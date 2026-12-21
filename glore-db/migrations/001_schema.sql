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
