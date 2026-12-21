/* GLORE · outils communs des fonctions serveur (Cloudflare Pages Functions).
   Variables secrètes requises (Cloudflare Pages > Settings > Variables, type « Secret ») :
   SUPABASE_URL, SERVICE_KEY (clé service_role : JAMAIS dans le navigateur), ANON_KEY, VISITOR_SALT, CRON_SECRET, TELEGRAM_TOKEN, TELEGRAM_CHAT_ID */
export function json(body, status = 200, headers = {}) {
  return new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store', ...headers } });
}
export const fail = (error, status = 400, code = '') => json({ error, code }, status);
export async function sha256hex(s) { const b = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(s)); return [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, '0')).join(''); }
export function clientIp(request) { return request.headers.get('cf-connecting-ip') || (request.headers.get('x-forwarded-for') || '').split(',')[0].trim() || '0.0.0.0'; }
export function bearer(request) { const m = /^Bearer\s+(.+)$/i.exec(request.headers.get('authorization') || ''); return m ? m[1] : null; }
export function missingEnv(env, names) { return names.filter((n) => !env[n]); }
/* Appel REST Supabase. as = 'service' (clé secrète) ou un jeton utilisateur (la base voit alors auth.uid()). */
export async function sb(env, method, path, { body, as = 'service', prefer } = {}) {
  const key = as === 'service' ? env.SERVICE_KEY : env.ANON_KEY;
  // Nouvelles clés (sb_secret_… / sb_publishable_…) : en-tête « apikey » seulement. Anciennes clés (JWT « eyJ… ») : aussi en Bearer.
  const headers = { apikey: key, 'content-type': 'application/json' };
  if (as !== 'service') headers.authorization = 'Bearer ' + as;                 // jeton de l'utilisateur connecté (vrai JWT)
  else if (/^eyJ/.test(key)) headers.authorization = 'Bearer ' + key;            // ancienne clé service_role (JWT)
  if (prefer) headers.prefer = prefer;
  const r = await fetch(env.SUPABASE_URL + path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
  const tx = await r.text(); let j = null; if (tx) { try { j = JSON.parse(tx); } catch { j = tx; } }
  if (!r.ok) { const e = new Error((j && (j.message || j.msg || j.error)) || ('http_' + r.status)); e.status = r.status; e.code = j && j.code; throw e; }
  return j;
}
export const rpc = (env, name, args, as = 'service') => sb(env, 'POST', '/rest/v1/rpc/' + name, { body: args || {}, as });
/* Vérifie le jeton de l'utilisateur auprès de Supabase Auth (jamais en lisant le jeton soi-même) */
export async function whoami(env, token) {
  if (!token) return null;
  try { const r = await fetch(env.SUPABASE_URL + '/auth/v1/user', { headers: { apikey: env.ANON_KEY, authorization: 'Bearer ' + token } }); if (!r.ok) return null; const u = await r.json(); return u && u.id ? u : null; } catch { return null; }
}
export const isUuid = (s) => typeof s === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(s);
export async function readJson(request, max = 20000) { const tx = await request.text(); if (tx.length > max) throw new Error('too_large'); try { return tx ? JSON.parse(tx) : {}; } catch { throw new Error('bad_json'); } }
