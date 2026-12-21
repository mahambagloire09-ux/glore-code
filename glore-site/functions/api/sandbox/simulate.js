/* POST /api/sandbox/simulate { attempt_id, outcome } : simulateur de TEST (aucun argent réel).
   Actif seulement si la variable GLORE_SANDBOX vaut « 1 » ET si la base est déclarée « staging ». Passe par le même traitement qu'un vrai webhook signé. */
import { json, fail, bearer, rpc, sb, whoami, readJson, isUuid, missingEnv } from '../../_lib/util.js';
import { hmacHex } from '../../_lib/gateway.js';
import { handleWebhook } from '../webhook/[provider].js';

const OUTCOMES = { success: ['succeeded', null], failure: ['failed', null], underpaid: ['succeeded', 'under'], overpaid: ['succeeded', 'over'], processing: ['pending', null] };
export async function onRequestPost({ request, env }) {
  if (env.GLORE_SANDBOX !== '1') return fail('not_found', 404);
  if (missingEnv(env, ['SUPABASE_URL', 'SERVICE_KEY', 'ANON_KEY', 'SANDBOX_WEBHOOK_SECRET']).length) return fail('server_not_configured', 500);
  const token = bearer(request); const user = await whoami(env, token); if (!user) return fail('not_authenticated', 401);
  let b; try { b = await readJson(request, 2000); } catch (e) { return fail(e.message); }
  if (!isUuid(b.attempt_id) || !OUTCOMES[b.outcome]) return fail('invalid_request');
  let st; try { st = await rpc(env, 'payments_status', {}, token); } catch { return fail('not_found', 404); }
  if (!st || st.database_kind !== 'staging') return fail('not_found', 404);                         // jamais hors projet de test
  const rows = await sb(env, 'GET', '/rest/v1/payment_attempts?id=eq.' + b.attempt_id + '&select=id,status,amount,currency,provider_code,provider_reference', { as: token });   // RLS : seulement ma tentative
  const a = Array.isArray(rows) ? rows[0] : null; if (!a || a.provider_code !== 'sandbox' || !a.provider_reference) return fail('not_found', 404);
  const [tstatus, delta] = OUTCOMES[b.outcome];
  const paid = delta === 'under' ? Math.max(1, Math.floor(a.amount * 0.8)) : delta === 'over' ? a.amount + 1000 : a.amount;
  await sb(env, 'PATCH', '/rest/v1/sandbox_transactions?reference=eq.' + encodeURIComponent(a.provider_reference), { body: { status: tstatus, paid_amount: tstatus === 'succeeded' ? paid : null } });
  const mapped = { succeeded: 'PAID', failed: 'FAILED', pending: 'PROCESSING' }[tstatus];
  const body = JSON.stringify({ event_id: 'sbx-' + crypto.randomUUID(), reference: a.provider_reference, status: mapped });
  const ts = String(Date.now());
  const headers = new Headers({ 'x-glore-timestamp': ts, 'x-glore-signature': await hmacHex(env.SANDBOX_WEBHOOK_SECRET, ts + '.' + body) });
  const r = await handleWebhook(env, 'sandbox', body, headers);
  return json({ ok: true, simulated: b.outcome, webhook: r.body }, 200);
}
