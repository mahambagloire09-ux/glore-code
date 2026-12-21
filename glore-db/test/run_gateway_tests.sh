#!/bin/bash
# Tests de la passerelle de paiement (migration 007) sur PostgreSQL 16 local, sans Supabase réel.
# Deux bases jetables : g_gw_prod (nature « production », défaut) et g_gw (nature « staging » : le bac à sable n'y existe que là).
# NE PROUVE PAS : le comportement d'un vrai prestataire, de vrais webhooks signés, ni de Supabase réel.
S0=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)
source $S0/test/lib.sh
PGC="psql -X -q -h /var/tmp/glore-pg -p 54329 -U postgres"
usedb() { PSQL="psql -X -qAt -v ON_ERROR_STOP=1 -h /var/tmp/glore-pg -p 54329 -U postgres -d $1"; }
newdb() {  # newdb <nom> : base vide + stubs + migrations + données de départ
  $PGC -d postgres -c "drop database if exists $1 with (force)" -c "create database $1" >/dev/null 2>&1 || exit 1
  for f in test/00_supabase_stubs.sql migrations/001_schema.sql migrations/002_helpers.sql migrations/003_functions.sql migrations/004_security.sql migrations/006_launch_gate.sql migrations/007_payment_gateway.sql migrations/countries_seed.sql migrations/seed.sql; do
    $PGC -d $1 -v ON_ERROR_STOP=1 -f $S0/$f >/dev/null 2>&1 || { echo "ERREUR de chargement dans $f ($1)"; exit 1; }
  done; usedb $1
}
A=${ID[admin]}; SELL1=${ID[sell1]}; BUY1=${ID[buy1]}; BUY2=${ID[buy2]}; MAL=${ID[mal]}
fixture() {  # compte de test, vendeur approuvé, produit publié (USD 50,00), commission de TEST (5 %), taux de change de TEST
  S "création des comptes de test" pg "insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data,raw_app_meta_data) values
   ('$A','admin@test.local',now(),'{}','{}'),('$SELL1','sell1@test.local',now(),'{\"name\":\"Vendeur Un\"}','{}'),('$BUY1','buy1@test.local',now(),'{}','{}'),('$BUY2','buy2@test.local',now(),'{}','{}'),('$MAL','mal@test.local',now(),'{}','{}');
   insert into public.user_roles(user_id, role) values ('$A','admin');"
  S "vendeur candidat puis approuvé" pg "set request.jwt.claims='{\"sub\":\"$SELL1\",\"role\":\"authenticated\"}'; set role authenticated; select public.apply_seller('Boutique Un','boutique-un','{}','CD','Kinshasa')"
  S "approbation par l'admin (aal2)" "u:admin:aal2" "select public.approve_seller('$SELL1', true)"
  CAT=$(V pg "select id from categories where slug='ebooks'")
  PROD=$(V u:sell1 "insert into products(seller_id,category_id,slug,title,description,price,currency,rights_confirmed,affiliate_bps,delivery_type) values ('$SELL1','$CAT','ebook-gw','{\"fr\":\"Ebook GW\"}','{\"fr\":\"d\"}',5000,'USD',true,1000,'pdf') returning id")
  S "fichier du produit" "u:sell1" "insert into product_files(product_id,kind,storage_path,file_name,size_bytes) values ('$PROD','storage','$SELL1/gw.pdf','gw.pdf',1000)"
  S "commission de TEST 5 % (affilié 5–50 %)" "u:admin:aal2" "select public.set_commission('global',null,500,500,5000)"
  S "soumission et validation du produit" "u:sell1" "select public.submit_product('$PROD')"
  S "publication par l'admin" "u:admin:aal2" "select public.review_product('$PROD', true)"
  T "produit publié" pg "select status from products where id='$PROD'" published
  S "taux de change de TEST USD→CDF" "u:admin:aal2" "select public.set_exchange_rate('USD','CDF',2800,'test')"
}

# ============================================================ BASE « PRODUCTION » (défaut)
section "G1. Base de nature « production » : le bac à sable n'existe pas"
newdb g_gw_prod; fixture
T "nature de la base par défaut : production" pg "select app.database_kind()" production
T "aucun prestataire sandbox en production" pg "select count(*) from payment_providers where code='sandbox'" 0
T "aucun moyen de paiement sandbox en production" pg "select count(*) from payment_methods where environment='sandbox'" 0
T "5 prestataires prévus, tous « planned » et désactivés (aucun faux prestataire opérationnel)" pg "select count(*) from payment_providers where state='planned' and not enabled" 5
E "un prestataire « planned » ne peut pas être activé" "u:admin:aal2" "update payment_providers set enabled=true where code='stripe'" "check constraint|violates"
E "un prestataire sandbox ne peut pas être activé en production" pg "insert into payment_providers(code,name,kind,state,enabled) values ('sbx_x','{}','other','sandbox',true)" "sandbox_not_allowed"
E "un prestataire « live » sans test réel daté est refusé" pg "insert into payment_providers(code,name,kind,state,enabled) values ('live_x','{}','card','live',false)" "check constraint|violates"
E "le simulateur sandbox est inutilisable en production (service)" service "insert into sandbox_transactions(reference,attempt_id,amount,currency) values ('X',gen_random_uuid(),1,'USD')" "sandbox_not_allowed"
E "l'admin ne peut pas déclarer la base « staging » par l'API" "u:admin:aal2" "select app.set_database_kind('staging')" "permission denied"
E "même postgres en contexte API ne peut pas déclarer « staging »" pg "set request.jwt.claims='{\"role\":\"service_role\"}'; select app.set_database_kind('staging')" "launch_gate_locked"
E "UPDATE direct de la nature en contexte API refusé" pg "set request.jwt.claims='{\"role\":\"service_role\"}'; update app.launch_gate set database_kind='staging'" "launch_gate_locked"
T "un acheteur ne voit aucun prestataire (réservé à l'admin)" "u:buy1" "select count(*) from payment_providers" 0
T "l'admin voit les prestataires" "u:admin:aal2" "select count(*) from payment_providers" 5
T "un acheteur ne peut pas activer un prestataire (0 ligne modifiée)" "u:buy1" "with u as (update payment_providers set enabled=true returning 1) select count(*) from u" 0
section "G1b. Une base déjà utilisée ne peut plus devenir « staging »"
S "ouverture du verrou (base jetable, faux justificatifs) et moyen manuel activé" pg "select app.unlock_real_payments('dddddddddddddddddddd', repeat('d',64), true, 'TEST LOCAL passerelle - base jetable');
  insert into payment_accounts(method_id,operator,account_number,holder_name) select id,'Test Money','000111222','GLORE TEST' from payment_methods; update payment_methods set enabled=true"
PMM=$(V pg "select id from payment_methods where code='mobile_money_manual'")
E "avec les paiements réels ouverts, passer en staging est refusé" pg "select app.set_database_kind('staging')" "base déjà utilisée|launch_gate_locked"
R=$(V u:buy1 "select public.create_order('$PROD','$PMM','USD','idemPROD0001',null,null)")
C "moyen manuel : le compte de réception est communiqué" "$(jq -r '.pay_to.operator' <<<"$R")" "Test Money"
C "moyen manuel : mode indiqué « manual »" "$(jq -r '.method_mode' <<<"$R")" manual
O1=$(jq -r '.order_id' <<<"$R")
E "start_payment refusé pour un moyen manuel" "u:buy1" "select public.start_payment('$O1','idemSTART001')" "payment_method_unavailable"
$PGC -d postgres -c "drop database if exists g_gw_prod with (force)" >/dev/null 2>&1; true

# ============================================================ BASE « STAGING » (projet de test séparé)
section "G2. Base « staging » : déclaration, bac à sable, verrou des paiements réels intact"
newdb g_gw; fixture
S "déclaration « staging » par le propriétaire de la base" pg "select app.set_database_kind('staging')"
T "nature de la base : staging" pg "select app.database_kind()" staging
T "prestataire sandbox créé, désactivé" pg "select state||'/'||enabled from payment_providers where code='sandbox'" "sandbox/false"
T "moyen sandbox créé, désactivé, marqué sandbox" pg "select environment||'/'||enabled||'/'||mode from payment_methods where code='sandbox_pay'" "sandbox/false/automatic"
S "déclarer « staging » une seconde fois ne change rien (rejouable)" pg "select app.set_database_kind('staging')"
T "toujours un seul prestataire sandbox" pg "select count(*) from payment_providers where code='sandbox'" 1
E "retour à « production » refusé (staging est définitif)" pg "update app.launch_gate set database_kind='production'" "staging est définitif"
E "une base staging ne peut JAMAIS ouvrir les paiements réels" pg "select app.unlock_real_payments('eeeeeeeeeeeeeeeeeeee', repeat('e',64), true, 'TEST LOCAL staging - doit échouer')" "check constraint|violates"
T "paiements réels toujours verrouillés" pg "select app.real_payments_unlocked()" f
E "moyen réel (manuel) non activable en staging : real_payments_locked" "u:admin:aal2" "update payment_methods set enabled=true where code='mobile_money_manual'" "real_payments_locked"
E "moyen sandbox : prestataire non activé d'abord : provider_not_enabled" "u:admin:aal2" "update payment_methods set enabled=true where code='sandbox_pay'" "provider_not_enabled"
T "un acheteur ne peut pas activer le prestataire sandbox (0 ligne modifiée)" "u:buy1" "with u as (update payment_providers set enabled=true where code='sandbox' returning 1) select count(*) from u" 0
E "l'admin sans double authentification (aal1) ne peut pas activer le prestataire (0 ligne)" "u:admin:aal1" "with u as (update payment_providers set enabled=true where code='sandbox' returning 1) select 1/(count(*)) from u" "division by zero|permission|row-level"
S "l'admin (aal2) active le prestataire sandbox" "u:admin:aal2" "update payment_providers set enabled=true where code='sandbox'"
S "l'admin (aal2) active le moyen sandbox" "u:admin:aal2" "update payment_methods set enabled=true where code='sandbox_pay'"
PMS=$(V pg "select id from payment_methods where code='sandbox_pay'")

section "G3. Devis de paiement : tous les frais, sans surprise"
T "devis USD→USD : total = prix, aucun frais caché" "u:buy1" "select (q->>'total')||'/'||(q->>'payment_fee')||'/'||(q->>'conversion_fee')||'/'||(q->>'delivery_fee') from (select public.checkout_quote('$PROD','$PMS','USD') q) s" "5000/0/0/0"
T "devis : environnement du moyen indiqué (sandbox)" "u:buy1" "select public.checkout_quote('$PROD','$PMS','USD')->>'method_environment'" sandbox
E "devis CDF sans taux de change refusé" "u:buy1" "select public.checkout_quote('$PROD','$PMS','EUR')" "exchange_rate_missing"
E "devis anonyme refusé" anon "select public.checkout_quote('$PROD','$PMS','USD')" "permission denied"
E "devis pour une devise non prise en charge par le moyen" "u:buy1" "select public.checkout_quote('$PROD','$PMS','GBP')" "payment_method_unavailable"

section "G4. Commande sandbox et démarrage du paiement (idempotent)"
R=$(V u:buy1 "select public.create_order('$PROD','$PMS','USD','idemGW000001',null,null)")
O1=$(jq -r '.order_id' <<<"$R")
C "commande sandbox : montant = devis" "$(jq -r '.amount_to_pay' <<<"$R")" 5000
C "commande sandbox : aucun compte de réception (le prestataire encaisse)" "$(jq -r '.pay_to' <<<"$R")" null
C "commande sandbox : mode automatique, environnement sandbox" "$(jq -r '.method_mode+"/"+.method_environment' <<<"$R")" "automatic/sandbox"
T "rejeu de create_order : même commande (une seule)" "u:buy1" "select (public.create_order('$PROD','$PMS','USD','idemGW000001',null,null)->>'order_id')::uuid = '$O1'::uuid" t
E "un paiement automatique ne peut pas être « déclaré » à la main" "u:buy1" "select public.submit_payment('$O1','FAKEREF1234')" "invalid_state"
E "l'admin ne peut pas confirmer à la main une commande automatique" "u:admin:aal2" "select public.confirm_payment('$O1')" "invalid_state"
E "un autre acheteur ne peut pas démarrer le paiement de cette commande" "u:buy2" "select public.start_payment('$O1','idemSTART001')" "not_found"
E "mal ne peut pas non plus" "u:mal" "select public.start_payment('$O1','idemSTART001')" "not_found"
E "clé d'idempotence obligatoire" "u:buy1" "select public.start_payment('$O1','court')" "idempotency_key_required"
A1=$(V u:buy1 "select public.start_payment('$O1','idemSTART001','M-Pesa')->>'attempt_id'")
T "tentative créée en PENDING, montant et devise = commande" pg "select status||'/'||amount||'/'||currency||'/'||environment from payment_attempts where id='$A1'" "PENDING/5000/USD/sandbox"
T "rejeu de start_payment : même tentative, aucune nouvelle" "u:buy1" "select public.start_payment('$O1','idemSTART001')->>'attempt_id' = '$A1'" t
T "autre clé d'idempotence : on retrouve la tentative active (déjà active)" "u:buy1" "select (public.start_payment('$O1','idemSTART002')->>'attempt_id' = '$A1') and (public.start_payment('$O1','idemSTART002')->>'already_active')::boolean" t
T "une seule tentative vivante" pg "select count(*) from payment_attempts where order_id='$O1'" 1
E "l'acheteur ne peut pas créer une tentative directement" "u:buy1" "insert into payment_attempts(order_id,method_id,provider_code,environment,amount,currency,idempotency_key,expires_at,created_by) values ('$O1','$PMS','sandbox','sandbox',1,'USD','idemDIRECT01',now(),'$BUY1')" "permission denied"
E "l'acheteur ne peut pas modifier une tentative (se marquer payé)" "u:buy1" "update payment_attempts set status='PAID'" "permission denied"
E "le serveur (service_role) ne peut pas non plus écrire directement" service "update payment_attempts set status='PAID'" "permission denied"
T "l'acheteur voit sa tentative" "u:buy1" "select count(*) from payment_attempts" 1
T "un autre acheteur ne voit rien" "u:buy2" "select count(*) from payment_attempts" 0
T "l'admin voit la tentative" "u:admin:aal2" "select count(*) from payment_attempts" 1
E "start_payment : réservé aux comptes connectés" anon "select public.start_payment('$O1','idemSTART001')" "permission denied"
E "gw_attach_reference interdit à l'acheteur" "u:buy1" "select public.gw_attach_reference('$A1','SBX-1')" "permission denied"
E "gw_apply_event interdit à l'acheteur" "u:buy1" "select public.gw_apply_event('sandbox','evt1',true,'{}','SBX-1','PAID',5000,'USD')" "permission denied"
E "gw_apply_event interdit à anon" anon "select public.gw_apply_event('sandbox','evt1',true,'{}','SBX-1','PAID',5000,'USD')" "permission denied"
S "le serveur attache la référence du prestataire" service "select public.gw_attach_reference('$A1','SBX-1')"
T "…rejouable avec la même référence" service "select public.gw_attach_reference('$A1','SBX-1')->>'provider_reference'" SBX-1
E "…mais la référence est définitive" service "select public.gw_attach_reference('$A1','SBX-AUTRE')" "immutable_attempt_fields"

section "G5. Webhooks : signature, rejeu, montants, état de la commande"
T "signature INVALIDE : rejetée, aucun effet" service "select public.gw_apply_event('sandbox','evtA',false,'{\"x\":1}','SBX-1','PAID',5000,'USD')->>'outcome'" bad_signature
T "…la tentative est toujours PENDING" pg "select status from payment_attempts where id='$A1'" PENDING
T "…journalisée avec signature_valid=false" pg "select count(*) from webhook_events where signature_valid=false and outcome='bad_signature'" 1
T "un faux événement ne consomme pas l'identifiant du vrai" pg "select count(*) from webhook_events where event_id='evtA'" 0
T "événement PROCESSING valide : tentative → PROCESSING" service "select public.gw_apply_event('sandbox','evtB',true,'{}','SBX-1','PROCESSING',null,null)->>'outcome'" processing
T "…statut PROCESSING" pg "select status from payment_attempts where id='$A1'" PROCESSING
T "paiement INSUFFISANT (40,00 au lieu de 50,00) : refusé" service "select public.gw_apply_event('sandbox','evtC',true,'{}','SBX-1','PAID',4000,'USD')->>'outcome'" underpaid
T "…tentative en échec « underpaid »" pg "select status||'/'||failure_code from payment_attempts where id='$A1'" "FAILED/underpaid"
T "…commande toujours en attente, aucun accès ouvert, aucune écriture comptable" pg "select o.status||'/'||(select count(*) from commission_ledger where order_id=o.id)||'/'||(select count(*) from downloads d join order_items i on i.id=d.order_item_id where i.order_id=o.id) from orders o where o.id='$O1'" "awaiting_payment/0/0"
A2=$(V u:buy1 "select public.start_payment('$O1','idemSTART003')->>'attempt_id'")
T "après échec, une nouvelle tentative est possible" pg "select status from payment_attempts where id='$A2'" PENDING
S "référence 2" service "select public.gw_attach_reference('$A2','SBX-2')"
T "paiement EXCÉDENTAIRE (60,00) : refusé" service "select public.gw_apply_event('sandbox','evtD',true,'{}','SBX-2','PAID',6000,'USD')->>'outcome'" overpaid
A3=$(V u:buy1 "select public.start_payment('$O1','idemSTART004')->>'attempt_id'")
S "référence 3" service "select public.gw_attach_reference('$A3','SBX-3')"
T "mauvaise devise : refusée" service "select public.gw_apply_event('sandbox','evtE',true,'{}','SBX-3','PAID',5000,'CDF')->>'outcome'" amount_mismatch
A4=$(V u:buy1 "select public.start_payment('$O1','idemSTART005')->>'attempt_id'")
S "référence 4" service "select public.gw_attach_reference('$A4','SBX-4')"
T "événement pour une référence inconnue" service "select public.gw_apply_event('sandbox','evtF',true,'{}','SBX-INCONNUE','PAID',5000,'USD')->>'outcome'" unknown_reference
T "PAIEMENT CORRECT : commande payée" service "select public.gw_apply_event('sandbox','evtG',true,'{\"ok\":1}','SBX-4','PAID',5000,'USD')->>'outcome'" paid
T "…tentative PAID avec date de paiement" pg "select status||'/'||(paid_at is not null) from payment_attempts where id='$A4'" "PAID/true"
T "…commande payée" pg "select status from orders where id='$O1'" paid
T "…paiement enregistré « verified » (un seul)" pg "select count(*) from payments where order_id='$O1' and status='verified'" 1
T "…écritures comptables : GLORE 2,50 + vendeur 47,50 (5 % de test)" pg "select coalesce(string_agg(party||':'||amount, ',' order by party),'') from commission_ledger where order_id='$O1'" "platform:250,seller:4750"
T "…téléchargement ouvert (1 fichier)" pg "select count(*) from downloads d join order_items i on i.id=d.order_item_id where i.order_id='$O1'" 1
T "REJEU du même événement : sans effet, même résultat" service "select public.gw_apply_event('sandbox','evtG',true,'{\"ok\":1}','SBX-4','PAID',5000,'USD')->>'outcome'" paid
T "…(marqué « already »)" service "select (public.gw_apply_event('sandbox','evtG',true,'{\"ok\":1}','SBX-4','PAID',5000,'USD')->>'already')::boolean" t
T "…toujours 2 écritures comptables" pg "select count(*) from commission_ledger where order_id='$O1'" 2
T "autre événement PAID sur la même tentative : doublon ignoré" service "select public.gw_apply_event('sandbox','evtH',true,'{}','SBX-4','PAID',5000,'USD')->>'outcome'" duplicate_paid
T "…toujours 2 écritures, 1 paiement" pg "select (select count(*) from commission_ledger where order_id='$O1')||'/'||(select count(*) from payments where order_id='$O1')" "2/1"
T "journal des webhooks : événement unique par (prestataire, identifiant)" pg "select count(*) from webhook_events where provider='sandbox' and event_id='evtG'" 1
E "l'admin ne peut pas rouvrir un paiement par l'API (commande payée)" "u:admin:aal2" "select public.reject_payment('$O1','x')" "invalid_state"
E "plus de nouvelle tentative sur une commande payée" "u:buy1" "select public.start_payment('$O1','idemSTART006')" "invalid_state"
T "chaînes de hachage intactes" service "select bool_and(ok) from verify_chains()" t

section "G6. Transitions, annulation, expiration, paiement tardif"
E "transition interdite PAID → PENDING" pg "update payment_attempts set status='PENDING' where id='$A4'" "invalid_attempt_transition"
E "montant d'une tentative immuable" pg "update payment_attempts set amount=1 where id='$A4'" "immutable_attempt_fields"
E "référence prestataire immuable" pg "update payment_attempts set provider_reference='AUTRE' where id='$A4'" "immutable_attempt_fields"
E "tentatives non effaçables" pg "delete from payment_attempts where id='$A4'" "immutable_table"
E "pas deux tentatives vivantes pour une commande" pg "insert into payment_attempts(order_id,method_id,provider_code,environment,amount,currency,idempotency_key,expires_at,created_by) values ('$O1','$PMS','sandbox','sandbox',5000,'USD','idemTWICE001',now()+interval '1 hour','$BUY1')" "duplicate key|unique"
R2=$(V u:buy2 "select public.create_order('$PROD','$PMS','USD','idemGW000002',null,null)"); O2=$(jq -r '.order_id' <<<"$R2")
B1=$(V u:buy2 "select public.start_payment('$O2','idemSTART101')->>'attempt_id'")
S "référence" service "select public.gw_attach_reference('$B1','SBX-11')"
S "l'acheteur annule la commande" "u:buy2" "select public.cancel_order('$O2')"
T "…la tentative passe à CANCELLED automatiquement" pg "select status from payment_attempts where id='$B1'" CANCELLED
T "paiement reçu APRÈS annulation : signalé, jamais confirmé" service "select public.gw_apply_event('sandbox','evtI',true,'{}','SBX-11','PAID',5000,'USD')->>'outcome'" paid_after_closed
T "…commande toujours annulée, aucune écriture" pg "select (select status from orders where id='$O2')||'/'||(select count(*) from commission_ledger where order_id='$O2')" "cancelled/0"
R3=$(V u:buy2 "select public.create_order('$PROD','$PMS','USD','idemGW000003',null,null)"); O3=$(jq -r '.order_id' <<<"$R3")
B2=$(V u:buy2 "select public.start_payment('$O3','idemSTART201')->>'attempt_id'")
S "référence" service "select public.gw_attach_reference('$B2','SBX-21')"
S "la commande expire (délai dépassé)" pg "update orders set expires_at = now() - interval '1 minute' where id='$O3'"
S "tâche d'expiration (serveur)" service "select public.expire_orders()"
T "…commande expirée et tentative EXPIRED" pg "select (select status from orders where id='$O3')||'/'||status from payment_attempts where id='$B2'" "expired/EXPIRED"
R4=$(V u:buy2 "select public.create_order('$PROD','$PMS','USD','idemGW000004',null,null)"); O4=$(jq -r '.order_id' <<<"$R4")
B3=$(V u:buy2 "select public.start_payment('$O4','idemSTART301')->>'attempt_id'")
S "référence" service "select public.gw_attach_reference('$B3','SBX-31')"
T "refus du prestataire : tentative FAILED" service "select public.gw_apply_event('sandbox','evtJ',true,'{}','SBX-31','FAILED',null,null)->>'outcome'" failed
T "…la commande reste payable (nouvelle tentative)" "u:buy2" "select public.start_payment('$O4','idemSTART302')->>'status'" PENDING
E "statut d'événement inconnu refusé" service "select public.gw_apply_event('sandbox','evtK',true,'{}','SBX-31','BIDON',null,null)" "invalid_status"

section "G7. Remboursements : le statut du paiement suit"
S "remboursement partiel de 10,00 (admin aal2)" "u:admin:aal2" "select public.process_refund('$O1',1000,'test partiel','idemREFGW001')"
T "…tentative PARTIALLY_REFUNDED, 10,00 remboursés" pg "select status||'/'||refunded_amount from payment_attempts where id='$A4'" "PARTIALLY_REFUNDED/1000"
S "remboursement du solde" "u:admin:aal2" "select public.process_refund('$O1',4000,'test solde','idemREFGW002')"
T "…tentative REFUNDED" pg "select status||'/'||refunded_amount from payment_attempts where id='$A4'" "REFUNDED/5000"
T "…somme des écritures de la commande = 0" pg "select sum(amount) from commission_ledger where order_id='$O1'" 0
S "avalanche de 250 faux appels (signature invalide)" service "select count(*) from generate_series(1,250) g where public.gw_apply_event('sandbox','x',false,null,null,'FAILED',null,null) is not null"
T "…le journal des faux appels est plafonné (200 par heure)" pg "select count(*) from webhook_events where signature_valid=false" 200
T "chaînes de hachage intactes à la fin" service "select bool_and(ok) from verify_chains()" t
T "paiements réels TOUJOURS verrouillés à la fin" pg "select app.real_payments_unlocked()" f
T "aucun moyen réel activé à la fin" pg "select count(*) from payment_methods where enabled and environment='live'" 0
$PGC -d postgres -c "drop database if exists g_gw with (force)" >/dev/null 2>&1
summary
