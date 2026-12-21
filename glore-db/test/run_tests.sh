#!/bin/bash
# Tests locaux PostgreSQL 16 (sans Supabase réel). Voir le rapport pour ce que ces tests NE prouvent PAS.
S=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)
source $S/test/lib.sh
A=${ID[admin]}; SELL1=${ID[sell1]}; SELL2=${ID[sell2]}; BUY1=${ID[buy1]}; BUY2=${ID[buy2]}; BUY3=${ID[buy3]}; AFF1=${ID[aff1]}; AFF2=${ID[aff2]}; MAL=${ID[mal]}; UNC=${ID[unc]}
VH1=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; VH2=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb; VH3=cccccccccccccccccccccccccccccccc

section "0. Préparation (comptes de test)"
S "création des comptes (profil + rôle acheteur automatiques)" pg "
insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data,raw_app_meta_data) values
 ('$A','admin@test.local',now(),'{}','{}'),('$SELL1','sell1@test.local',now(),'{\"name\":\"Vendeur Un\"}','{}'),('$SELL2','sell2@test.local',now(),'{\"name\":\"Vendeur Deux\"}','{}'),
 ('$BUY1','buy1@test.local',now(),'{}','{}'),('$BUY2','buy2@test.local',now(),'{}','{}'),('$BUY3','buy3@test.local',now(),'{}','{}'),
 ('$AFF1','aff1@test.local',now(),'{}','{}'),('$AFF2','aff2@test.local',now(),'{}','{}'),
 ('$MAL','mal@test.local',now(),'{\"role\":\"admin\",\"roles\":[\"admin\"],\"is_admin\":true}','{\"role\":\"admin\",\"roles\":[\"admin\"],\"claims_admin\":true}'),
 ('$UNC','unc@test.local',null,'{}','{}');
-- le premier administrateur est créé directement en base (jamais par l'interface)
insert into public.user_roles(user_id, role) values ('$A','admin');"
S "seed chargé" pg "\\i $S/migrations/countries_seed.sql
\\i $S/migrations/seed.sql"
T "10 comptes = 10 profils" pg "select count(*) from profiles" 10
T "chaque compte n'a QUE le rôle acheteur (sauf l'admin créé en base)" pg "select count(*) from user_roles where role='buyer'" 10
T "un seul admin en base" pg "select count(*) from user_roles where role='admin'" 1

section "1. Faux administrateur : métadonnées et jeton falsifiés"
T "compte inscrit avec metadata role=admin : aucun rôle admin attribué" pg "select count(*) from user_roles where user_id='$MAL' and role='admin'" 0
T "is_admin() faux pour mal même avec jeton falsifié (app_metadata/user_metadata admin) en aal2" "u:mal:aal2:forge" "select app.is_admin()" f
T "is_admin() vrai pour le vrai admin en aal2" "u:admin:aal2" "select app.is_admin()" t
T "is_admin() FAUX pour le vrai admin en aal1 (sans double authentification)" "u:admin:aal1" "select app.is_admin()" f
T "is_admin() faux sans jeton (anon)" anon "select app.is_admin()" f
E "mal ne peut pas s'ajouter le rôle admin" "u:mal:aal2:forge" "insert into user_roles(user_id,role) values ('$MAL','admin')" "permission denied|row-level security"
E "mal ne peut pas modifier un rôle existant" "u:mal:aal2:forge" "update user_roles set role='admin' where user_id='$MAL'" "permission denied"
E "mal ne peut pas supprimer de rôle" "u:mal:aal2:forge" "delete from user_roles where user_id='$MAL'" "permission denied"
E "même le vrai admin en aal2 ne peut pas créer d'admin par l'API (aucune règle d'écriture)" "u:admin:aal2" "insert into user_roles(user_id,role) values ('$MAL','admin')" "permission denied|row-level security"
E "mal ne peut pas changer son statut de profil" "u:mal" "update profiles set status='active' where id='$MAL'" "permission denied"
E "mal ne peut pas lire auth.users" "u:mal" "select * from auth.users" "permission denied"
E "mal ne peut pas modifier auth.users (métadonnées)" "u:mal" "update auth.users set raw_app_meta_data='{\"role\":\"admin\"}'" "permission denied"
S "mal peut modifier son nom affiché" "u:mal" "update profiles set display_name='Mal' where id='$MAL'"
E "fonction admin refusée à mal (aal2 + jeton falsifié)" "u:mal:aal2:forge" "select public.confirm_payment('$MAL')" "admin_required"
E "fonction admin refusée au vrai admin en aal1" "u:admin:aal1" "select public.set_commission('global',null,1000,0,3000)" "admin_required"
E "fonction admin refusée à anon" anon "select public.set_commission('global',null,1000,0,3000)" "permission denied"
T "journal d'audit invisible pour le vrai admin en aal1" "u:admin:aal1" "select count(*) from audit_log" 0
T "journal d'audit visible pour l'admin en aal2" "u:admin:aal2" "select (count(*)>0) from audit_log" t
# Détournement du search_path : table temporaire factice user_roles qui ferait de mal un admin
T "table temporaire factice user_roles : is_admin() reste faux (search_path sûr)" "u:mal:aal2:forge" "create temp table user_roles(user_id uuid, role text); insert into user_roles values ('$MAL','admin'); create temp table profiles(id uuid, status text); insert into profiles values ('$MAL','active'); select app.is_admin();" f

section "2. Droits : aucune fonction ni table ouverte par erreur"
T "toutes les tables de public ont la RLS activée" pg "select count(*) from pg_tables where schemaname='public' and not rowsecurity" 0
T "toutes les fonctions SECURITY DEFINER ont un search_path fixé finissant par pg_temp" pg "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','app') and p.prosecdef and not exists (select 1 from unnest(coalesce(p.proconfig,'{}')) c where c like 'search_path=%pg_temp')" 0
T "aucune fonction de public/app exécutable par PUBLIC" pg "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','app') and has_function_privilege('public', p.oid, 'execute')" 0
T "anon n'a le droit d'exécuter AUCUNE fonction de public" pg "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and has_function_privilege('anon', p.oid, 'execute')" 0
T "authenticated : seules app.is_admin() est exécutable dans le schéma app" pg "select string_agg(p.proname, ',') from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='app' and has_function_privilege('authenticated', p.oid, 'execute')" is_admin
T "service_role n'a que 7 fonctions exécutables (track_click, submit_report, expire_orders, run_retention, verify_chains, gw_attach_reference, gw_apply_event)" pg "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and has_function_privilege('service_role', p.oid, 'execute')" 7
T "anon : aucune écriture sur aucune table" pg "select count(*) from information_schema.role_table_grants where grantee='anon' and table_schema='public' and privilege_type in ('INSERT','UPDATE','DELETE','TRUNCATE')" 0
T "authenticated : aucun TRUNCATE ni DELETE hors 3 tables ouvertes" pg "select count(*) from information_schema.role_table_grants where grantee='authenticated' and table_schema='public' and privilege_type in ('TRUNCATE') or (grantee='authenticated' and table_schema='public' and privilege_type='DELETE' and table_name not in ('notifications','product_files','promo_optins'))" 0
T "colonnes sensibles : anon n'a aucun droit de lecture sur payout_details/buyer_id/rejection_reason" pg "select count(*) from information_schema.column_privileges where grantee='anon' and table_schema='public' and column_name in ('payout_details','buyer_id','rejection_reason','payer_phone','account_number') and privilege_type='SELECT' and table_name <> 'payment_accounts'" 0
# Chaque fonction admin refuse tout appelant non-admin, quels que soient les arguments (test automatique sur la liste réelle)
ADMIN_FUNCS=$(V pg "select p.oid::regprocedure::text from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.prosrc like '%app.require_admin()%' and p.proname not in ('verify_chains','create_promo') order by 1")
n=0; bad=0; for f in $ADMIN_FUNCS; do :; done
while IFS= read -r sig; do
  [ -z "$sig" ] && continue; n=$((n+1)); nm=${sig%%(*}; args=${sig#*(}; args=${args%)}
  call="select $nm("; first=1; IFS=',' read -ra TY <<<"$args"
  for t in "${TY[@]}"; do [ -z "$t" ] && continue; [ $first -eq 0 ] && call="$call,"; call="$call null::$t"; first=0; done; call="$call)"
  for who in "u:mal:aal2:forge" "u:admin:aal1" "u:buy1:aal2"; do run "$who" "$call"; if ! { [ $RC -ne 0 ] && grep -q "admin_required" <<<"$ERR"; }; then bad=$((bad+1)); echo "    contournement possible: $sig par $who -> $ERR"; fi; done
done <<<"$ADMIN_FUNCS"
C "les $n fonctions d'administration refusent mal / admin aal1 / acheteur (3 profils chacune)" "$bad" 0
SERVICE_FUNCS="public.track_click(text,uuid,text,text,text) public.submit_report(uuid,text,text,text,text,text,uuid) public.expire_orders() public.run_retention()"
bad=0; for sig in $SERVICE_FUNCS; do nm=${sig%%(*}; args=${sig#*(}; args=${args%)}; call="select $nm("; first=1; IFS=',' read -ra TY <<<"$args"; for t in "${TY[@]}"; do [ -z "$t" ] && continue; [ $first -eq 0 ] && call="$call,"; call="$call null::$t"; first=0; done; call="$call)"
  for who in anon "u:mal:aal2:forge" "u:admin:aal2"; do run "$who" "$call"; grep -qiE "permission denied|service_required" <<<"$ERR" && [ $RC -ne 0 ] || { bad=$((bad+1)); echo "    $sig ouvert à $who"; }; done; done
C "les 4 fonctions réservées au serveur refusent anon, utilisateurs et même l'admin" "$bad" 0
E "appel direct d'une fonction interne app.* refusé" "u:mal" "select app.require_admin()" "permission denied"
E "appel direct de app.eval_promo refusé" "u:mal" "select * from app.eval_promo('X', null, null, 'USD', 1)" "permission denied"
E "authenticated ne peut pas créer d'objet dans public" "u:mal" "create function public.evil() returns int language sql as 'select 1'" "permission denied"
E "create_promo « plateforme » refusé à un non-admin" "u:mal:aal2:forge" "select public.create_promo('HACK','platform',5000)" "admin_required"
E "create_promo « plateforme » refusé à l'admin en aal1" "u:admin:aal1" "select public.create_promo('HACK','platform',5000)" "admin_required"

section "3. Vendeur : candidature, produit, validation (avant toute commission configurée)"
CAT=$(V pg "select id from categories where slug='ebooks'")
E "compte non confirmé ne peut pas devenir vendeur" "u:unc" "select public.apply_seller('Boutique X','boutique-x')" "email_not_confirmed"
S "SELL2 candidate" "u:sell2" "select public.apply_seller('Boutique Deux','boutique-deux','{\"fr\":\"Ebooks\"}','CD','Lubumbashi')"
S "SELL1 candidate" "u:sell1" "select public.apply_seller('Boutique Un','boutique-un','{}','CD','Kinshasa')"
E "vendeur en attente ne peut pas créer de produit" "u:sell2" "insert into products(seller_id,category_id,slug,title,price,currency,rights_confirmed) values ('$SELL2','$CAT','e1','{\"fr\":\"E1\"}',5000,'USD',true)" "row-level security"
E "mal ne peut pas approuver un vendeur" "u:mal:aal2:forge" "select public.approve_seller('$SELL2', true)" "admin_required"
T "vendeur en attente invisible pour le public" anon "select count(*) from sellers" 0
S "l'admin (aal2) approuve SELL2" "u:admin:aal2" "select public.approve_seller('$SELL2', true)"
S "l'admin (aal2) approuve SELL1" "u:admin:aal2" "select public.approve_seller('$SELL1', true)"
T "SELL2 a maintenant le rôle seller" pg "select count(*) from user_roles where user_id='$SELL2' and role='seller'" 1
E "SELL2 ne peut pas s'auto-approuver / changer son statut" "u:sell2" "update sellers set status='approved' where id='$SELL2'" "permission denied"
T "SELL2 ne peut pas écrire dans un autre vendeur (0 ligne modifiée)" "u:sell2" "with u as (update sellers set shop_name='Piraté' where id='$SELL1' returning 1) select count(*) from u" 0
T "…et la boutique de SELL1 n'a pas changé" pg "select shop_name from sellers where id='$SELL1'" "Boutique Un"
P2=$(V u:sell2 "insert into products(seller_id,category_id,slug,title,description,price,currency,rights_confirmed,affiliate_bps,delivery_type) values ('$SELL2','$CAT','ebook-p2','{\"fr\":\"Ebook P2\"}','{\"fr\":\"desc\"}',5000,'USD',true,2000,'pdf') returning id")
P1=$(V u:sell1 "insert into products(seller_id,category_id,slug,title,price,currency,rights_confirmed,affiliate_bps,delivery_type) values ('$SELL1','$CAT','template-p1','{\"fr\":\"Template P1\"}',2000,'USD',true,1000,'file') returning id")
C "produits P1 et P2 créés en brouillon" "$(V pg "select string_agg(status,',' order by slug) from products")" "draft,draft"
E "SELL2 ne peut pas créer un produit au nom de SELL1" "u:sell2" "insert into products(seller_id,category_id,slug,title,price,currency) values ('$SELL1','$CAT','vol','{}',100,'USD')" "row-level security"
E "SELL2 ne peut pas se publier lui-même (colonne status interdite)" "u:sell2" "update products set status='published' where id='$P2'" "permission denied"
E "SELL2 ne peut pas insérer directement un produit déjà publié" "u:sell2" "insert into products(seller_id,category_id,slug,title,price,currency,status) values ('$SELL2','$CAT','p-direct','{}',100,'USD','published')" "permission denied"
E "prix zéro refusé (produits gratuits exclus)" "u:sell2" "update products set price=0 where id='$P2'" "check constraint|violates"
E "soumission sans fichier refusée" "u:sell2" "select public.submit_product('$P2')" "no_file"
E "fichier hors du dossier du vendeur refusé" "u:sell2" "insert into product_files(product_id,kind,storage_path,file_name) values ('$P2','storage','$SELL1/vol.pdf','vol.pdf')" "row-level security"
S "fichier dans le dossier du vendeur accepté" "u:sell2" "insert into product_files(product_id,kind,storage_path,file_name,size_bytes) values ('$P2','storage','$SELL2/p2.pdf','p2.pdf',1000)"
S "fichier de SELL1" "u:sell1" "insert into product_files(product_id,kind,storage_path,file_name) values ('$P1','storage','$SELL1/p1.zip','p1.zip')"
E "soumission refusée tant que l'admin n'a PAS fixé de commission (aucun taux imposé par défaut)" "u:sell2" "select public.submit_product('$P2')" "commission_not_configured"

section "4. Commissions, taux de change, moyen de paiement (VALEURS DE TEST, pas des recommandations)"
E "plafond de garde : commission GLORE 60 % refusée" "u:admin:aal2" "select public.set_commission('global',null,6000,0,3000)" "platform_bps_above_guard"
E "scope global avec scope_id refusé" "u:admin:aal2" "select public.set_commission('global','$P2',1000,0,3000)" "check constraint|violates"
S "commission globale de test : 10 % GLORE, affilié 0–30 % du reste" "u:admin:aal2" "select public.set_commission('global',null,1000,0,3000)"
E "commission_settings : modification interdite (même admin)" "u:admin:aal2" "update commission_settings set platform_bps=0" "permission denied"
E "commission_settings : modification interdite (même postgres)" pg "update commission_settings set platform_bps=0" "immutable_table"
S "taux de change de test USD→CDF 2800" "u:admin:aal2" "select public.set_exchange_rate('USD','CDF',2800,'test')"
E "taux de change : modification interdite" pg "update exchange_rates set rate=1" "immutable_table"
S "ajout d'un compte de réception de test" "u:admin:aal2" "insert into payment_accounts(method_id,operator,account_number,holder_name) select id,'Test Money','000111222','GLORE TEST' from payment_methods"

section "5b. Verrou strict des paiements réels (migration 006) — fermé par défaut"
REF=aaaaaaaaaaaaaaaaaaaa; SHA=$(printf 'a%.0s' $(seq 64)); NOTE='TEST LOCAL - faux justificatif, base jetable'
API="set request.jwt.claims='{\"role\":\"service_role\"}';"
T "le verrou est FERMÉ dès l'installation" pg "select app.real_payments_unlocked()" f
T "un compte connecté voit seulement « verrouillé » (aucune preuve exposée)" "u:buy1" "select public.payments_status()::text" '{"unlocked": false, "database_kind": "production"}'
T "le vrai admin (aal2) voit l'état détaillé" "u:admin:aal2" "select (public.payments_status()->>'unlocked')" false
E "l'admin (aal2) ne peut pas activer un moyen de paiement : real_payments_locked" "u:admin:aal2" "update payment_methods set enabled=true" "real_payments_locked"
E "l'admin ne peut pas créer un moyen déjà activé : real_payments_locked" "u:admin:aal2" "insert into payment_methods(code,name,type,mode,state,enabled) values ('z','{}','mobile_money','manual','manual',true)" "real_payments_locked"
E "même le propriétaire de la base (postgres) ne peut pas activer un moyen tant que le verrou est fermé" pg "update payment_methods set enabled=true" "real_payments_locked"
T "aucun moyen de paiement n'est activé" pg "select count(*) from payment_methods where enabled" 0
E "anon ne peut pas lire le verrou" anon "select * from app.launch_gate" "permission denied"
E "authenticated ne peut pas lire le verrou" "u:buy1" "select * from app.launch_gate" "permission denied"
E "l'admin (aal2) ne peut pas lire/modifier la table du verrou" "u:admin:aal2" "update app.launch_gate set real_payments_unlocked=true" "permission denied"
E "la clé service ne peut pas modifier la table du verrou" service "update app.launch_gate set real_payments_unlocked=true" "permission denied"
E "l'admin (aal2) ne peut pas appeler la fonction d'ouverture" "u:admin:aal2" "select app.unlock_real_payments('$REF','$SHA',true,'$NOTE')" "permission denied"
E "la clé service ne peut pas appeler la fonction d'ouverture" service "select app.unlock_real_payments('$REF','$SHA',true,'$NOTE')" "permission denied"
E "même en superutilisateur, un contexte API (jeton présent) ne peut pas ouvrir" pg "$API select app.unlock_real_payments('$REF','$SHA',true,'$NOTE')" "launch_gate_locked"
E "même en superutilisateur, un UPDATE direct en contexte API est refusé" pg "$API update app.launch_gate set real_payments_unlocked=true, supabase_project_ref='$REF', test_report_sha256='$SHA', email_confirmation_on=true, unlocked_at=now()" "launch_gate_locked"
E "preuve manquante : référence de projet invalide refusée" pg "select app.unlock_real_payments('LOCAL-TEST','$SHA',true,'$NOTE')" "check constraint|violates"
E "preuve manquante : empreinte du rapport invalide refusée" pg "select app.unlock_real_payments('$REF','abc',true,'$NOTE')" "check constraint|violates"
E "preuve manquante : confirmation d'e-mail non réactivée refusée" pg "select app.unlock_real_payments('$REF','$SHA',false,'$NOTE')" "check constraint|violates"
E "justification obligatoire" pg "select app.unlock_real_payments('$REF','$SHA',true,'')" "launch_gate_note_required"
T "après ces refus, le verrou est toujours fermé" pg "select app.real_payments_unlocked()" f
E "suppression du verrou refusée (même postgres)" pg "delete from app.launch_gate" "launch_gate_locked"
E "TRUNCATE du verrou refusé (même postgres)" pg "truncate app.launch_gate" "launch_gate_locked"
T "aucune ouverture n'est journalisée" pg "select count(*) from app.launch_gate_log" 0
S "OUVERTURE légitime (session propriétaire, 3 preuves + justification) — sur la base de TEST uniquement" pg "select app.unlock_real_payments('$REF','$SHA',true,'$NOTE')"
T "verrou ouvert" pg "select app.real_payments_unlocked()" t
T "l'admin voit les preuves enregistrées" "u:admin:aal2" "select public.payments_status()->>'project_ref'" "$REF"
T "un compte connecté voit seulement « ouvert » (sans preuve)" "u:buy1" "select public.payments_status()::text" '{"unlocked": true, "database_kind": "production"}'
E "anon ne peut pas appeler payments_status" anon "select public.payments_status()" "permission denied"
T "l'ouverture est journalisée" pg "select count(*) from app.launch_gate_log where action='unlock'" 1
E "le journal est non modifiable (même postgres)" pg "update app.launch_gate_log set note='x'" "immutable_table"
E "le journal est non effaçable (même postgres)" pg "delete from app.launch_gate_log" "immutable_table"
S "activation du moyen de paiement manuel" "u:admin:aal2" "update payment_methods set enabled=true"
E "un moyen « planned » ne peut pas être activé" "u:admin:aal2" "insert into payment_methods(code,name,type,mode,state,provider_code,enabled) values ('x','{}','card','automatic','planned','card_psp',true)" "check constraint|violates"
E "un moyen « active » sans test réel daté est refusé" "u:admin:aal2" "insert into payment_methods(code,name,type,mode,state,provider_code,enabled) values ('y','{}','card','automatic','active','card_psp',false)" "check constraint|violates"
T "mal ne peut pas modifier les moyens de paiement (0 ligne modifiée)" "u:mal:aal2:forge" "with u as (update payment_methods set enabled=false returning 1) select count(*) from u" 0
T "mal ne voit pas les numéros de compte inactifs" "u:mal" "select count(*) from payment_accounts where not active" 0
PM=$(V pg "select id from payment_methods limit 1")
E "réglage inconnu refusé" "u:admin:aal2" "insert into settings(key,value) values ('typo_hold','3')" "unknown_setting"
E "réglage hors bornes refusé (hold_days=999)" "u:admin:aal2" "update settings set value='999' where key='hold_days'" "setting_out_of_bounds"
E "réglage non numérique refusé" "u:admin:aal2" "update settings set value='\"abc\"' where key='hold_days'" "setting_must_be_number"
T "mal ne peut pas modifier les réglages (0 ligne modifiée)" "u:mal:aal2:forge" "with u as (update settings set value='0' where key='hold_days' returning 1) select count(*) from u" 0
T "…et le réglage n'a pas bougé" pg "select value from settings where key='hold_days'" 14
S "SELL2 soumet son produit" "u:sell2" "select public.submit_product('$P2')"
S "SELL1 soumet son produit" "u:sell1" "select public.submit_product('$P1')"
E "mal ne peut pas valider un produit" "u:mal:aal2:forge" "select public.review_product('$P2', true)" "admin_required"
E "SELL2 ne peut pas auto-valider" "u:sell2" "select public.review_product('$P2', true)" "admin_required"
T "produit en revue invisible pour le public" anon "select count(*) from products" 0
S "l'admin publie P2" "u:admin:aal2" "select public.review_product('$P2', true)"
S "l'admin publie P1" "u:admin:aal2" "select public.review_product('$P1', true)"
T "le public voit 2 produits publiés" anon "select count(*) from products" 2
E "le public ne peut pas lire la raison de refus" anon "select rejection_reason from products" "permission denied"
E "le public ne peut pas lire les coordonnées de versement vendeur" anon "select payout_details from sellers" "permission denied"
E "un autre utilisateur ne peut pas lire payout_details vendeur" "u:buy1" "select payout_details from sellers" "permission denied"
T "SELL2 ne peut plus modifier directement son produit publié (0 ligne modifiée, révision obligatoire)" "u:sell2" "with u as (update products set price=1 where id='$P2' returning 1) select count(*) from u" 0
T "…le prix n'a pas changé" pg "select price from products where id='$P2'" 5000
S "SELL2 propose une révision (nouveau titre)" "u:sell2" "select public.submit_revision('$P2','{\"title\":{\"fr\":\"Ebook P2 v2\"}}')"
REV=$(V pg "select id from product_revisions limit 1")
E "mal ne peut pas valider une révision" "u:mal:aal2:forge" "select public.review_revision('$REV', true)" "admin_required"
S "l'admin valide la révision" "u:admin:aal2" "select public.review_revision('$REV', true)"
T "le titre est mis à jour après validation" anon "select title->>'fr' from products where id='$P2'" "Ebook P2 v2"

# ---------- aides ----------
mkorder() { # <qui> <produit> <devise> <idem> [promo] [clic]
  V "$1" "select public.create_order('$2','$PM','$3','$4',$( [ -n "$5" ] && echo "'$5'" || echo null ),$( [ -n "$6" ] && echo "'$6'" || echo null ))->>'order_id'"; }
paysub() { # <acheteur> <commande> <référence> [téléphone]
  V "u:$1" "select public.submit_payment('$2','$3',$( [ -n "$4" ] && echo "'$4'" || echo null))->>'ok'"; }
payconf() { # <acheteur> <commande> <référence> [téléphone]  -> 't' si confirmé
  paysub "$1" "$2" "$3" "$4" >/dev/null; V "u:admin:aal2" "select public.confirm_payment('$2')->>'ok'"; }
led() { V pg "select coalesce(sum(amount),0) from commission_ledger where order_id='$1' and party='$2'"; }
bal() { V "u:$1" "select $2 from my_balances() where party='$3' and currency='$4'"; }

section "5. Affiliation, codes promo, commandes"
E "un acheteur ne peut pas enregistrer de clic (fonction serveur)" "u:buy1" "select public.track_click('X','$P2','$VH1')" "permission denied|service_required"
E "anon non plus" anon "select public.track_click('X','$P2','$VH1')" "permission denied"
C "AFF1 devient affilié" "$(V u:aff1 "select public.become_affiliate('AFFONE')")" AFFONE
C "AFF2 devient affilié" "$(V u:aff2 "select public.become_affiliate('AFFTWO')")" AFFTWO
T "devenir affilié ne donne pas d'autre rôle que affiliate" pg "select string_agg(role,',' order by role) from user_roles where user_id='$AFF1'" "affiliate,buyer"
T "code affilié inconnu : pas de clic enregistré" service "select public.track_click('NOPE0000','$P2','$VH1')" ""
CK1=$(V service "select public.track_click('AFFONE','$P2','$VH1','CD','example.com')")
CK1b=$(V service "select public.track_click('AFFONE','$P2','$VH1','CD','example.com')")
C "deux clics identiques en 10 minutes = un seul clic enregistré" "$CK1b" "$CK1"
T "le clic expire dans 30 jours" pg "select (expires_at between now()+interval '29 days 23 hours' and now()+interval '30 days 1 hour') from affiliate_clicks where id='$CK1'" t
E "visiteur invalide refusé" service "select public.track_click('AFFONE','$P2','court')" "invalid_visitor"

OA=$(mkorder u:buy1 "$P2" USD idemA0001 "" "$CK1")
T "commande A : montant 50,00 \$ = 5000, attribuée au clic AFF1" pg "select paid_amount||'/'||attribution_source||'/'||(affiliate_id='$AFF1') from orders where id='$OA'" "5000/click/true"
C "idempotence : même clé = même commande" "$(mkorder u:buy1 "$P2" USD idemA0001 "" "$CK1")" "$OA"
T "…et une seule commande existe" pg "select count(*) from orders" 1
E "même clé pour un autre produit refusée" "u:buy1" "select public.create_order('$P1','$PM','USD','idemA0001',null,null)" "idempotency_conflict"
E "clé d'idempotence trop courte refusée" "u:buy1" "select public.create_order('$P2','$PM','USD','x',null,null)" "idempotency_key_required"
E "un vendeur ne peut pas acheter son propre produit" "u:sell2" "select public.create_order('$P2','$PM','USD','idemSELF001',null,null)" "own_product"
E "anon ne peut pas commander" anon "select public.create_order('$P2','$PM','USD','idemANON001',null,null)" "permission denied"
E "devise de paiement non proposée refusée" "u:buy1" "select public.create_order('$P2','$PM','EUR','idemEUR0001',null,null)" "payment_method_unavailable"
OSELF=$(mkorder u:aff1 "$P2" USD idemSELF002 "" "$CK1")
T "AUTO-AFFILIATION : l'affilié qui achète via son propre clic ne reçoit aucune commission" pg "select coalesce(affiliate_id::text,'aucun')||'/'||coalesce(attribution_source,'aucune') from orders where id='$OSELF'" "aucun/aucune"
S "annulation de cette commande" "u:aff1" "select public.cancel_order('$OSELF')"
E "annulation de la commande d'un autre refusée" "u:buy2" "select public.cancel_order('$OA')" "invalid_state"

# Dernier clic valide : un visiteur clique AFF1 puis AFF2 -> AFF2 gagne
VH5x=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
CKa=$(V service "select public.track_click('AFFONE','$P2','$VH5x','CD')")
sleep 1; V service "select public.track_click('AFFTWO','$P2','$VH5x','CD')" >/dev/null
OLAST=$(mkorder u:buy3 "$P2" USD idemLAST001 "" "$CKa")
T "DERNIER CLIC : AFF2 (dernier clic valide) l'emporte sur AFF1" pg "select (affiliate_id='$AFF2')||'/'||attribution_source from orders where id='$OLAST'" "true/click"
S "annulation" "u:buy3" "select public.cancel_order('$OLAST')"
# Clic expiré : ignoré
CKold=$(V pg "insert into affiliate_clicks(affiliate_id,product_id,visitor_hash,created_at,expires_at) values ('$AFF1','$P2','ffffffffffffffffffffffffffffffff',now()-interval '31 days',now()-interval '1 day') returning id")
OOLD=$(mkorder u:buy3 "$P2" USD idemOLD0001 "" "$CKold")
T "clic expiré (31 jours) : aucune attribution" pg "select coalesce(affiliate_id::text,'aucun') from orders where id='$OOLD'" aucun
S "annulation" "u:buy3" "select public.cancel_order('$OOLD')"

section "5b. Codes promo"
E "code GLORE : seul l'admin peut en créer" "u:sell2" "select public.create_promo('GLORE10','platform',1000)" "admin_required"
S "l'admin crée GLORE10 (10 %)" "u:admin:aal2" "select public.create_promo('GLORE10','platform',1000)"
E "réduction à 100 % refusée (produits gratuits exclus)" "u:admin:aal2" "select public.create_promo('FULL100','platform',10000)" "discount_not_allowed"
E "réduction nulle refusée" "u:admin:aal2" "select public.create_promo('ZERO0','platform',0)" "discount_not_allowed"
S "SELL2 crée un code vendeur S2OFF20 (20 %)" "u:sell2" "select public.create_promo('S2OFF20','seller',2000)"
E "un acheteur simple ne peut pas créer de code" "u:buy1" "select public.create_promo('BUYER10','seller',1000)" "seller_not_approved"
E "un vendeur ne peut pas créer un code sur le produit d'un autre" "u:sell2" "select public.create_promo('STEAL10','seller',1000,'product','$P1')" "not_your_product"
S "AFF2 crée un code affilié AFF2PROMO (10 %)" "u:aff2" "select public.create_promo('AFF2PROMO','affiliate',1000)"
E "code affilié au-dessus du plafond refusé" "u:aff2" "select public.create_promo('AFFBIG','affiliate',1500)" "discount_above_affiliate_cap"
E "code en double refusé" "u:aff1" "select public.create_promo('AFF2PROMO','affiliate',500)" "duplicate key|unique"
T "…aucune ligne visible même avec le droit de lecture" "u:buy1" "select count(*) from promo_codes" 0
E "GLORE10 inutilisable tant que le vendeur n'a pas accepté la promotion" "u:buy3" "select public.create_order('$P2','$PM','USD','idemGL000001','GLORE10',null)" "invalid_promo"
E "un acheteur simple ne peut pas rejoindre un code GLORE" "u:buy1" "select public.join_platform_promo('GLORE10')" "seller_not_approved"
E "code GLORE inexistant refusé" "u:sell2" "select public.join_platform_promo('NOPE')" "invalid_promo"
E "un vendeur ne peut pas inscrire un autre vendeur par insertion directe" "u:sell1" "insert into promo_optins(promo_id,seller_id) select id,'$SELL2' from promo_codes" "permission denied"
S "SELL2 accepte les codes GLORE" "u:sell2" "select public.join_platform_promo('GLORE10')"
T "…l'inscription existe bien (1 ligne)" pg "select count(*) from promo_optins where seller_id='$SELL2'" 1
T "aperçu du code : réduction 500 sur 5000" "u:buy3" "select public.preview_promo('GLORE10','$P2')->>'discount'" 500

CK2=$(V service "select public.track_click('AFFONE','$P2','$VH2','CD')")
OPA=$(mkorder u:buy2 "$P2" USD idemPA000001 AFF2PROMO "$CK2")
T "CODE AFFILIÉ PRIORITAIRE : AFF2 gagne malgré le clic AFF1 ; réduction 10 % -> 4500" pg "select (affiliate_id='$AFF2')||'/'||attribution_source||'/'||paid_amount||'/'||discount_amount from orders where id='$OPA'" "true/code/4500/500"
E "même code une seconde fois par le même acheteur refusé (1 usage par personne)" "u:buy2" "select public.create_order('$P2','$PM','USD','idemPA000002','AFF2PROMO',null)" "invalid_promo"
E "AUTO-AFFILIATION par code : AFF2 ne peut pas utiliser son propre code" "u:aff2" "select public.create_order('$P2','$PM','USD','idemPA000003','AFF2PROMO',null)" "self_affiliation"
CK3=$(V service "select public.track_click('AFFONE','$P2','$VH3','CD')")
OGL=$(mkorder u:buy3 "$P2" USD idemGL000002 GLORE10 "$CK3")
T "CODE GLORE : réduction appliquée mais le clic AFF1 reste l'attribution" pg "select (affiliate_id='$AFF1')||'/'||attribution_source||'/'||paid_amount from orders where id='$OGL'" "true/click/4500"
S "annulation" "u:buy3" "select public.cancel_order('$OGL')"
OSV=$(mkorder u:buy1 "$P2" USD idemSV000001 S2OFF20 "$CK1")
T "CODE VENDEUR : réduction 20 % -> 4000, attribution par clic conservée" pg "select (affiliate_id='$AFF1')||'/'||attribution_source||'/'||paid_amount from orders where id='$OSV'" "true/click/4000"
S "annulation" "u:buy1" "select public.cancel_order('$OSV')"
E "code vendeur sur le produit d'un autre vendeur refusé" "u:buy1" "select public.create_order('$P1','$PM','USD','idemSV000002','S2OFF20',null)" "invalid_promo"
S "code affilié expiré inséré en base (test)" pg "insert into promo_codes(code,owner_type,owner_id,discount_type,percent_bps,valid_from,valid_until) values ('AFFOLD','affiliate','$AFF2','percent',500,now()-interval '40 days',now()-interval '1 day')"
NB=$(V pg "select count(*) from orders where buyer_id='$BUY3'")
E "CODE AFFILIÉ EXPIRÉ : refusé, il ne remplace jamais l'attribution" "u:buy3" "select public.create_order('$P2','$PM','USD','idemOLD00002','AFFOLD','$CK3')" "invalid_promo"
C "…aucune commande n'a été créée par cette tentative" "$(V pg "select count(*) from orders where buyer_id='$BUY3'")" "$NB"
E "produit gratuit impossible (prix > 0 imposé)" "u:sell2" "insert into products(seller_id,category_id,slug,title,price,currency) values ('$SELL2','$CAT','gratuit','{}',0,'USD')" "check constraint|violates"

section "6. Paiement, commissions exactes, blocage 14 jours"
T "commande A : en attente de paiement, 0 écriture comptable" pg "select count(*) from commission_ledger" 0
E "numéro de référence trop court refusé" "u:buy1" "select public.submit_payment('$OA','12')" "invalid_reference"
E "un autre acheteur ne peut pas payer la commande de buy1" "u:buy2" "select public.submit_payment('$OA','MPA0000001')" "not_found"
C "buy1 déclare son paiement" "$(paysub buy1 "$OA" MP-A-0001 +243970111222)" true
E "mal ne peut pas confirmer un paiement" "u:mal:aal2:forge" "select public.confirm_payment('$OA')" "admin_required"
E "l'admin sans double authentification ne peut pas confirmer" "u:admin:aal1" "select public.confirm_payment('$OA')" "admin_required"
T "…aucune écriture comptable après ces refus" pg "select count(*) from commission_ledger" 0
C "l'admin (aal2) confirme" "$(V u:admin:aal2 "select public.confirm_payment('$OA')->>'ok'")" true
C "VENDEUR : 36 \$ (3600)" "$(led $OA seller)" 3600
C "GLORE : 5 \$ (500)" "$(led $OA platform)" 500
C "AFFILIÉ : 9 \$ (900)" "$(led $OA affiliate)" 900
C "total des parts = montant payé exactement" "$(V pg "select sum(amount) from commission_ledger where order_id='$OA'")" 5000
T "l'affilié des écritures est bien AFF1" pg "select count(*) from commission_ledger where order_id='$OA' and party='affiliate' and party_id='$AFF1'" 1
T "blocage : parts disponibles seulement dans ~14 jours" pg "select count(*) from commission_ledger where order_id='$OA' and available_at > now()+interval '13 days'" 3
T "confirmation rejouée : sans effet (idempotente)" "u:admin:aal2" "select public.confirm_payment('$OA')->>'already'" true
T "…toujours 3 écritures" pg "select count(*) from commission_ledger where order_id='$OA'" 3
T "téléchargement créé pour l'acheteur" pg "select count(*) from downloads where buyer_id='$BUY1'" 1
T "notification de vente pour le vendeur" pg "select count(*) from notifications where user_id='$SELL2' and type='sale'" 1
T "SELL2 : 36 \$ en attente, 0 disponible" "u:sell2" "select pending||'/'||available from my_balances() where party='seller' and currency='USD'" "3600/0"
S "SELL2 renseigne ses coordonnées de versement" "u:sell2" "update sellers set payout_method='mobile_money', payout_details='+243000000222' where id='$SELL2'"
E "versement refusé pendant le blocage" "u:sell2" "select public.request_payout('seller','USD',100)" "insufficient_available_balance"
E "un acheteur simple n'est pas bénéficiaire" "u:buy1" "select public.request_payout('seller','USD',100)" "not_a_beneficiary"
C "buy2 déclare son paiement pour la commande avec code AFF2PROMO" "$(paysub buy2 "$OPA" MP-A-0001)" false
T "…référence déjà utilisée : refusée" "u:buy2" "select public.submit_payment('$OPA','MP-A-0001')->>'error'" provider_ref_already_used
T "…et une alerte de fraude est créée à chaque tentative (2 tentatives)" pg "select count(*) from fraud_flags where rule='provider_ref_reuse'" 2
C "buy2 déclare avec une vraie référence puis l'admin confirme" "$(payconf buy2 "$OPA" MP-B-0002)" true
C "commande avec code : vendeur 32,40 \$ (3240)" "$(led $OPA seller)" 3240
C "commande avec code : GLORE 4,50 \$ (450)" "$(led $OPA platform)" 450
C "commande avec code : AFF2 (code prioritaire) 8,10 \$ (810)" "$(V pg "select sum(amount) from commission_ledger where order_id='$OPA' and party='affiliate' and party_id='$AFF2'")" 810
C "total = montant réellement payé après remise (4500)" "$(V pg "select sum(amount) from commission_ledger where order_id='$OPA'")" 4500
T "SELL2 : 68,40 \$ en attente (3600 + 3240)" "u:sell2" "select pending from my_balances() where party='seller' and currency='USD'" 6840
T "calc_split : 5000 sur 10 %/20 % = 500/900/3600" pg "select platform||'/'||affiliate||'/'||seller from app.calc_split(5000,1000,2000)" "500/900/3600"
T "calc_split : somme exacte et jamais négative sur 20 000 cas (arrondis)" pg "select count(*) from generate_series(1,20000) g, lateral app.calc_split(g*7+1, ((g%31)*100)::int, ((g%101)*100)::int) c where c.platform+c.affiliate+c.seller <> g*7+1 or c.platform<0 or c.affiliate<0 or c.seller<0" 0

section "7. Versements et REMBOURSEMENT APRÈS VERSEMENT (vendeur, affilié, GLORE)"
S "l'admin met le blocage à 0 jour pour la suite des tests (réglage administrable)" "u:admin:aal2" "update settings set value='0' where key='hold_days'"
S "AFF1 renseigne ses coordonnées de versement" "u:aff1" "update affiliates set payout_method='mobile_money', payout_details='+243970000111' where id='$AFF1'"
E "AFF1 ne peut pas changer son propre statut" "u:aff1" "update affiliates set status='active' where id='$AFF1'" "permission denied"
CKb=$(V service "select public.track_click('AFFONE','$P2','$VH4x','CD')"); VH4x=dddddddddddddddddddddddddddddddd
CKb=$(V service "select public.track_click('AFFONE','$P2','$VH4x','CD')")
OB=$(mkorder u:buy3 "$P2" USD idemOB000001 "" "$CKb")
C "commande B (buy3, clic AFF1) confirmée" "$(payconf buy3 "$OB" MP-C-0003 '+243 970 000 111')" true
T "numéro de paiement = numéro de versement de l'affilié : alerte (sans blocage)" pg "select count(*) from fraud_flags where rule='possible_self_affiliation' and entity_id='$OB'" 1
C "B : vendeur 3600 / GLORE 500 / affilié 900" "$(led $OB seller)/$(led $OB platform)/$(led $OB affiliate)" "3600/500/900"
T "SELL2 : 36 \$ disponibles (blocage 0 jour) et 68,40 \$ encore en attente" "u:sell2" "select available||'/'||pending from my_balances() where party='seller' and currency='USD'" "3600/6840"
T "AFF1 : 9 \$ disponibles, 9 \$ en attente (commande A)" "u:aff1" "select available||'/'||pending from my_balances() where party='affiliate' and currency='USD'" "900/900"
E "versement supérieur au disponible refusé (le « en attente » ne compte pas)" "u:sell2" "select public.request_payout('seller','USD',3601)" "insufficient_available_balance"
PS=$(V u:sell2 "select public.request_payout('seller','USD',3600)")
S "SELL2 demande 36 \$" pg "select 1 where '$PS' ~ '^[0-9a-f-]{36}$'"
E "une seconde demande ouverte dans la même devise est refusée" "u:sell2" "select public.request_payout('seller','USD',1)" "duplicate key|one_open_payout|insufficient"
E "mal ne peut pas approuver un versement" "u:mal:aal2:forge" "select public.approve_payout('$PS')" "admin_required"
E "le vendeur ne peut pas modifier son versement" "u:sell2" "update payouts set status='paid' where id='$PS'" "permission denied"
S "l'admin approuve" "u:admin:aal2" "select public.approve_payout('$PS')"
E "marquer payé sans référence ni preuve refusé" "u:admin:aal2" "select public.mark_payout_paid('$PS','','')" "reference_and_proof_required"
S "marqué payé avec référence + preuve" "u:admin:aal2" "select public.mark_payout_paid('$PS','PAY-001','proofs/pay-001.png')"
S "rejouer le même marquage est sans effet" "u:admin:aal2" "select public.mark_payout_paid('$PS','PAY-001','proofs/pay-001.png')"
T "un seul justificatif enregistré" pg "select count(*) from payout_proofs where payout_id='$PS'" 1
E "un versement payé ne peut plus être rejeté" "u:admin:aal2" "select public.reject_payout('$PS','x')" "invalid_state"
E "même en base : un versement payé ne revient pas en arrière" pg "update payouts set status='requested' where id='$PS'" "invalid_payout_transition"
E "même en base : montant d'un versement non modifiable" pg "update payouts set amount=1 where id='$PS'" "immutable_payout_fields"
T "SELL2 : disponible 3600, déjà versé 3600, net 0" "u:sell2" "select available||'/'||committed||'/'||net_available from my_balances() where party='seller' and currency='USD'" "3600/3600/0"
PA=$(V u:aff1 "select public.request_payout('affiliate','USD',900)")
S "AFF1 demande 9 \$" pg "select 1 where '$PA' ~ '^[0-9a-f-]{36}$'"
S "versement de l'affilié approuvé" "u:admin:aal2" "select public.approve_payout('$PA')"
E "même en base : passer en « payé » sans référence ni preuve est impossible" pg "update payouts set status='paid' where id='$PA'" "paid_requires_reference_and_proof"
S "puis payé avec référence et preuve" "u:admin:aal2" "select public.mark_payout_paid('$PA','PAY-002','proofs/pay-002.png')"
E "transfert GLORE supérieur au disponible refusé" "u:admin:aal2" "select public.record_platform_transfer('USD',600,'TR-0','proofs/tr0.png')" "insufficient_available_balance"
S "GLORE transfère sa part disponible (5 \$) vers son compte" "u:admin:aal2" "select public.record_platform_transfer('USD',500,'TR-001','proofs/tr-001.png')"
E "mal ne peut pas enregistrer de transfert" "u:mal:aal2:forge" "select public.record_platform_transfer('USD',1,'T','p')" "admin_required"

# --- Remboursement TOTAL de la commande B après que vendeur, affilié ET GLORE ont tout reçu ---
E "mal ne peut pas rembourser" "u:mal:aal2:forge" "select public.process_refund('$OB',5000,'x','refund-mal-0001')" "admin_required"
E "remboursement supérieur au payé refusé" "u:admin:aal2" "select public.process_refund('$OB',5001,'x','refund-big-0001')" "invalid_refund_amount"
E "clé d'idempotence obligatoire" "u:admin:aal2" "select public.process_refund('$OB',5000,'x','a')" "idempotency_key_required"
C "remboursement complet de B (50 \$)" "$(V u:admin:aal2 "select public.process_refund('$OB',5000,'client insatisfait','refund-OB-0001')->>'ok'")" true
T "remboursement rejoué : sans effet" "u:admin:aal2" "select public.process_refund('$OB',5000,'client insatisfait','refund-OB-0001')->>'already'" true
T "B : écritures de VENTE conservées (3) + écritures de CORRECTION ajoutées (3), rien supprimé" pg "select count(*) filter (where entry_type='sale')||'/'||count(*) filter (where entry_type='reversal') from commission_ledger where order_id='$OB'" "3/3"
C "B : la somme de toutes les écritures revient à 0" "$(V pg "select sum(amount) from commission_ledger where order_id='$OB'")" 0
C "corrections : vendeur -3600 / GLORE -500 / affilié -900" "$(V pg "select string_agg(party||':'||amount, ',' order by party) from commission_ledger where order_id='$OB' and entry_type='reversal'")" "affiliate:-900,platform:-500,seller:-3600"
T "commande B = remboursée ; paiement = remboursé" pg "select o.status||'/'||p.status from orders o join payments p on p.order_id=o.id where o.id='$OB'" "refunded/refunded"
T "accès au téléchargement révoqué" pg "select count(*) from downloads d join order_items i on i.id=d.order_item_id where i.order_id='$OB' and d.revoked_at is not null" 1
E "le client ne peut plus télécharger" "u:buy3" "select public.download_authorize((select id from order_items where order_id='$OB'),(select product_file_id from downloads d join order_items i on i.id=d.order_item_id where i.order_id='$OB'))" "payment_not_confirmed|access_revoked"
E "rembourser deux fois la même commande refusé" "u:admin:aal2" "select public.process_refund('$OB',100,'x','refund-OB-0002')" "invalid_state"
section "7b. SOLDES NÉGATIFS : suivis par bénéficiaire et par devise, récupérés sur les gains futurs"
T "SELL2 : net -36 \$ (déjà versé, puis remboursé) ; la partie en attente (68,40 \$) n'est pas touchée" "u:sell2" "select net_available||'/'||pending from my_balances() where party='seller' and currency='USD'" "-3600/6840"
T "AFF1 : net -9 \$" "u:aff1" "select net_available from my_balances() where party='affiliate' and currency='USD'" -900
T "GLORE : net -5 \$ (déjà transféré)" "u:admin:aal2" "select net_available from admin_balances() where party='platform' and currency='USD'" -500
E "SELL2 ne peut rien retirer tant que le solde est négatif" "u:sell2" "select public.request_payout('seller','USD',1)" "insufficient_available_balance"
E "AFF1 non plus" "u:aff1" "select public.request_payout('affiliate','USD',1)" "insufficient_available_balance"
T "le journal n'a jamais été effacé : toutes les écritures d'origine existent encore" pg "select count(*) from commission_ledger where entry_type='sale'" 9
T "chaque ligne de correction pointe vers l'écriture d'origine" pg "select count(*) from commission_ledger r join commission_ledger o on o.id=r.reverses_id where r.entry_type='reversal' and o.entry_type='sale' and o.order_id=r.order_id and o.party=r.party and o.currency=r.currency" 3

section "8. SÉPARATION STRICTE DES DEVISES"
OC1=$(mkorder u:buy1 "$P1" CDF idemCDF00001)
T "commande en CDF d'un produit en USD : montant converti au taux 2800, taux et devises conservés" pg "select product_currency||'/'||product_amount||'/'||pay_currency||'/'||list_amount||'/'||fx_rate::numeric(10,2)||'/'||(fx_rate_id is not null) from orders where id='$OC1'" "USD/2000/CDF/5600000/2800.00/true"
C "payée et confirmée" "$(payconf buy1 "$OC1" MP-CDF-001)" true
C "CDF : GLORE 560 000 / vendeur 5 040 000 (écritures en CDF)" "$(led $OC1 platform)/$(led $OC1 seller)" "560000/5040000"
T "toutes les écritures de cette commande sont en CDF" pg "select string_agg(distinct currency,',') from commission_ledger where order_id='$OC1'" CDF
T "SELL1 voit deux soldes séparés : CDF et USD (USD = 0)" "u:sell1" "select string_agg(currency||':'||available, ',' order by currency) from my_balances() where party='seller'" "CDF:5040000"
E "SELL1 : le CDF disponible ne finance pas un versement en USD" "u:sell1" "select public.request_payout('seller','USD',100)" "insufficient_available_balance|payout_destination_missing"
OC2=$(mkorder u:buy2 "$P2" CDF idemCDF00002)
C "commande CDF de SELL2 payée" "$(payconf buy2 "$OC2" MP-CDF-002)" true
T "SELL2 : USD reste négatif (-36 \$) PENDANT que le CDF est positif (12 600 000)" "u:sell2" "select string_agg(currency||':'||net_available, ',' order by currency) from my_balances() where party='seller'" "CDF:12600000,USD:-3600"
S "SELL2 retire son CDF malgré le solde USD négatif (aucun mélange)" "u:sell2" "select public.request_payout('seller','CDF',12600000)"
T "le versement est bien en CDF" pg "select currency||'/'||amount from payouts where user_id='$SELL2' and currency='CDF'" "CDF/12600000"
T "USD toujours à -3600 après ce versement CDF" "u:sell2" "select net_available from my_balances() where party='seller' and currency='USD'" -3600
S "l'admin change le taux : USD→CDF 3000" "u:admin:aal2" "select public.set_exchange_rate('USD','CDF',3000,'test')"
OC3=$(mkorder u:buy3 "$P1" CDF idemCDF00003)
T "nouvelle commande : taux 3000" pg "select fx_rate::numeric(10,2)||'/'||list_amount from orders where id='$OC3'" "3000.00/6000000"
T "l'ancienne commande garde son taux 2800" pg "select fx_rate::numeric(10,2)||'/'||list_amount from orders where id='$OC1'" "2800.00/5600000"
S "annulation de la commande de test" "u:buy3" "select public.cancel_order('$OC3')"
T "aucune somme n'est jamais mélangée : par devise, ventes - corrections - versements = solde net (contrôle croisé SQL)" pg "select count(*) from (select party, party_id, currency, sum(amount) l from commission_ledger where party<>'platform' group by 1,2,3) a left join lateral (select coalesce(sum(amount),0) c from payouts p where p.user_id=a.party_id and p.currency=a.currency and p.party=a.party and p.status in ('requested','approved','paid')) b on true join lateral app.balance(a.party,a.party_id,a.currency) bal on true where bal.available + bal.pending <> a.l or bal.committed <> b.c" 0

section "7c. Récupération sur les gains futurs"
VH6=gggggggggggggggggggggggggggggggg
CK6=$(V service "select public.track_click('AFFONE','$P2','$VH6','CD')")
OCC=$(mkorder u:buy1 "$P2" USD idemOCC00001 "" "$CK6")
C "nouvelle vente (C) confirmée" "$(payconf buy1 "$OCC" MP-D-0004)" true
T "SELL2 : le nouveau gain de 36 \$ efface le solde négatif (net 0)" "u:sell2" "select net_available from my_balances() where party='seller' and currency='USD'" 0
T "AFF1 : net 0" "u:aff1" "select net_available from my_balances() where party='affiliate' and currency='USD'" 0
T "GLORE : net 0" "u:admin:aal2" "select net_available from admin_balances() where party='platform' and currency='USD'" 0
E "toujours rien à retirer (la dette est remboursée, pas d'excédent)" "u:sell2" "select public.request_payout('seller','USD',1)" "insufficient_available_balance"
OD=$(mkorder u:buy2 "$P2" USD idemOD000001)
C "vente D (sans affilié) confirmée" "$(payconf buy2 "$OD" MP-E-0005)" true
C "D : sans affilié, le vendeur reçoit 45 \$ et GLORE 5 \$" "$(led $OD seller)/$(led $OD platform)/$(led $OD affiliate)" "4500/500/0"
T "SELL2 : net 45 \$ retirables" "u:sell2" "select net_available from my_balances() where party='seller' and currency='USD'" 4500
S "SELL2 demande 45 \$" "u:sell2" "select public.request_payout('seller','USD',4500)"

section "7d. Remboursements PARTIELS cumulés (produit P1, 20 \$)"
OE=$(mkorder u:buy1 "$P1" USD idemOE000001)
C "commande E (20 \$) confirmée" "$(payconf buy1 "$OE" MP-F-0006)" true
C "E : GLORE 2 \$ / vendeur 18 \$" "$(led $OE platform)/$(led $OE seller)" "200/1800"
C "remboursement partiel 1 : 5 \$" "$(V u:admin:aal2 "select public.process_refund('$OE',500,'partiel 1','refund-OE-0001')->>'full'")" false
T "E : statut partiellement remboursé" pg "select status from orders where id='$OE'" partially_refunded
C "corrections proportionnelles : vendeur -450 / GLORE -50" "$(V pg "select string_agg(party||':'||amount,',' order by party) from commission_ledger where order_id='$OE' and entry_type='reversal'")" "platform:-50,seller:-450"
T "accès téléchargement conservé après un remboursement partiel" pg "select count(*) from downloads d join order_items i on i.id=d.order_item_id where i.order_id='$OE' and d.revoked_at is null" 1
C "remboursement partiel 2 : 5 \$ de plus" "$(V u:admin:aal2 "select public.process_refund('$OE',500,'partiel 2','refund-OE-0002')->>'full'")" false
C "cumul exact : corrections totales vendeur -900 / GLORE -100" "$(V pg "select string_agg(party||':'||s,',' order by party) from (select party, sum(amount) s from commission_ledger where order_id='$OE' and entry_type='reversal' group by party) x")" "platform:-100,seller:-900"
E "dépassement du reste remboursable refusé (reste 10 \$)" "u:admin:aal2" "select public.process_refund('$OE',1001,'x','refund-OE-0003')" "invalid_refund_amount"
C "dernier remboursement : le reste (10 \$) => remboursement total" "$(V u:admin:aal2 "select public.process_refund('$OE',1000,'solde','refund-OE-0004')->>'full'")" true
C "E : somme des écritures = 0, aucune écriture supprimée (2 ventes + 6 corrections en 3 remboursements)" "$(V pg "select sum(amount)||'/'||count(*) filter (where entry_type='sale')||'/'||count(*) filter (where entry_type='reversal') from commission_ledger where order_id='$OE'")" "0/2/6"
T "E : remboursée, accès révoqué" pg "select o.status||'/'||(select count(*) from downloads d join order_items i on i.id=d.order_item_id where i.order_id=o.id and d.revoked_at is null) from orders o where o.id='$OE'" "refunded/0"
T "tout remboursement est tracé dans le journal d'audit (3 sur E + 1 sur B)" pg "select count(*) from audit_log where action='order.refund'" 4

section "9. Journaux protégés au niveau PostgreSQL + détection de falsification"
T "chaînes de hachage intactes (6 journaux)" service "select string_agg(tbl||':'||ok, ',' order by tbl) from verify_chains()" "audit_log:true,commission_ledger:true,exchange_rates:true,payout_events:true,platform_transfers:true,report_events:true"
T "visible aussi pour l'admin (aal2)" "u:admin:aal2" "select bool_and(ok) from verify_chains()" t
E "refusée à un utilisateur ordinaire (pas admin)" "u:buy1" "select * from verify_chains()" "admin_required|permission denied"
E "refusée à l'admin sans double authentification" "u:admin:aal1" "select * from verify_chains()" "admin_required"
for t in commission_ledger audit_log payout_events exchange_rates platform_transfers; do
  E "$t : UPDATE refusé même au propriétaire (postgres)" pg "update $t set created_at=now()" "immutable_table"
  E "$t : DELETE refusé même au propriétaire (postgres)" pg "delete from $t" "immutable_table"
  E "$t : TRUNCATE refusé même au propriétaire (postgres)" pg "truncate $t cascade" "immutable_table"
  E "$t : UPDATE refusé à l'admin (aal2) par l'interface" "u:admin:aal2" "update $t set created_at=now()" "permission denied"
  E "$t : DELETE refusé à l'admin (aal2) par l'interface" "u:admin:aal2" "delete from $t" "permission denied"
  E "$t : écriture refusée à la clé service_role" service "delete from $t" "permission denied"
done
E "refunds : modification refusée" pg "update refunds set amount=1" "immutable_table"
E "refunds : suppression refusée" pg "delete from refunds" "immutable_table"
E "order_items : modification refusée" pg "update order_items set paid_amount=1" "immutable_table"
E "payout_proofs : modification refusée" pg "update payout_proofs set reference='x'" "immutable_table"
E "orders : montant payé non modifiable" pg "update orders set paid_amount=1 where id='$OA'" "immutable_order_fields"
E "orders : acheteur non modifiable" pg "update orders set buyer_id='$BUY2' where id='$OA'" "immutable_order_fields"
E "orders : une commande payée ne redevient pas « en attente »" pg "update orders set status='awaiting_payment' where id='$OA'" "invalid_order_transition"
E "orders : suppression refusée" pg "delete from orders where id='$OA'" "immutable_table"
E "payments : montant non modifiable" pg "update payments set amount=1 where order_id='$OA'" "immutable_payment_fields"
E "payments : suppression refusée" pg "delete from payments" "immutable_table"
E "payouts : suppression refusée" pg "delete from payouts" "immutable_table"
E "l'admin ne peut pas désactiver les protections (pas propriétaire)" "u:admin:aal2" "alter table commission_ledger disable trigger all" "must be owner"
E "l'admin ne peut pas contourner les déclencheurs (session_replication_role)" "u:admin:aal2" "set session_replication_role = replica" "permission denied"
T "FALSIFICATION simulée par le propriétaire (déclencheur coupé) : la vérification la DÉTECTE" pg "begin; alter table commission_ledger disable trigger b_immutable; update commission_ledger set amount=amount+1 where seq=1; select ok from verify_chains() where tbl='commission_ledger'; rollback;" f
T "…après annulation de la simulation, la chaîne est de nouveau intacte" pg "select ok from verify_chains() where tbl='commission_ledger'" t
T "falsification d'une ligne d'audit : détectée aussi" pg "begin; alter table audit_log disable trigger b_immutable; delete from audit_log where seq=3; select ok from verify_chains() where tbl='audit_log'; rollback;" f
T "journal d'audit : aucune VALEUR de téléphone ou de compte (seuls les noms de colonnes modifiées sont notés)" pg "select count(*) from audit_log where details::text ~ '(243970|243 970|000111222|\\+243)'" 0
T "audit : les confirmations de paiement sont tracées avec l'identité de l'admin" pg "select count(*) from audit_log where action='payment.confirm' and actor_id='$A' and actor_role='admin'" 8

section "10. Qui voit quoi (RLS)"
C "buy1 voit uniquement ses commandes" "$(V u:buy1 "select count(*) from orders")" "$(V pg "select count(*) from orders where buyer_id='$BUY1'")"
T "buy2 ne voit aucune commande de buy1" "u:buy2" "select count(*) from orders where buyer_id='$BUY1'" 0
T "un vendeur ne voit aucune commande (ni acheteur) directement" "u:sell2" "select count(*) from orders" 0
T "…ni les lignes de commande" "u:sell2" "select count(*) from order_items" 0
T "…ni les paiements" "u:sell2" "select count(*) from payments" 0
T "SELL2 voit ses ventes par la vue dédiée (A, code AFF2, B remboursée, C, D, CDF)" "u:sell2" "select count(*) from v_seller_sales where status in ('paid','refunded','partially_refunded')" 6
T "…cette vue n'expose aucune colonne acheteur" pg "select count(*) from information_schema.columns where table_name='v_seller_sales' and column_name like '%buyer%'" 0
T "SELL2 ne voit jamais les écritures de GLORE ni des autres" "u:sell2" "select count(*) from commission_ledger where party<>'seller' or party_id<>'$SELL2'" 0
T "un affilié ne voit que ses propres écritures" "u:aff1" "select count(*) from commission_ledger where party<>'affiliate' or party_id<>'$AFF1'" 0
T "AFF1 voit ses commissions par la vue dédiée (A, B, correction de B, C)" "u:aff1" "select count(*) from v_affiliate_sales" 4
T "l'affilié ne lit pas les clics bruts" "u:aff1" "select count(*) from affiliate_clicks" 0
T "…mais ses statistiques agrégées existent" "u:aff1" "select sum(clicks) > 0 from my_affiliate_stats()" t
E "anon ne lit pas les commandes" anon "select count(*) from orders" "permission denied"
E "anon ne lit pas le journal comptable" anon "select count(*) from commission_ledger" "permission denied"
E "anon ne lit pas les comptes de réception" anon "select count(*) from payment_accounts" "permission denied"
E "anon ne lit pas l'identité des auteurs d'avis" anon "select buyer_id from reviews" "permission denied"
E "aucun utilisateur ne lit les clés d'idempotence" "u:buy1" "select * from idempotency_keys" "permission denied"
E "ni les événements de limitation" "u:buy1" "select * from rate_events" "permission denied"
T "SELL1 ne voit pas les fichiers de SELL2" "u:sell1" "select count(*) from product_files where product_id='$P2'" 0
T "l'admin sans double authentification ne voit rien" "u:admin:aal1" "select (select count(*) from orders)+(select count(*) from commission_ledger)+(select count(*) from payouts)" 0
T "l'admin en aal2 voit tout" "u:admin:aal2" "select (select count(*) from orders) > 0 and (select count(*) from commission_ledger) > 0 and (select count(*) from payouts) > 0" t
E "écriture directe d'un faux solde par un utilisateur impossible" "u:sell2" "insert into commission_ledger(order_item_id,order_id,party,party_id,entry_type,amount,currency,available_at) select id,order_id,'seller','$SELL2','sale',999999,'USD',now() from order_items limit 1" "permission denied"
E "création directe d'une commande à prix réduit impossible" "u:buy1" "insert into orders(ref,buyer_id,product_currency,product_amount,pay_currency,list_amount,paid_amount) values ('GL-FAKE01','$BUY1','USD',1,'USD',1,1)" "permission denied"

section "11. Téléchargements, avis, limites, expiration"
ITEM=$(V pg "select id from order_items where order_id='$OA'"); FILE=$(V pg "select product_file_id from downloads where order_item_id='$ITEM'")
E "un autre utilisateur ne peut pas télécharger le fichier de buy1" "u:buy2" "select public.download_authorize('$ITEM','$FILE')" "not_found"
E "anon non plus" anon "select public.download_authorize('$ITEM','$FILE')" "permission denied"
T "l'acheteur obtient le chemin du fichier (dossier du vendeur), 4 usages restants" "u:buy1" "select (r->>'storage_path')||'/'||(r->>'remaining') from (select public.download_authorize('$ITEM','$FILE') r) x" "$SELL2/p2.pdf/4"
for i in 1 2 3 4; do V u:buy1 "select public.download_authorize('$ITEM','$FILE')" >/dev/null; done
E "limite de téléchargements atteinte (5)" "u:buy1" "select public.download_authorize('$ITEM','$FILE')" "download_limit_reached"
T "chaque téléchargement est journalisé (5)" pg "select count(*) from download_logs" 5
OU=$(mkorder u:buy3 "$P1" USD idemUNPD0001)
UI=$(V pg "select id from order_items where order_id='$OU'")
E "avis refusé sans achat vérifié (commande non payée)" "u:buy3" "select public.submit_review('$UI',5,'super')" "purchase_not_verified"
S "annulation" "u:buy3" "select public.cancel_order('$OU')"
E "avis d'un autre sur l'achat de buy1 refusé" "u:buy2" "select public.submit_review('$ITEM',5,'x')" "not_found"
E "note hors 1-5 refusée" "u:buy1" "select public.submit_review('$ITEM',6,'x')" "check constraint|violates"
S "buy1 note son achat vérifié" "u:buy1" "select public.submit_review('$ITEM',5,'Très bien')"
E "un seul avis par achat" "u:buy1" "select public.submit_review('$ITEM',4,'x')" "already_reviewed"
T "le public voit l'avis" anon "select count(*) from reviews" 1
E "mal ne peut pas masquer un avis" "u:mal:aal2:forge" "select public.hide_review((select id from reviews limit 1), true)" "admin_required"
S "l'admin masque l'avis" "u:admin:aal2" "select public.hide_review((select id from reviews limit 1), true)"
T "avis masqué : invisible pour le public" anon "select count(*) from reviews" 0
S "limite de commandes : 1 par heure (réglage administrable)" "u:admin:aal2" "update settings set value='1' where key='orders_per_hour'"
E "buy1 dépasse la limite" "u:buy1" "select public.create_order('$P1','$PM','USD','idemRATE0001',null,null)" "rate_limited"
S "limite remise à 10" "u:admin:aal2" "update settings set value='10' where key='orders_per_hour'"
OX=$(mkorder u:buy2 "$P1" USD idemEXP00001)
S "(simulation) la commande dépasse son délai" pg "update orders set expires_at=now()-interval '1 hour' where id='$OX'"
E "expire_orders est réservé au serveur" "u:buy2" "select public.expire_orders()" "permission denied"
T "le serveur expire la commande" service "select public.expire_orders()" 1
T "…statut expiré" pg "select status from orders where id='$OX'" expired
E "paiement impossible sur une commande expirée" "u:buy2" "select public.submit_payment('$OX','LATE-0001')" "invalid_state"

section "12. Rétention des données"
S "données anciennes fabriquées pour le test" pg "
insert into affiliate_clicks(affiliate_id,product_id,visitor_hash,created_at,expires_at) values ('$AFF1','$P2','hhhhhhhhhhhhhhhhhhhhhhhhhhhhhhhh',now()-interval '100 days',now()-interval '70 days');
insert into rate_events(key,created_at) values ('old',now()-interval '8 days'),('recent',now()-interval '1 day');
insert into fraud_flags(entity_type,entity_id,rule,status,created_at) values ('order','x','old_cleared','cleared',now()-interval '25 months'),('order','y','old_open','open',now()-interval '25 months');
insert into webhook_events(provider,event_id,payload,received_at) values ('test','e-old','{\"a\":1}',now()-interval '13 months'),('test','e-new','{\"a\":1}',now());
update download_logs set created_at=now()-interval '13 months', ip_hash='abc' where id=(select id from download_logs limit 1);"
E "run_retention est réservé au serveur" "u:admin:aal2" "select public.run_retention()" "permission denied"
T "purge : 1 clic / 1 rate_event / 1 alerte fraude / 1 ip de téléchargement / 1 webhook" service "with r as (select public.run_retention() j) select (j->>'clicks')||'/'||(j->>'rate_events')||'/'||(j->>'fraud_flags')||'/'||(j->>'download_logs')||'/'||(j->>'webhooks') from r" "1/1/1/1/1"
T "le clic ancien est agrégé en statistiques avant suppression" pg "select coalesce(sum(clicks),0) from affiliate_click_stats where affiliate_id='$AFF1' and day=(now()-interval '100 days')::date" 1
T "les alertes de fraude encore ouvertes sont conservées" pg "select count(*) from fraud_flags where rule='old_open'" 1
T "les données récentes sont conservées (clics, rate_events, webhooks)" pg "select (select count(*) from affiliate_clicks where visitor_hash like 'hhh%')||'/'||(select count(*) from rate_events where key='recent')||'/'||(select count(*) from webhook_events where event_id='e-new' and payload is not null)" "0/1/1"
T "les écritures comptables et le journal d'audit ne sont JAMAIS purgés" pg "select count(*) from commission_ledger where entry_type='sale'" 20
T "téléphone de paiement masqué après 24 mois (simulation annulée ensuite)" pg "begin; alter table payments disable trigger b_guard; update payments set created_at=now()-interval '25 months' where order_id='$OA'; select public.run_retention()->>'phones'; select payer_phone from payments where order_id='$OA'; rollback;" $'1\n***22'
T "…après annulation, le numéro d'origine est intact" pg "select payer_phone from payments where order_id='$OA'" "+243970111222"

section "13. Suppression de compte contrôlée"
OOPEN=$(mkorder u:buy1 "$P1" USD idemOPEN0001)
T "buy1 avec une commande ouverte : suppression refusée" "u:buy1" "select (public.delete_account()->'reasons')::text" '["open_orders"]'
S "annulation" "u:buy1" "select public.cancel_order('$OOPEN')"
T "SELL2 (solde non nul, versement en cours) : suppression refusée" "u:sell2" "select (public.delete_account()->>'ok')" false
T "…raisons : versement en cours et solde non nul" "u:sell2" "select (public.delete_account()->'reasons')::text like '%open_payouts%' and (public.delete_account()->'reasons')::text like '%non_zero_balance%'" t
T "AFF1 (gains en attente) : suppression refusée" "u:aff1" "select (public.delete_account()->>'ok')" false
BEFORE=$(V pg "select count(*) from commission_ledger")
T "buy3 (aucune commande ouverte) : suppression acceptée" "u:buy3" "select (public.delete_account()->>'ok')" true
T "profil anonymisé" pg "select status||'/'||display_name from profiles where id='$BUY3'" "deleted/Utilisateur supprimé"
T "téléphone de paiement effacé" pg "select count(*) from payments p join orders o on o.id=p.order_id where o.buyer_id='$BUY3' and p.payer_phone is not null" 0
C "écritures comptables intactes après suppression" "$(V pg "select count(*) from commission_ledger")" "$BEFORE"
T "la commande remboursée de buy3 reste dans les livres" pg "select count(*) from orders where id='$OB'" 1
E "un compte supprimé ne peut plus commander" "u:buy3" "select public.create_order('$P1','$PM','USD','idemDEL00001',null,null)" "account_not_active"
E "…ni se réactiver lui-même" "u:buy3" "update profiles set status='active' where id='$BUY3'" "permission denied"

section "14. Signalements / retrait (droit d'auteur, règles)"
E "un utilisateur connecté ne peut pas appeler submit_report directement" "u:buy1" "select public.submit_report('$P1','copyright','Ce produit copie mon livre intégralement','Jean','jean@x.com')" "permission denied"
R1=$(V service "select public.submit_report('$P1','copyright','Ce produit copie mon livre intégralement','Jean','jean@x.com')")
for i in 1 2 3 4; do V service "select public.submit_report('$P1','copyright','Ce produit copie mon livre intégralement','Jean','jean@x.com')" >/dev/null; done
E "limite anti-abus : 6e signalement du même contact refusé (5/24 h)" service "select public.submit_report('$P1','copyright','Ce produit copie mon livre intégralement','Jean','jean@x.com')" "rate_limited"
E "description trop courte refusée" service "select public.submit_report('$P1','copyright','court','Jean','j2@x.com')" "check constraint|violates"
T "mal ne voit aucun signalement" "u:mal:aal2:forge" "select count(*) from reports" 0
T "le vendeur voit les signalements de SES produits, sans l'identité du plaignant" "u:sell1" "select count(*) from v_seller_reports" 5
T "…colonnes de la vue sans coordonnées" pg "select count(*) from information_schema.columns where table_name='v_seller_reports' and column_name like 'reporter%'" 0
E "SELL2 ne peut pas contester un signalement qui ne le concerne pas" "u:sell2" "select public.submit_counter_notice('$R1','non')" "not_found"
E "mal ne peut pas décider" "u:mal:aal2:forge" "select public.decide_report('$R1', true)" "admin_required"
S "l'admin retient le signalement et révoque les accès" "u:admin:aal2" "select public.decide_report('$R1', true, 'copie avérée', true)"
S "décision rejouée : sans effet" "u:admin:aal2" "select public.decide_report('$R1', true, 'copie avérée', true)"
T "produit retiré, invisible du public" anon "select count(*) from products where id='$P1'" 0
T "un seul avertissement au vendeur" pg "select count(*) from seller_strikes where seller_id='$SELL1'" 1
T "accès aux achats de ce produit révoqués" pg "select count(*) from downloads d join order_items i on i.id=d.order_item_id where i.product_id='$P1' and d.revoked_at is null" 0
E "un produit retiré ne peut plus être commandé" "u:buy2" "select public.create_order('$P1','$PM','USD','idemREM00001',null,null)" "product_unavailable"
E "un produit retiré ne peut pas être republié directement" pg "update products set status='published' where id='$P1'" "invalid_product_transition"
S "SELL1 dépose une contre-notification" "u:sell1" "select public.submit_counter_notice('$R1','Je suis l auteur, voir preuves')"
T "…statut : contre-notification, historique chaîné conservé" pg "select r.status||'/'||(select count(*) from report_events e where e.report_id=r.id) from reports r where r.id='$R1'" "counter_notice/3"

section "14b. Re-fermeture du verrou : tout s'arrête, défense en profondeur dans create_order"
S "re-fermeture par le propriétaire de la base" pg "select app.relock_real_payments('TEST LOCAL - re-fermeture')"
T "tous les moyens de paiement sont désactivés automatiquement" pg "select count(*) from payment_methods where enabled" 0
E "create_order refuse toute commande verrou fermé : real_payments_locked" "u:buy2" "select public.create_order('$P2','$PM','USD','idemLOCK0001',null,null)" "real_payments_locked"
E "l'admin ne peut pas réactiver un moyen après re-fermeture" "u:admin:aal2" "update payment_methods set enabled=true" "real_payments_locked"
E "re-fermer depuis l'API est refusé" pg "$API select app.relock_real_payments('x')" "launch_gate_locked"
T "preuves effacées à la re-fermeture" pg "select coalesce(supabase_project_ref,'-')||'/'||coalesce(test_report_sha256,'-') from app.launch_gate" "-/-"
T "le journal contient ouverture + re-fermeture (2 lignes)" pg "select count(*) from app.launch_gate_log" 2

section "15. Contrôles finaux"
T "chaînes de hachage toujours intactes après toute la suite" service "select bool_and(ok) from verify_chains()" t
T "aucune devise mélangée : chaque écriture a la devise de sa commande" pg "select count(*) from commission_ledger l join orders o on o.id=l.order_id where l.currency<>o.pay_currency" 0
T "somme des écritures par commande = montant payé - remboursé (toutes commandes confirmées)" pg "select count(*) from orders o where o.status in ('paid','partially_refunded','refunded') and (select coalesce(sum(amount),0) from commission_ledger l where l.order_id=o.id) <> o.paid_amount - coalesce((select sum(amount) from refunds r where r.order_id=o.id),0)" 0
T "aucun montant payé nul ou négatif" pg "select count(*) from orders where paid_amount<=0" 0
T "aucun compte (sauf l'admin créé en base) n'a le rôle admin" pg "select count(*) from user_roles where role='admin' and user_id<>'$A'" 0
summary
