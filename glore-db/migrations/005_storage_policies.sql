-- GLORE · 005 · Stockage privé Supabase.   ⚠ NON TESTÉ : nécessite un vrai projet Supabase (schéma storage). À tester avant tout lancement public.
-- Principe : les fichiers vendus ne sont JAMAIS lisibles directement par le navigateur d'un acheteur. Le serveur (clé service_role) crée un lien signé
-- de courte durée seulement après que public.download_authorize() a répondu OK. Les couvertures (images) sont publiques.
insert into storage.buckets(id, name, public, file_size_limit, allowed_mime_types) values
  ('product-files', 'product-files', false, 52428800, array['application/pdf','application/zip','application/epub+zip','video/mp4','audio/mpeg','image/png','image/jpeg']),
  ('covers',        'covers',        true,  3145728,  array['image/png','image/jpeg','image/webp']),
  ('payout-proofs', 'payout-proofs', false, 5242880,  array['image/png','image/jpeg','application/pdf'])
on conflict (id) do update set public = excluded.public, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- Un fichier déjà vendu ne peut pas être supprimé par le vendeur (l'acheteur doit pouvoir le télécharger).
create or replace function app.storage_path_in_use(p text) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from public.product_files f join public.downloads d on d.product_file_id = f.id where f.storage_path = p) $$;
revoke all on function app.storage_path_in_use(text) from public, anon;
grant execute on function app.storage_path_in_use(text) to authenticated;

-- Couvertures : lecture publique ; écriture seulement dans son propre dossier <uid>/...
create policy covers_read   on storage.objects for select to anon, authenticated using (bucket_id = 'covers');
create policy covers_write  on storage.objects for insert to authenticated with check (bucket_id = 'covers' and (storage.foldername(name))[1] = auth.uid()::text
                                                                                      and exists (select 1 from public.sellers s where s.id = auth.uid() and s.status = 'approved'));
create policy covers_update on storage.objects for update to authenticated using (bucket_id = 'covers' and (storage.foldername(name))[1] = auth.uid()::text);
create policy covers_delete on storage.objects for delete to authenticated using (bucket_id = 'covers' and (storage.foldername(name))[1] = auth.uid()::text);

-- Fichiers vendus : le vendeur dépose et voit seulement son propre dossier ; aucune lecture par les acheteurs (liens signés par le serveur).
create policy pf_seller_read   on storage.objects for select to authenticated using (bucket_id = 'product-files' and (storage.foldername(name))[1] = auth.uid()::text);
create policy pf_seller_insert on storage.objects for insert to authenticated with check (bucket_id = 'product-files' and (storage.foldername(name))[1] = auth.uid()::text
                                                                                         and exists (select 1 from public.sellers s where s.id = auth.uid() and s.status = 'approved'));
create policy pf_seller_delete on storage.objects for delete to authenticated using (bucket_id = 'product-files' and (storage.foldername(name))[1] = auth.uid()::text and not app.storage_path_in_use(name));

-- Preuves de versement : administrateur en double authentification uniquement.
create policy proofs_admin_all on storage.objects for all to authenticated using (bucket_id = 'payout-proofs' and app.is_admin()) with check (bucket_id = 'payout-proofs' and app.is_admin());
