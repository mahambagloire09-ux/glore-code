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
