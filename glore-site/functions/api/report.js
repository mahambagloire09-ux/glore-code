/* POST /api/report : signalement d'un produit (public). Anti-robot : champ piège + limite par contact (appliquée en base). */
import { json, fail, bearer, rpc, whoami, readJson, isUuid, missingEnv } from '../_lib/util.js';
export async function onRequestPost({ request, env }) {
  if (missingEnv(env, ['SUPABASE_URL', 'SERVICE_KEY', 'ANON_KEY']).length) return fail('server_not_configured', 500);
  let b; try { b = await readJson(request, 8000); } catch (e) { return fail(e.message); }
  if (b.website) return json({ ok: true });   // champ piège rempli : on répond « ok » sans rien enregistrer
  if (!isUuid(b.product_id)) return fail('not_found', 404);
  if (!['copyright', 'rules', 'fraud', 'other'].includes(b.type)) return fail('Motif invalide.');
  const desc = String(b.description || '').trim(); if (desc.length < 10 || desc.length > 4000) return fail('Description : 10 à 4000 caractères.');
  const contact = String(b.contact || '').trim().slice(0, 120); if (contact.length < 5) return fail('Indiquez un contact (e-mail ou téléphone).');
  let ev = String(b.evidence || '').trim(); if (ev && !/^https?:\/\/[^\s]{3,480}$/i.test(ev)) return fail('Lien de preuve invalide.'); if (!ev) ev = null;
  const user = bearer(request) ? await whoami(env, bearer(request)) : null;
  try { await rpc(env, 'submit_report', { p_product: b.product_id, p_type: b.type, p_description: desc, p_name: String(b.name || '').trim().slice(0, 80) || null, p_contact: contact, p_evidence: ev, p_reporter: user ? user.id : null }); return json({ ok: true }); }
  catch (e) { return fail(/rate_limited/.test(e.message) ? 'rate_limited' : 'report_failed', /rate_limited/.test(e.message) ? 429 : 400); }
}
