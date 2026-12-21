-- 006 — VERROU STRICT DES PAIEMENTS RÉELS
-- Règle : tant que ce verrou est fermé, AUCUN moyen de paiement ne peut être activé et AUCUNE commande ne peut être créée.
-- Seul le propriétaire de la base (éditeur SQL Supabase, rôle postgres) peut l'ouvrir, avec des preuves enregistrées.
-- Ni un administrateur de GLORE (même en double authentification), ni l'API, ni la clé « service » ne le peuvent.
-- LIMITE HONNÊTE : la base ne peut pas vérifier elle-même que les tests réels ont eu lieu ; elle impose un geste volontaire,
-- des preuves nommées (projet, empreinte du rapport, e-mail de confirmation actif) et une trace non effaçable.

create table app.launch_gate (
  id boolean primary key default true check (id),                 -- une seule ligne possible
  real_payments_unlocked boolean not null default false,
  supabase_project_ref text, test_report_sha256 text, email_confirmation_on boolean,
  unlocked_at timestamptz, note text,
  check (not real_payments_unlocked or (
    supabase_project_ref ~ '^[a-z]{20}$'                          -- référence d'un vrai projet Supabase (20 lettres)
    and test_report_sha256 ~ '^[0-9a-f]{64}$'                      -- empreinte SHA-256 du rapport de tests réels
    and email_confirmation_on is true                              -- confirmation d'e-mail réactivée
    and unlocked_at is not null))
);
insert into app.launch_gate(id) values (true);

create table app.launch_gate_log (
  id bigserial primary key, at timestamptz not null default now(), action text not null check (action in ('unlock','relock')),
  actor text not null default session_user, supabase_project_ref text, test_report_sha256 text, note text
);
create trigger b_immutable before update or delete on app.launch_gate_log for each row execute function app.deny_mutation();

revoke all on app.launch_gate, app.launch_gate_log from public, anon, authenticated, service_role;
revoke all on sequence app.launch_gate_log_id_seq from public, anon, authenticated, service_role;

-- Contexte autorisé à modifier le verrou : session ouverte par le propriétaire de la base, sans jeton d'API.
create function app.is_db_owner_session() returns boolean language sql stable as $$
  select session_user in ('postgres', 'supabase_admin')
     and coalesce(nullif(current_setting('request.jwt.claims', true), ''), '') = ''
$$;

create function app.real_payments_unlocked() returns boolean language sql stable security definer set search_path = app, pg_temp as $$
  select coalesce((select real_payments_unlocked from app.launch_gate where id), false)
$$;

create function app.launch_gate_guard() returns trigger language plpgsql as $$
begin
  if tg_op in ('DELETE') then raise exception 'launch_gate_locked: suppression refusée' using errcode = '42501'; end if;
  if tg_op = 'UPDATE' then
    if new.id is distinct from old.id then raise exception 'launch_gate_locked' using errcode = '42501'; end if;
    -- refermer est toujours permis ; ouvrir exige une session du propriétaire de la base
    if new.real_payments_unlocked and not old.real_payments_unlocked and not app.is_db_owner_session() then
      raise exception 'launch_gate_locked: ouverture refusée hors session propriétaire de la base' using errcode = '42501';
    end if;
  end if;
  return new;
end $$;
create trigger b_guard before update or delete on app.launch_gate for each row execute function app.launch_gate_guard();
create function app.launch_gate_no_truncate() returns trigger language plpgsql as $$ begin raise exception 'launch_gate_locked: TRUNCATE refusé' using errcode = '42501'; end $$;
create trigger b_no_truncate before truncate on app.launch_gate execute function app.launch_gate_no_truncate();

-- Ouvrir : réservé au propriétaire de la base. Toutes les preuves sont obligatoires.
create function app.unlock_real_payments(p_project_ref text, p_report_sha256 text, p_email_confirmation_on boolean, p_note text)
returns void language plpgsql security definer set search_path = app, pg_temp as $$
begin
  if not app.is_db_owner_session() then raise exception 'launch_gate_locked: réservé au propriétaire de la base (éditeur SQL)' using errcode = '42501'; end if;
  if p_note is null or length(trim(p_note)) < 10 then raise exception 'launch_gate_note_required'; end if;
  update app.launch_gate set real_payments_unlocked = true, supabase_project_ref = p_project_ref, test_report_sha256 = p_report_sha256,
         email_confirmation_on = p_email_confirmation_on, unlocked_at = now(), note = p_note where id;
  insert into app.launch_gate_log(action, supabase_project_ref, test_report_sha256, note) values ('unlock', p_project_ref, p_report_sha256, p_note);
end $$;
revoke all on function app.unlock_real_payments(text, text, boolean, text) from public, anon, authenticated, service_role;

-- Refermer : réservé au propriétaire ; désactive aussitôt tous les moyens de paiement.
create function app.relock_real_payments(p_note text) returns void language plpgsql security definer set search_path = app, public, pg_temp as $$
begin
  if not app.is_db_owner_session() then raise exception 'launch_gate_locked: réservé au propriétaire de la base' using errcode = '42501'; end if;
  update app.launch_gate set real_payments_unlocked = false, supabase_project_ref = null, test_report_sha256 = null, email_confirmation_on = null,
         unlocked_at = null, note = p_note where id;
  update public.payment_methods set enabled = false where enabled;
  insert into app.launch_gate_log(action, note) values ('relock', p_note);
end $$;
revoke all on function app.relock_real_payments(text) from public, anon, authenticated, service_role;

-- Aucun moyen de paiement ne peut être activé (insertion ou modification) tant que le verrou est fermé.
create function app.payment_methods_gate() returns trigger language plpgsql security definer set search_path = app, pg_temp as $$
begin
  if new.enabled and not app.real_payments_unlocked() then
    raise exception 'real_payments_locked' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger b_gate before insert or update on public.payment_methods for each row execute function app.payment_methods_gate();

-- État public (booléen seul) et état détaillé pour l'administrateur (aal2).
create function public.payments_status() returns jsonb language sql stable security definer set search_path = app, pg_temp as $$
  select case when app.is_admin()
    then (select jsonb_build_object('unlocked', real_payments_unlocked, 'project_ref', supabase_project_ref, 'report_sha256', test_report_sha256, 'unlocked_at', unlocked_at) from app.launch_gate where id)
    else jsonb_build_object('unlocked', app.real_payments_unlocked()) end
$$;
revoke all on function public.payments_status() from public;
grant execute on function public.payments_status() to authenticated;   -- pas anon : aucune fonction publique n'est exécutable sans compte

-- Ceinture et bretelles : aucun rôle d'API n'a de droit direct sur les aides du verrou.
revoke all on function app.is_db_owner_session(), app.real_payments_unlocked(), app.launch_gate_guard(), app.launch_gate_no_truncate(), app.payment_methods_gate() from public, anon, authenticated, service_role;
revoke all on function public.payments_status() from anon, service_role;
