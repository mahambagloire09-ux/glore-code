-- GLORE · installation complète en UN fichier (001 → 004 + 006 verrou + 007 passerelle de paiement + pays + données de départ). À coller dans Supabase > SQL Editor puis « Run ».
-- INCLUT LE VERROU DES PAIEMENTS RÉELS (006) : fermé par défaut ; aucun moyen de paiement réel ne peut être activé tant qu'il n'est pas ouvert par le propriétaire de la base.
-- INCLUT LA PASSERELLE DE PAIEMENT (007) : base « production » par défaut (aucun moyen de test). Le projet de TEST se déclare ensuite avec staging_declare.sql.
-- Le fichier 005_storage_policies.sql (stockage des fichiers) reste séparé et n'a jamais été testé hors Supabase.

-- ====================== 001_schema.sql ======================
-- GLORE · 001 · Tables. Montants en unités mineures (bigint). Pourcentages en points de base (bps : 1000 = 10 %).
create schema if not exists app;

create table public.currencies(code text primary key check (code ~ '^[A-Z]{3}$'), name text not null, minor_unit smallint not null check (minor_unit between 0 and 4), active boolean not null default true);
create table public.countries(code text primary key check (code ~ '^[A-Z]{2}$'), name_fr text not null, name_en text not null, active boolean not null default true);

-- ===== Identité =====
create table public.profiles(
  id uuid primary key,   -- = auth.users.id ; pas de clé étrangère : le profil anonymisé survit à la suppression du compte
  display_name text not null default '' check (length(display_name) <= 80),
  country text references public.countries(code), lang text not null default 'fr' check (lang in ('fr','en')),
  status text not null default 'active' check (status in ('active','suspended','deleted')),
  created_at timestamptz not null default now(), updated_at timestamptz not null default now());
create table public.user_roles(user_id uuid not null references public.profiles(id), role text not null check (role in ('buyer','seller','affiliate','admin')),
  granted_by uuid, granted_at timestamptz not null default now(), primary key (user_id, role));
create table public.terms_acceptances(user_id uuid not null references public.profiles(id), document text not null, version text not null, accepted_at timestamptz not null default now(), primary key (user_id, document, version));
create table public.deletion_requests(id uuid primary key default gen_random_uuid(), user_id uuid not null references public.profiles(id),
  status text not null default 'requested' check (status in ('requested','completed','refused')), refusal_reason text, requested_at timestamptz not null default now(), completed_at timestamptz);

-- ===== Vendeurs et catalogue =====
create table public.sellers(
  id uuid primary key references public.profiles(id), slug text unique check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' and length(slug) <= 60),
  shop_name text not null check (length(shop_name) between 2 and 80), bio jsonb not null default '{}', logo_path text, country text, city text,
  status text not null default 'pending' check (status in ('pending','approved','rejected','suspended','closed')),
  approved_by uuid, approved_at timestamptz, payout_method text, payout_details text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now());
create table public.categories(id uuid primary key default gen_random_uuid(), slug text unique not null check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'), name jsonb not null, sort int not null default 0, active boolean not null default true);
create table public.products(
  id uuid primary key default gen_random_uuid(), seller_id uuid not null references public.sellers(id), category_id uuid not null references public.categories(id),
  slug text unique not null check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' and length(slug) <= 80),
  title jsonb not null, description jsonb not null default '{}', price bigint not null check (price > 0), currency text not null references public.currencies(code),
  cover_path text, language text, delivery_type text check (delivery_type in ('pdf','file','link','call','msg','other')), rights_confirmed boolean not null default false,
  affiliate_bps int not null default 0 check (affiliate_bps between 0 and 10000),
  status text not null default 'draft' check (status in ('draft','in_review','published','rejected','removed','archived')),
  rejection_reason text, published_at timestamptz, created_at timestamptz not null default now(), updated_at timestamptz not null default now());
create table public.product_files(id uuid primary key default gen_random_uuid(), product_id uuid not null references public.products(id) on delete cascade,
  kind text not null check (kind in ('storage','link')), storage_path text, external_url text, file_name text, size_bytes bigint, version int not null default 1, created_at timestamptz not null default now(),
  check ((kind='storage' and storage_path is not null) or (kind='link' and external_url is not null)));
create table public.product_revisions(id uuid primary key default gen_random_uuid(), product_id uuid not null references public.products(id), seller_id uuid not null references public.sellers(id),
  proposed jsonb not null, status text not null default 'pending' check (status in ('pending','approved','rejected')), reviewed_by uuid, reviewed_at timestamptz, created_at timestamptz not null default now());

-- ===== Paramètres (modifiables sans toucher au code) =====
create table public.settings(key text primary key, value jsonb not null, updated_by uuid, updated_at timestamptz not null default now());
create table public.commission_settings(   -- ajout seulement : chaque changement est une nouvelle ligne
  id uuid primary key default gen_random_uuid(), scope text not null check (scope in ('global','category','seller','product')), scope_id uuid,
  platform_bps int not null check (platform_bps between 0 and 10000), affiliate_min_bps int not null default 0 check (affiliate_min_bps between 0 and 10000),
  affiliate_max_bps int not null default 0 check (affiliate_max_bps between 0 and 10000), valid_from timestamptz not null default now(), created_by uuid, created_at timestamptz not null default now(),
  check ((scope = 'global') = (scope_id is null)), check (affiliate_min_bps <= affiliate_max_bps));
create table public.exchange_rates(seq bigint not null unique, id uuid primary key default gen_random_uuid(),
  base text not null references public.currencies(code), quote text not null references public.currencies(code), rate numeric(20,8) not null check (rate > 0),
  effective_at timestamptz not null default now(), source text, created_by uuid, created_at timestamptz not null default now(), prev_hash text, row_hash text, check (base <> quote));

-- ===== Moyens de paiement =====
create table public.payment_methods(id uuid primary key default gen_random_uuid(), code text unique not null, name jsonb not null,
  type text not null check (type in ('mobile_money','card','wallet','bank','other')), mode text not null check (mode in ('manual','automatic')),
  state text not null check (state in ('planned','manual','active')), tested_at timestamptz, countries text[] not null default '{}', currencies text[] not null default '{}',
  enabled boolean not null default false, created_at timestamptz not null default now(),
  check (state <> 'active' or tested_at is not null),   -- « actif » exige un test réel daté
  check ((mode = 'manual' and state in ('manual','planned')) or (mode = 'automatic' and state in ('planned','active'))));
create table public.payment_accounts(id uuid primary key default gen_random_uuid(), method_id uuid not null references public.payment_methods(id),
  operator text not null, account_number text not null, holder_name text not null, active boolean not null default true, created_at timestamptz not null default now());

-- ===== Affiliation et promotions =====
create table public.affiliates(id uuid primary key references public.profiles(id), code text unique not null check (code ~ '^[A-Z0-9]{4,20}$'),
  status text not null default 'active' check (status in ('active','suspended')), payout_method text, payout_details text, created_at timestamptz not null default now());
create table public.affiliate_clicks(id uuid primary key default gen_random_uuid(), affiliate_id uuid not null references public.affiliates(id), product_id uuid,
  visitor_hash text not null, country text, referrer_host text, created_at timestamptz not null default now(), expires_at timestamptz not null);
create index on public.affiliate_clicks(visitor_hash, created_at desc);
create index on public.affiliate_clicks(created_at);
create table public.affiliate_click_stats(affiliate_id uuid not null, product_id uuid not null default '00000000-0000-0000-0000-000000000000', day date not null, clicks int not null default 0, primary key (affiliate_id, product_id, day));
create table public.promo_codes(id uuid primary key default gen_random_uuid(), code text not null check (code ~ '^[A-Z0-9_-]{3,30}$'),
  owner_type text not null check (owner_type in ('platform','seller','affiliate')), owner_id uuid,
  discount_type text not null check (discount_type in ('percent','fixed')), percent_bps int check (percent_bps between 1 and 10000),
  fixed_amount bigint check (fixed_amount > 0), fixed_currency text references public.currencies(code),
  scope_type text not null default 'all' check (scope_type in ('all','seller','category','product')), scope_id uuid,
  max_uses int check (max_uses > 0), max_uses_per_user int not null default 1 check (max_uses_per_user > 0),
  valid_from timestamptz not null default now(), valid_until timestamptz, active boolean not null default true, created_by uuid, created_at timestamptz not null default now(),
  check ((owner_type = 'platform') = (owner_id is null)),
  check ((discount_type = 'percent' and percent_bps is not null and fixed_amount is null) or (discount_type = 'fixed' and fixed_amount is not null and fixed_currency is not null and percent_bps is null)));
create unique index promo_code_unique on public.promo_codes (upper(code));
create table public.promo_optins(promo_id uuid not null references public.promo_codes(id), seller_id uuid not null references public.sellers(id), created_at timestamptz not null default now(), primary key (promo_id, seller_id));

-- ===== Commandes et paiements =====
create table public.orders(id uuid primary key default gen_random_uuid(), ref text unique not null, buyer_id uuid not null references public.profiles(id),
  status text not null default 'awaiting_payment' check (status in ('awaiting_payment','payment_submitted','paid','cancelled','expired','refunded','partially_refunded','disputed')),
  product_currency text not null references public.currencies(code), product_amount bigint not null check (product_amount > 0),
  pay_currency text not null references public.currencies(code), list_amount bigint not null check (list_amount > 0),
  fx_rate numeric(20,8) not null default 1 check (fx_rate > 0), fx_rate_id uuid references public.exchange_rates(id), discount_amount bigint not null default 0 check (discount_amount >= 0),
  paid_amount bigint not null check (paid_amount > 0),   -- montant réellement payé : toujours > 0
  payment_method_id uuid not null references public.payment_methods(id), payment_account_id uuid references public.payment_accounts(id), promo_code_id uuid references public.promo_codes(id),
  affiliate_id uuid references public.affiliates(id), affiliate_click_id uuid, attribution_source text check (attribution_source in ('click','code')),
  expires_at timestamptz not null, paid_at timestamptz, created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  check (paid_amount = list_amount - discount_amount), check ((affiliate_id is null) = (attribution_source is null)));
create index on public.orders(buyer_id, created_at desc);
create table public.promo_redemptions(id uuid primary key default gen_random_uuid(), promo_id uuid not null references public.promo_codes(id), order_id uuid not null unique references public.orders(id),
  user_id uuid not null references public.profiles(id), discount_amount bigint not null check (discount_amount > 0), created_at timestamptz not null default now());
create table public.order_items(id uuid primary key default gen_random_uuid(), order_id uuid not null references public.orders(id), product_id uuid not null references public.products(id),
  seller_id uuid not null references public.sellers(id), title_snapshot text not null, quantity int not null default 1 check (quantity = 1),
  paid_amount bigint not null check (paid_amount > 0), pay_currency text not null, platform_bps int not null, affiliate_id uuid references public.affiliates(id),
  affiliate_bps int not null default 0, commission_setting_id uuid references public.commission_settings(id), created_at timestamptz not null default now());
create index on public.order_items(order_id);
create table public.payments(id uuid primary key default gen_random_uuid(), order_id uuid not null references public.orders(id), method_id uuid not null references public.payment_methods(id),
  amount bigint not null check (amount > 0), currency text not null, provider_ref text not null check (length(provider_ref) between 4 and 80), payer_phone text,
  status text not null default 'submitted' check (status in ('submitted','verified','rejected','refunded')), verified_by uuid, verified_at timestamptz, reject_reason text,
  created_at timestamptz not null default now(), unique (method_id, provider_ref));
create unique index one_verified_payment_per_order on public.payments(order_id) where status = 'verified';
create unique index one_open_payment_per_order on public.payments(order_id) where status in ('submitted','verified');
create table public.refunds(id uuid primary key default gen_random_uuid(), order_id uuid not null references public.orders(id), amount bigint not null check (amount > 0), currency text not null,
  reason text not null, idempotency_key text not null unique, created_by uuid, created_at timestamptz not null default now());

-- ===== Journaux inaltérables (chaînés) =====
create table public.commission_ledger(seq bigint not null unique, id uuid primary key default gen_random_uuid(), order_item_id uuid not null references public.order_items(id),
  order_id uuid not null references public.orders(id), party text not null check (party in ('seller','affiliate','platform')), party_id uuid,
  entry_type text not null check (entry_type in ('sale','reversal')), amount bigint not null check (amount <> 0), currency text not null references public.currencies(code),
  pct_bps int, setting_id uuid, reverses_id uuid references public.commission_ledger(id), refund_id uuid references public.refunds(id),
  available_at timestamptz not null, created_at timestamptz not null default now(), prev_hash text, row_hash text,
  check ((party = 'platform') = (party_id is null)),
  check ((entry_type = 'sale' and amount > 0 and reverses_id is null) or (entry_type = 'reversal' and amount < 0 and reverses_id is not null)));
create unique index one_sale_line_per_party on public.commission_ledger(order_item_id, party) where entry_type = 'sale';
create index on public.commission_ledger(party, party_id, currency);
create table public.payouts(id uuid primary key default gen_random_uuid(), party text not null check (party in ('seller','affiliate')), user_id uuid not null references public.profiles(id),
  currency text not null references public.currencies(code), amount bigint not null check (amount > 0), status text not null default 'requested' check (status in ('requested','approved','paid','rejected')),
  method text, destination text, reference text, reject_reason text, requested_at timestamptz not null default now(), decided_by uuid, decided_at timestamptz, paid_at timestamptz);
create unique index one_open_payout on public.payouts(party, user_id, currency) where status in ('requested','approved');
create table public.payout_events(seq bigint not null unique, id uuid primary key default gen_random_uuid(), payout_id uuid not null references public.payouts(id),
  from_status text, to_status text not null, actor uuid, note text, created_at timestamptz not null default now(), prev_hash text, row_hash text);
create table public.payout_proofs(id uuid primary key default gen_random_uuid(), payout_id uuid not null unique references public.payouts(id), reference text not null check (length(reference) >= 3),
  proof_path text not null, uploaded_by uuid, created_at timestamptz not null default now());
create table public.platform_transfers(seq bigint not null unique, id uuid primary key default gen_random_uuid(), currency text not null references public.currencies(code),
  amount bigint not null check (amount > 0), reference text not null, proof_path text, created_by uuid, created_at timestamptz not null default now(), prev_hash text, row_hash text);

-- ===== Téléchargements et avis =====
create table public.downloads(id uuid primary key default gen_random_uuid(), order_item_id uuid not null references public.order_items(id), product_file_id uuid not null references public.product_files(id),
  buyer_id uuid not null references public.profiles(id), max_uses int not null check (max_uses > 0), use_count int not null default 0, expires_at timestamptz, revoked_at timestamptz,
  created_at timestamptz not null default now(), unique (order_item_id, product_file_id));
create table public.download_logs(id uuid primary key default gen_random_uuid(), download_id uuid not null references public.downloads(id), ip_hash text, created_at timestamptz not null default now());
create table public.reviews(id uuid primary key default gen_random_uuid(), order_item_id uuid not null unique references public.order_items(id), product_id uuid not null references public.products(id),
  buyer_id uuid not null references public.profiles(id), rating smallint not null check (rating between 1 and 5), body text check (length(body) <= 2000),
  status text not null default 'published' check (status in ('published','hidden')), created_at timestamptz not null default now(), edited_at timestamptz);

-- ===== Notifications, sécurité, suivi =====
create table public.notifications(id uuid primary key default gen_random_uuid(), user_id uuid not null references public.profiles(id), type text not null, payload jsonb not null default '{}', read_at timestamptz, created_at timestamptz not null default now());
create index on public.notifications(user_id, created_at desc);
create table public.notification_outbox(id uuid primary key default gen_random_uuid(), channel text not null check (channel in ('telegram','email','whatsapp_link')), to_ref text, payload jsonb not null,
  status text not null default 'pending' check (status in ('pending','sent','failed')), attempts int not null default 0, created_at timestamptz not null default now());
create table public.fraud_flags(id uuid primary key default gen_random_uuid(), entity_type text not null, entity_id text not null, rule text not null, score int not null default 1,
  status text not null default 'open' check (status in ('open','cleared','confirmed')), details jsonb not null default '{}', created_at timestamptz not null default now(), reviewed_by uuid, reviewed_at timestamptz);
create table public.blocklist(id uuid primary key default gen_random_uuid(), kind text not null check (kind in ('email_hash','phone_hash','ip_hash','user')), value_hash text not null, reason text, created_at timestamptz not null default now(), unique (kind, value_hash));
create table public.rate_events(id bigint generated always as identity primary key, key text not null, created_at timestamptz not null default now());
create index on public.rate_events(key, created_at);
create table public.idempotency_keys(scope text not null, user_id uuid not null, key text not null check (length(key) between 8 and 100), response jsonb not null, created_at timestamptz not null default now(), primary key (scope, user_id, key));
create table public.webhook_events(id uuid primary key default gen_random_uuid(), provider text not null, event_id text not null, payload jsonb, received_at timestamptz not null default now(), processed_at timestamptz, unique (provider, event_id));
create table public.audit_log(seq bigint not null unique, id uuid primary key default gen_random_uuid(), actor_id uuid, actor_role text, action text not null, entity text, entity_id text,
  details jsonb not null default '{}', created_at timestamptz not null default now(), prev_hash text, row_hash text);
create table public.backup_runs(id uuid primary key default gen_random_uuid(), started_at timestamptz not null default now(), finished_at timestamptz, kind text not null,
  status text not null check (status in ('running','ok','failed')), location_ref text, checksum text, notes text);

-- ===== Signalements =====
create table public.reports(id uuid primary key default gen_random_uuid(), product_id uuid not null references public.products(id), reporter_user uuid, reporter_name text, reporter_contact text,
  type text not null check (type in ('copyright','rules','fraud','other')), description text not null check (length(description) between 10 and 4000), evidence_url text,
  status text not null default 'received' check (status in ('received','under_review','upheld','rejected','counter_notice')), decided_by uuid, decided_at timestamptz, created_at timestamptz not null default now());
create table public.report_events(seq bigint not null unique, id uuid primary key default gen_random_uuid(), report_id uuid not null references public.reports(id), event text not null, actor uuid, note text,
  created_at timestamptz not null default now(), prev_hash text, row_hash text);
create table public.seller_strikes(id uuid primary key default gen_random_uuid(), seller_id uuid not null references public.sellers(id), report_id uuid not null unique references public.reports(id), created_at timestamptz not null default now());

-- ====================== 002_helpers.sql ======================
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

-- ====================== 003_functions.sql ======================
-- GLORE · 003 · Fonctions appelables (RPC). Toutes SECURITY DEFINER avec search_path fixé ; chacune vérifie elle-même qui l'appelle.
-- Les droits d'exécution sont attribués dans 004 : rien n'est exécutable par défaut.

-- ================= Comptes =================
create function public.accept_terms(p_document text, p_version text) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user();
begin insert into public.terms_acceptances(user_id, document, version) values (uid, p_document, p_version) on conflict do nothing; end $$;

create function public.admin_set_profile_status(p_user uuid, p_status text, p_reason text default null) returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform app.require_admin();
  if p_status not in ('active','suspended') then raise exception 'invalid_status'; end if;
  update public.profiles set status = p_status where id = p_user and status <> 'deleted';
  if not found then raise exception 'not_found'; end if;
  perform app.audit('profile.status', 'profiles', p_user::text, jsonb_build_object('status', p_status, 'reason', p_reason));
end $$;

-- ================= Vendeurs et catalogue =================
create function public.apply_seller(p_shop_name text, p_slug text, p_bio jsonb default '{}', p_country text default null, p_city text default null) returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user();
begin
  if not app.email_confirmed(uid) then perform app.deny('email_not_confirmed'); end if;
  insert into public.sellers(id, slug, shop_name, bio, country, city) values (uid, p_slug, p_shop_name, coalesce(p_bio, '{}'), p_country, p_city);
  perform app.audit('seller.apply', 'sellers', uid::text);
  perform app.notify_admin('seller_applied', jsonb_build_object('seller_id', uid));
  return uid;
end $$;

create function public.approve_seller(p_seller uuid, p_approve boolean, p_reason text default null) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare s public.sellers;
begin
  perform app.require_admin();
  select * into s from public.sellers where id = p_seller for update;
  if not found then raise exception 'not_found'; end if;
  if p_approve then
    if s.status = 'approved' then return; end if;
    update public.sellers set status = 'approved', approved_by = auth.uid(), approved_at = now() where id = p_seller;
    insert into public.user_roles(user_id, role, granted_by) values (p_seller, 'seller', auth.uid()) on conflict do nothing;
    perform app.notify(p_seller, 'seller_approved');
  else
    update public.sellers set status = 'rejected' where id = p_seller;
    perform app.notify(p_seller, 'seller_rejected', jsonb_build_object('reason', p_reason));
  end if;
  perform app.audit(case when p_approve then 'seller.approve' else 'seller.reject' end, 'sellers', p_seller::text, jsonb_build_object('reason', p_reason));
end $$;

create function public.suspend_seller(p_seller uuid, p_reason text) returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform app.require_admin();
  update public.sellers set status = 'suspended' where id = p_seller;
  if not found then raise exception 'not_found'; end if;
  perform app.audit('seller.suspend', 'sellers', p_seller::text, jsonb_build_object('reason', p_reason));
  perform app.notify(p_seller, 'seller_suspended');
end $$;

create function public.submit_product(p_product uuid) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user(); p public.products; cs public.commission_settings;
begin
  select * into p from public.products where id = p_product and seller_id = uid for update;
  if not found then raise exception 'not_found'; end if;
  if p.status not in ('draft','rejected') then raise exception 'invalid_state'; end if;
  if not exists (select 1 from public.sellers where id = uid and status = 'approved') then perform app.deny('seller_not_approved'); end if;
  if not p.rights_confirmed then raise exception 'rights_not_confirmed'; end if;
  if not exists (select 1 from public.product_files where product_id = p.id) then raise exception 'no_file'; end if;
  cs := app.resolve_commission(p.id);
  if cs.id is null then raise exception 'commission_not_configured'; end if;
  if p.affiliate_bps < cs.affiliate_min_bps or p.affiliate_bps > cs.affiliate_max_bps then raise exception 'affiliate_bps_out_of_bounds'; end if;
  update public.products set status = 'in_review', rejection_reason = null where id = p.id;
  perform app.audit('product.submit', 'products', p.id::text);
  perform app.notify_admin('product_submitted', jsonb_build_object('product_id', p.id));
end $$;

create function public.review_product(p_product uuid, p_approve boolean, p_reason text default null) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare p public.products;
begin
  perform app.require_admin();
  select * into p from public.products where id = p_product for update;
  if not found then raise exception 'not_found'; end if;
  if p.status <> 'in_review' then raise exception 'invalid_state'; end if;
  if p_approve then update public.products set status = 'published', published_at = now() where id = p.id;
  else update public.products set status = 'rejected', rejection_reason = p_reason where id = p.id; end if;
  perform app.audit(case when p_approve then 'product.publish' else 'product.reject' end, 'products', p.id::text, jsonb_build_object('reason', p_reason));
  perform app.notify(p.seller_id, case when p_approve then 'product_published' else 'product_rejected' end, jsonb_build_object('product_id', p.id));
end $$;

create function public.takedown_product(p_product uuid, p_reason text) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare p public.products;
begin
  perform app.require_admin();
  update public.products set status = 'removed', rejection_reason = p_reason where id = p_product returning * into p;
  if not found then raise exception 'not_found'; end if;
  perform app.audit('product.takedown', 'products', p.id::text, jsonb_build_object('reason', p_reason));
  perform app.notify(p.seller_id, 'product_removed', jsonb_build_object('product_id', p.id));
end $$;

create function public.submit_revision(p_product uuid, p_proposed jsonb) returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user(); rid uuid;
begin
  if not exists (select 1 from public.products where id = p_product and seller_id = uid and status = 'published') then raise exception 'not_found'; end if;
  insert into public.product_revisions(product_id, seller_id, proposed) values (p_product, uid, p_proposed) returning id into rid;
  perform app.notify_admin('revision_submitted', jsonb_build_object('revision_id', rid));
  return rid;
end $$;

create function public.review_revision(p_revision uuid, p_approve boolean) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare r public.product_revisions;
begin
  perform app.require_admin();
  select * into r from public.product_revisions where id = p_revision for update;
  if not found then raise exception 'not_found'; end if;
  if r.status <> 'pending' then return; end if;
  if p_approve then   -- seuls ces champs peuvent être modifiés par une révision
    update public.products set title = coalesce(r.proposed -> 'title', title), description = coalesce(r.proposed -> 'description', description),
      price = coalesce((r.proposed ->> 'price')::bigint, price), cover_path = coalesce(r.proposed ->> 'cover_path', cover_path),
      affiliate_bps = coalesce((r.proposed ->> 'affiliate_bps')::int, affiliate_bps) where id = r.product_id;
  end if;
  update public.product_revisions set status = case when p_approve then 'approved' else 'rejected' end, reviewed_by = auth.uid(), reviewed_at = now() where id = r.id;
  perform app.audit('revision.review', 'product_revisions', r.id::text, jsonb_build_object('approved', p_approve));
end $$;

-- ================= Affiliation et promotions =================
create function public.become_affiliate(p_code text default null) returns text language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user(); c text;
begin
  select code into c from public.affiliates where id = uid;
  if found then return c; end if;
  if not app.email_confirmed(uid) then perform app.deny('email_not_confirmed'); end if;
  c := upper(coalesce(p_code, substr(replace(gen_random_uuid()::text, '-', ''), 1, 8)));
  insert into public.affiliates(id, code) values (uid, c);
  insert into public.user_roles(user_id, role) values (uid, 'affiliate') on conflict do nothing;
  perform app.audit('affiliate.join', 'affiliates', uid::text);
  return c;
end $$;

create function public.track_click(p_code text, p_product uuid, p_visitor_hash text, p_country text default null, p_referrer text default null) returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare a public.affiliates; cid uuid;
begin
  perform app.require_service();
  select * into a from public.affiliates where code = upper(p_code) and status = 'active';
  if not found then return null; end if;
  if length(coalesce(p_visitor_hash, '')) < 16 then raise exception 'invalid_visitor'; end if;
  select id into cid from public.affiliate_clicks where affiliate_id = a.id and visitor_hash = p_visitor_hash and created_at > now() - interval '10 minutes' order by created_at desc limit 1;
  if cid is not null then return cid; end if;
  insert into public.affiliate_clicks(affiliate_id, product_id, visitor_hash, country, referrer_host, expires_at)
  values (a.id, p_product, p_visitor_hash, p_country, p_referrer, now() + make_interval(days => app.setting_int('attribution_days', 30)::int)) returning id into cid;
  return cid;
end $$;

create function public.create_promo(p_code text, p_owner_type text, p_percent_bps int, p_scope_type text default 'all', p_scope_id uuid default null,
  p_max_uses int default null, p_max_per_user int default 1, p_valid_until timestamptz default null) returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user(); pid uuid; cap bigint;
begin
  if p_owner_type = 'platform' then perform app.require_admin();
  elsif p_owner_type = 'seller' then
    if not exists (select 1 from public.sellers where id = uid and status = 'approved') then perform app.deny('seller_not_approved'); end if;
    if p_scope_type = 'product' and not exists (select 1 from public.products where id = p_scope_id and seller_id = uid) then perform app.deny('not_your_product'); end if;
    if p_scope_type in ('category','seller') and not (p_scope_type = 'seller' and p_scope_id = uid) then perform app.deny('scope_not_allowed'); end if;
  elsif p_owner_type = 'affiliate' then
    if not exists (select 1 from public.affiliates where id = uid and status = 'active') then perform app.deny('not_an_affiliate'); end if;
    cap := app.setting_int('affiliate_promo_max_bps', 1000);
    if p_percent_bps > cap then raise exception 'discount_above_affiliate_cap'; end if;
    if p_scope_type not in ('all','product') then perform app.deny('scope_not_allowed'); end if;
  else raise exception 'invalid_owner'; end if;
  if p_percent_bps is null or p_percent_bps <= 0 or p_percent_bps > app.setting_int('max_discount_bps', 9000) then raise exception 'discount_not_allowed'; end if;
  insert into public.promo_codes(code, owner_type, owner_id, discount_type, percent_bps, scope_type, scope_id, max_uses, max_uses_per_user, valid_until, created_by)
  values (upper(p_code), p_owner_type, case when p_owner_type = 'platform' then null else uid end, 'percent', p_percent_bps, p_scope_type, p_scope_id, p_max_uses, p_max_per_user, p_valid_until, uid) returning id into pid;
  perform app.audit('promo.create', 'promo_codes', pid::text, jsonb_build_object('owner_type', p_owner_type));
  return pid;
end $$;

-- Un vendeur approuvé accepte qu'un code GLORE s'applique à ses produits (il ne peut pas lister les codes : il doit connaître le code).
create function public.join_platform_promo(p_code text) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user(); pid uuid;
begin
  if not exists (select 1 from public.sellers where id = uid and status = 'approved') then perform app.deny('seller_not_approved'); end if;
  select id into pid from public.promo_codes where upper(code) = upper(p_code) and owner_type = 'platform' and active and (valid_until is null or valid_until > now());
  if pid is null then raise exception 'invalid_promo'; end if;
  insert into public.promo_optins(promo_id, seller_id) values (pid, uid) on conflict do nothing;
  perform app.audit('promo.join', 'promo_codes', pid::text);
end $$;

-- Évalue un code (interne). Erreurs : invalid_promo / self_affiliation / discount_not_allowed.
create function app.eval_promo(p_code text, p_product uuid, p_buyer uuid, p_pay_currency text, p_list bigint)
returns table(promo_id uuid, owner_type text, owner_id uuid, discount bigint) language plpgsql security definer set search_path = public, pg_temp as $$
#variable_conflict use_column
declare c public.promo_codes; p public.products; used int; used_user int; d bigint;
begin
  select * into p from public.products where id = p_product;
  select * into c from public.promo_codes where upper(code) = upper(p_code) and active and valid_from <= now() and (valid_until is null or valid_until > now());
  if not found then raise exception 'invalid_promo'; end if;
  if c.scope_type = 'seller' and c.scope_id <> p.seller_id then raise exception 'invalid_promo'; end if;
  if c.scope_type = 'category' and c.scope_id <> p.category_id then raise exception 'invalid_promo'; end if;
  if c.scope_type = 'product' and c.scope_id <> p.id then raise exception 'invalid_promo'; end if;
  if c.owner_type = 'seller' and c.owner_id <> p.seller_id then raise exception 'invalid_promo'; end if;
  if c.owner_type = 'platform' and not exists (select 1 from public.promo_optins po where po.promo_id = c.id and po.seller_id = p.seller_id) then raise exception 'invalid_promo'; end if;
  if c.owner_type = 'affiliate' then
    if not exists (select 1 from public.affiliates where id = c.owner_id and status = 'active') then raise exception 'invalid_promo'; end if;
    if c.owner_id = p_buyer or c.owner_id = p.seller_id then raise exception 'self_affiliation'; end if;
  end if;
  select count(*), count(*) filter (where o.buyer_id = p_buyer) into used, used_user
    from public.promo_redemptions r join public.orders o on o.id = r.order_id where r.promo_id = c.id and o.status not in ('cancelled','expired');
  if c.max_uses is not null and used >= c.max_uses then raise exception 'invalid_promo'; end if;
  if used_user >= c.max_uses_per_user then raise exception 'invalid_promo'; end if;
  if c.discount_type = 'percent' then d := (p_list * c.percent_bps + 5000) / 10000;
  else
    if c.fixed_currency <> p_pay_currency then raise exception 'invalid_promo'; end if;
    d := c.fixed_amount;
  end if;
  -- produits gratuits et réductions à 100 % exclus : le montant payé reste > 0 et sous le plafond
  if d <= 0 or d >= p_list or d * 10000 > p_list * app.setting_int('max_discount_bps', 9000) then raise exception 'discount_not_allowed'; end if;
  return query select c.id, c.owner_type, c.owner_id, d;
end $$;

create function public.preview_promo(p_code text, p_product uuid, p_pay_currency text default null) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user(); p public.products; cur text; r record;
begin
  select * into p from public.products where id = p_product and status = 'published';
  if not found then raise exception 'not_found'; end if;
  cur := coalesce(p_pay_currency, p.currency);
  if cur <> p.currency then raise exception 'preview_same_currency_only'; end if;
  select * into r from app.eval_promo(p_code, p.id, uid, cur, p.price);
  return jsonb_build_object('discount', r.discount, 'final_amount', p.price - r.discount, 'currency', cur);
end $$;

-- ================= Commandes =================
create function public.create_order(p_product uuid, p_method uuid, p_pay_currency text, p_idem text, p_promo text default null, p_click uuid default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  uid uuid := app.require_user(); prod public.products; sel public.sellers; pm public.payment_methods; pa public.payment_accounts; prev jsonb;
  fx numeric := 1; fxid uuid; list_amt bigint; disc bigint := 0; promo_id uuid; aff uuid; src text; click_id uuid; cs public.commission_settings; aff_bps int := 0;
  oid uuid; iid uuid; ref text; exp timestamptz; pr record; res jsonb; cnt int;
begin
  if p_idem is null or length(p_idem) < 8 then raise exception 'idempotency_key_required'; end if;
  perform pg_advisory_xact_lock(hashtext('idem:create_order:' || uid::text || p_idem));
  select response into prev from public.idempotency_keys where scope = 'create_order' and user_id = uid and key = p_idem;
  if found then
    if prev ->> 'product_id' <> p_product::text then raise exception 'idempotency_conflict'; end if;
    return prev;
  end if;
  select count(*) into cnt from public.orders where buyer_id = uid and created_at > now() - interval '1 hour';
  if cnt >= app.setting_int('orders_per_hour', 10) then raise exception 'rate_limited'; end if;
  if exists (select 1 from public.blocklist where kind = 'user' and value_hash = uid::text) then perform app.deny('blocked'); end if;

  select * into prod from public.products where id = p_product and status = 'published';
  if not found then raise exception 'product_unavailable'; end if;
  select * into sel from public.sellers where id = prod.seller_id and status = 'approved';
  if not found then raise exception 'product_unavailable'; end if;
  if prod.seller_id = uid then raise exception 'own_product'; end if;
  -- défense en profondeur : verrou 006/007 (paiements réels fermés, sandbox interdit en production), même si le moyen a été désactivé entre-temps
  select * into pm from public.payment_methods where id = p_method;
  if found and not app.payment_method_allowed(pm.environment) then raise exception '%', case pm.environment when 'sandbox' then 'sandbox_not_allowed' else 'real_payments_locked' end; end if;
  select * into pm from public.payment_methods where id = p_method and enabled;
  if not found or not (p_pay_currency = any (pm.currencies)) then raise exception 'payment_method_unavailable'; end if;
  if pm.mode = 'manual' then   -- un moyen automatique n'a pas de compte de réception : le prestataire encaisse
    select * into pa from public.payment_accounts where method_id = pm.id and active order by created_at limit 1;
    if not found then raise exception 'payment_account_missing'; end if;
  end if;

  if p_pay_currency = prod.currency then list_amt := prod.price;
  else
    select id, rate into fxid, fx from public.exchange_rates where base = prod.currency and quote = p_pay_currency and effective_at <= now() order by effective_at desc, seq desc limit 1;
    if fxid is null then raise exception 'exchange_rate_missing'; end if;
    list_amt := round(prod.price * fx)::bigint;
  end if;
  if list_amt <= 0 then raise exception 'invalid_amount'; end if;
  cs := app.resolve_commission(prod.id);
  if cs.id is null then raise exception 'commission_not_configured'; end if;

  -- Un code affilié valide est prioritaire sur le dernier clic. Un code GLORE ou vendeur ne change pas l'attribution.
  -- Un code invalide est refusé : la commande n'est pas créée et l'attribution par clic n'est pas touchée.
  if p_promo is not null and length(trim(p_promo)) > 0 then
    select * into pr from app.eval_promo(p_promo, prod.id, uid, p_pay_currency, list_amt);
    promo_id := pr.promo_id; disc := pr.discount;
    if pr.owner_type = 'affiliate' then aff := pr.owner_id; src := 'code'; end if;
  end if;
  -- Dernier clic valide du même visiteur : non expiré, affilié actif, jamais l'acheteur ni le vendeur du produit.
  if aff is null and p_click is not null then
    select c.id, c.affiliate_id into click_id, aff from public.affiliate_clicks c
     where c.visitor_hash = (select visitor_hash from public.affiliate_clicks where id = p_click) and c.expires_at > now()
       and c.affiliate_id <> uid and c.affiliate_id <> prod.seller_id and exists (select 1 from public.affiliates a where a.id = c.affiliate_id and a.status = 'active')
     order by c.created_at desc limit 1;
    if aff is not null then src := 'click'; end if;
  end if;
  if aff is not null then aff_bps := least(greatest(prod.affiliate_bps, cs.affiliate_min_bps), cs.affiliate_max_bps); end if;

  exp := now() + make_interval(hours => app.setting_int('order_expiry_hours', 48)::int);
  ref := app.new_ref();
  insert into public.orders(ref, buyer_id, product_currency, product_amount, pay_currency, list_amount, fx_rate, fx_rate_id, discount_amount, paid_amount,
                            payment_method_id, payment_account_id, promo_code_id, affiliate_id, affiliate_click_id, attribution_source, expires_at)
  values (ref, uid, prod.currency, prod.price, p_pay_currency, list_amt, fx, fxid, disc, list_amt - disc, pm.id, pa.id, promo_id, aff, click_id, src, exp) returning id into oid;
  insert into public.order_items(order_id, product_id, seller_id, title_snapshot, paid_amount, pay_currency, platform_bps, affiliate_id, affiliate_bps, commission_setting_id)
  values (oid, prod.id, prod.seller_id, coalesce(prod.title ->> 'fr', prod.title ->> 'en', ''), list_amt - disc, p_pay_currency, cs.platform_bps, aff, aff_bps, cs.id) returning id into iid;
  if promo_id is not null then insert into public.promo_redemptions(promo_id, order_id, user_id, discount_amount) values (promo_id, oid, uid, disc); end if;
  res := jsonb_build_object('order_id', oid, 'order_item_id', iid, 'ref', ref, 'product_id', prod.id, 'currency', p_pay_currency, 'list_amount', list_amt, 'discount', disc,
           'amount_to_pay', list_amt - disc, 'expires_at', exp, 'method_mode', pm.mode, 'method_environment', pm.environment,
           'pay_to', case when pa.id is null then null else jsonb_build_object('operator', pa.operator, 'account_number', pa.account_number, 'holder_name', pa.holder_name) end);
  insert into public.idempotency_keys(scope, user_id, key, response) values ('create_order', uid, p_idem, res);
  perform app.audit('order.create', 'orders', oid::text, jsonb_build_object('ref', ref, 'amount', list_amt - disc, 'currency', p_pay_currency, 'attribution', src));
  return res;
end $$;

create function public.cancel_order(p_order uuid) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user();
begin
  update public.orders set status = 'cancelled' where id = p_order and buyer_id = uid and status = 'awaiting_payment';
  if not found then raise exception 'invalid_state'; end if;
end $$;

create function public.submit_payment(p_order uuid, p_provider_ref text, p_payer_phone text default null) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user(); o public.orders; ref text := upper(trim(coalesce(p_provider_ref, ''))); pid uuid; ex public.payments;
begin
  select * into o from public.orders where id = p_order and buyer_id = uid for update;
  if not found then raise exception 'not_found'; end if;
  if length(ref) < 4 then raise exception 'invalid_reference'; end if;
  if not exists (select 1 from public.payment_methods m where m.id = o.payment_method_id and m.mode = 'manual') then raise exception 'invalid_state'; end if;   -- un paiement automatique n'est jamais « déclaré » à la main
  select * into ex from public.payments where order_id = o.id and status = 'submitted';
  if found and ex.provider_ref = ref then return jsonb_build_object('ok', true, 'payment_id', ex.id, 'already', true); end if;
  if o.status <> 'awaiting_payment' then raise exception 'invalid_state'; end if;
  if o.expires_at < now() then update public.orders set status = 'expired' where id = o.id; return jsonb_build_object('ok', false, 'error', 'order_expired'); end if;
  if exists (select 1 from public.payments where method_id = o.payment_method_id and provider_ref = ref) then
    insert into public.fraud_flags(entity_type, entity_id, rule, score, details) values ('order', o.id::text, 'provider_ref_reuse', 5, jsonb_build_object('buyer', uid));
    return jsonb_build_object('ok', false, 'error', 'provider_ref_already_used');
  end if;
  if p_payer_phone is not null and exists (select 1 from public.blocklist where kind = 'phone_hash' and value_hash = encode(sha256(convert_to(regexp_replace(p_payer_phone, '\D', '', 'g'), 'UTF8')), 'hex')) then perform app.deny('blocked'); end if;
  insert into public.payments(order_id, method_id, amount, currency, provider_ref, payer_phone) values (o.id, o.payment_method_id, o.paid_amount, o.pay_currency, ref, p_payer_phone) returning id into pid;
  update public.orders set status = 'payment_submitted' where id = o.id;
  perform app.audit('payment.submit', 'payments', pid::text, jsonb_build_object('order', o.ref));
  perform app.notify_admin('payment_submitted', jsonb_build_object('order_ref', o.ref));
  return jsonb_build_object('ok', true, 'payment_id', pid);
end $$;

create function public.reject_payment(p_order uuid, p_reason text) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare o public.orders;
begin
  perform app.require_admin();
  select * into o from public.orders where id = p_order for update;
  if not found then raise exception 'not_found'; end if;
  if o.status <> 'payment_submitted' then raise exception 'invalid_state'; end if;
  update public.payments set status = 'rejected', reject_reason = p_reason, verified_by = auth.uid(), verified_at = now() where order_id = o.id and status = 'submitted';
  update public.orders set status = 'awaiting_payment' where id = o.id;
  perform app.audit('payment.reject', 'orders', o.id::text, jsonb_build_object('reason', p_reason));
  perform app.notify(o.buyer_id, 'payment_rejected', jsonb_build_object('order_ref', o.ref));
end $$;

-- Confirmation d'un paiement : atomique et rejouable sans effet (verrou sur la commande + contraintes d'unicité).
create function public.confirm_payment(p_order uuid) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare o public.orders; pay public.payments; it record; sp record; avail timestamptz; f record; buyer_digits text; aff_digits text;
begin
  perform app.require_admin();
  select * into o from public.orders where id = p_order for update;
  if not found then raise exception 'not_found'; end if;
  if o.status in ('paid','partially_refunded','refunded') then return jsonb_build_object('ok', true, 'already', true, 'ref', o.ref); end if;
  if o.status <> 'payment_submitted' then raise exception 'invalid_state'; end if;
  select * into pay from public.payments where order_id = o.id and status = 'submitted';
  if not found then raise exception 'no_submitted_payment'; end if;
  if pay.amount <> o.paid_amount or pay.currency <> o.pay_currency then raise exception 'amount_mismatch'; end if;
  update public.payments set status = 'verified', verified_by = auth.uid(), verified_at = now() where id = pay.id;
  update public.orders set status = 'paid', paid_at = now() where id = o.id;
  avail := now() + make_interval(days => app.setting_int('hold_days', 14)::int);
  for it in select * from public.order_items where order_id = o.id loop
    select * into sp from app.calc_split(it.paid_amount, it.platform_bps, it.affiliate_bps);
    insert into public.commission_ledger(order_item_id, order_id, party, party_id, entry_type, amount, currency, pct_bps, setting_id, available_at)
      values (it.id, o.id, 'seller', it.seller_id, 'sale', sp.seller, it.pay_currency, null, it.commission_setting_id, avail);
    if sp.platform > 0 then insert into public.commission_ledger(order_item_id, order_id, party, party_id, entry_type, amount, currency, pct_bps, setting_id, available_at)
      values (it.id, o.id, 'platform', null, 'sale', sp.platform, it.pay_currency, it.platform_bps, it.commission_setting_id, avail); end if;
    if it.affiliate_id is not null and sp.affiliate > 0 then insert into public.commission_ledger(order_item_id, order_id, party, party_id, entry_type, amount, currency, pct_bps, setting_id, available_at)
      values (it.id, o.id, 'affiliate', it.affiliate_id, 'sale', sp.affiliate, it.pay_currency, it.affiliate_bps, it.commission_setting_id, avail); end if;
    for f in select id from public.product_files where product_id = it.product_id loop
      insert into public.downloads(order_item_id, product_file_id, buyer_id, max_uses) values (it.id, f.id, o.buyer_id, app.setting_int('download_max_uses', 5)::int) on conflict do nothing;
    end loop;
    perform app.notify(it.seller_id, 'sale', jsonb_build_object('order_ref', o.ref));
    if it.affiliate_id is not null then perform app.notify(it.affiliate_id, 'affiliate_sale', jsonb_build_object('order_ref', o.ref)); end if;
  end loop;
  if o.affiliate_id is not null then   -- alerte sans blocage : même numéro côté acheteur et affilié
    buyer_digits := regexp_replace(coalesce(pay.payer_phone, ''), '\D', '', 'g');
    select regexp_replace(coalesce(payout_details, ''), '\D', '', 'g') into aff_digits from public.affiliates where id = o.affiliate_id;
    if length(buyer_digits) >= 6 and buyer_digits = aff_digits then insert into public.fraud_flags(entity_type, entity_id, rule, score, details) values ('order', o.id::text, 'possible_self_affiliation', 8, '{}'); end if;
  end if;
  perform app.notify(o.buyer_id, 'payment_confirmed', jsonb_build_object('order_ref', o.ref));
  perform app.audit('payment.confirm', 'orders', o.id::text, jsonb_build_object('ref', o.ref, 'amount', o.paid_amount, 'currency', o.pay_currency));
  return jsonb_build_object('ok', true, 'already', false, 'ref', o.ref);
end $$;

-- Remboursement total ou partiel : ajoute des écritures négatives proportionnelles, ne supprime jamais rien.
create function public.process_refund(p_order uuid, p_amount bigint, p_reason text, p_idem text, p_revoke boolean default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare o public.orders; prior bigint; cum bigint; rid uuid; it record; item_cum bigint; l record; tgt bigint; prior_rev bigint; plat_t bigint; aff_t bigint; sell_t bigint; need bigint; ex public.refunds; is_full boolean;
begin
  perform app.require_admin();
  if p_idem is null or length(p_idem) < 8 then raise exception 'idempotency_key_required'; end if;
  select * into ex from public.refunds where idempotency_key = p_idem;
  if found then return jsonb_build_object('ok', true, 'already', true, 'refund_id', ex.id); end if;
  select * into o from public.orders where id = p_order for update;
  if not found then raise exception 'not_found'; end if;
  if o.status not in ('paid','partially_refunded') then raise exception 'invalid_state'; end if;
  select coalesce(sum(amount), 0) into prior from public.refunds where order_id = o.id;
  if p_amount is null or p_amount <= 0 or p_amount > o.paid_amount - prior then raise exception 'invalid_refund_amount'; end if;
  cum := prior + p_amount; is_full := (cum = o.paid_amount);
  insert into public.refunds(order_id, amount, currency, reason, idempotency_key, created_by) values (o.id, p_amount, o.pay_currency, p_reason, p_idem, auth.uid()) returning id into rid;
  for it in select * from public.order_items where order_id = o.id loop
    item_cum := cum * it.paid_amount / o.paid_amount;
    select coalesce(round(sum(amount) filter (where party = 'platform') * item_cum::numeric / it.paid_amount), 0)::bigint into plat_t from public.commission_ledger where order_item_id = it.id and entry_type = 'sale';
    select coalesce(round(sum(amount) filter (where party = 'affiliate') * item_cum::numeric / it.paid_amount), 0)::bigint into aff_t from public.commission_ledger where order_item_id = it.id and entry_type = 'sale';
    sell_t := item_cum - plat_t - aff_t;
    for l in select * from public.commission_ledger where order_item_id = it.id and entry_type = 'sale' loop
      tgt := least(case l.party when 'platform' then plat_t when 'affiliate' then aff_t else sell_t end, l.amount);
      select coalesce(-sum(amount), 0) into prior_rev from public.commission_ledger where reverses_id = l.id;
      need := tgt - prior_rev;
      if need > 0 then
        insert into public.commission_ledger(order_item_id, order_id, party, party_id, entry_type, amount, currency, pct_bps, setting_id, reverses_id, refund_id, available_at)
        values (l.order_item_id, l.order_id, l.party, l.party_id, 'reversal', -need, l.currency, l.pct_bps, l.setting_id, l.id, rid, greatest(l.available_at, now()));
      end if;
    end loop;
    if is_full or coalesce(p_revoke, false) then update public.downloads set revoked_at = now() where order_item_id = it.id and revoked_at is null; end if;
  end loop;
  update public.orders set status = case when is_full then 'refunded' else 'partially_refunded' end where id = o.id;
  if is_full then update public.payments set status = 'refunded' where order_id = o.id and status = 'verified'; end if;
  perform app.notify(o.buyer_id, 'refund', jsonb_build_object('order_ref', o.ref));
  perform app.audit('order.refund', 'orders', o.id::text, jsonb_build_object('refund_id', rid, 'amount', p_amount, 'full', is_full));
  return jsonb_build_object('ok', true, 'already', false, 'refund_id', rid, 'full', is_full);
end $$;

-- ================= Versements =================
create function public.request_payout(p_party text, p_currency text, p_amount bigint) returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user(); net bigint; dest text; meth text; pid uuid;
begin
  if p_party not in ('seller','affiliate') then raise exception 'invalid_party'; end if;
  perform pg_advisory_xact_lock(hashtext('payout:' || uid::text || p_currency));
  if p_party = 'seller' then select payout_method, payout_details into meth, dest from public.sellers where id = uid and status = 'approved';
  else select payout_method, payout_details into meth, dest from public.affiliates where id = uid and status = 'active'; end if;
  if not found then perform app.deny('not_a_beneficiary'); end if;
  if dest is null or length(dest) = 0 then raise exception 'payout_destination_missing'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'invalid_amount'; end if;
  select net_available into net from app.balance(p_party, uid, p_currency);
  if p_amount > net then raise exception 'insufficient_available_balance'; end if;
  insert into public.payouts(party, user_id, currency, amount, method, destination) values (p_party, uid, p_currency, p_amount, meth, dest) returning id into pid;
  insert into public.payout_events(payout_id, from_status, to_status, actor) values (pid, null, 'requested', uid);
  perform app.notify_admin('payout_requested', jsonb_build_object('payout_id', pid));
  return pid;
end $$;

create function app.payout_move(p_id uuid, p_from text[], p_to text, p_note text) returns public.payouts language plpgsql security definer set search_path = public, pg_temp as $$
declare po public.payouts; was text;
begin
  select * into po from public.payouts where id = p_id for update;
  if not found then raise exception 'not_found'; end if;
  if po.status <> all (p_from) then raise exception 'invalid_state'; end if;
  was := po.status;
  update public.payouts set status = p_to, decided_by = auth.uid(), decided_at = now(), reject_reason = case when p_to = 'rejected' then p_note else reject_reason end,
         paid_at = case when p_to = 'paid' then now() else paid_at end where id = p_id returning * into po;
  insert into public.payout_events(payout_id, from_status, to_status, actor, note) values (p_id, was, p_to, auth.uid(), p_note);
  perform app.audit('payout.' || p_to, 'payouts', p_id::text);
  perform app.notify(po.user_id, 'payout_' || p_to, jsonb_build_object('payout_id', p_id));
  return po;
end $$;
create function public.approve_payout(p_id uuid) returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin perform app.require_admin(); perform app.payout_move(p_id, array['requested'], 'approved', null); end $$;
create function public.reject_payout(p_id uuid, p_reason text) returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin perform app.require_admin(); perform app.payout_move(p_id, array['requested','approved'], 'rejected', p_reason); end $$;
create function public.mark_payout_paid(p_id uuid, p_reference text, p_proof_path text) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare po public.payouts;
begin
  perform app.require_admin();
  if p_reference is null or length(trim(p_reference)) < 3 or p_proof_path is null or length(trim(p_proof_path)) = 0 then raise exception 'reference_and_proof_required'; end if;
  select * into po from public.payouts where id = p_id;
  if found and po.status = 'paid' and po.reference = p_reference then return; end if;
  -- référence et preuve sont enregistrées AVANT le passage à « paid » (un trigger refuse « paid » sans elles)
  update public.payouts set reference = p_reference where id = p_id and status = 'approved';
  insert into public.payout_proofs(payout_id, reference, proof_path, uploaded_by) values (p_id, p_reference, p_proof_path, auth.uid());
  perform app.payout_move(p_id, array['approved'], 'paid', null);
end $$;
create function public.record_platform_transfer(p_currency text, p_amount bigint, p_reference text, p_proof_path text) returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare net bigint; tid uuid;
begin
  perform app.require_admin();
  perform pg_advisory_xact_lock(hashtext('platform_transfer:' || p_currency));
  select net_available into net from app.balance('platform', null, p_currency);
  if p_amount > net then raise exception 'insufficient_available_balance'; end if;
  insert into public.platform_transfers(currency, amount, reference, proof_path, created_by) values (p_currency, p_amount, p_reference, p_proof_path, auth.uid()) returning id into tid;
  perform app.audit('platform.transfer', 'platform_transfers', tid::text, jsonb_build_object('amount', p_amount, 'currency', p_currency));
  return tid;
end $$;

create function public.my_balances() returns table(party text, currency text, available bigint, pending bigint, committed bigint, net_available bigint) language sql stable security definer set search_path = public, pg_temp as $$
  select k.party, k.currency, b.available, b.pending, b.committed, b.net_available
    from (select distinct l.party, l.currency from public.commission_ledger l where l.party_id = auth.uid() and auth.uid() is not null
          union select p.party, p.currency from public.payouts p where p.user_id = auth.uid() and auth.uid() is not null) k, lateral app.balance(k.party, auth.uid(), k.currency) b $$;
create function public.admin_balances() returns table(party text, party_id uuid, currency text, available bigint, pending bigint, committed bigint, net_available bigint) language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  perform app.require_admin();
  return query select k.party, k.party_id, k.currency, b.available, b.pending, b.committed, b.net_available
    from (select distinct l.party, l.party_id, l.currency from public.commission_ledger l) k, lateral app.balance(k.party, k.party_id, k.currency) b;
end $$;

-- ================= Téléchargements, avis =================
create function public.download_authorize(p_order_item uuid, p_file uuid, p_ip_hash text default null) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user(); d public.downloads; o public.orders; f public.product_files;
begin
  select dl.* into d from public.downloads dl where dl.order_item_id = p_order_item and dl.product_file_id = p_file and dl.buyer_id = uid for update;
  if not found then raise exception 'not_found'; end if;
  select o2.* into o from public.orders o2 join public.order_items i on i.order_id = o2.id where i.id = d.order_item_id;
  if o.status not in ('paid','partially_refunded') then raise exception 'payment_not_confirmed'; end if;
  if d.revoked_at is not null then raise exception 'access_revoked'; end if;
  if d.expires_at is not null and d.expires_at < now() then raise exception 'access_expired'; end if;
  if d.use_count >= d.max_uses then raise exception 'download_limit_reached'; end if;
  update public.downloads set use_count = use_count + 1 where id = d.id;
  insert into public.download_logs(download_id, ip_hash) values (d.id, p_ip_hash);
  select * into f from public.product_files where id = p_file;
  return jsonb_build_object('kind', f.kind, 'storage_path', f.storage_path, 'external_url', f.external_url, 'ttl_seconds', app.setting_int('download_link_ttl_seconds', 300), 'remaining', d.max_uses - d.use_count - 1);
end $$;

create function public.submit_review(p_order_item uuid, p_rating int, p_body text default null) returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user(); it record; rid uuid;
begin
  select i.id, i.product_id, o.status, o.buyer_id into it from public.order_items i join public.orders o on o.id = i.order_id where i.id = p_order_item;
  if not found or it.buyer_id <> uid then raise exception 'not_found'; end if;
  if it.status not in ('paid','partially_refunded') then raise exception 'purchase_not_verified'; end if;
  insert into public.reviews(order_item_id, product_id, buyer_id, rating, body) values (it.id, it.product_id, uid, p_rating, p_body) returning id into rid;
  return rid;
exception when unique_violation then raise exception 'already_reviewed';
end $$;
create function public.hide_review(p_review uuid, p_hide boolean) returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin perform app.require_admin(); update public.reviews set status = case when p_hide then 'hidden' else 'published' end where id = p_review; perform app.audit('review.moderate', 'reviews', p_review::text); end $$;

-- ================= Signalements =================
create function public.submit_report(p_product uuid, p_type text, p_description text, p_name text, p_contact text, p_evidence text default null, p_reporter uuid default null) returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare rid uuid; k text := 'report:' || encode(sha256(convert_to(lower(coalesce(p_contact, '')), 'UTF8')), 'hex'); n int;
begin
  perform app.require_service();
  select count(*) into n from public.rate_events where key = k and created_at > now() - interval '24 hours';
  if n >= 5 then raise exception 'rate_limited'; end if;
  insert into public.rate_events(key) values (k);
  insert into public.reports(product_id, reporter_user, reporter_name, reporter_contact, type, description, evidence_url) values (p_product, p_reporter, p_name, p_contact, p_type, p_description, p_evidence) returning id into rid;
  insert into public.report_events(report_id, event) values (rid, 'received');
  perform app.notify_admin('report_received', jsonb_build_object('report_id', rid, 'type', p_type));
  return rid;
end $$;
create function public.decide_report(p_report uuid, p_uphold boolean, p_note text default null, p_revoke_access boolean default false) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare r public.reports; p public.products; strikes int;
begin
  perform app.require_admin();
  select * into r from public.reports where id = p_report for update;
  if not found then raise exception 'not_found'; end if;
  if r.status in ('upheld','rejected') then return; end if;
  select * into p from public.products where id = r.product_id;
  update public.reports set status = case when p_uphold then 'upheld' else 'rejected' end, decided_by = auth.uid(), decided_at = now() where id = r.id;
  insert into public.report_events(report_id, event, actor, note) values (r.id, case when p_uphold then 'upheld' else 'rejected' end, auth.uid(), p_note);
  if p_uphold then
    update public.products set status = 'removed', rejection_reason = 'report:' || r.type where id = p.id;
    insert into public.seller_strikes(seller_id, report_id) values (p.seller_id, r.id) on conflict do nothing;
    select count(*) into strikes from public.seller_strikes where seller_id = p.seller_id;
    if strikes >= app.setting_int('strike_threshold', 3) then insert into public.fraud_flags(entity_type, entity_id, rule, score, details) values ('seller', p.seller_id::text, 'strike_threshold', 9, jsonb_build_object('strikes', strikes)); end if;
    if p_revoke_access then update public.downloads set revoked_at = now() where revoked_at is null and order_item_id in (select id from public.order_items where product_id = p.id); end if;
    perform app.notify(p.seller_id, 'product_removed', jsonb_build_object('product_id', p.id, 'report_id', r.id));
  end if;
  perform app.audit('report.decide', 'reports', r.id::text, jsonb_build_object('uphold', p_uphold, 'revoke_access', p_revoke_access));
end $$;
create function public.submit_counter_notice(p_report uuid, p_text text) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user();
begin
  update public.reports r set status = 'counter_notice' where r.id = p_report and r.status = 'upheld' and exists (select 1 from public.products p where p.id = r.product_id and p.seller_id = uid);
  if not found then raise exception 'not_found'; end if;
  insert into public.report_events(report_id, event, actor, note) values (p_report, 'counter_notice', uid, left(p_text, 4000));
  perform app.notify_admin('counter_notice', jsonb_build_object('report_id', p_report));
end $$;

-- ================= Paramètres administrables =================
create function public.set_commission(p_scope text, p_scope_id uuid, p_platform_bps int, p_aff_min int, p_aff_max int) returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare cid uuid;
begin
  perform app.require_admin();
  if p_platform_bps > app.setting_int('max_platform_bps', 3000) then raise exception 'platform_bps_above_guard'; end if;
  insert into public.commission_settings(scope, scope_id, platform_bps, affiliate_min_bps, affiliate_max_bps, created_by) values (p_scope, p_scope_id, p_platform_bps, p_aff_min, p_aff_max, auth.uid()) returning id into cid;
  perform app.audit('commission.set', 'commission_settings', cid::text, jsonb_build_object('scope', p_scope, 'platform_bps', p_platform_bps, 'aff_min', p_aff_min, 'aff_max', p_aff_max));
  return cid;
end $$;
create function public.set_exchange_rate(p_base text, p_quote text, p_rate numeric, p_source text) returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare eid uuid;
begin
  perform app.require_admin();
  insert into public.exchange_rates(base, quote, rate, source, created_by) values (p_base, p_quote, p_rate, p_source, auth.uid()) returning id into eid;
  perform app.audit('fx.set', 'exchange_rates', eid::text, jsonb_build_object('base', p_base, 'quote', p_quote, 'rate', p_rate));
  return eid;
end $$;

-- ================= Statistiques affilié (agrégées, jamais de lignes brutes) =================
create function public.my_affiliate_stats() returns table(day date, product_id uuid, clicks bigint) language sql stable security definer set search_path = public, pg_temp as $$
  select s.day, nullif(s.product_id, '00000000-0000-0000-0000-000000000000'::uuid), sum(s.clicks)::bigint from public.affiliate_click_stats s where s.affiliate_id = auth.uid() group by 1, 2
  union all
  select c.created_at::date, c.product_id, count(*) from public.affiliate_clicks c where c.affiliate_id = auth.uid() group by 1, 2 $$;

-- ================= Maintenance (service uniquement) =================
create function public.expire_orders() returns int language plpgsql security definer set search_path = public, pg_temp as $$
declare n int;
begin
  perform app.require_service();
  update public.orders set status = 'expired' where status = 'awaiting_payment' and expires_at < now();
  get diagnostics n = row_count; return n;
end $$;

create function public.run_retention() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare c_clicks int; c_dl int; c_rate int; c_flags int; c_wh int; c_phone int; d_clicks int := app.setting_int('retention_clicks_days', 90)::int;
begin
  perform app.require_service();
  insert into public.affiliate_click_stats(affiliate_id, product_id, day, clicks)
    select affiliate_id, coalesce(product_id, '00000000-0000-0000-0000-000000000000'), created_at::date, count(*) from public.affiliate_clicks
     where created_at < now() - make_interval(days => d_clicks) group by 1, 2, 3
  on conflict (affiliate_id, product_id, day) do update set clicks = public.affiliate_click_stats.clicks + excluded.clicks;
  update public.orders set affiliate_click_id = null where affiliate_click_id in (select id from public.affiliate_clicks where created_at < now() - make_interval(days => d_clicks));
  delete from public.affiliate_clicks where created_at < now() - make_interval(days => d_clicks); get diagnostics c_clicks = row_count;
  update public.download_logs set ip_hash = null where ip_hash is not null and created_at < now() - make_interval(months => app.setting_int('retention_downloads_months', 12)::int); get diagnostics c_dl = row_count;
  delete from public.rate_events where created_at < now() - make_interval(days => app.setting_int('retention_rate_events_days', 7)::int); get diagnostics c_rate = row_count;
  delete from public.fraud_flags where status <> 'open' and created_at < now() - make_interval(months => app.setting_int('retention_fraud_months', 24)::int); get diagnostics c_flags = row_count;
  update public.webhook_events set payload = null where payload is not null and received_at < now() - make_interval(months => app.setting_int('retention_webhook_months', 12)::int); get diagnostics c_wh = row_count;
  update public.payments set payer_phone = '***' || right(regexp_replace(payer_phone, '\D', '', 'g'), 2)
   where payer_phone is not null and payer_phone not like '***%' and created_at < now() - make_interval(months => app.setting_int('retention_phone_months', 24)::int); get diagnostics c_phone = row_count;
  perform app.audit('retention.run', 'system', null, jsonb_build_object('clicks', c_clicks, 'download_logs', c_dl, 'rate_events', c_rate, 'fraud_flags', c_flags, 'webhooks', c_wh, 'phones', c_phone));
  return jsonb_build_object('clicks', c_clicks, 'download_logs', c_dl, 'rate_events', c_rate, 'fraud_flags', c_flags, 'webhooks', c_wh, 'phones', c_phone);
end $$;

-- Suppression de compte contrôlée : anonymise sans toucher aux écritures financières. Le compte d'authentification est supprimé ensuite par la fonction serveur.
create function public.delete_account() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user(); reasons text[] := '{}'; did uuid;
begin
  insert into public.deletion_requests(user_id) values (uid) returning id into did;
  if exists (select 1 from public.orders where buyer_id = uid and status in ('awaiting_payment','payment_submitted','disputed')) then reasons := array_append(reasons, 'open_orders'); end if;
  if exists (select 1 from public.orders o join public.order_items i on i.order_id = o.id where i.seller_id = uid and o.status in ('payment_submitted','disputed')) then reasons := array_append(reasons, 'open_sales'); end if;
  if exists (select 1 from public.payouts where user_id = uid and status in ('requested','approved')) then reasons := array_append(reasons, 'open_payouts'); end if;
  if exists (select 1 from public.commission_ledger where party_id = uid group by currency, party having sum(amount) <> 0) then reasons := array_append(reasons, 'non_zero_balance'); end if;
  if exists (select 1 from public.reports r join public.products p on p.id = r.product_id where p.seller_id = uid and r.status in ('received','under_review','counter_notice')) then reasons := array_append(reasons, 'open_reports'); end if;
  if array_length(reasons, 1) > 0 then
    update public.deletion_requests set status = 'refused', refusal_reason = array_to_string(reasons, ',') where id = did;
    return jsonb_build_object('ok', false, 'reasons', to_jsonb(reasons));
  end if;
  update public.profiles set display_name = 'Utilisateur supprimé', country = null, status = 'deleted' where id = uid;
  update public.sellers set shop_name = 'Vendeur supprimé', slug = null, bio = '{}', logo_path = null, country = null, city = null, payout_method = null, payout_details = null, status = 'closed' where id = uid;
  update public.products set status = 'archived' where seller_id = uid and status <> 'removed';
  update public.affiliates set payout_method = null, payout_details = null, status = 'suspended' where id = uid;
  update public.payments set payer_phone = null where order_id in (select id from public.orders where buyer_id = uid);
  update public.reviews set body = null where buyer_id = uid;
  delete from public.notifications where user_id = uid;
  delete from public.terms_acceptances where user_id = uid;
  update public.deletion_requests set status = 'completed', completed_at = now() where id = did;
  perform app.audit('account.delete', 'profiles', uid::text);
  return jsonb_build_object('ok', true);
end $$;

-- ====================== 004_security.sql ======================
-- GLORE · 004 · Sécurité : droits, RLS, protections des journaux, garde-fous, vues.
-- Principe : tout est refusé par défaut ; on ouvre explicitement, table par table et colonne par colonne.

-- ===================== 1. Droits de base =====================
revoke all on all tables    in schema public from public, anon, authenticated, service_role;
revoke all on all sequences in schema public from public, anon, authenticated, service_role;
revoke all on all functions in schema public from public, anon, authenticated, service_role;
revoke all on all functions in schema app    from public, anon, authenticated, service_role;
alter default privileges for role postgres in schema public revoke all on tables    from anon, authenticated, service_role;
alter default privileges for role postgres in schema public revoke all on sequences from anon, authenticated, service_role;
alter default privileges for role postgres in schema public revoke execute on functions from anon, authenticated, service_role;
alter default privileges for role postgres revoke execute on functions from public;
grant usage on schema public to anon, authenticated, service_role;
grant usage on schema app to anon, authenticated;          -- nécessaire pour évaluer les règles RLS ; app n'est pas exposé par l'API
grant execute on function app.is_admin() to anon, authenticated;

-- RLS activée sur TOUTES les tables (une table sans règle = fermée)
do $$ declare r record; begin
  for r in select tablename from pg_tables where schemaname = 'public' loop
    execute format('alter table public.%I enable row level security', r.tablename);
  end loop; end $$;

-- ===================== 2. Lecture publique (colonnes limitées) =====================
grant select on public.categories, public.countries, public.currencies, public.commission_settings, public.exchange_rates to anon, authenticated;
grant select (id, category_id, seller_id, slug, title, description, price, currency, cover_path, language, delivery_type, published_at, created_at) on public.products to anon;
grant select on public.products to authenticated;      -- les lignes visibles restent filtrées par RLS
grant select (id, slug, shop_name, bio, logo_path, country, city, status, created_at) on public.sellers to anon, authenticated;   -- jamais payout_*
grant select (id, product_id, rating, body, status, created_at, edited_at) on public.reviews to anon, authenticated;              -- jamais buyer_id
grant select (key, value) on public.settings to anon;
grant select on public.settings to authenticated;
grant select on public.payment_methods to anon, authenticated;
grant select (id, method_id, operator, account_number, holder_name, active) on public.payment_accounts to authenticated;

create policy cat_read   on public.categories  for select to anon, authenticated using (active or app.is_admin());
create policy cty_read   on public.countries   for select to anon, authenticated using (active or app.is_admin());
create policy cur_read   on public.currencies  for select to anon, authenticated using (active or app.is_admin());
create policy cs_read    on public.commission_settings for select to anon, authenticated using (true);
create policy fx_read    on public.exchange_rates      for select to anon, authenticated using (true);
create policy pm_read_a  on public.payment_methods    for select to anon using (enabled);
create policy pm_read_u  on public.payment_methods    for select to authenticated using (enabled or app.is_admin());
create policy pa_read    on public.payment_accounts   for select to authenticated using (active or app.is_admin());
create policy set_read_a on public.settings for select to anon using (key in ('hold_days','attribution_days','max_discount_bps'));
create policy set_read_u on public.settings for select to authenticated using (key in ('hold_days','attribution_days','max_discount_bps') or app.is_admin());

create policy prod_read_a on public.products for select to anon using (status = 'published' and exists (select 1 from public.sellers s where s.id = seller_id and s.status = 'approved'));
create policy prod_read_u on public.products for select to authenticated using (
  (status = 'published' and exists (select 1 from public.sellers s where s.id = seller_id and s.status = 'approved')) or seller_id = auth.uid() or app.is_admin());
create policy sel_read_a  on public.sellers  for select to anon using (status = 'approved');
create policy sel_read_u  on public.sellers  for select to authenticated using (status = 'approved' or id = auth.uid() or app.is_admin());
create policy rev_read_a  on public.reviews  for select to anon using (status = 'published');
create policy rev_read_u  on public.reviews  for select to authenticated using (status = 'published' or buyer_id = auth.uid() or app.is_admin());

-- ===================== 3. Compte et profil =====================
grant select on public.profiles, public.user_roles, public.terms_acceptances, public.deletion_requests to authenticated;
grant update (display_name, country, lang) on public.profiles to authenticated;     -- jamais status
create policy prof_read on public.profiles for select to authenticated using (id = auth.uid() or app.is_admin());
create policy prof_upd  on public.profiles for update to authenticated using (id = auth.uid() and status = 'active') with check (id = auth.uid() and status = 'active');
create policy role_read on public.user_roles for select to authenticated using (user_id = auth.uid() or app.is_admin());   -- aucune règle d'écriture : personne ne s'attribue un rôle
create policy terms_read on public.terms_acceptances for select to authenticated using (user_id = auth.uid() or app.is_admin());
create policy del_read  on public.deletion_requests  for select to authenticated using (user_id = auth.uid() or app.is_admin());

grant select, delete on public.notifications to authenticated;
grant update (read_at) on public.notifications to authenticated;
create policy notif_read on public.notifications for select to authenticated using (user_id = auth.uid());
create policy notif_upd  on public.notifications for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy notif_del  on public.notifications for delete to authenticated using (user_id = auth.uid());

-- ===================== 4. Vendeur : boutique, produits, fichiers =====================
grant update (slug, shop_name, bio, logo_path, country, city, payout_method, payout_details) on public.sellers to authenticated;   -- jamais status / approved_*
create policy sel_upd on public.sellers for update to authenticated using (id = auth.uid() and status in ('pending','approved')) with check (id = auth.uid() and status in ('pending','approved'));

grant insert (seller_id, category_id, slug, title, description, price, currency, cover_path, language, delivery_type, rights_confirmed, affiliate_bps) on public.products to authenticated;
grant update (category_id, slug, title, description, price, currency, cover_path, language, delivery_type, rights_confirmed, affiliate_bps) on public.products to authenticated;
create policy prod_ins on public.products for insert to authenticated with check (seller_id = auth.uid() and status = 'draft' and exists (select 1 from public.sellers s where s.id = auth.uid() and s.status = 'approved'));
create policy prod_upd on public.products for update to authenticated using (seller_id = auth.uid() and status in ('draft','rejected')) with check (seller_id = auth.uid() and status in ('draft','rejected'));

grant select, delete on public.product_files to authenticated;
grant insert (product_id, kind, storage_path, external_url, file_name, size_bytes) on public.product_files to authenticated;
create policy pf_read on public.product_files for select to authenticated using (app.is_admin() or exists (select 1 from public.products p where p.id = product_id and p.seller_id = auth.uid()));
create policy pf_ins  on public.product_files for insert to authenticated with check (
  exists (select 1 from public.products p where p.id = product_id and p.seller_id = auth.uid() and p.status in ('draft','rejected'))
  and (kind = 'link' or storage_path like auth.uid()::text || '/%'));       -- un vendeur ne peut référencer que son propre dossier de stockage
create policy pf_del  on public.product_files for delete to authenticated using (exists (select 1 from public.products p where p.id = product_id and p.seller_id = auth.uid() and p.status in ('draft','rejected')));

grant select on public.product_revisions, public.seller_strikes to authenticated;
create policy prv_read on public.product_revisions for select to authenticated using (seller_id = auth.uid() or app.is_admin());
create policy str_read on public.seller_strikes    for select to authenticated using (seller_id = auth.uid() or app.is_admin());

-- ===================== 5. Affilié et promotions =====================
grant select (id, code, status, created_at) on public.affiliates to authenticated;     -- jamais payout_*
grant update (payout_method, payout_details) on public.affiliates to authenticated;
create policy aff_read on public.affiliates for select to authenticated using (id = auth.uid() or app.is_admin());
create policy aff_upd  on public.affiliates for update to authenticated using (id = auth.uid() and status = 'active') with check (id = auth.uid() and status = 'active');

grant select on public.promo_codes, public.promo_redemptions to authenticated;
grant update (active) on public.promo_codes to authenticated;
create policy promo_read on public.promo_codes for select to authenticated using (owner_id = auth.uid() or app.is_admin());   -- pas de recherche de codes par les autres
create policy promo_upd  on public.promo_codes for update to authenticated using (owner_id = auth.uid() or app.is_admin()) with check (owner_id = auth.uid() or app.is_admin());
create policy red_read   on public.promo_redemptions for select to authenticated using (user_id = auth.uid() or app.is_admin());
grant select, delete on public.promo_optins to authenticated;   -- l'inscription passe par join_platform_promo()
create policy opt_read on public.promo_optins for select to authenticated using (seller_id = auth.uid() or app.is_admin());
create policy opt_del  on public.promo_optins for delete to authenticated using (seller_id = auth.uid());
grant select on public.affiliate_clicks to authenticated;     -- admin seulement (aucune stat brute pour l'affilié : fonction my_affiliate_stats)
create policy click_read on public.affiliate_clicks for select to authenticated using (app.is_admin());

-- ===================== 6. Commandes, paiements, argent =====================
grant select on public.orders, public.order_items, public.payments, public.refunds, public.downloads, public.commission_ledger, public.payouts, public.payout_events to authenticated;
create policy ord_read  on public.orders      for select to authenticated using (buyer_id = auth.uid() or app.is_admin());
create policy oi_read   on public.order_items for select to authenticated using (app.is_admin() or exists (select 1 from public.orders o where o.id = order_id and o.buyer_id = auth.uid()));
create policy pay_read  on public.payments    for select to authenticated using (app.is_admin() or exists (select 1 from public.orders o where o.id = order_id and o.buyer_id = auth.uid()));
create policy ref_read  on public.refunds     for select to authenticated using (app.is_admin() or exists (select 1 from public.orders o where o.id = order_id and o.buyer_id = auth.uid()));
create policy dl_read   on public.downloads   for select to authenticated using (buyer_id = auth.uid() or app.is_admin());
create policy led_read  on public.commission_ledger for select to authenticated using (party_id = auth.uid() or app.is_admin());
create policy po_read   on public.payouts     for select to authenticated using (user_id = auth.uid() or app.is_admin());
create policy poe_read  on public.payout_events for select to authenticated using (app.is_admin() or exists (select 1 from public.payouts p where p.id = payout_id and p.user_id = auth.uid()));

-- ===================== 7. Administration (lecture admin uniquement + écritures contrôlées) =====================
grant select on public.platform_transfers, public.payout_proofs, public.audit_log, public.fraud_flags, public.blocklist, public.backup_runs, public.webhook_events,
                public.reports, public.report_events, public.download_logs, public.notification_outbox to authenticated;
create policy pt_read  on public.platform_transfers for select to authenticated using (app.is_admin());
create policy pp_read  on public.payout_proofs      for select to authenticated using (app.is_admin());
create policy al_read  on public.audit_log          for select to authenticated using (app.is_admin());
create policy ff_read  on public.fraud_flags        for select to authenticated using (app.is_admin());
create policy bl_read  on public.blocklist          for select to authenticated using (app.is_admin());
create policy br_read  on public.backup_runs        for select to authenticated using (app.is_admin());
create policy we_read  on public.webhook_events     for select to authenticated using (app.is_admin());
create policy rp_read  on public.reports            for select to authenticated using (app.is_admin());
create policy re_read  on public.report_events      for select to authenticated using (app.is_admin());
create policy dll_read on public.download_logs      for select to authenticated using (app.is_admin());
create policy ob_read  on public.notification_outbox for select to authenticated using (app.is_admin());
-- idempotency_keys, rate_events : aucune règle = inaccessibles par l'API (fonctions seulement)

-- Écritures directes de l'admin (toujours soumises à is_admin() = rôle en base + double authentification)
grant insert, update on public.categories, public.countries, public.currencies, public.payment_methods, public.payment_accounts, public.settings to authenticated;
grant insert, update on public.blocklist to authenticated;
grant update (status, reviewed_by, reviewed_at) on public.fraud_flags to authenticated;
create policy cat_w  on public.categories       for all to authenticated using (app.is_admin()) with check (app.is_admin());
create policy cty_w  on public.countries        for all to authenticated using (app.is_admin()) with check (app.is_admin());
create policy cur_w  on public.currencies       for all to authenticated using (app.is_admin()) with check (app.is_admin());
create policy pm_w   on public.payment_methods  for all to authenticated using (app.is_admin()) with check (app.is_admin());
create policy pa_w   on public.payment_accounts for all to authenticated using (app.is_admin()) with check (app.is_admin());
create policy set_w  on public.settings         for all to authenticated using (app.is_admin()) with check (app.is_admin());
create policy bl_w   on public.blocklist        for all to authenticated using (app.is_admin()) with check (app.is_admin());
create policy ff_upd on public.fraud_flags      for update to authenticated using (app.is_admin()) with check (app.is_admin());
revoke delete, truncate on all tables in schema public from anon, authenticated;
grant delete on public.notifications, public.product_files, public.promo_optins to authenticated;   -- seules suppressions permises, limitées par RLS

-- Un moyen de paiement « planned » (non testé) ne peut jamais être activé
alter table public.payment_methods add constraint pm_enabled_needs_usable_state check (not enabled or state in ('manual','active'));

-- Serveur (clé service_role) : lecture seule + files techniques
grant select on all tables in schema public to service_role;
grant insert, update on public.webhook_events to service_role;
grant update (status, attempts) on public.notification_outbox to service_role;

-- ===================== 8. Vues « mon espace » (lignes filtrées par auth.uid(), sans données d'autrui) =====================
create view public.v_my_seller as select * from public.sellers where id = auth.uid();
create view public.v_my_affiliate as select * from public.affiliates where id = auth.uid();
create view public.v_seller_sales as
  select i.id as order_item_id, o.ref, o.status, o.paid_at, o.created_at, i.product_id, i.title_snapshot, i.paid_amount, i.pay_currency
    from public.order_items i join public.orders o on o.id = i.order_id where i.seller_id = auth.uid();
create view public.v_affiliate_sales as
  select l.id as ledger_id, o.ref, o.status, l.entry_type, l.amount, l.currency, l.available_at, l.created_at
    from public.commission_ledger l join public.orders o on o.id = l.order_id where l.party = 'affiliate' and l.party_id = auth.uid();
create view public.v_seller_reports as
  select r.id, r.product_id, r.type, r.description, r.status, r.decided_at, r.created_at
    from public.reports r join public.products p on p.id = r.product_id where p.seller_id = auth.uid();
grant select on public.v_my_seller, public.v_my_affiliate, public.v_seller_sales, public.v_affiliate_sales, public.v_seller_reports to authenticated;

-- ===================== 9. Fonctions : qui peut appeler quoi =====================
-- Utilisateur connecté (chaque fonction revérifie l'identité elle-même)
grant execute on function
  public.accept_terms(text,text), public.apply_seller(text,text,jsonb,text,text), public.submit_product(uuid), public.submit_revision(uuid,jsonb), public.become_affiliate(text),
  public.create_promo(text,text,int,text,uuid,int,int,timestamptz), public.preview_promo(text,uuid,text), public.create_order(uuid,uuid,text,text,text,uuid), public.cancel_order(uuid),
  public.submit_payment(uuid,text,text), public.request_payout(text,text,bigint), public.my_balances(), public.download_authorize(uuid,uuid,text), public.submit_review(uuid,int,text),
  public.submit_counter_notice(uuid,text), public.my_affiliate_stats(), public.delete_account(), public.join_platform_promo(text)
  to authenticated;
-- Administration (refusent d'elles-mêmes tout appelant qui n'est pas admin en aal2)
grant execute on function
  public.admin_set_profile_status(uuid,text,text), public.approve_seller(uuid,boolean,text), public.suspend_seller(uuid,text), public.review_product(uuid,boolean,text), public.takedown_product(uuid,text),
  public.review_revision(uuid,boolean), public.reject_payment(uuid,text), public.confirm_payment(uuid), public.process_refund(uuid,bigint,text,text,boolean), public.approve_payout(uuid),
  public.reject_payout(uuid,text), public.mark_payout_paid(uuid,text,text), public.record_platform_transfer(text,bigint,text,text), public.admin_balances(), public.hide_review(uuid,boolean),
  public.decide_report(uuid,boolean,text,boolean), public.set_commission(text,uuid,int,int,int), public.set_exchange_rate(text,text,numeric,text), public.verify_chains()
  to authenticated;
-- Serveur uniquement (clé secrète service_role, jamais dans le navigateur)
grant execute on function public.track_click(text,uuid,text,text,text), public.submit_report(uuid,text,text,text,text,text,uuid), public.expire_orders(), public.run_retention(), public.verify_chains() to service_role;

-- ===================== 10. Déclencheurs =====================
create trigger on_auth_user_created after insert on auth.users for each row execute function app.handle_new_user();

-- Journaux chaînés et immuables (aucun UPDATE / DELETE / TRUNCATE, quel que soit le rôle)
do $$ declare t text; begin
  foreach t in array array['commission_ledger','audit_log','payout_events','exchange_rates','platform_transfers','report_events'] loop
    execute format('create trigger a_chain before insert on public.%I for each row execute function app.chain_hash()', t);
    execute format('create trigger b_immutable before update or delete on public.%I for each row execute function app.deny_mutation()', t);
    execute format('create trigger c_no_truncate before truncate on public.%I for each statement execute function app.deny_mutation()', t);
  end loop;
  foreach t in array array['commission_settings','refunds','payout_proofs','order_items','promo_redemptions'] loop   -- ajout seulement
    execute format('create trigger b_immutable before update or delete on public.%I for each row execute function app.deny_mutation()', t);
    execute format('create trigger c_no_truncate before truncate on public.%I for each statement execute function app.deny_mutation()', t);
  end loop;
  foreach t in array array['orders','payments','payouts','products','sellers','profiles','affiliates','downloads','promo_codes','deletion_requests','reports'] loop
    execute format('create trigger c_no_truncate before truncate on public.%I for each statement execute function app.deny_mutation()', t);
  end loop;
  foreach t in array array['orders','payments','payouts','refunds','products','downloads','sellers','affiliates','profiles'] loop
    if t not in ('refunds') then execute format('create trigger a_no_delete before delete on public.%I for each row execute function app.deny_mutation()', t); end if;
  end loop;
end $$;

create trigger z_touch before update on public.orders   for each row execute function app.touch();
create trigger z_touch before update on public.products for each row execute function app.touch();
create trigger z_touch before update on public.sellers  for each row execute function app.touch();
create trigger z_touch before update on public.profiles for each row execute function app.touch();

-- Les montants d'une commande ne changent jamais après création ; les statuts suivent un chemin autorisé.
create function app.guard_orders() returns trigger language plpgsql as $$
declare ok boolean;
begin
  if (new.ref, new.buyer_id, new.product_currency, new.product_amount, new.pay_currency, new.list_amount, new.fx_rate, new.fx_rate_id, new.discount_amount, new.paid_amount,
      new.payment_method_id, new.payment_account_id, new.promo_code_id, new.affiliate_id, new.attribution_source, new.created_at)
     is distinct from
     (old.ref, old.buyer_id, old.product_currency, old.product_amount, old.pay_currency, old.list_amount, old.fx_rate, old.fx_rate_id, old.discount_amount, old.paid_amount,
      old.payment_method_id, old.payment_account_id, old.promo_code_id, old.affiliate_id, old.attribution_source, old.created_at)
  then raise exception 'immutable_order_fields' using errcode = '42501'; end if;
  if new.status <> old.status then
    ok := (old.status || '>' || new.status) = any (array[
      'awaiting_payment>payment_submitted','awaiting_payment>cancelled','awaiting_payment>expired','payment_submitted>paid','payment_submitted>awaiting_payment',
      'paid>partially_refunded','paid>refunded','paid>disputed','partially_refunded>refunded','disputed>paid','disputed>refunded','disputed>partially_refunded']);
    if not ok then raise exception 'invalid_order_transition: % -> %', old.status, new.status using errcode = '42501'; end if;
  end if;
  return new;
end $$;
create trigger b_guard before update on public.orders for each row execute function app.guard_orders();

create function app.guard_payments() returns trigger language plpgsql as $$
begin
  if (new.order_id, new.method_id, new.amount, new.currency, new.provider_ref, new.created_at) is distinct from (old.order_id, old.method_id, old.amount, old.currency, old.provider_ref, old.created_at)
  then raise exception 'immutable_payment_fields' using errcode = '42501'; end if;
  if new.status <> old.status and not ((old.status || '>' || new.status) = any (array['submitted>verified','submitted>rejected','verified>refunded']))
  then raise exception 'invalid_payment_transition: % -> %', old.status, new.status using errcode = '42501'; end if;
  return new;
end $$;
create trigger b_guard before update on public.payments for each row execute function app.guard_payments();

create function app.guard_payouts() returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if (new.party, new.user_id, new.currency, new.amount, new.method, new.destination, new.requested_at) is distinct from (old.party, old.user_id, old.currency, old.amount, old.method, old.destination, old.requested_at)
  then raise exception 'immutable_payout_fields' using errcode = '42501'; end if;
  if new.status <> old.status and not ((old.status || '>' || new.status) = any (array['requested>approved','requested>rejected','approved>paid','approved>rejected']))
  then raise exception 'invalid_payout_transition: % -> %', old.status, new.status using errcode = '42501'; end if;
  if new.status = 'paid' and (new.reference is null or not exists (select 1 from public.payout_proofs where payout_id = new.id))
  then raise exception 'paid_requires_reference_and_proof' using errcode = '42501'; end if;
  return new;
end $$;
create trigger b_guard before update on public.payouts for each row execute function app.guard_payouts();

-- Un produit publié ne se modifie plus directement (révision validée par l'admin) ; propriétaire et date de création fixes.
create function app.guard_products() returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if new.seller_id <> old.seller_id or new.created_at <> old.created_at then raise exception 'immutable_product_fields' using errcode = '42501'; end if;
  if new.status <> old.status and not ((old.status || '>' || new.status) = any (array[
       'draft>in_review','rejected>in_review','in_review>published','in_review>rejected','published>removed','in_review>removed','draft>removed','rejected>removed','draft>archived','rejected>archived','published>archived']))
  then raise exception 'invalid_product_transition: % -> %', old.status, new.status using errcode = '42501'; end if;
  if old.status = 'published' and new.status = 'published' and (new.price, new.currency, new.title, new.description, new.affiliate_bps) is distinct from (old.price, old.currency, old.title, old.description, old.affiliate_bps)
     and not app.is_admin() and not app.is_service()
  then raise exception 'published_product_requires_revision' using errcode = '42501'; end if;
  return new;
end $$;
create trigger b_guard before update on public.products for each row execute function app.guard_products();

-- Valeurs d'administration : seules les clés connues, avec bornes (une faute de frappe ne doit pas bloquer les ventes)
create function app.validate_setting() returns trigger language plpgsql as $$
declare bounds jsonb := '{
  "hold_days":[0,90],"attribution_days":[1,365],"max_discount_bps":[0,9000],"affiliate_promo_max_bps":[0,9000],"max_platform_bps":[0,5000],
  "orders_per_hour":[1,100],"order_expiry_hours":[1,720],"download_max_uses":[1,100],"download_link_ttl_seconds":[30,3600],"strike_threshold":[1,20],
  "retention_clicks_days":[1,3650],"retention_downloads_months":[1,120],"retention_rate_events_days":[1,365],"retention_fraud_months":[1,120],
  "retention_webhook_months":[1,120],"retention_phone_months":[1,120],"payment_attempt_ttl_minutes":[5,1440]}'; b jsonb; v numeric;
begin
  b := bounds -> new.key;
  if b is null then raise exception 'unknown_setting: %', new.key using errcode = '22023'; end if;
  if jsonb_typeof(new.value) <> 'number' then raise exception 'setting_must_be_number: %', new.key using errcode = '22023'; end if;
  v := (new.value #>> '{}')::numeric;
  if v <> trunc(v) or v < (b ->> 0)::numeric or v > (b ->> 1)::numeric then raise exception 'setting_out_of_bounds: %', new.key using errcode = '22023'; end if;
  new.updated_by := coalesce(auth.uid(), new.updated_by); new.updated_at := now();
  return new;
end $$;
create trigger b_validate before insert or update on public.settings for each row execute function app.validate_setting();

-- Journal d'audit des changements faits directement par l'admin (noms des colonnes modifiées, jamais les données sensibles)
do $$ declare t text; begin
  foreach t in array array['settings','payment_methods','payment_accounts','user_roles','categories','blocklist','fraud_flags','promo_codes','sellers','affiliates','products','profiles'] loop
    execute format('create trigger y_audit after insert or update or delete on public.%I for each row execute function app.audit_row()', t);
  end loop;
end $$;

-- ====================== 006_launch_gate.sql ======================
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

-- ====================== 007_payment_gateway.sql ======================
-- 007 — PASSERELLE DE PAIEMENT (cœur) : prestataires, tentatives, webhooks, bac à sable séparé de la production.
-- Principes :
--  * Aucun secret en base : les clés des prestataires vivent uniquement dans les variables sécurisées du serveur.
--  * Un paiement n'est confirmé que par le serveur, après vérification de la signature ET interrogation du prestataire (jamais sur une capture d'écran).
--  * « Bac à sable » = environnement de TEST. Il ne peut exister que dans une base déclarée « staging » (projet de test séparé) ;
--    une base « production » (défaut) refuse tout moyen de paiement sandbox. Une base « staging » ne peut jamais ouvrir les paiements réels.

-- ===== 1. Nature de la base : production (défaut) ou staging =====
alter table app.launch_gate add column database_kind text not null default 'production' check (database_kind in ('production','staging'));
alter table app.launch_gate add constraint launch_gate_staging_never_unlocked check (not (real_payments_unlocked and database_kind = 'staging'));
alter table app.launch_gate_log drop constraint launch_gate_log_action_check;
alter table app.launch_gate_log add constraint launch_gate_log_action_check check (action in ('unlock','relock','kind'));

create function app.database_kind() returns text language sql stable security definer set search_path = app, pg_temp as
$$ select coalesce((select database_kind from app.launch_gate where id), 'production') $$;

-- Autorise ou non un moyen de paiement selon son environnement.
create function app.payment_method_allowed(p_environment text) returns boolean language sql stable security definer set search_path = app, pg_temp as
$$ select case p_environment when 'live' then app.real_payments_unlocked() when 'sandbox' then app.database_kind() = 'staging' else false end $$;

-- La nature de la base ne change qu'une fois, production -> staging, par le propriétaire de la base, base vide de commandes.
create or replace function app.launch_gate_guard() returns trigger language plpgsql as $$
begin
  if tg_op in ('DELETE') then raise exception 'launch_gate_locked: suppression refusée' using errcode = '42501'; end if;
  if tg_op = 'UPDATE' then
    if new.id is distinct from old.id then raise exception 'launch_gate_locked' using errcode = '42501'; end if;
    if new.real_payments_unlocked and not old.real_payments_unlocked and not app.is_db_owner_session() then
      raise exception 'launch_gate_locked: ouverture refusée hors session propriétaire de la base' using errcode = '42501';
    end if;
    if new.database_kind is distinct from old.database_kind then
      if not app.is_db_owner_session() then raise exception 'launch_gate_locked: nature de la base modifiable seulement par le propriétaire' using errcode = '42501'; end if;
      if not (old.database_kind = 'production' and new.database_kind = 'staging') then raise exception 'launch_gate_locked: staging est définitif' using errcode = '42501'; end if;
      if old.real_payments_unlocked or exists (select 1 from public.orders) then raise exception 'launch_gate_locked: base déjà utilisée (commandes ou paiements réels ouverts)' using errcode = '42501'; end if;
    end if;
  end if;
  return new;
end $$;

-- ===== 2. Prestataires de paiement (catalogue) =====
create table public.payment_providers (
  code text primary key check (code ~ '^[a-z0-9_]{3,40}$'),
  name jsonb not null,
  kind text not null check (kind in ('mobile_money','card','wallet','bank','crypto','other')),
  state text not null default 'planned' check (state in ('planned','sandbox','live')),
  countries text[] not null default '{}', currencies text[] not null default '{}',
  capabilities jsonb not null default '{}',          -- ex. {"collect":true,"refund":false,"payout":false}
  enabled boolean not null default false,
  tested_at timestamptz, last_event_at timestamptz, notes text,
  created_at timestamptz not null default now(),
  check (not enabled or state in ('sandbox','live')),
  check (state <> 'live' or tested_at is not null)    -- « live » exige un test réel daté
);
alter table public.payment_providers enable row level security;
grant select on public.payment_providers to authenticated;
grant update (enabled, notes, tested_at) on public.payment_providers to authenticated;
create policy prov_read on public.payment_providers for select to authenticated using (app.is_admin());
create policy prov_upd  on public.payment_providers for update to authenticated using (app.is_admin()) with check (app.is_admin());

create function app.payment_providers_gate() returns trigger language plpgsql security definer set search_path = app, pg_temp as $$
begin
  if new.enabled and new.state in ('sandbox','live') and not app.payment_method_allowed(case new.state when 'sandbox' then 'sandbox' else 'live' end) then
    raise exception '%', case new.state when 'sandbox' then 'sandbox_not_allowed' else 'real_payments_locked' end using errcode = '42501';
  end if;
  return new;
end $$;
create trigger b_gate before insert or update on public.payment_providers for each row execute function app.payment_providers_gate();
revoke all on function app.payment_providers_gate(), app.payment_method_allowed(text), app.database_kind() from public, anon, authenticated, service_role;

-- Prestataires prévus : jamais présentés comme opérationnels (état « planned », désactivés).
insert into public.payment_providers(code, name, kind, state, notes) values
 ('mobile_money_aggregator', '{"fr":"Mobile Money (agrégateur à choisir)","en":"Mobile Money (aggregator to choose)"}', 'mobile_money', 'planned', 'Prestataire non choisi : exige compte marchand et vérification KYC.'),
 ('card_psp',   '{"fr":"Cartes bancaires (prestataire à choisir)","en":"Bank cards (provider to choose)"}', 'card', 'planned', 'Non choisi. 3-D Secure obligatoire. Aucun numéro de carte ne doit jamais transiter par GLORE.'),
 ('paypal',     '{"fr":"PayPal Checkout","en":"PayPal Checkout"}', 'wallet', 'planned', 'Disponibilité en RDC à vérifier auprès de PayPal.'),
 ('stripe',     '{"fr":"Stripe","en":"Stripe"}', 'card', 'planned', 'Disponibilité en RDC à vérifier auprès de Stripe.'),
 ('crypto_psp', '{"fr":"Cryptomonnaies (prestataire réglementé à choisir)","en":"Crypto (regulated provider to choose)"}', 'crypto', 'planned', 'Contrôles AML/KYC et restrictions légales par pays à valider.');

-- ===== 3. Moyens de paiement : environnement, prestataire, cohérence =====
alter table public.payment_methods add column environment text not null default 'live' check (environment in ('live','sandbox'));
alter table public.payment_methods add column provider_code text references public.payment_providers(code);
alter table public.payment_methods drop constraint payment_methods_type_check;
alter table public.payment_methods add constraint payment_methods_type_check check (type in ('mobile_money','card','wallet','bank','crypto','other'));
alter table public.payment_methods drop constraint payment_methods_state_check;
alter table public.payment_methods add constraint payment_methods_state_check check (state in ('planned','manual','sandbox','active'));
alter table public.payment_methods drop constraint payment_methods_check1;
alter table public.payment_methods add constraint payment_methods_mode_state_check
  check ((mode = 'manual' and state in ('manual','planned')) or (mode = 'automatic' and state in ('planned','sandbox','active')));
alter table public.payment_methods add constraint payment_methods_env_state_check check ((state = 'sandbox') = (environment = 'sandbox') or state = 'planned');
alter table public.payment_methods add constraint payment_methods_auto_needs_provider check (mode = 'manual' or provider_code is not null);
alter table public.payment_methods drop constraint pm_enabled_needs_usable_state;
alter table public.payment_methods add constraint pm_enabled_needs_usable_state check (not enabled or state in ('manual','sandbox','active'));

create or replace function app.payment_methods_gate() returns trigger language plpgsql security definer set search_path = app, public, pg_temp as $$
begin
  if new.enabled then
    if not app.payment_method_allowed(new.environment) then
      raise exception '%', case new.environment when 'sandbox' then 'sandbox_not_allowed' else 'real_payments_locked' end using errcode = '42501';
    end if;
    if new.mode = 'automatic' and new.state in ('sandbox','active') and not exists (select 1 from public.payment_providers p where p.code = new.provider_code and p.enabled) then
      raise exception 'provider_not_enabled' using errcode = '42501';
    end if;
  end if;
  return new;
end $$;

-- ===== 4. Tentatives de paiement : 8 statuts, transitions contrôlées, idempotence =====
create table public.payment_attempts (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id),
  method_id uuid not null references public.payment_methods(id),
  provider_code text not null references public.payment_providers(code),
  environment text not null check (environment in ('live','sandbox')),
  status text not null default 'PENDING' check (status in ('PENDING','PROCESSING','PAID','FAILED','EXPIRED','CANCELLED','REFUNDED','PARTIALLY_REFUNDED')),
  amount bigint not null check (amount > 0), currency text not null references public.currencies(code),
  idempotency_key text not null check (length(idempotency_key) >= 8),
  provider_reference text, operator text,
  failure_code text, fee_amount bigint not null default 0 check (fee_amount >= 0), refunded_amount bigint not null default 0 check (refunded_amount >= 0),
  expires_at timestamptz not null, paid_at timestamptz,
  created_by uuid not null references public.profiles(id), created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (order_id, idempotency_key), unique (provider_code, provider_reference)
);
-- une seule tentative « vivante » par commande (tout sauf échec, expiration, annulation)
create unique index one_live_attempt_per_order on public.payment_attempts(order_id) where status not in ('FAILED','EXPIRED','CANCELLED');
create index on public.payment_attempts(order_id, created_at desc);

create function app.attempt_guard() returns trigger language plpgsql as $$
declare ok boolean;
begin
  if tg_op = 'DELETE' then raise exception 'immutable_table: payment_attempts DELETE refused' using errcode = '42501'; end if;
  if (new.order_id, new.method_id, new.provider_code, new.environment, new.amount, new.currency, new.idempotency_key, new.created_by, new.created_at, new.expires_at)
     is distinct from (old.order_id, old.method_id, old.provider_code, old.environment, old.amount, old.currency, old.idempotency_key, old.created_by, old.created_at, old.expires_at)
     or (old.provider_reference is not null and new.provider_reference is distinct from old.provider_reference) then
    raise exception 'immutable_attempt_fields' using errcode = '42501';
  end if;
  if new.status <> old.status then
    ok := (old.status = 'PENDING' and new.status in ('PROCESSING','PAID','FAILED','EXPIRED','CANCELLED'))
       or (old.status = 'PROCESSING' and new.status in ('PAID','FAILED','EXPIRED','CANCELLED'))
       or (old.status in ('PAID','PARTIALLY_REFUNDED') and new.status in ('PARTIALLY_REFUNDED','REFUNDED'));
    if not ok then raise exception 'invalid_attempt_transition: % -> %', old.status, new.status using errcode = '42501'; end if;
  end if;
  new.updated_at := now();
  return new;
end $$;
create trigger b_guard before update or delete on public.payment_attempts for each row execute function app.attempt_guard();

alter table public.payment_attempts enable row level security;
grant select on public.payment_attempts to authenticated, service_role;
create policy att_read on public.payment_attempts for select to authenticated
  using (app.is_admin() or exists (select 1 from public.orders o where o.id = order_id and o.buyer_id = auth.uid()));

-- Le statut de la commande entraîne celui de la tentative (annulation, expiration, remboursements).
create function app.sync_attempts_with_order() returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if new.status = old.status then return new; end if;
  if new.status = 'cancelled' then update public.payment_attempts set status = 'CANCELLED' where order_id = new.id and status in ('PENDING','PROCESSING');
  elsif new.status = 'expired' then update public.payment_attempts set status = 'EXPIRED' where order_id = new.id and status in ('PENDING','PROCESSING');
  elsif new.status = 'refunded' then update public.payment_attempts set status = 'REFUNDED', refunded_amount = new.paid_amount where order_id = new.id and status in ('PAID','PARTIALLY_REFUNDED');
  elsif new.status = 'partially_refunded' then
    update public.payment_attempts set status = 'PARTIALLY_REFUNDED', refunded_amount = (select coalesce(sum(amount), 0) from public.refunds where order_id = new.id)
     where order_id = new.id and status in ('PAID','PARTIALLY_REFUNDED');
  end if;
  return new;
end $$;
create trigger a_sync_attempts after update of status on public.orders for each row execute function app.sync_attempts_with_order();
revoke all on function app.sync_attempts_with_order(), app.attempt_guard() from public, anon, authenticated, service_role;

-- ===== 5. Journal des webhooks (table existante, enrichie) =====
alter table public.webhook_events add column signature_valid boolean, add column payload_sha256 text, add column outcome text, add column attempt_id uuid references public.payment_attempts(id);
create index on public.webhook_events(received_at desc);

-- ===== 6. Faux prestataire « sandbox » : état simulé, service uniquement, staging uniquement =====
create table public.sandbox_transactions (
  reference text primary key, attempt_id uuid not null unique references public.payment_attempts(id),
  amount bigint not null, currency text not null,
  status text not null default 'pending' check (status in ('pending','succeeded','failed','expired')), paid_amount bigint,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
alter table public.sandbox_transactions enable row level security;
grant select, insert, update on public.sandbox_transactions to service_role;
create function app.sandbox_guard() returns trigger language plpgsql security definer set search_path = app, pg_temp as $$
begin
  if app.database_kind() <> 'staging' then raise exception 'sandbox_not_allowed' using errcode = '42501'; end if;
  new.updated_at := now(); return new;
end $$;
create trigger b_guard before insert or update on public.sandbox_transactions for each row execute function app.sandbox_guard();
revoke all on function app.sandbox_guard() from public, anon, authenticated, service_role;

-- Déclarer la base « staging » (projet de test séparé) : réservé au propriétaire de la base, définitif, crée le prestataire et le moyen sandbox.
create function app.set_database_kind(p_kind text) returns void language plpgsql security definer set search_path = app, public, pg_temp as $$
begin
  if not app.is_db_owner_session() then raise exception 'launch_gate_locked: réservé au propriétaire de la base' using errcode = '42501'; end if;
  if p_kind <> 'staging' then raise exception 'invalid_kind'; end if;
  update app.launch_gate set database_kind = 'staging' where id;
  insert into app.launch_gate_log(action, note) values ('kind', 'base déclarée staging (projet de test)');
  insert into public.payment_providers(code, name, kind, state, currencies, capabilities, notes) values
    ('sandbox', '{"fr":"Prestataire de TEST (sandbox)","en":"TEST provider (sandbox)"}', 'other', 'sandbox', '{USD,CDF,EUR}', '{"collect":true,"refund":false,"payout":false}',
     'Simulateur interne : aucun argent réel, jamais disponible en production.') on conflict do nothing;
  insert into public.payment_methods(code, name, type, mode, state, environment, provider_code, countries, currencies, enabled) values
    ('sandbox_pay', '{"fr":"Paiement de TEST (aucun argent réel)","en":"TEST payment (no real money)"}', 'other', 'automatic', 'sandbox', 'sandbox', 'sandbox', '{}', '{USD,CDF,EUR}', false) on conflict do nothing;
end $$;
revoke all on function app.set_database_kind(text) from public, anon, authenticated, service_role;

-- ===== 7. Devises supplémentaires (inactives : elles s'activent avec un taux de change et un moyen de paiement compatibles) =====
insert into public.currencies(code, name, minor_unit, active) values
  ('XAF','Franc CFA (CEMAC)',0,false), ('XOF','Franc CFA (UEMOA)',0,false), ('NGN','Naira nigérian',2,false), ('GHS','Cedi ghanéen',2,false),
  ('KES','Shilling kényan',2,false), ('ZAR','Rand sud-africain',2,false), ('GBP','Livre sterling',2,false), ('CAD','Dollar canadien',2,false)
on conflict (code) do nothing;
insert into public.settings(key, value) values ('payment_attempt_ttl_minutes', '30') on conflict (key) do nothing;

-- ===== 8. Règlement d'une commande (partagé par la confirmation manuelle ET la passerelle) =====
create function app.settle_order(p_order uuid, p_payment uuid, p_actor uuid) returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare o public.orders; pay public.payments; it record; sp record; avail timestamptz; f record; buyer_digits text; aff_digits text;
begin
  select * into o from public.orders where id = p_order for update;
  select * into pay from public.payments where id = p_payment and order_id = o.id;
  if not found or pay.status <> 'submitted' then raise exception 'invalid_state'; end if;
  update public.payments set status = 'verified', verified_by = p_actor, verified_at = now() where id = pay.id;
  update public.orders set status = 'paid', paid_at = now() where id = o.id;
  avail := now() + make_interval(days => app.setting_int('hold_days', 14)::int);
  for it in select * from public.order_items where order_id = o.id loop
    select * into sp from app.calc_split(it.paid_amount, it.platform_bps, it.affiliate_bps);
    insert into public.commission_ledger(order_item_id, order_id, party, party_id, entry_type, amount, currency, pct_bps, setting_id, available_at)
      values (it.id, o.id, 'seller', it.seller_id, 'sale', sp.seller, it.pay_currency, null, it.commission_setting_id, avail);
    if sp.platform > 0 then insert into public.commission_ledger(order_item_id, order_id, party, party_id, entry_type, amount, currency, pct_bps, setting_id, available_at)
      values (it.id, o.id, 'platform', null, 'sale', sp.platform, it.pay_currency, it.platform_bps, it.commission_setting_id, avail); end if;
    if it.affiliate_id is not null and sp.affiliate > 0 then insert into public.commission_ledger(order_item_id, order_id, party, party_id, entry_type, amount, currency, pct_bps, setting_id, available_at)
      values (it.id, o.id, 'affiliate', it.affiliate_id, 'sale', sp.affiliate, it.pay_currency, it.affiliate_bps, it.commission_setting_id, avail); end if;
    for f in select id from public.product_files where product_id = it.product_id loop
      insert into public.downloads(order_item_id, product_file_id, buyer_id, max_uses) values (it.id, f.id, o.buyer_id, app.setting_int('download_max_uses', 5)::int) on conflict do nothing;
    end loop;
    perform app.notify(it.seller_id, 'sale', jsonb_build_object('order_ref', o.ref));
    if it.affiliate_id is not null then perform app.notify(it.affiliate_id, 'affiliate_sale', jsonb_build_object('order_ref', o.ref)); end if;
  end loop;
  if o.affiliate_id is not null then   -- alerte sans blocage : même numéro côté acheteur et affilié
    buyer_digits := regexp_replace(coalesce(pay.payer_phone, ''), '\D', '', 'g');
    select regexp_replace(coalesce(payout_details, ''), '\D', '', 'g') into aff_digits from public.affiliates where id = o.affiliate_id;
    if length(buyer_digits) >= 6 and buyer_digits = aff_digits then insert into public.fraud_flags(entity_type, entity_id, rule, score, details) values ('order', o.id::text, 'possible_self_affiliation', 8, '{}'); end if;
  end if;
  perform app.notify(o.buyer_id, 'payment_confirmed', jsonb_build_object('order_ref', o.ref));
  perform app.audit('payment.confirm', 'orders', o.id::text, jsonb_build_object('ref', o.ref, 'amount', o.paid_amount, 'currency', o.pay_currency, 'via', case when p_actor is null then 'gateway' else 'admin' end));
end $$;
revoke all on function app.settle_order(uuid, uuid, uuid) from public, anon, authenticated, service_role;

create or replace function public.confirm_payment(p_order uuid) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare o public.orders; pay public.payments;
begin
  perform app.require_admin();
  select * into o from public.orders where id = p_order for update;
  if not found then raise exception 'not_found'; end if;
  if o.status in ('paid','partially_refunded','refunded') then return jsonb_build_object('ok', true, 'already', true, 'ref', o.ref); end if;
  if o.status <> 'payment_submitted' then raise exception 'invalid_state'; end if;
  select * into pay from public.payments where order_id = o.id and status = 'submitted';
  if not found then raise exception 'no_submitted_payment'; end if;
  if pay.amount <> o.paid_amount or pay.currency <> o.pay_currency then raise exception 'amount_mismatch'; end if;
  perform app.settle_order(o.id, pay.id, auth.uid());
  return jsonb_build_object('ok', true, 'already', false, 'ref', o.ref);
end $$;

-- ===== 9. Démarrer un paiement automatique (acheteur) =====
create function app.attempt_json(a public.payment_attempts) returns jsonb language sql immutable as $$
  select jsonb_build_object('ok', true, 'attempt_id', a.id, 'order_id', a.order_id, 'status', a.status, 'amount', a.amount, 'currency', a.currency, 'environment', a.environment,
         'provider', a.provider_code, 'provider_reference', a.provider_reference, 'expires_at', a.expires_at, 'failure_code', a.failure_code) $$;

create function public.start_payment(p_order uuid, p_idem text, p_operator text default null) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user(); o public.orders; pm public.payment_methods; a public.payment_attempts;
begin
  if p_idem is null or length(p_idem) < 8 then raise exception 'idempotency_key_required'; end if;
  select * into o from public.orders where id = p_order and buyer_id = uid for update;
  if not found then raise exception 'not_found'; end if;
  select * into a from public.payment_attempts where order_id = o.id and idempotency_key = p_idem;
  if found then return app.attempt_json(a); end if;                       -- rejeu : même réponse, aucune nouvelle tentative
  if o.status <> 'awaiting_payment' then raise exception 'invalid_state'; end if;
  if o.expires_at < now() then update public.orders set status = 'expired' where id = o.id; return jsonb_build_object('ok', false, 'error', 'order_expired'); end if;
  select * into pm from public.payment_methods where id = o.payment_method_id;
  if pm.mode <> 'automatic' or pm.provider_code is null then raise exception 'payment_method_unavailable'; end if;
  if not app.payment_method_allowed(pm.environment) then raise exception '%', case pm.environment when 'sandbox' then 'sandbox_not_allowed' else 'real_payments_locked' end; end if;
  if not pm.enabled or not exists (select 1 from public.payment_providers p where p.code = pm.provider_code and p.enabled) then raise exception 'payment_method_unavailable'; end if;
  select * into a from public.payment_attempts where order_id = o.id and status in ('PENDING','PROCESSING');
  if found then return app.attempt_json(a) || jsonb_build_object('already_active', true); end if;
  insert into public.payment_attempts(order_id, method_id, provider_code, environment, amount, currency, idempotency_key, operator, expires_at, created_by)
  values (o.id, pm.id, pm.provider_code, pm.environment, o.paid_amount, o.pay_currency, p_idem, left(p_operator, 40),
          least(o.expires_at, now() + make_interval(mins => app.setting_int('payment_attempt_ttl_minutes', 30)::int)), uid) returning * into a;
  perform app.audit('payment.attempt', 'payment_attempts', a.id::text, jsonb_build_object('order', o.ref, 'provider', pm.provider_code, 'environment', pm.environment));
  return app.attempt_json(a);
end $$;

-- ===== 10. Fonctions réservées au serveur (clé service) =====
create function public.gw_attach_reference(p_attempt uuid, p_reference text, p_status text default 'PENDING', p_failure text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare a public.payment_attempts;
begin
  perform app.require_service();
  if p_status not in ('PENDING','PROCESSING','FAILED') then raise exception 'invalid_status'; end if;
  select * into a from public.payment_attempts where id = p_attempt for update;
  if not found then raise exception 'not_found'; end if;
  if a.provider_reference is not null then
    if a.provider_reference = p_reference then return app.attempt_json(a); end if;
    raise exception 'immutable_attempt_fields';
  end if;
  if p_reference is null and p_status <> 'FAILED' then raise exception 'reference_required'; end if;
  update public.payment_attempts set provider_reference = p_reference, status = p_status, failure_code = case when p_status = 'FAILED' then left(coalesce(p_failure, 'provider_error'), 60) end
   where id = a.id returning * into a;
  return app.attempt_json(a);
end $$;

-- Applique un événement du prestataire, déjà authentifié et revérifié auprès du prestataire par le serveur. Rejouable sans effet.
create function public.gw_apply_event(p_provider text, p_event_id text, p_signature_valid boolean, p_payload jsonb, p_reference text, p_status text, p_amount bigint, p_currency text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare wid uuid; outc text; a public.payment_attempts; o public.orders; pid uuid; sha text; oid uuid;
begin
  perform app.require_service();
  sha := encode(sha256(convert_to(coalesce(p_payload::text, ''), 'UTF8')), 'hex');
  if not coalesce(p_signature_valid, false) then   -- signature invalide : journalisé sans occuper l'identifiant d'événement (un faux événement ne doit pas bloquer le vrai)
    if (select count(*) from public.webhook_events where signature_valid = false and received_at > now() - interval '1 hour') < 200 then   -- plafond : une avalanche de faux appels ne doit pas remplir la base
      insert into public.webhook_events(provider, event_id, payload, signature_valid, payload_sha256, outcome, processed_at)
      values (left(coalesce(p_provider, '?'), 40), 'rejected:' || gen_random_uuid()::text, null, false, sha, 'bad_signature', now());
    end if;
    return jsonb_build_object('ok', false, 'outcome', 'bad_signature');
  end if;
  if p_event_id is null or length(p_event_id) < 3 or length(p_event_id) > 200 then raise exception 'invalid_event'; end if;
  if p_status not in ('PROCESSING','PAID','FAILED','EXPIRED','CANCELLED') then raise exception 'invalid_status'; end if;
  insert into public.webhook_events(provider, event_id, payload, signature_valid, payload_sha256) values (p_provider, p_event_id, p_payload, true, sha)
  on conflict (provider, event_id) do nothing returning id into wid;
  if wid is null then
    select outcome into outc from public.webhook_events where provider = p_provider and event_id = p_event_id;
    return jsonb_build_object('ok', true, 'already', true, 'outcome', outc);
  end if;
  select order_id into oid from public.payment_attempts where provider_code = p_provider and provider_reference = p_reference;
  if oid is null then
    update public.webhook_events set outcome = 'unknown_reference', processed_at = now() where id = wid;
    return jsonb_build_object('ok', false, 'outcome', 'unknown_reference');
  end if;
  select * into o from public.orders where id = oid for update;                                      -- verrou commande d'abord (même ordre que partout : évite les blocages croisés)
  select * into a from public.payment_attempts where provider_code = p_provider and provider_reference = p_reference for update;
  if p_status = 'PAID' then
    if a.status in ('PAID','PARTIALLY_REFUNDED','REFUNDED') then outc := 'duplicate_paid';
    elsif a.status in ('FAILED','EXPIRED','CANCELLED') or o.status <> 'awaiting_payment' then
      outc := 'paid_after_closed'; perform app.notify_admin('payment_review', jsonb_build_object('order_ref', o.ref, 'reason', outc));
    elsif p_amount is null or p_currency is distinct from a.currency then
      outc := 'amount_mismatch'; update public.payment_attempts set status = 'FAILED', failure_code = 'amount_mismatch' where id = a.id;
      perform app.notify_admin('payment_review', jsonb_build_object('order_ref', o.ref, 'reason', outc));
    elsif p_amount < a.amount then
      outc := 'underpaid'; update public.payment_attempts set status = 'FAILED', failure_code = 'underpaid' where id = a.id;
      perform app.notify_admin('payment_review', jsonb_build_object('order_ref', o.ref, 'reason', outc));
    elsif p_amount > a.amount then
      outc := 'overpaid'; update public.payment_attempts set status = 'FAILED', failure_code = 'overpaid' where id = a.id;
      perform app.notify_admin('payment_review', jsonb_build_object('order_ref', o.ref, 'reason', outc));
    else
      insert into public.payments(order_id, method_id, amount, currency, provider_ref) values (o.id, a.method_id, a.amount, a.currency, upper(left(p_reference, 80))) returning id into pid;
      update public.payment_attempts set status = 'PAID', paid_at = now() where id = a.id;
      update public.orders set status = 'payment_submitted' where id = o.id;      -- la machine d'états des commandes passe toujours par « paiement soumis »
      perform app.settle_order(o.id, pid, null);
      outc := 'paid';
    end if;
  elsif p_status = 'PROCESSING' then
    if a.status = 'PENDING' then update public.payment_attempts set status = 'PROCESSING' where id = a.id; outc := 'processing'; else outc := 'ignored_state'; end if;
  else
    if a.status in ('PENDING','PROCESSING') then
      update public.payment_attempts set status = p_status, failure_code = case when p_status = 'FAILED' then 'provider_failed' end where id = a.id;
      if p_status = 'FAILED' then perform app.notify(o.buyer_id, 'payment_failed', jsonb_build_object('order_ref', o.ref)); end if;
      outc := lower(p_status);
    else outc := 'ignored_state'; end if;
  end if;
  update public.webhook_events set outcome = outc, processed_at = now(), attempt_id = a.id where id = wid;
  update public.payment_providers set last_event_at = now() where code = p_provider;
  return jsonb_build_object('ok', true, 'outcome', outc, 'attempt_id', a.id);
end $$;

-- ===== 11. Devis de paiement : tous les frais détaillés avant de payer =====
create function public.checkout_quote(p_product uuid, p_method uuid, p_pay_currency text, p_promo text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := app.require_user(); prod public.products; pm public.payment_methods; fx numeric := 1; fxid uuid; list_amt bigint; disc bigint := 0; pr record;
begin
  select * into prod from public.products where id = p_product and status = 'published';
  if not found then raise exception 'product_unavailable'; end if;
  select * into pm from public.payment_methods where id = p_method and enabled;
  if not found or not (p_pay_currency = any (pm.currencies)) then raise exception 'payment_method_unavailable'; end if;
  if p_pay_currency = prod.currency then list_amt := prod.price;
  else
    select id, rate into fxid, fx from public.exchange_rates where base = prod.currency and quote = p_pay_currency and effective_at <= now() order by effective_at desc, seq desc limit 1;
    if fxid is null then raise exception 'exchange_rate_missing'; end if;
    list_amt := round(prod.price * fx)::bigint;
  end if;
  if p_promo is not null and length(trim(p_promo)) > 0 then select * into pr from app.eval_promo(p_promo, prod.id, uid, p_pay_currency, list_amt); disc := pr.discount; end if;
  return jsonb_build_object('product_amount', prod.price, 'product_currency', prod.currency, 'pay_currency', p_pay_currency, 'fx_rate', fx, 'list_amount', list_amt,
    'discount', disc, 'delivery_fee', 0, 'payment_fee', 0, 'conversion_fee', 0, 'total', list_amt - disc, 'settlement_currency', p_pay_currency,
    'method_environment', pm.environment, 'method_mode', pm.mode);
end $$;

-- ===== 12. Droits =====
revoke all on function app.attempt_json(public.payment_attempts) from public, anon, authenticated, service_role;
revoke all on function public.start_payment(uuid, text, text), public.checkout_quote(uuid, uuid, text, text),
  public.gw_attach_reference(uuid, text, text, text), public.gw_apply_event(text, text, boolean, jsonb, text, text, bigint, text) from public, anon, authenticated, service_role;
grant execute on function public.start_payment(uuid, text, text), public.checkout_quote(uuid, uuid, text, text) to authenticated;
grant execute on function public.gw_attach_reference(uuid, text, text, text), public.gw_apply_event(text, text, boolean, jsonb, text, text, bigint, text) to service_role;

-- l'état public du verrou indique aussi la nature de la base (pour afficher le bandeau « environnement de TEST »)
create or replace function public.payments_status() returns jsonb language sql stable security definer set search_path = app, pg_temp as $$
  select case when app.is_admin()
    then (select jsonb_build_object('unlocked', real_payments_unlocked, 'database_kind', database_kind, 'project_ref', supabase_project_ref, 'report_sha256', test_report_sha256, 'unlocked_at', unlocked_at) from app.launch_gate where id)
    else jsonb_build_object('unlocked', app.real_payments_unlocked(), 'database_kind', app.database_kind()) end
$$;

-- ====================== countries_seed.sql ======================
insert into public.countries(code,name_fr,name_en) values
('AD','Andorre','Andorra'),
('AE','Émirats arabes unis','United Arab Emirates'),
('AF','Afghanistan','Afghanistan'),
('AG','Antigua-et-Barbuda','Antigua & Barbuda'),
('AI','Anguilla','Anguilla'),
('AL','Albanie','Albania'),
('AM','Arménie','Armenia'),
('AO','Angola','Angola'),
('AR','Argentine','Argentina'),
('AT','Autriche','Austria'),
('AU','Australie','Australia'),
('AW','Aruba','Aruba'),
('AZ','Azerbaïdjan','Azerbaijan'),
('BA','Bosnie-Herzégovine','Bosnia & Herzegovina'),
('BB','Barbade','Barbados'),
('BD','Bangladesh','Bangladesh'),
('BE','Belgique','Belgium'),
('BF','Burkina Faso','Burkina Faso'),
('BG','Bulgarie','Bulgaria'),
('BH','Bahreïn','Bahrain'),
('BI','Burundi','Burundi'),
('BJ','Bénin','Benin'),
('BL','Saint-Barthélemy','St. Barthélemy'),
('BM','Bermudes','Bermuda'),
('BN','Brunei','Brunei'),
('BO','Bolivie','Bolivia'),
('BR','Brésil','Brazil'),
('BS','Bahamas','Bahamas'),
('BT','Bhoutan','Bhutan'),
('BW','Botswana','Botswana'),
('BY','Biélorussie','Belarus'),
('BZ','Belize','Belize'),
('CA','Canada','Canada'),
('CD','Congo-Kinshasa','Congo - Kinshasa'),
('CF','République centrafricaine','Central African Republic'),
('CG','Congo-Brazzaville','Congo - Brazzaville'),
('CH','Suisse','Switzerland'),
('CI','Côte d’Ivoire','Côte d’Ivoire'),
('CK','Îles Cook','Cook Islands'),
('CL','Chili','Chile'),
('CM','Cameroun','Cameroon'),
('CN','Chine','China'),
('CO','Colombie','Colombia'),
('CR','Costa Rica','Costa Rica'),
('CU','Cuba','Cuba'),
('CV','Cap-Vert','Cape Verde'),
('CW','Curaçao','Curaçao'),
('CY','Chypre','Cyprus'),
('CZ','Tchéquie','Czechia'),
('DE','Allemagne','Germany'),
('DJ','Djibouti','Djibouti'),
('DK','Danemark','Denmark'),
('DM','Dominique','Dominica'),
('DO','République dominicaine','Dominican Republic'),
('DZ','Algérie','Algeria'),
('EC','Équateur','Ecuador'),
('EE','Estonie','Estonia'),
('EG','Égypte','Egypt'),
('ER','Érythrée','Eritrea'),
('ES','Espagne','Spain'),
('ET','Éthiopie','Ethiopia'),
('FI','Finlande','Finland'),
('FJ','Fidji','Fiji'),
('FM','Micronésie','Micronesia'),
('FO','Îles Féroé','Faroe Islands'),
('FR','France','France'),
('GA','Gabon','Gabon'),
('GB','Royaume-Uni','United Kingdom'),
('GD','Grenade','Grenada'),
('GE','Géorgie','Georgia'),
('GH','Ghana','Ghana'),
('GI','Gibraltar','Gibraltar'),
('GL','Groenland','Greenland'),
('GM','Gambie','Gambia'),
('GN','Guinée','Guinea'),
('GP','Guadeloupe','Guadeloupe'),
('GQ','Guinée équatoriale','Equatorial Guinea'),
('GR','Grèce','Greece'),
('GT','Guatemala','Guatemala'),
('GU','Guam','Guam'),
('GW','Guinée-Bissau','Guinea-Bissau'),
('GY','Guyana','Guyana'),
('HK','R.A.S. chinoise de Hong Kong','Hong Kong SAR China'),
('HN','Honduras','Honduras'),
('HR','Croatie','Croatia'),
('HT','Haïti','Haiti'),
('HU','Hongrie','Hungary'),
('ID','Indonésie','Indonesia'),
('IE','Irlande','Ireland'),
('IL','Israël','Israel'),
('IN','Inde','India'),
('IQ','Irak','Iraq'),
('IR','Iran','Iran'),
('IS','Islande','Iceland'),
('IT','Italie','Italy'),
('JM','Jamaïque','Jamaica'),
('JO','Jordanie','Jordan'),
('JP','Japon','Japan'),
('KE','Kenya','Kenya'),
('KG','Kirghizstan','Kyrgyzstan'),
('KH','Cambodge','Cambodia'),
('KI','Kiribati','Kiribati'),
('KM','Comores','Comoros'),
('KN','Saint-Christophe-et-Niévès','St. Kitts & Nevis'),
('KP','Corée du Nord','North Korea'),
('KR','Corée du Sud','South Korea'),
('KW','Koweït','Kuwait'),
('KY','Îles Caïmans','Cayman Islands'),
('KZ','Kazakhstan','Kazakhstan'),
('LA','Laos','Laos'),
('LB','Liban','Lebanon'),
('LC','Sainte-Lucie','St. Lucia'),
('LI','Liechtenstein','Liechtenstein'),
('LK','Sri Lanka','Sri Lanka'),
('LR','Liberia','Liberia'),
('LS','Lesotho','Lesotho'),
('LT','Lituanie','Lithuania'),
('LU','Luxembourg','Luxembourg'),
('LV','Lettonie','Latvia'),
('LY','Libye','Libya'),
('MA','Maroc','Morocco'),
('MC','Monaco','Monaco'),
('MD','Moldavie','Moldova'),
('ME','Monténégro','Montenegro'),
('MG','Madagascar','Madagascar'),
('MH','Îles Marshall','Marshall Islands'),
('MK','Macédoine du Nord','North Macedonia'),
('ML','Mali','Mali'),
('MM','Myanmar (Birmanie)','Myanmar (Burma)'),
('MN','Mongolie','Mongolia'),
('MO','R.A.S. chinoise de Macao','Macao SAR China'),
('MQ','Martinique','Martinique'),
('MR','Mauritanie','Mauritania'),
('MT','Malte','Malta'),
('MU','Maurice','Mauritius'),
('MV','Maldives','Maldives'),
('MW','Malawi','Malawi'),
('MX','Mexique','Mexico'),
('MY','Malaisie','Malaysia'),
('MZ','Mozambique','Mozambique'),
('NA','Namibie','Namibia'),
('NC','Nouvelle-Calédonie','New Caledonia'),
('NE','Niger','Niger'),
('NG','Nigeria','Nigeria'),
('NI','Nicaragua','Nicaragua'),
('NL','Pays-Bas','Netherlands'),
('NO','Norvège','Norway'),
('NP','Népal','Nepal'),
('NR','Nauru','Nauru'),
('NZ','Nouvelle-Zélande','New Zealand'),
('OM','Oman','Oman'),
('PA','Panama','Panama'),
('PE','Pérou','Peru'),
('PF','Polynésie française','French Polynesia'),
('PG','Papouasie-Nouvelle-Guinée','Papua New Guinea'),
('PH','Philippines','Philippines'),
('PK','Pakistan','Pakistan'),
('PL','Pologne','Poland'),
('PS','Territoires palestiniens','Palestinian Territories'),
('PT','Portugal','Portugal'),
('PW','Palaos','Palau'),
('PY','Paraguay','Paraguay'),
('QA','Qatar','Qatar'),
('RE','La Réunion','Réunion'),
('RO','Roumanie','Romania'),
('RS','Serbie','Serbia'),
('RU','Russie','Russia'),
('RW','Rwanda','Rwanda'),
('SA','Arabie saoudite','Saudi Arabia'),
('SB','Îles Salomon','Solomon Islands'),
('SC','Seychelles','Seychelles'),
('SD','Soudan','Sudan'),
('SE','Suède','Sweden'),
('SG','Singapour','Singapore'),
('SI','Slovénie','Slovenia'),
('SK','Slovaquie','Slovakia'),
('SL','Sierra Leone','Sierra Leone'),
('SM','Saint-Marin','San Marino'),
('SN','Sénégal','Senegal'),
('SO','Somalie','Somalia'),
('SR','Suriname','Suriname'),
('SS','Soudan du Sud','South Sudan'),
('ST','Sao Tomé-et-Principe','São Tomé & Príncipe'),
('SV','Salvador','El Salvador'),
('SY','Syrie','Syria'),
('SZ','Eswatini','Eswatini'),
('TC','Îles Turques-et-Caïques','Turks & Caicos Islands'),
('TD','Tchad','Chad'),
('TG','Togo','Togo'),
('TH','Thaïlande','Thailand'),
('TJ','Tadjikistan','Tajikistan'),
('TL','Timor oriental','Timor-Leste'),
('TM','Turkménistan','Turkmenistan'),
('TN','Tunisie','Tunisia'),
('TO','Tonga','Tonga'),
('TR','Turquie','Türkiye'),
('TT','Trinité-et-Tobago','Trinidad & Tobago'),
('TV','Tuvalu','Tuvalu'),
('TW','Taïwan','Taiwan'),
('TZ','Tanzanie','Tanzania'),
('UA','Ukraine','Ukraine'),
('UG','Ouganda','Uganda'),
('US','États-Unis','United States'),
('UY','Uruguay','Uruguay'),
('UZ','Ouzbékistan','Uzbekistan'),
('VA','État de la Cité du Vatican','Vatican City'),
('VC','Saint-Vincent-et-les Grenadines','St. Vincent & Grenadines'),
('VE','Venezuela','Venezuela'),
('VG','Îles Vierges britanniques','British Virgin Islands'),
('VN','Viêt Nam','Vietnam'),
('VU','Vanuatu','Vanuatu'),
('WS','Samoa','Samoa'),
('YE','Yémen','Yemen'),
('YT','Mayotte','Mayotte'),
('ZA','Afrique du Sud','South Africa'),
('ZM','Zambie','Zambia'),
('ZW','Zimbabwe','Zimbabwe')
on conflict do nothing;

-- ====================== seed.sql ======================
-- GLORE · seed · Données de départ NEUTRES. Aucun taux de commission n'est défini ici : l'administrateur doit les choisir (sinon aucun produit ne peut être soumis).
insert into public.currencies(code, name, minor_unit, active) values ('USD','Dollar américain',2,true),('CDF','Franc congolais',2,true),('EUR','Euro',2,true) on conflict do nothing;

insert into public.categories(slug, name, sort) values
 ('ebooks',     '{"fr":"Ebooks","en":"Ebooks"}', 1),
 ('formations', '{"fr":"Formations en ligne","en":"Online courses"}', 2),
 ('coaching',   '{"fr":"Coaching","en":"Coaching"}', 3),
 ('templates',  '{"fr":"Modèles et templates","en":"Templates"}', 4),
 ('licences',   '{"fr":"Licences et logiciels","en":"Licenses and software"}', 5),
 ('packs',      '{"fr":"Packs","en":"Bundles"}', 6) on conflict do nothing;

-- Réglages techniques (modifiables par l'admin ; bornes vérifiées par la base). Ce ne sont PAS des taux de commission.
insert into public.settings(key, value) values
 ('hold_days', '14'), ('attribution_days', '30'), ('max_discount_bps', '9000'), ('affiliate_promo_max_bps', '1000'), ('max_platform_bps', '3000'),
 ('orders_per_hour', '10'), ('order_expiry_hours', '48'), ('download_max_uses', '5'), ('download_link_ttl_seconds', '300'), ('strike_threshold', '3'),
 ('retention_clicks_days', '90'), ('retention_downloads_months', '12'), ('retention_rate_events_days', '7'), ('retention_fraud_months', '24'),
 ('retention_webhook_months', '12'), ('retention_phone_months', '24') on conflict do nothing;

-- Moyen de paiement manuel (désactivé tant que l'admin n'a pas ajouté un compte de réception réel et fait un test réel)
insert into public.payment_methods(code, name, type, mode, state, countries, currencies, enabled)
values ('mobile_money_manual', '{"fr":"Mobile Money (manuel)","en":"Mobile Money (manual)"}', 'mobile_money', 'manual', 'manual', '{CD}', '{USD,CDF}', false) on conflict do nothing;
