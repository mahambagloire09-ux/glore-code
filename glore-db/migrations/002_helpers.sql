-- GLORE · 002 · Fonctions internes (schéma app, non exposé par l'API) : sécurité, calcul des commissions, chaînage, audit.

create function app.caller_role() returns text language sql stable as $$ select coalesce(nullif(current_setting('role', true), ''), 'none') $$;
-- « service » = clé serveur secrète (service_role) ou connexion directe à la base. Jamais anon ni authenticated.
create function app.is_service() returns boolean language sql stable as $$ select app.caller_role() in ('service_role','none') $$;

-- Administrateur = rôle admin enregistré en base ET session en double authentification (aal2). Les métadonnées du jeton sont ignorées.
create function app.is_admin() returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select auth.uid() is not null
     and coalesce(auth.jwt() ->> 'aal', '') = 'aal2'
     and exists (select 1 from public.user_roles r join public.profiles p on p.id = r.user_id
                 where r.user_id = auth.uid() and r.role = 'admin' and p.status = 'active') $$;

create function app.deny(p_msg text) returns void language plpgsql as $$ begin raise exception '%', p_msg using errcode = '42501'; end $$;
create function app.require_admin() returns void language plpgsql stable as $$ begin if not app.is_admin() then perform app.deny('admin_required'); end if; end $$;
create function app.require_service() returns void language plpgsql stable as $$ begin if not app.is_service() then perform app.deny('service_required'); end if; end $$;
create function app.require_user() returns uuid language plpgsql stable security definer set search_path = public, pg_temp as $$
declare uid uuid := auth.uid();
begin
  if uid is null then perform app.deny('not_authenticated'); end if;
  if not exists (select 1 from public.profiles where id = uid and status = 'active') then perform app.deny('account_not_active'); end if;
  return uid;
end $$;
create function app.email_confirmed(p_uid uuid) returns boolean language sql stable security definer set search_path = public, pg_temp as
$$ select exists (select 1 from auth.users where id = p_uid and email_confirmed_at is not null) $$;

-- Retire les champs personnels ou secrets avant toute écriture dans le journal d'audit.
create function app.sanitize(j jsonb) returns jsonb language sql immutable as $$
  select j - 'payer_phone' - 'email' - 'phone' - 'payout_details' - 'account_number' - 'destination' - 'ip' - 'ip_hash' - 'visitor_hash'
           - 'reporter_contact' - 'reporter_name' - 'holder_name' - 'external_url' - 'storage_path' $$;

create function app.setting_int(p_key text, p_default bigint) returns bigint language sql stable security definer set search_path = public, pg_temp as
$$ select coalesce((select (value #>> '{}')::bigint from public.settings where key = p_key), p_default) $$;

create function app.audit(p_action text, p_entity text, p_entity_id text, p_details jsonb default '{}') returns void
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  insert into public.audit_log(actor_id, actor_role, action, entity, entity_id, details)
  values (auth.uid(), case when app.is_admin() then 'admin' when auth.uid() is not null then 'user' else app.caller_role() end,
          p_action, p_entity, p_entity_id, app.sanitize(coalesce(p_details, '{}')));
end $$;

create function app.audit_row() returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
declare j jsonb; changed jsonb := '[]';
begin
  j := case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end;
  if tg_op = 'UPDATE' then
    select coalesce(jsonb_agg(n.key), '[]') into changed from jsonb_each(to_jsonb(new)) n join jsonb_each(to_jsonb(old)) o using (key) where n.value is distinct from o.value;
  end if;
  perform app.audit(lower(tg_table_name || '.' || tg_op), tg_table_name, coalesce(j ->> 'id', j ->> 'key', j ->> 'user_id'), jsonb_build_object('changed', changed));
  return null;
end $$;

create function app.notify(p_user uuid, p_type text, p_payload jsonb default '{}') returns void language sql security definer set search_path = public, pg_temp as
$$ insert into public.notifications(user_id, type, payload) values (p_user, p_type, p_payload) $$;
create function app.notify_admin(p_type text, p_payload jsonb default '{}') returns void language sql security definer set search_path = public, pg_temp as
$$ insert into public.notification_outbox(channel, payload) values ('telegram', jsonb_build_object('type', p_type) || p_payload) $$;
create function app.touch() returns trigger language plpgsql as $$ begin new.updated_at := now(); return new; end $$;

-- ===== Création automatique du profil. Les métadonnées envoyées par l'utilisateur ne donnent JAMAIS de rôle. =====
create function app.handle_new_user() returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  insert into public.profiles(id, display_name) values (new.id, left(coalesce(new.raw_user_meta_data ->> 'name', ''), 80)) on conflict do nothing;
  insert into public.user_roles(user_id, role) values (new.id, 'buyer') on conflict do nothing;
  return new;
end $$;

-- ===== Immutabilité et chaînage de hachage =====
create function app.deny_mutation() returns trigger language plpgsql as $$
begin raise exception 'immutable_table: % % refused', tg_table_name, tg_op using errcode = '42501'; end $$;

create function app.chain_hash() returns trigger language plpgsql security definer set search_path = public, pg_temp set timezone = 'UTC' as $$
declare prev text; last_seq bigint;
begin
  perform pg_advisory_xact_lock(hashtext('glore_chain_' || tg_table_name));
  execute format('select seq, row_hash from public.%I order by seq desc limit 1', tg_table_name) into last_seq, prev;
  new.seq := coalesce(last_seq, 0) + 1;
  new.prev_hash := coalesce(prev, 'genesis');
  new.row_hash := encode(sha256(convert_to(new.prev_hash || (to_jsonb(new) - 'row_hash' - 'prev_hash')::text, 'UTF8')), 'hex');
  return new;
end $$;

-- Détecte toute ligne altérée, supprimée ou réordonnée dans les journaux chaînés.
create function public.verify_chains() returns table(tbl text, ok boolean, row_count bigint, first_bad_seq bigint)
language plpgsql security definer set search_path = public, pg_temp set timezone = 'UTC' as $$
declare t text; r record; prev text; bad bigint; n bigint; expect bigint;
begin
  if not (app.is_admin() or app.is_service()) then perform app.deny('admin_required'); end if;
  foreach t in array array['commission_ledger','audit_log','payout_events','exchange_rates','platform_transfers','report_events'] loop
    prev := 'genesis'; bad := null; n := 0; expect := 1;
    for r in execute format('select seq, to_jsonb(x) as j from public.%I x order by seq', t) loop
      n := n + 1;
      if bad is null and ((r.j ->> 'prev_hash') is distinct from prev or r.seq <> expect
         or (r.j ->> 'row_hash') is distinct from encode(sha256(convert_to(prev || (r.j - 'row_hash' - 'prev_hash')::text, 'UTF8')), 'hex')) then bad := r.seq; end if;
      prev := r.j ->> 'row_hash'; expect := expect + 1;
    end loop;
    tbl := t; ok := bad is null; row_count := n; first_bad_seq := bad; return next;
  end loop;
end $$;

-- ===== Calcul des commissions (unités mineures, arrondi à l'unité la plus proche) =====
-- GLORE = payé × taux ; reste = payé − GLORE ; affilié = reste × taux affilié ; vendeur = reste − affilié (le vendeur absorbe l'arrondi).
create function app.calc_split(p_paid bigint, p_platform_bps int, p_aff_bps int) returns table(platform bigint, affiliate bigint, seller bigint) language sql immutable as $$
  with a as (select ((p_paid * p_platform_bps + 5000) / 10000) as pf), b as (select pf, p_paid - pf as rest from a),
       c as (select pf, rest, ((rest * p_aff_bps + 5000) / 10000) as af from b)
  select pf, af, rest - af from c $$;

create function app.resolve_commission(p_product uuid) returns public.commission_settings language sql stable security definer set search_path = public, pg_temp as $$
  select cs.* from public.commission_settings cs join public.products p on p.id = p_product
   where cs.valid_from <= now() and ((cs.scope = 'product' and cs.scope_id = p.id) or (cs.scope = 'seller' and cs.scope_id = p.seller_id)
       or (cs.scope = 'category' and cs.scope_id = p.category_id) or cs.scope = 'global')
   order by case cs.scope when 'product' then 1 when 'seller' then 2 when 'category' then 3 else 4 end, cs.valid_from desc, cs.created_at desc limit 1 $$;

-- ===== Soldes : séparés par bénéficiaire ET par devise =====
create function app.balance(p_party text, p_user uuid, p_currency text) returns table(available bigint, pending bigint, committed bigint, net_available bigint)
language sql stable security definer set search_path = public, pg_temp as $$
  with l as (select coalesce(sum(amount) filter (where available_at <= now()), 0) as av, coalesce(sum(amount) filter (where available_at > now()), 0) as pe
               from public.commission_ledger where party = p_party and party_id is not distinct from p_user and currency = p_currency),
       c as (select case when p_party = 'platform' then (select coalesce(sum(amount), 0) from public.platform_transfers where currency = p_currency)
                         else (select coalesce(sum(amount), 0) from public.payouts where party = p_party and user_id = p_user and currency = p_currency and status in ('requested','approved','paid')) end as co)
  select av, pe, co, av - co from l, c $$;

create function app.new_ref() returns text language plpgsql volatile as $$
declare r text;
begin
  loop r := 'GL-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6)); exit when not exists (select 1 from public.orders where ref = r); end loop;
  return r;
end $$;
