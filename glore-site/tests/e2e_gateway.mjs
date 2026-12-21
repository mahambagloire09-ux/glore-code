// GLORE · test navigateur du paiement automatique en mode TEST (prestataire « sandbox »), sur une base déclarée « staging ».
// ATTENTION : aucun argent réel, aucun vrai prestataire. Ne valide PAS un vrai projet Supabase ni un vrai opérateur.
import { createRequire } from 'module'; const require = createRequire(import.meta.url); const { chromium } = require('/opt/npm-tools/node_modules/playwright');
import crypto from 'crypto'; import { execFileSync } from 'child_process'; import fs from 'fs'; import path from 'path';
const TEST_PW = 'T-' + crypto.randomBytes(10).toString('hex');   // mot de passe aléatoire, base de test jetable
const BASE = 'http://localhost:' + (process.env.PORT || 8787), DBN = process.env.DB || 'g_stage', HERE = path.dirname(new URL(import.meta.url).pathname), SHOTS = path.join(HERE, 'shots'); fs.mkdirSync(SHOTS, { recursive: true });
const db = (q) => execFileSync('psql', ['-X', '-qAt', '-h', '/var/tmp/glore-pg', '-p', '54329', '-U', 'postgres', '-d', DBN, '-c', q]).toString().trim();
let pass = 0, fail = 0; const errors = [];
const ok = (n, c, x = '') => { if (c) { pass++; console.log('  PASS  ' + n); } else { fail++; console.log('  FAIL  ' + n + (x ? '\n        ' + x : '')); } };
const step = async (n, fn) => { try { await fn(); } catch (e) { for (const [k, u] of Object.entries({ S, B, AD })) { try { await u.page.screenshot({ path: SHOTS + '/gfail-' + k + '.png', fullPage: true }); } catch (_) {} } try { console.log('   [debug acheteur] ' + (await B.page.locator('body').innerText()).replace(/\s+/g, ' ').slice(0, 500)); } catch (_) {} fail++; console.log('  FAIL  ' + n + '\n        ' + String(e.message).split('\n').slice(0, 3).join(' | ')); } };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const browser = await chromium.launch();
async function newUser(viewport = { width: 390, height: 800 }) { const ctx = await browser.newContext({ viewport, locale: 'fr-FR' }); const page = await ctx.newPage(); page.on('pageerror', (e) => errors.push('pageerror: ' + e.message)); page.on('console', (m) => { if (m.type() === 'error' && !/Failed to load resource/.test(m.text())) errors.push('console: ' + m.text()); }); await ctx.route(/fonts\.(googleapis|gstatic)\.com/, (r) => r.abort()); return { ctx, page }; }
async function signup(page, name, email) { await page.goto(BASE + '/#connexion'); await page.getByRole('tab', { name: 'Inscription' }).click(); await page.getByPlaceholder('Votre nom').fill(name); await page.locator('input[type=email]').fill(email); await page.locator('input[type=password]').fill(TEST_PW); await page.locator('#cgu').check(); await page.getByRole('button', { name: 'Créer mon compte' }).click(); await page.getByText('Mon compte').first().waitFor({ timeout: 10000 }).catch(() => {}); await sleep(500); }
const tab = (page, n) => page.getByRole('tab', { name: n, exact: true }).click();
const gotoHash = async (page, h) => { await page.evaluate((x) => { location.hash = x; }, h); await sleep(300); };
const claims = (id, aal) => `set request.jwt.claims='{"sub":"${id}","role":"authenticated","aal":"${aal || 'aal1'}"}'; set role authenticated;`;
const uid = (email) => db(`select id from auth.users where email='${email}'`);

console.log('== 1. Comptes et préparation (vendeur, produit publié : fixtures SQL)');
var S, B, AD; S = await newUser(); B = await newUser(); AD = await newUser({ width: 1280, height: 900 });
await step('inscriptions', async () => { await signup(S.page, 'Vendeur Test', 'vendeur@test.local'); await signup(B.page, 'Acheteur Test', 'acheteur@test.local'); await signup(AD.page, 'Admin Test', 'admin@test.local'); ok('3 comptes créés', db('select count(*) from auth.users') === '3'); });
db("insert into user_roles(user_id, role) select id, 'admin' from auth.users where email='admin@test.local'");
const A = uid('admin@test.local'), SE = uid('vendeur@test.local'), BU = uid('acheteur@test.local');
await step('fixtures : vendeur approuvé, produit publié 50 $, commission de test 5 %', async () => {
  db(`${claims(SE)} select public.apply_seller('Boutique Test','boutique-test','{}','CD','Lubumbashi')`);
  db(`${claims(A, 'aal2')} select public.approve_seller('${SE}', true)`);
  db(`${claims(A, 'aal2')} select public.set_commission('global',null,500,500,5000)`);
  const cat = db("select id from categories where slug='ebooks'");
  const prod = db(`${claims(SE)} insert into products(seller_id,category_id,slug,title,description,price,currency,rights_confirmed,affiliate_bps,delivery_type) values ('${SE}','${cat}','ebook-e2e','{"fr":"Ebook E2E"}','{"fr":"d"}',5000,'USD',true,1000,'pdf') returning id`).split('\n')[0];
  db(`${claims(SE)} insert into product_files(product_id,kind,storage_path,file_name,size_bytes) values ('${prod}','storage','${SE}/e2e.pdf','e2e.pdf',1000)`);
  db(`${claims(SE)} select public.submit_product('${prod}')`); db(`${claims(A, 'aal2')} select public.review_product('${prod}', true)`);
  ok('produit publié', db("select status from products where slug='ebook-e2e'") === 'published');
});

console.log('== 2. Nature de la base et bandeau de test');
await step('bandeau « ENVIRONNEMENT DE TEST » visible, nature = staging', async () => {
  await B.page.reload(); await B.page.getByText('ENVIRONNEMENT DE TEST').waitFor(); ok('bandeau de test affiché', true); ok('base déclarée staging', db('select app.database_kind()') === 'staging');
  ok('paiements réels toujours verrouillés', db('select app.real_payments_unlocked()') === 'f');
});

console.log('== 3. Administration : activer le prestataire et le moyen de TEST (double authentification requise)');
await step('admin : MFA puis activation du prestataire sandbox et de son moyen', async () => {
  const p = AD.page; await p.reload(); await gotoHash(p, '#admin'); await p.getByText('Activer la double authentification').waitFor();
  await p.getByRole('button', { name: "Configurer l'authentification" }).click(); await p.locator('code.k').waitFor(); await sleep(300);
  const code = (await (await fetch(BASE + '/__test/totp?email=admin@test.local')).json()).code;
  await p.getByPlaceholder('Code à 6 chiffres').fill(code); await p.getByRole('button', { name: 'Activer' }).click(); await p.getByText('Session sécurisée').waitFor(); ok('admin en aal2', true);
  await tab(p, 'Réglages'); await p.getByText('Prestataires de paiement').waitFor();
  ok('prestataires « prévus » non activables (aucun bouton, mention « non disponible »)', (await p.getByText('Prévu — non disponible').count()) >= 5);
  const row = p.locator('tr', { hasText: 'Test (sandbox)' }); await row.getByRole('button', { name: 'Activer' }).click(); await p.getByText('Mis à jour').first().waitFor();
  ok('prestataire sandbox activé', db("select enabled from payment_providers where code='sandbox'") === 't');
  await p.reload(); await tab(p, 'Réglages'); const item = p.locator('.item', { hasText: 'sandbox_pay' }).first();
  const nm = db("select name->>'fr' from payment_methods where code='sandbox_pay'"); const mi = p.locator('.item', { hasText: nm }).filter({ has: p.getByRole('button', { name: 'Activer ce moyen' }) }).first();
  await mi.getByRole('button', { name: 'Activer ce moyen' }).click(); await p.getByText('Mis à jour').first().waitFor();
  ok('moyen de test activé sans compte de réception (automatique)', db("select enabled from payment_methods where code='sandbox_pay'") === 't');
  ok('un moyen réel reste inactivable (verrou)', db("select count(*) from payment_methods where enabled and environment='live'") === '0');
});

console.log('== 4. Acheteur : devis détaillé puis paiement de TEST');
const B1 = B.page;
await step('devis détaillé avant de commander', async () => {
  await B1.goto(BASE + '/#p-ebook-e2e'); await B1.reload(); await B1.getByText('Récapitulatif').waitFor();
  const t = await B1.locator('.quote').innerText();
  ok('devis : prix, livraison numérique, frais de paiement/conversion, total, devise de règlement', /Prix du produit/.test(t) && /aucun frais/i.test(t) && /Frais de paiement/.test(t) && /Frais de conversion/.test(t) && /Total à payer/.test(t) && /Règlement du vendeur en/.test(t) && /50,00/.test(t), t.replace(/\s+/g, ' '));
  ok('devis : pas de débordement horizontal (mobile)', await B1.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth + 1));
  ok('devis : mention « Paiement de TEST »', /TEST/.test(await B1.locator('.orderbox').innerText()));
  await B1.screenshot({ path: SHOTS + '/g1-devis.png', fullPage: true });
  await B1.getByRole('button', { name: 'Commander' }).click(); await B1.getByText('Payez maintenant').waitFor(); await B1.getByRole('button', { name: 'Payer maintenant' }).waitFor();
  ok('commande créée en attente', db("select status from orders") === 'awaiting_payment');
});
const sim = async (label) => { await B1.getByRole('button', { name: label }).click(); await sleep(700); };
await step('échec du prestataire : message clair, nouvelle tentative possible', async () => {
  await B1.getByRole('button', { name: 'Payer maintenant' }).click(); await B1.getByText('En attente de la confirmation').waitFor(); ok('tentative PENDING', db("select status from payment_attempts") === 'PENDING');
  await sim('Simuler : échec'); await B1.getByText('Le prestataire a refusé le paiement').waitFor(); ok('échec affiché, commande toujours impayée, aucun accès', db("select status from orders") === 'awaiting_payment' && db('select count(*) from downloads') === '0');
});
await step('montant insuffisant : refusé et signalé, aucun accès donné', async () => {
  await B1.getByRole('button', { name: 'Réessayer' }).click(); await B1.getByRole('button', { name: 'Payer maintenant' }).click(); await B1.getByText('En attente de la confirmation').waitFor();
  await sim('Simuler : montant insuffisant'); await B1.getByText('Montant insuffisant').waitFor(); ok('sous-paiement jamais accepté comme payé', db("select status from orders") === 'awaiting_payment' && db("select count(*) from payment_attempts where status='PAID'") === '0');
});
await step('montant excédentaire : non confirmé automatiquement', async () => {
  await B1.getByRole('button', { name: 'Réessayer' }).click(); await B1.getByRole('button', { name: 'Payer maintenant' }).click(); await B1.getByText('En attente de la confirmation').waitFor();
  await sim('Simuler : montant excédentaire'); await B1.getByText('Montant excédentaire').waitFor(); ok('sur-paiement non confirmé automatiquement', db("select status from orders") === 'awaiting_payment');
});
await step('en cours puis succès : commande payée, répartition exacte, accès donné', async () => {
  await B1.getByRole('button', { name: 'Réessayer' }).click(); await B1.getByRole('button', { name: 'Payer maintenant' }).click(); await B1.getByText('En attente de la confirmation').waitFor();
  await sim('Simuler : en cours'); await B1.getByText('Le prestataire vérifie votre paiement').waitFor(); ok('statut PROCESSING', db("select status from payment_attempts order by created_at desc limit 1") === 'PROCESSING');
  await sim('Simuler : paiement réussi'); await B1.getByText('Paiement confirmé').waitFor();
  ok('commande payée', db("select status from orders") === 'paid'); ok('commission GLORE 2,50 $ / vendeur 47,50 $ (frais de test 5 %)', db("select string_agg(party||':'||amount, ',' order by party) from commission_ledger where entry_type='sale'") === 'platform:250,seller:4750');
  ok('accès au produit créé', Number(db('select count(*) from downloads')) >= 1);
  ok('4 tentatives dont 1 payée, une seule « vivante »', db("select count(*) from payment_attempts") === '4' && db("select count(*) from payment_attempts where status='PAID'") === '1');
  await B1.screenshot({ path: SHOTS + '/g2-paye.png', fullPage: true });
});
await step('Mes achats : statut, reçu de TEST', async () => {
  await gotoHash(B1, '#compte'); await tab(B1, 'Achats'); await B1.getByText('Payée').waitFor(); await B1.getByRole('button', { name: 'Reçu' }).click(); await B1.getByText('REÇU DE TEST').waitFor();
  ok('reçu marqué « TEST » avec référence et montant', /50,00/.test(await B1.locator('.receipt').innerText()) && /Réf|Référence/.test(await B1.locator('.receipt').innerText()));
});

console.log('== 5. Webhooks : signature, rejeu');
await step('faux webhook (signature invalide) refusé, rien ne change', async () => {
  const before = db("select status from orders");
  const r = await fetch(BASE + '/api/webhook/sandbox', { method: 'POST', headers: { 'content-type': 'application/json', 'x-glore-timestamp': String(Math.floor(Date.now() / 1000)), 'x-glore-signature': 'deadbeef' }, body: JSON.stringify({ event_id: 'evt-forge-1', reference: 'SBX-INCONNU', status: 'PAID', amount: 5000, currency: 'USD' }) });
  ok('signature invalide : HTTP 401', r.status === 401, 'statut ' + r.status); ok('état inchangé', db("select status from orders") === before);
  ok('le faux appel est journalisé (signature_valid = false)', Number(db("select count(*) from webhook_events where signature_valid=false")) >= 1);
  const r2 = await fetch(BASE + '/api/webhook/inconnu', { method: 'POST', body: '{}' }); ok('prestataire inconnu refusé', [400, 404].includes(r2.status), 'statut ' + r2.status);
});
await step('admin : paiements récents et webhooks visibles', async () => {
  const p = AD.page; await p.reload(); await tab(p, 'Réglages'); await p.getByText('Paiements récents').waitFor();
  const t = await p.locator('section', { hasText: 'Paiements récents' }).innerText(); ok('l\'admin voit les tentatives (Payé, Échec, test)', /payé/i.test(t) && /échec/i.test(t) && /\(test\)/.test(t), t.replace(/\s+/g, ' ').slice(0, 300));
  const w = await p.locator('section', { hasText: 'Webhooks reçus' }).innerText(); ok('l\'admin voit les webhooks (valide / INVALIDE)', /valide/.test(w) && /INVALIDE/.test(w));
  await p.screenshot({ path: SHOTS + '/g3-admin.png', fullPage: true });
});
await step('remboursement : la tentative passe à REFUNDED', async () => {
  const a = AD.page; await tab(a, 'Paiements'); await a.getByText('Commandes payées récentes').waitFor(); await a.locator('input[aria-label="Motif du remboursement"]').first().fill('Test'); await a.getByRole('button', { name: 'Rembourser' }).click();
  await a.getByRole('button', { name: /Confirmer/ }).click().catch(() => {}); await sleep(1200);
  ok('commande remboursée', db("select status from orders") === 'refunded'); ok('tentative REFUNDED', db("select status from payment_attempts where status in ('REFUNDED','PAID')") === 'REFUNDED');
  await B1.reload(); await gotoHash(B1, '#compte'); await tab(B1, 'Achats'); await B1.getByText('Remboursée').first().waitFor(); ok('l\'acheteur voit « Remboursée »', true);
});
ok('aucune erreur JavaScript pendant tout le parcours', errors.length === 0, errors.slice(0, 3).join(' | '));
await browser.close(); console.log(`\nRÉSULTAT : ${pass} réussis, ${fail} échoués`); process.exit(fail ? 1 : 0);
