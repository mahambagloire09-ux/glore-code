/* POST /api/cron (en-tête x-cron-secret) : expiration des commandes, rétention, vérification des journaux, envoi des alertes Telegram de l'administrateur.
   À appeler toutes les heures par un planificateur gratuit (GitHub Actions « schedule » ou cron-job.org). */
import { json, fail, rpc, sb, missingEnv } from '../_lib/util.js';
const LABEL = { seller_applied: 'Nouvelle demande vendeur', product_submitted: 'Produit à examiner', revision_submitted: 'Modification de produit à examiner', payment_submitted: 'Paiement à vérifier', payout_requested: 'Demande de versement', report_received: 'Nouveau signalement' };
async function tg(env, text) {
  const base = env.TELEGRAM_API_BASE || 'https://api.telegram.org';
  const r = await fetch(base + '/bot' + env.TELEGRAM_TOKEN + '/sendMessage', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ chat_id: env.TELEGRAM_CHAT_ID, text }) });
  if (!r.ok) throw new Error('telegram_' + r.status);
}
export async function onRequestPost({ request, env }) {
  if (missingEnv(env, ['SUPABASE_URL', 'SERVICE_KEY', 'CRON_SECRET']).length) return fail('server_not_configured', 500);
  if ((request.headers.get('x-cron-secret') || '') !== env.CRON_SECRET) return fail('forbidden', 403);
  const out = { expired: null, retention: null, chains: null, sent: 0, failed: 0 };
  try { out.expired = await rpc(env, 'expire_orders'); } catch (e) { out.expired = 'erreur'; }
  const url = new URL(request.url);
  if (url.searchParams.get('daily') === '1') {
    try { out.retention = await rpc(env, 'run_retention'); } catch (e) { out.retention = 'erreur'; }
    try { const c = await rpc(env, 'verify_chains'); out.chains = c.every((x) => x.ok) ? 'ok' : 'ALTÉRÉ'; if (out.chains !== 'ok' && env.TELEGRAM_TOKEN) await tg(env, 'ALERTE GLORE : un journal inaltérable ne correspond plus à son empreinte : ' + c.filter((x) => !x.ok).map((x) => x.tbl).join(', ')).catch(() => {}); } catch (e) { out.chains = 'erreur'; }
  }
  if (env.TELEGRAM_TOKEN && env.TELEGRAM_CHAT_ID) {
    let rows = []; try { rows = await sb(env, 'GET', '/rest/v1/notification_outbox?status=eq.pending&channel=eq.telegram&order=created_at.asc&limit=20&select=id,payload,attempts'); } catch (e) { rows = []; }
    for (const m of rows) {
      const t = m.payload && m.payload.type; const text = 'GLORE · ' + (LABEL[t] || 'Notification') + (m.payload && m.payload.order_ref ? ' (' + m.payload.order_ref + ')' : '');   // aucun nom ni contact dans le message
      try { await tg(env, text); await sb(env, 'PATCH', '/rest/v1/notification_outbox?id=eq.' + m.id, { body: { status: 'sent', attempts: m.attempts + 1 } }); out.sent++; }
      catch (e) { await sb(env, 'PATCH', '/rest/v1/notification_outbox?id=eq.' + m.id, { body: { status: m.attempts + 1 >= 5 ? 'failed' : 'pending', attempts: m.attempts + 1 } }).catch(() => {}); out.failed++; }
    }
  }
  return json(out);
}
