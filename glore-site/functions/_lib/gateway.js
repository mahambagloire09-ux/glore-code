/* GLORE · passerelle de paiement : adaptateurs indépendants (un fichier de code par prestataire, aucun secret dans la base).
   Interface d'un adaptateur :
     code
     createPayment(env, { attempt, phone, operator }) -> { reference, status: 'PENDING'|'PROCESSING'|'FAILED', instructions?, failure? }
     verifyWebhook(env, rawBody, headers)            -> { valid: boolean, event?: { id, reference, status } }     (signature SEULEMENT)
     confirmWithProvider(env, reference)             -> { status, amount, currency } | null                       (interrogation directe du prestataire)
   Règle : un événement n'est appliqué que si sa signature est valide ET si le prestataire, interrogé directement, confirme le statut et le montant.
   Seul l'adaptateur « sandbox » existe aujourd'hui (simulateur de TEST, refusé par la base hors projet « staging »).
   Les adaptateurs réels (mobile money, cartes, PayPal, crypto…) ne sont PAS écrits : ils exigent un compte marchand approuvé. */
import { sb } from './util.js';

const enc = new TextEncoder();
export async function hmacHex(secret, data) {
  const key = await crypto.subtle.importKey('raw', enc.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return [...new Uint8Array(await crypto.subtle.sign('HMAC', key, enc.encode(data)))].map((x) => x.toString(16).padStart(2, '0')).join('');
}
export function safeEqual(a, b) {   // comparaison à durée constante
  a = String(a || ''); b = String(b || ''); if (a.length !== b.length) return false;
  let d = 0; for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i); return d === 0;
}
const randHex = (n) => [...crypto.getRandomValues(new Uint8Array(n))].map((x) => x.toString(16).padStart(2, '0')).join('');

/* ---------- Adaptateur SANDBOX (TEST uniquement) ---------- */
export const sandbox = {
  code: 'sandbox',
  async createPayment(env, { attempt }) {
    const reference = 'SBX-' + randHex(6).toUpperCase();
    await sb(env, 'POST', '/rest/v1/sandbox_transactions', { body: { reference, attempt_id: attempt.attempt_id, amount: attempt.amount, currency: attempt.currency } });
    return { reference, status: 'PENDING', instructions: { sandbox: true, message: 'Paiement de TEST : aucun argent réel. Choisissez un résultat à simuler.' } };
  },
  async verifyWebhook(env, rawBody, headers) {
    const secret = env.SANDBOX_WEBHOOK_SECRET; if (!secret) return { valid: false };
    const ts = headers.get('x-glore-timestamp') || '', sig = headers.get('x-glore-signature') || '';
    if (!/^\d{10,13}$/.test(ts) || Math.abs(Date.now() - Number(ts)) > 5 * 60 * 1000) return { valid: false };   // anti-rejeu : 5 minutes
    if (!safeEqual(await hmacHex(secret, ts + '.' + rawBody), sig)) return { valid: false };
    let e; try { e = JSON.parse(rawBody); } catch { return { valid: false }; }
    if (!e || typeof e.event_id !== 'string' || typeof e.reference !== 'string' || typeof e.status !== 'string') return { valid: false };
    return { valid: true, event: { id: e.event_id, reference: e.reference, status: e.status } };
  },
  async confirmWithProvider(env, reference) {
    const rows = await sb(env, 'GET', '/rest/v1/sandbox_transactions?reference=eq.' + encodeURIComponent(reference) + '&select=status,amount,currency,paid_amount');
    const t = Array.isArray(rows) ? rows[0] : null; if (!t) return null;
    if (t.status === 'succeeded') return { status: 'PAID', amount: Number(t.paid_amount), currency: t.currency };
    if (t.status === 'failed') return { status: 'FAILED', amount: null, currency: null };
    if (t.status === 'pending') return { status: 'PROCESSING', amount: null, currency: null };   // le prestataire a bien reçu le paiement et le traite encore
    if (t.status === 'expired') return { status: 'EXPIRED', amount: null, currency: null };
    return { status: 'PENDING', amount: null, currency: null };
  },
};

export const ADAPTERS = { sandbox };
export const getAdapter = (code) => ADAPTERS[code] || null;
