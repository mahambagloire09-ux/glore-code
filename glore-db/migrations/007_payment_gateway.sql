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
