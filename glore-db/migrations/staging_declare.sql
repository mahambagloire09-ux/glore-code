-- GLORE · À exécuter UNIQUEMENT sur le projet Supabase de TEST (jamais sur le projet de production).
-- Déclare la base « staging » : elle reçoit alors un faux prestataire de paiement (aucun argent réel).
-- DÉFINITIF : une base déclarée « staging » ne pourra plus jamais ouvrir les paiements réels (verrou 006).
-- Refusé si une commande existe déjà ou si les paiements réels ont été déverrouillés. Réservé au propriétaire de la base (éditeur SQL Supabase).
-- Non testé sur un vrai projet Supabase : à vérifier sur le projet de test avant tout usage.
select app.set_database_kind('staging');
select public.payments_status();
