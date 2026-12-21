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
