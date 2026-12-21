/* POST /api/click {code, product?} : enregistre un clic affilié. Public, sans cookie. Le visiteur n'est stocké que sous forme d'empreinte salée. */
import { json, fail, sha256hex, clientIp, rpc, readJson, isUuid, missingEnv } from '../_lib/util.js';
export async function onRequestPost({ request, env }) {
  if (missingEnv(env, ['SUPABASE_URL', 'SERVICE_KEY', 'VISITOR_SALT']).length) return fail('server_not_configured', 500);
  let b; try { b = await readJson(request, 2000); } catch (e) { return fail(e.message); }
  const code = String(b.code || '').toUpperCase(); if (!/^[A-Z0-9]{4,20}$/.test(code)) return fail('invalid_code');
  const product = b.product && isUuid(b.product) ? b.product : null;
  const visitor = await sha256hex(env.VISITOR_SALT + '|' + clientIp(request) + '|' + (request.headers.get('user-agent') || ''));
  let ref = null; try { ref = new URL(request.headers.get('referer') || '').hostname || null; } catch {}
  try {
    const id = await rpc(env, 'track_click', { p_code: code, p_product: product, p_visitor_hash: visitor, p_country: (request.headers.get('cf-ipcountry') || '').slice(0, 2) || null, p_referrer: ref });
    return json({ click_id: id || null });
  } catch (e) { return fail('click_failed', 500); }
}
