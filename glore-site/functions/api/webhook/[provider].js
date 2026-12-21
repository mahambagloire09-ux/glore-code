/* POST /api/webhook/<prestataire> : réception des notifications de paiement.
   1) signature vérifiée par l'adaptateur ; 2) le prestataire est interrogé directement (on ne croit pas le corps du message) ;
   3) la base applique l'événement (idempotent, rejouable) et le journalise. Réponses : 200 traité/déjà traité, 401 signature invalide, 202 à renvoyer plus tard. */
import { json, fail, rpc, missingEnv } from '../../_lib/util.js';
import { getAdapter } from '../../_lib/gateway.js';

export async function handleWebhook(env, providerCode, rawBody, headers) {
  const adapter = getAdapter(providerCode); if (!adapter) return { status: 404, body: { error: 'unknown_provider' } };
  const v = await adapter.verifyWebhook(env, rawBody, headers);
  if (!v.valid) {   // journalisé, sans effet
    try { await rpc(env, 'gw_apply_event', { p_provider: providerCode, p_event_id: 'x', p_signature_valid: false, p_payload: null, p_reference: null, p_status: 'FAILED', p_amount: null, p_currency: null }); } catch {}
    return { status: 401, body: { error: 'bad_signature' } };
  }
  let truth; try { truth = await adapter.confirmWithProvider(env, v.event.reference); } catch { truth = null; }
  if (!truth) return { status: 202, body: { ok: false, outcome: 'provider_unreachable' } };                 // le prestataire doit renvoyer l'événement
  if (!['PROCESSING', 'PAID', 'FAILED', 'EXPIRED', 'CANCELLED'].includes(truth.status)) return { status: 202, body: { ok: false, outcome: 'not_confirmed_by_provider' } };
  let payload; try { payload = JSON.parse(rawBody); } catch { payload = null; }
  try {
    const r = await rpc(env, 'gw_apply_event', { p_provider: providerCode, p_event_id: v.event.id, p_signature_valid: true, p_payload: payload,
      p_reference: v.event.reference, p_status: truth.status, p_amount: truth.amount, p_currency: truth.currency });
    return { status: r && r.outcome === 'unknown_reference' ? 202 : 200, body: r };
  } catch (e) { return { status: 500, body: { error: 'apply_failed' } }; }
}

export async function onRequestPost({ request, env, params }) {
  if (missingEnv(env, ['SUPABASE_URL', 'SERVICE_KEY']).length) return fail('server_not_configured', 500);
  const raw = await request.text(); if (raw.length > 20000) return fail('too_large', 413);
  const r = await handleWebhook(env, String(params.provider || ''), raw, request.headers);
  return json(r.body, r.status);
}
