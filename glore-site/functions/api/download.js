/* POST /api/download {order_item_id, file_id} : l'acheteur connecté demande son fichier.
   1) la base vérifie (paiement confirmé, accès non retiré, limite de téléchargements) avec l'identité de l'acheteur ;
   2) seulement ensuite, un lien signé de courte durée est fabriqué avec la clé secrète. Le fichier n'est jamais lisible directement. */
import { json, fail, sha256hex, clientIp, bearer, rpc, sb, whoami, readJson, isUuid, missingEnv } from '../_lib/util.js';
export async function onRequestPost({ request, env }) {
  if (missingEnv(env, ['SUPABASE_URL', 'SERVICE_KEY', 'ANON_KEY', 'VISITOR_SALT']).length) return fail('server_not_configured', 500);
  const token = bearer(request), user = await whoami(env, token); if (!user) return fail('not_authenticated', 401);
  let b; try { b = await readJson(request, 1000); } catch (e) { return fail(e.message); }
  if (!isUuid(b.order_item_id) || !isUuid(b.file_id)) return fail('not_found', 404);
  const ipHash = await sha256hex(env.VISITOR_SALT + '|' + clientIp(request));
  let a;
  try { a = await rpc(env, 'download_authorize', { p_order_item: b.order_item_id, p_file: b.file_id, p_ip_hash: ipHash }, token); }
  catch (e) { return fail(e.message || 'download_failed', e.status === 401 ? 401 : 400); }
  if (a.kind === 'link') { if (!/^https:\/\//i.test(a.external_url || '')) return fail('invalid_link', 400); return json({ kind: 'link', url: a.external_url, remaining: a.remaining }); }
  if (!a.storage_path) return fail('not_found', 404);
  try {
    const s = await sb(env, 'POST', '/storage/v1/object/sign/product-files/' + a.storage_path.split('/').map(encodeURIComponent).join('/'), { body: { expiresIn: a.ttl_seconds || 300 } });
    const rel = s.signedURL || s.signedUrl; if (!rel) throw new Error('no_signed_url');
    return json({ kind: 'storage', url: env.SUPABASE_URL + '/storage/v1' + (rel.startsWith('/') ? rel : '/' + rel), remaining: a.remaining, ttl_seconds: a.ttl_seconds });
  } catch (e) { return fail('file_unavailable', 502); }
}
