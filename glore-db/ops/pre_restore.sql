-- À exécuter AVANT pg_restore sur la base cible (nouveau projet Supabase inclus).
-- Pourquoi : Supabase (et nos stubs de test) accordent par défaut tous les droits sur tout nouvel objet de « public » à anon / authenticated / service_role.
-- La sauvegarde ne contient que les droits FINAUX accordés, pas les retraits : sans cette étape, une restauration RÉOUVRIRAIT l'accès aux fonctions et tables.
alter default privileges for role postgres in schema public revoke all on tables    from anon, authenticated, service_role;
alter default privileges for role postgres in schema public revoke all on sequences from anon, authenticated, service_role;
alter default privileges for role postgres in schema public revoke execute on functions from anon, authenticated, service_role;
alter default privileges for role postgres revoke execute on functions from public;
