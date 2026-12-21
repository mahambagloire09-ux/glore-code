/* POST /api/delete-account : anonymise le compte (en base, avec ses garde-fous), puis supprime l'identité d'authentification. */
import { json, fail, bearer, rpc, sb, whoami, missingEnv } from '../_lib/util.js';
const WHY = { open_orders: 'une commande est en cours', open_sales: 'une vente est en cours de vérification', open_payouts: 'un versement est en cours', non_zero_balance: 'votre solde n\'est pas à zéro (demandez un versement ou attendez la fin des remboursements)', open_reports: 'un signalement est en cours' };
export async function onRequestPost({ request, env }) {
  if (missingEnv(env, ['SUPABASE_URL', 'SERVICE_KEY', 'ANON_KEY']).length) return fail('server_not_configured', 500);
  const token = bearer(request), user = await whoami(env, token); if (!user) return fail('not_authenticated', 401);
  let r; try { r = await rpc(env, 'delete_account', {}, token); } catch (e) { return fail(e.message || 'delete_failed'); }
  if (!r.ok) return json({ ok: false, error: 'Suppression impossible : ' + (r.reasons || []).map((x) => WHY[x] || x).join(' ; ') + '.' }, 409);
  try { await sb(env, 'DELETE', '/auth/v1/admin/users/' + user.id); } catch (e) { return json({ ok: true, warning: 'auth_user_not_deleted' }); }
  return json({ ok: true });
}
