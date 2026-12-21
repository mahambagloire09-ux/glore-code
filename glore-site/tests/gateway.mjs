// GLORE · Passerelle de TEST. Imite l'API Supabase (REST/RPC, Auth + TOTP, Storage) devant une vraie base PostgreSQL locale.
// Les requêtes SQL, la RLS, les droits et les fonctions sont les VRAIS (migrations 001-004). Ce n'est PAS Supabase : à ne jamais déployer.
import http from 'node:http'; import { spawn } from 'node:child_process'; import crypto from 'node:crypto'; import fs from 'node:fs'; import path from 'node:path'; import { pathToFileURL } from 'node:url';
const HERE = path.dirname(new URL(import.meta.url).pathname), ROOT = path.resolve(HERE, '..');
const PORT = +(process.env.PORT || 8787), DB = process.env.DB || 'g_site', ORIGIN = `http://localhost:${PORT}`;
const CONFIRM = process.env.CONFIRM !== '0';
const PSQL = ['-X', '-qAt', '-h', '/var/tmp/glore-pg', '-p', '54329', '-U', 'postgres', '-d', DB];
const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
const unb64 = (s) => JSON.parse(Buffer.from(s, 'base64url').toString());
const mkTok = (claims) => `${b64({ alg: 'HS256', typ: 'JWT' })}.${b64(claims)}.sig`;
const NEWKEYS = process.env.KEYSTYLE === 'new';   // KEYSTYLE=new : clés « sb_publishable_ / sb_secret_ » (pas des JWT), à envoyer dans l'en-tête apikey seulement
const ANON = NEWKEYS ? 'sb_publishable_clef-de-test' : mkTok({ role: 'anon' }), SERVICE = NEWKEYS ? 'sb_secret_clef-de-test' : mkTok({ role: 'service_role' });
class BadJwt extends Error {}
const decode = (t) => { try { return unb64(String(t).split('.')[1]); } catch { return null; } };
const lit = (v) => "'" + String(v).replace(/'/g, "''") + "'";
function sql(text) { return new Promise((res) => { const p = spawn('psql', PSQL); let o = '', e = ''; p.stdout.on('data', (d) => o += d); p.stderr.on('data', (d) => e += d); p.on('close', (c) => res({ code: c, out: o.trim(), err: e })); p.stdin.end('\\set VERBOSITY verbose\n\\set ON_ERROR_STOP on\n' + text); }); }
class PgErr extends Error { constructor(code, msg) { super(msg); this.pg = code; } }
async function run(claims, role, body) {
  const pre = role === 'none' ? '' : `set request.jwt.claims = ${lit(JSON.stringify(claims))}; set role ${role};\n`;
  const r = await sql(pre + body);
  if (r.code !== 0) { const m = /ERROR:\s+(\w{5}):\s+([^\n]*)/.exec(r.err); throw new PgErr(m ? m[1] : 'XX000', m ? m[2] : r.err.slice(0, 300)); }
  return r.out;
}
// ---------- contexte d'appel ----------
function ctx(req) {
  const raw = req.headers.authorization, apikey = req.headers.apikey || '';
  if (!raw) { if (apikey === SERVICE && NEWKEYS) return { role: 'service_role', claims: { role: 'service_role' } }; return { role: 'anon', claims: { role: 'anon' } }; }
  const auth = raw.replace(/^Bearer\s+/i, ''); const c = decode(auth);
  if (!c) throw new BadJwt('JWSError (CompactDecodeError Invalid number of parts: Expected 3 parts; got 1)');   // comme PostgREST : un « Bearer » qui n'est pas un JWT est refusé
  if (c.role === 'anon') return { role: 'anon', claims: { role: 'anon' } };
  if (c.role === 'service_role') return { role: 'service_role', claims: { role: 'service_role' } };
  if (c.exp && c.exp < Date.now() / 1000) return { role: 'anon', claims: { role: 'anon' }, expired: true };
  return { role: 'authenticated', claims: c };
}
// ---------- REST (sous-ensemble de PostgREST) ----------
const COL = /^[a-z_][a-z0-9_]*(->>[a-z_]+)?$/, IDENT = /^[a-z_][a-z0-9_]*$/;
const col = (c) => { if (!COL.test(c)) throw new PgErr('PGRST100', 'colonne invalide ' + c); return c.replace(/->>([a-z_]+)/, "->>'$1'"); };
function cond(c, spec) {
  let neg = false; if (spec.startsWith('not.')) { neg = true; spec = spec.slice(4); }
  const i = spec.indexOf('.'), op = spec.slice(0, i), val = spec.slice(i + 1), cc = col(c); let s;
  const like = (v) => lit(v.replace(/\*/g, '%'));
  switch (op) {
    case 'eq': s = `${cc} = ${lit(val)}`; break; case 'neq': s = `${cc} <> ${lit(val)}`; break; case 'gt': s = `${cc} > ${lit(val)}`; break; case 'gte': s = `${cc} >= ${lit(val)}`; break;
    case 'lt': s = `${cc} < ${lit(val)}`; break; case 'lte': s = `${cc} <= ${lit(val)}`; break; case 'like': s = `${cc} like ${like(val)}`; break; case 'ilike': s = `${cc} ilike ${like(val)}`; break;
    case 'is': s = `${cc} is ${val === 'null' ? 'null' : val === 'true' ? 'true' : 'false'}`; break;
    case 'in': s = `${cc} in (${val.replace(/^\(|\)$/g, '').split(',').map((x) => lit(x.replace(/^"|"$/g, ''))).join(',')})`; break;
    default: throw new PgErr('PGRST100', 'opérateur inconnu ' + op);
  }
  return neg ? `not (${s})` : s;
}
function where(sp) {
  const w = [];
  for (const [k, v] of sp) {
    if (['select', 'order', 'limit', 'offset', 'on_conflict', 'columns'].includes(k)) continue;
    if (k === 'or') { const inner = v.replace(/^\(|\)$/g, '').split(/,(?![^()]*\))/); w.push('(' + inner.map((p) => { const j = p.indexOf('.'); return cond(p.slice(0, j), p.slice(j + 1)); }).join(' or ') + ')'); } else w.push(cond(k, v));
  }
  return w.length ? ' where ' + w.join(' and ') : '';
}
function tail(sp) {
  let s = ''; const o = sp.get('order');
  if (o) s += ' order by ' + o.split(',').map((p) => { const [c, d] = p.split('.'); return col(c) + (d === 'desc' ? ' desc' : ' asc') + ' nulls last'; }).join(',');
  if (sp.get('limit')) s += ' limit ' + parseInt(sp.get('limit'), 10); if (sp.get('offset')) s += ' offset ' + parseInt(sp.get('offset'), 10); return s;
}
const FN = {};
async function fnInfo(name) {
  if (!IDENT.test(name)) throw new PgErr('PGRST202', 'fonction invalide');
  if (FN[name]) return FN[name];
  const out = await sql(`select jsonb_agg(jsonb_build_object('names', p.proargnames, 'types', (select jsonb_agg(format_type(t, null)) from unnest(p.proargtypes) t), 'set', p.proretset, 'ret', format_type(p.prorettype, null))) from pg_proc p where p.proname = ${lit(name)} and p.pronamespace = 'public'::regnamespace`);
  const arr = JSON.parse(out.out || 'null'); if (!arr) throw new PgErr('PGRST202', 'Could not find the function public.' + name); return (FN[name] = arr[0]);
}
async function rest(req, url, c, body) {
  const parts = url.pathname.replace('/rest/v1/', '').split('/'); const sp = url.searchParams;
  if (parts[0] === 'rpc') {
    const info = await fnInfo(parts[1]); const args = body || {}; const names = info.names || [];
    const call = Object.keys(args).map((k) => { if (!IDENT.test(k)) throw new PgErr('PGRST100', 'arg'); const i = names.indexOf(k); if (i < 0) throw new PgErr('PGRST202', 'Could not find the function with parameter ' + k);
      const v = args[k]; return `${k} => ${v === null ? 'null' : lit(typeof v === 'object' ? JSON.stringify(v) : v)}::${info.types[i]}`; }).join(', ');
    const q = info.set ? `select coalesce(jsonb_agg(to_jsonb(r)), '[]') from public.${parts[1]}(${call}) r` : `select to_jsonb(public.${parts[1]}(${call}))`;
    const out = await run(c.claims, c.role, q + ';'); return { status: out === 'null' || out === '' ? 204 : 200, body: out === 'null' ? '' : out };
  }
  const t = parts[0]; if (!IDENT.test(t)) throw new PgErr('PGRST205', 'table invalide');
  const rep = /return=representation/.test(req.headers.prefer || '');
  if (req.method === 'GET') {
    const sel = (sp.get('select') || '*').split(',').map((s) => s === '*' ? '*' : col(s)).join(',');
    const out = await run(c.claims, c.role, `select coalesce(jsonb_agg(to_jsonb(t)), '[]') from (select ${sel} from public.${t}${where(sp)}${tail(sp)}) t;`); return { status: 200, body: out };
  }
  if (req.method === 'POST') {
    const rows = Array.isArray(body) ? body : [body]; const keys = Object.keys(rows[0]).map((k) => { if (!IDENT.test(k)) throw new PgErr('PGRST100', 'col'); return k; });
    const q = `insert into public.${t} (${keys.join(',')}) select ${keys.join(',')} from jsonb_populate_recordset(null::public.${t}, ${lit(JSON.stringify(rows))}::jsonb) ${rep ? 'returning *' : ''}`;
    const out = await run(c.claims, c.role, rep ? `with i as (${q}) select coalesce(jsonb_agg(to_jsonb(i)), '[]') from i;` : q + ';'); return { status: rep ? 201 : 201, body: rep ? out : '' };
  }
  if (req.method === 'PATCH') {
    const keys = Object.keys(body).map((k) => { if (!IDENT.test(k)) throw new PgErr('PGRST100', 'col'); return k; });
    const q = `update public.${t} set (${keys.join(',')}) = (select ${keys.join(',')} from jsonb_populate_record(null::public.${t}, ${lit(JSON.stringify(body))}::jsonb))${where(sp)} returning ${rep ? '*' : '1 as x'}`;
    const out = await run(c.claims, c.role, `with u as (${q}) select coalesce(jsonb_agg(to_jsonb(u)), '[]') from u;`); return { status: rep ? 200 : 204, body: rep ? out : '' };
  }
  if (req.method === 'DELETE') { const out = await run(c.claims, c.role, `with d as (delete from public.${t}${where(sp)} returning 1 as x) select count(*) from d;`); return { status: 204, body: '' }; }
  throw new PgErr('PGRST000', 'méthode');
}
// ---------- Auth (GoTrue simulé) ----------
const USERS = new Map(), REFRESH = new Map(), FACTORS = new Map(), CHAL = new Map();
const hashPw = (p) => crypto.createHash('sha256').update('s' + p).digest('hex');
function session(u, aal = 'aal1') {
  const now = Math.floor(Date.now() / 1000), claims = { sub: u.id, email: u.email, role: 'authenticated', aal, exp: now + 3600, iat: now, app_metadata: {}, user_metadata: u.meta || {} };
  const rt = crypto.randomUUID(); REFRESH.set(rt, { id: u.id, aal });
  return { access_token: mkTok(claims), token_type: 'bearer', expires_in: 3600, refresh_token: rt, user: userJson(u) };
}
const userJson = (u) => ({ id: u.id, email: u.email, email_confirmed_at: u.confirmed ? new Date().toISOString() : null, user_metadata: u.meta || {}, factors: (FACTORS.get(u.id) || []).map((f) => ({ id: f.id, factor_type: 'totp', status: f.verified ? 'verified' : 'unverified', friendly_name: f.name })) });
function totp(secretHex, step = 0) { const ctr = Buffer.alloc(8); ctr.writeBigUInt64BE(BigInt(Math.floor(Date.now() / 30000) + step)); const h = crypto.createHmac('sha1', Buffer.from(secretHex, 'hex')).update(ctr).digest(); const o = h[19] & 15; return String(((h.readUInt32BE(o) & 0x7fffffff) % 1e6)).padStart(6, '0'); }
const B32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'; const base32 = (buf) => { let bits = '', s = ''; for (const b of buf) bits += b.toString(2).padStart(8, '0'); for (let i = 0; i < bits.length; i += 5) s += B32[parseInt(bits.slice(i, i + 5).padEnd(5, '0'), 2)]; return s; };
const authErr = (status, msg, code) => ({ status, body: JSON.stringify({ code: status, error_code: code || 'error', msg, message: msg }) });
async function auth(req, url, body) {
  const p = url.pathname.replace('/auth/v1', ''), cx = ctx(req);
  if (p === '/signup') {
    const email = String(body.email || '').toLowerCase(); if (!/^\S+@\S+\.\S+$/.test(email)) return authErr(422, 'Unable to validate email address: invalid format', 'validation_failed');
    if (String(body.password || '').length < 6) return authErr(422, 'Password should be at least 6 characters.', 'weak_password');
    if (USERS.has(email)) return authErr(422, 'User already registered', 'user_already_exists');
    const meta = body.data || {}; const id = (await run({}, 'none', `insert into auth.users(email, email_confirmed_at, raw_user_meta_data) values (${lit(email)}, ${CONFIRM ? 'now()' : 'null'}, ${lit(JSON.stringify(meta))}::jsonb) returning id;`));
    const u = { id, email, pw: hashPw(body.password), meta, confirmed: CONFIRM }; USERS.set(email, u);
    return { status: 200, body: JSON.stringify(CONFIRM ? session(u) : userJson(u)) };
  }
  if (p === '/token') {
    const g = url.searchParams.get('grant_type');
    if (g === 'password') { const u = USERS.get(String(body.email || '').toLowerCase()); if (!u || u.pw !== hashPw(body.password)) return authErr(400, 'Invalid login credentials', 'invalid_credentials'); if (!u.confirmed) return authErr(400, 'Email not confirmed', 'email_not_confirmed'); return { status: 200, body: JSON.stringify(session(u)) }; }
    if (g === 'refresh_token') { const r = REFRESH.get(body.refresh_token); if (!r) return authErr(400, 'Invalid Refresh Token', 'refresh_token_not_found'); REFRESH.delete(body.refresh_token); const u = [...USERS.values()].find((x) => x.id === r.id); return { status: 200, body: JSON.stringify(session(u, r.aal)) }; }
  }
  if (p === '/logout') return { status: 204, body: '' };
  if (p === '/recover') return { status: 200, body: '{}' };
  { const am = /^\/admin\/users\/([^/]+)$/.exec(p); if (am && req.method === 'DELETE') { if (cx.role !== 'service_role') return authErr(403, 'not_admin', 'not_admin'); for (const [e, u] of USERS) if (u.id === am[1]) USERS.delete(e); await run({}, 'none', `delete from auth.users where id = '${am[1]}';`); return { status: 200, body: '{}' }; } }
  const claims = cx.role === 'authenticated' ? cx.claims : null; if (!claims) return authErr(401, 'invalid JWT', 'bad_jwt');
  const u = [...USERS.values()].find((x) => x.id === claims.sub);
  if (p === '/user') return { status: 200, body: JSON.stringify(userJson(u)) };
  if (p === '/factors' && req.method === 'POST') {
    const sec = crypto.randomBytes(20), f = { id: crypto.randomUUID(), secret: sec.toString('hex'), verified: false, name: body.friendly_name || 'GLORE' }; FACTORS.set(u.id, [...(FACTORS.get(u.id) || []), f]);
    const s32 = base32(sec); return { status: 200, body: JSON.stringify({ id: f.id, type: 'totp', totp: { qr_code: 'data:image/svg+xml;utf-8,<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10"/></svg>', secret: s32, uri: `otpauth://totp/GLORE:${u.email}?secret=${s32}&issuer=GLORE` } }) };
  }
  const m = /^\/factors\/([^/]+)\/(challenge|verify)$/.exec(p);
  if (m) {
    const f = (FACTORS.get(u.id) || []).find((x) => x.id === m[1]); if (!f) return authErr(404, 'factor not found', 'mfa_factor_not_found');
    if (m[2] === 'challenge') { const id = crypto.randomUUID(); CHAL.set(id, f.id); return { status: 200, body: JSON.stringify({ id, expires_at: Math.floor(Date.now() / 1000) + 300 }) }; }
    if (CHAL.get(body.challenge_id) !== f.id) return authErr(400, 'challenge invalid', 'mfa_challenge_expired');
    if (![-1, 0, 1].some((s) => totp(f.secret, s) === String(body.code))) return authErr(400, 'Invalid TOTP code entered', 'mfa_verification_failed');
    f.verified = true; return { status: 200, body: JSON.stringify(session(u, 'aal2')) };
  }
  return authErr(404, 'not found', 'not_found');
}
// ---------- Storage simulé : applique l'INTENTION de 005 (dossier du vendeur, admin pour les preuves). Les vraies règles Storage ne sont PAS testées ici. ----------
const STORE = path.join(HERE, 'data', 'storage'); const SIGNED = new Map();
async function storage(req, url, raw) {
  const p = url.pathname.replace('/storage/v1', ''), cx = ctx(req);
  let m;
  if ((m = /^\/object\/sign\/([^/]+)\/(.+)$/.exec(p)) && req.method === 'POST') { if (cx.role !== 'service_role') return { status: 403, body: '{"message":"service role required"}' }; const tk = crypto.randomUUID(); SIGNED.set(tk, { b: m[1], k: decodeURIComponent(m[2]), exp: Date.now() + 1000 * (JSON.parse(raw.toString() || '{}').expiresIn || 60) }); return { status: 200, body: JSON.stringify({ signedURL: `/object/sign/${m[1]}/${m[2]}?token=${tk}` }) }; }
  if ((m = /^\/object\/sign\/([^/]+)\/(.+)$/.exec(p)) && req.method === 'GET') { const s = SIGNED.get(url.searchParams.get('token')); if (!s || s.exp < Date.now() || s.b !== m[1]) return { status: 400, body: '{"message":"invalid token"}' }; return file(s.b, s.k); }
  if ((m = /^\/object\/public\/([^/]+)\/(.+)$/.exec(p))) { if (m[1] !== 'covers') return { status: 400, body: '{"message":"bucket not public"}' }; return file(m[1], decodeURIComponent(m[2])); }
  if ((m = /^\/object\/([^/]+)\/(.+)$/.exec(p)) && req.method === 'POST') {
    const bucket = m[1], key = decodeURIComponent(m[2]); if (cx.role !== 'authenticated') return { status: 401, body: '{"message":"not authenticated"}' };
    let okp = false; if (bucket === 'payout-proofs') okp = (await run(cx.claims, 'authenticated', 'select app.is_admin();')) === 't'; else if (bucket === 'covers' || bucket === 'product-files') okp = key.startsWith(cx.claims.sub + '/') && (await run(cx.claims, 'authenticated', `select exists(select 1 from public.sellers where id = auth.uid() and status = 'approved');`)) === 't';
    if (!okp) return { status: 403, body: '{"message":"new row violates row-level security policy"}' };
    const f = path.join(STORE, bucket, key); fs.mkdirSync(path.dirname(f), { recursive: true }); fs.writeFileSync(f, raw); return { status: 200, body: JSON.stringify({ Key: `${bucket}/${key}` }) };
  }
  return { status: 404, body: '{}' };
}
function file(b, k) { const f = path.join(STORE, b, k); if (!fs.existsSync(f)) return { status: 404, body: '{"message":"not found"}' }; return { status: 200, body: fs.readFileSync(f), type: 'application/octet-stream' }; }
// ---------- Fonctions Cloudflare Pages (le vrai code de /functions) ----------
const SENT = []; // messages « Telegram » capturés
const ENV = { SUPABASE_URL: ORIGIN, SERVICE_KEY: SERVICE, ANON_KEY: ANON, VISITOR_SALT: 'sel-de-test', CRON_SECRET: 'cron-test', TELEGRAM_TOKEN: 'tg-test', TELEGRAM_CHAT_ID: '42', TELEGRAM_API_BASE: ORIGIN + '/__telegram', GLORE_SANDBOX: process.env.GLORE_SANDBOX || '1', SANDBOX_WEBHOOK_SECRET: 'sbx-secret-de-test' };
async function pagesFn(req, url, raw) {
  const name = url.pathname.replace('/api/', '').replace(/\/$/, ''); let f = path.join(ROOT, 'functions', 'api', name + '.js'); const params = {};
  if (!fs.existsSync(f)) {   // route dynamique Cloudflare : functions/api/<dossier>/[parametre].js
    const dir = path.dirname(f), dyn = fs.existsSync(dir) ? fs.readdirSync(dir).find((x) => /^\[[a-z]+\]\.js$/i.test(x)) : null;
    if (dyn) { f = path.join(dir, dyn); params[dyn.slice(1, -4)] = path.basename(name); }
  }
  if (!fs.existsSync(f)) return { status: 404, body: '{"error":"not found"}' };
  const mod = await import(pathToFileURL(f).href + '?v=' + fs.statSync(f).mtimeMs); const handler = mod['onRequest' + req.method[0] + req.method.slice(1).toLowerCase()] || mod.onRequest;
  if (!handler) return { status: 405, body: '{"error":"method"}' };
  const headers = new Headers(); for (const [k, v] of Object.entries(req.headers)) if (v) headers.set(k, String(v)); headers.set('cf-connecting-ip', headers.get('x-test-ip') || '203.0.113.9');
  const r = new Request(ORIGIN + req.url, { method: req.method, headers, body: ['GET', 'HEAD'].includes(req.method) ? undefined : raw });
  const resp = await handler({ request: r, env: ENV, params }); return { status: resp.status, body: Buffer.from(await resp.arrayBuffer()), type: resp.headers.get('content-type') || 'application/json' };
}
// ---------- Serveur ----------
const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8', '.svg': 'image/svg+xml', '.json': 'application/json', '.png': 'image/png' };
http.createServer(async (req, res) => {
  const chunks = []; for await (const c of req) chunks.push(c); const raw = Buffer.concat(chunks), url = new URL(req.url, ORIGIN);
  const send = (r) => { res.writeHead(r.status, { 'content-type': r.type || 'application/json', 'access-control-allow-origin': '*', 'access-control-allow-headers': '*', 'access-control-allow-methods': '*' }); res.end(r.body); };
  try {
    if (req.method === 'OPTIONS') return send({ status: 204, body: '' });
    const json = () => (raw.length && (req.headers['content-type'] || '').includes('json') ? JSON.parse(raw.toString()) : {});
    if (url.pathname.startsWith('/rest/v1/')) return send(await rest(req, url, ctx(req), json()));
    if (url.pathname.startsWith('/auth/v1/')) return send(await auth(req, url, json()));
    if (url.pathname.startsWith('/storage/v1/')) return send(await storage(req, url, raw));
    if (url.pathname.startsWith('/api/')) return send(await pagesFn(req, url, raw));
    if (url.pathname === '/__telegram/bottg-test/sendMessage') { SENT.push(json()); return send({ status: 200, body: '{"ok":true}' }); }
    if (url.pathname === '/__test/sent') return send({ status: 200, body: JSON.stringify(SENT) });
    if (url.pathname === '/__test/totp') { const u = USERS.get(url.searchParams.get('email')); const f = (FACTORS.get(u.id) || []).slice(-1)[0]; return send({ status: 200, body: JSON.stringify({ code: totp(f.secret) }) }); }
    if (url.pathname === '/__test/reset-users') { USERS.clear(); FACTORS.clear(); return send({ status: 200, body: '{}' }); }
    if (url.pathname === '/js/config.js') return send({ status: 200, type: MIME['.js'], body: `window.GLORE_CONFIG={supabaseUrl:${JSON.stringify(ORIGIN)},anonKey:${JSON.stringify(ANON)},whatsapp:"",apiBase:"/api"};` });
    let f = path.join(ROOT, 'public', url.pathname === '/' ? 'index.html' : url.pathname); if (!f.startsWith(path.join(ROOT, 'public'))) return send({ status: 403, body: '' });
    if (fs.existsSync(f) && fs.statSync(f).isFile()) return send({ status: 200, type: MIME[path.extname(f)] || 'application/octet-stream', body: fs.readFileSync(f) });
    return send({ status: 404, body: 'not found', type: 'text/plain' });
  } catch (e) {
    if (e instanceof BadJwt) return send({ status: 401, body: JSON.stringify({ code: 'PGRST301', message: e.message, details: null, hint: null }) });
    if (e instanceof PgErr) { const code = e.pg; let who = 'anon'; try { who = ctx(req).role; } catch {} const st = code === '42501' ? (who === 'anon' ? 401 : 403) : code.startsWith('23') ? 409 : 400; return send({ status: st, body: JSON.stringify({ code, message: e.message, details: null, hint: null }) }); }
    console.error(e); return send({ status: 500, body: JSON.stringify({ message: String(e) }) });
  }
}).listen(PORT, () => console.log('gateway prête sur ' + ORIGIN + ' (base ' + DB + ')'));
