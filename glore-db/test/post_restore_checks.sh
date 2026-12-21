#!/bin/bash
# Vérifie, sur une base RESTAURÉE (DB=...), que les règles de sécurité fonctionnent et que la base peut continuer à travailler.
S=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)
source $S/test/lib.sh
A=${ID[admin]}; SELL2=${ID[sell2]}; BUY1=${ID[buy1]}; BUY2=${ID[buy2]}; MAL=${ID[mal]}; AFF1=${ID[aff1]}
section "R1. Règles de sécurité sur la base restaurée"
T "RLS activée sur toutes les tables" pg "select count(*) from pg_tables where schemaname='public' and not rowsecurity" 0
T "aucune fonction exécutable par anon" pg "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and has_function_privilege('anon', p.oid, 'EXECUTE')" 0
T "toutes les fonctions SECURITY DEFINER ont un search_path fixé" pg "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','app') and p.prosecdef and not exists (select 1 from unnest(p.proconfig) c where c like 'search_path=%')" 0
T "faux admin (jeton falsifié, aal2) : toujours refusé" "u:mal:aal2:forge" "select app.is_admin()" f
T "vrai admin en aal1 : refusé ; en aal2 : accepté" "u:admin:aal1" "select app.is_admin()" f
T "…aal2" "u:admin:aal2" "select app.is_admin()" t
E "personne ne s'attribue le rôle admin" "u:mal:aal2:forge" "insert into user_roles(user_id,role) values ('$MAL','admin')" "permission denied|row-level security"
E "journal comptable : modification refusée (propriétaire)" pg "update commission_ledger set amount=amount+1" "immutable_table"
E "journal comptable : modification refusée (admin interface)" "u:admin:aal2" "update commission_ledger set amount=amount+1" "permission denied"
E "journal d'audit : suppression refusée" pg "delete from audit_log" "immutable_table"
E "commandes : montant payé non modifiable" pg "update orders set paid_amount=1" "immutable_order_fields"
T "chaînes de hachage intactes après restauration" pg "select bool_and(ok) from verify_chains()" t
E "anon ne lit pas les commandes" anon "select count(*) from orders" "permission denied"
C "buy2 ne voit que ses propres commandes" "$(V u:buy2 "select count(*) from orders")" "$(V pg "select count(*) from orders where buyer_id='$BUY2'")"
T "SELL2 ne voit aucune commande directement" "u:sell2" "select count(*) from orders" 0
E "un utilisateur ne peut pas lire les coordonnées de versement d'un vendeur" anon "select payout_details from sellers" "permission denied"
E "commission : modification interdite" pg "update commission_settings set platform_bps=0" "immutable_table"
T "verrou des paiements réels : FERMÉ après restauration (refermé automatiquement)" pg "select app.real_payments_unlocked()" f
T "…et aucun moyen de paiement n'est activé après restauration" pg "select count(*) from payment_methods where enabled" 0
section "R2. La base restaurée continue de fonctionner (nouvelle vente, chaînes prolongées)"
S "(base de TEST jetable) ouverture du verrou avec de faux justificatifs, pour rejouer une vente" pg "select app.unlock_real_payments('cccccccccccccccccccc', repeat('c',64), true, 'TEST LOCAL post-restauration - base jetable')"
S "(base de TEST jetable) réactivation du moyen de paiement" pg "update payment_methods set enabled=true"
PM=$(V pg "select id from payment_methods limit 1"); P2=$(V pg "select id from products where slug='ebook-p2'")
HEAD0=$(V pg "select max(seq) from commission_ledger"); SUM0=$(V pg "select sum(amount) from commission_ledger")
NO=$(V u:buy2 "select public.create_order('$P2','$PM','USD','idemRESTORE01',null,null)->>'order_id'")
S "nouvelle commande après restauration" pg "select 1 where '$NO' ~ '^[0-9a-f-]{36}$'"
T "déclaration de paiement" "u:buy2" "select public.submit_payment('$NO','RESTORE-0001')->>'ok'" true
T "confirmation par l'admin (aal2)" "u:admin:aal2" "select public.confirm_payment('$NO')->>'ok'" true
T "3 nouvelles écritures (vendeur 45 \$, GLORE 5 \$, pas d'affilié) à la suite de la chaîne" pg "select count(*)||'/'||sum(amount) from commission_ledger where seq > $HEAD0" "2/5000"
T "…la chaîne de hachage reste intacte après prolongation" pg "select bool_and(ok) from verify_chains()" t
T "remboursement après restauration : somme de la commande revient à 0" "u:admin:aal2" "select public.process_refund('$NO',5000,'test restauration','refund-restore-001')->>'ok'" true
T "…écritures de correction ajoutées, rien supprimé" pg "select sum(amount)||'/'||count(*) from commission_ledger where order_id='$NO'" "0/4"
summary
