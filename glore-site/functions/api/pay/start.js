/* POST /api/pay/start { order_id, idem, operator?, phone? } : démarre un paiement automatique (utilisateur connecté, propriétaire de la commande).
   La base crée la tentative (idempotent), le serveur demande la référence au prestataire puis l'attache à la tentative. Le montant vient de la base, jamais du navigateur. */
import { json, fail, bearer, rpc, whoami, readJson, isUuid, missingEnv } from '../../_lib/util.js';
import { getAdapter } from '../../_lib/gateway.js';

export async function onRequestPost({ request, env }) {
  if (missingEnv(env, ['SUPABASE_URL', 'SERVICE_KEY', 'ANON_KEY']).length) return fail('server_not_configured', 500);
  const token = bearer(request); const user = await whoami(env, token); if (!user) return fail('not_authenticated', 401);
  let b; try { b = await readJson(request, 4000); } catch (e) { return fail(e.message); }
  if (!isUuid(b.order_id)) return fail('not_found', 404);
  const idem = String(b.idem || ''); if (idem.length < 8 || idem.length > 80) return fail('idempotency_key_required');
  const operator = b.operator ? String(b.operator).slice(0, 40) : null;
  const phone = b.phone ? String(b.phone).replace(/[\s.-]/g, '') : null; if (phone && !/^\+?[0-9]{8,15}$/.test(phone)) return fail('Numéro de téléphone invalide.');
  let att;
  try { att = await rpc(env, 'start_payment', { p_order: b.order_id, p_idem: idem, p_operator: operator }, token); }
  catch (e) { const m = String(e.message || ''); const known = /not_found|invalid_state|payment_method_unavailable|real_payments_locked|sandbox_not_allowed|idempotency_key_required/.exec(m); return fail(known ? known[0] : 'start_failed', known && known[0] === 'not_found' ? 404 : 400); }
  if (att.ok === false) return json(att, 409);
  if (att.provider_reference || att.status !== 'PENDING') return json({ ok: true, attempt: att, replay: true });   // déjà initialisée : rien à refaire chez le prestataire
  const adapter = getAdapter(att.provider);
  if (!adapter) { try { await rpc(env, 'gw_attach_reference', { p_attempt: att.attempt_id, p_reference: null, p_status: 'FAILED', p_failure: 'no_adapter' }); } catch {} return fail('provider_unavailable', 503); }
  let created;
  try { created = await adapter.createPayment(env, { attempt: att, phone, operator }); }
  catch { try { await rpc(env, 'gw_attach_reference', { p_attempt: att.attempt_id, p_reference: null, p_status: 'FAILED', p_failure: 'provider_error' }); } catch {} return fail('provider_error', 502); }
  try { att = await rpc(env, 'gw_attach_reference', { p_attempt: att.attempt_id, p_reference: created.reference, p_status: created.status || 'PENDING', p_failure: created.failure || null }); }
  catch { return fail('attach_failed', 500); }
  return json({ ok: true, attempt: att, instructions: created.instructions || null });
}
