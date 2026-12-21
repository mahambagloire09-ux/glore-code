-- Après restauration : recrée le déclencheur sur auth.users (il appartient au schéma auth, non sauvegardé avec public/app).
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute function app.handle_new_user();

-- SÉCURITÉ : une base restaurée repart TOUJOURS avec le verrou des paiements réels FERMÉ (même si la sauvegarde venait d'une base déverrouillée),
-- et tous les moyens de paiement sont désactivés. Le propriétaire de la base doit rouvrir le verrou avec de nouvelles preuves.
update app.launch_gate set real_payments_unlocked = false, supabase_project_ref = null, test_report_sha256 = null, email_confirmation_on = null,
       unlocked_at = null, note = 'verrou refermé automatiquement après restauration' where id and real_payments_unlocked;
update public.payment_methods set enabled = false where enabled;
