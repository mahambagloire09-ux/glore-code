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
