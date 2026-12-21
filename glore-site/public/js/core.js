/* GLORE · noyau : outils, langue, client API, session. Aucune donnée d'exemple. */
var GL = window.GL = { cfg: window.GLORE_CONFIG || {}, S: { session: null, profile: null, roles: [], seller: null, affiliate: null, currencies: {}, categories: [], methods: [] }, views: {} };

/* ---------- outils ---------- */
function $(id) { return document.getElementById(id); }
function h(tag, attrs, kids) {
  var e = document.createElement(tag), k, v; attrs = attrs || {};
  for (k in attrs) { v = attrs[k]; if (v === null || v === undefined || v === false) continue;
    if (k === "class") e.className = v; else if (k === "text") e.textContent = v; else if (k === "value") e.value = v;
    else if (k.slice(0, 2) === "on") e.addEventListener(k.slice(2), v); else e.setAttribute(k, v === true ? "" : v); }
  (kids || []).forEach(function (c) { if (c === null || c === undefined || c === false) return; if (Array.isArray(c)) c.forEach(function (x) { if (x) e.appendChild(typeof x === "string" ? document.createTextNode(x) : x); }); else e.appendChild(typeof c === "string" ? document.createTextNode(c) : c); });
  return e;
}
function clear(n) { while (n.firstChild) n.removeChild(n.firstChild); return n; }
function norm(s) { return String(s || "").toLowerCase().normalize("NFD").replace(/[̀-ͯ]/g, ""); }
function slugify(s) { return norm(s).replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 60); }
function safeImg(src) { return typeof src === "string" && /^data:image\/(jpeg|png|webp);base64,[A-Za-z0-9+\/=]+$/.test(src) ? src : ""; }
function uid8() { var a = new Uint8Array(12); (window.crypto || {}).getRandomValues ? crypto.getRandomValues(a) : a.forEach(function (_, i) { a[i] = Math.floor(Math.random() * 256); }); return Array.prototype.map.call(a, function (b) { return b.toString(16).padStart(2, "0"); }).join(""); }
function store(k, v) { try { if (v === undefined) return JSON.parse(localStorage.getItem(k)); if (v === null) localStorage.removeItem(k); else localStorage.setItem(k, JSON.stringify(v)); } catch (e) { return null; } }

/* ---------- langue : la clé est le texte français ; une traduction absente s'affiche en français ---------- */
var LANGS = [{ code: "fr", pret: true }, { code: "en", pret: false }];
var I18N = { en: {} };  /* anglais : ajouter "Texte français": "English text" puis passer pret à true */
var LANG = "fr";
function t(s, vars) { var r = (I18N[LANG] && I18N[LANG][s]) || s; if (vars) for (var n in vars) r = r.split("{" + n + "}").join(vars[n]); return r; }
function money(minor, cur) {
  if (minor === null || minor === undefined || isNaN(minor)) return "—";
  var c = GL.S.currencies[cur], u = c ? c.minor_unit : 2, v = Number(minor) / Math.pow(10, u);
  try { return new Intl.NumberFormat("fr-FR", { style: "currency", currency: cur, minimumFractionDigits: u, maximumFractionDigits: u }).format(v); } catch (e) { return v.toFixed(u) + " " + cur; }
}
function toMinor(str, cur) { var c = GL.S.currencies[cur], u = c ? c.minor_unit : 2, n = parseFloat(String(str).replace(",", ".")); return isFinite(n) ? Math.round(n * Math.pow(10, u)) : NaN; }
function fromMinor(minor, cur) { var c = GL.S.currencies[cur], u = c ? c.minor_unit : 2; return (Number(minor) / Math.pow(10, u)).toString(); }
function pct(bps) { return (bps / 100).toLocaleString("fr-FR", { maximumFractionDigits: 2 }) + " %"; }
function dt(s) { if (!s) return "—"; try { return new Date(s).toLocaleString("fr-FR", { dateStyle: "medium", timeStyle: "short" }); } catch (e) { return s; } }
function dd(s) { if (!s) return "—"; try { return new Date(s).toLocaleDateString("fr-FR", { dateStyle: "medium" }); } catch (e) { return s; } }
var SELLER_COLS = "id,slug,shop_name,bio,logo_path,country,city,status,created_at", ACCT_COLS = "id,method_id,operator,account_number,holder_name,active";  // seules colonnes lisibles (jamais les coordonnées de versement)
function loc(j) { if (!j) return ""; if (typeof j === "string") return j; return j.fr || j.en || Object.values(j)[0] || ""; }

/* ---------- statuts d'un paiement (tentative) ---------- */
var PAYST = { PENDING: ["En attente de paiement", "warn"], PROCESSING: ["Vérification en cours", "warn"], PAID: ["Payé", "ok"], FAILED: ["Échec", "bad"], EXPIRED: ["Expiré", "bad"], CANCELLED: ["Annulé", ""], REFUNDED: ["Remboursé", ""], PARTIALLY_REFUNDED: ["Partiellement remboursé", ""] };
var FAILMSG = { underpaid: "Montant insuffisant : le paiement reçu est inférieur au montant demandé. Contactez le support.", overpaid: "Montant excédentaire : contactez le support pour le remboursement de la différence.", amount_mismatch: "Montant ou devise différents de la commande : contactez le support.", provider_failed: "Le prestataire a refusé le paiement.", provider_error: "Le prestataire est indisponible.", no_adapter: "Ce moyen de paiement n'est pas encore opérationnel." };
function pbadge(s) { var v = PAYST[s] || [s, ""]; return h("span", { class: "st " + v[1], text: v[0] }); }

/* ---------- messages d'erreur lisibles ---------- */
var ERR = {
  not_authenticated: "Connectez-vous pour continuer.", account_not_active: "Votre compte n'est pas actif.", admin_required: "Action réservée à l'administrateur connecté avec la double authentification.",
  service_required: "Action réservée au serveur.", email_not_confirmed: "Confirmez d'abord votre adresse e-mail.", sandbox_not_allowed: "Le paiement de TEST n'existe que sur le projet de test.", provider_not_enabled: "Activez d'abord le prestataire de ce moyen de paiement.", provider_unavailable: "Le prestataire de paiement est indisponible pour le moment.", provider_error: "Le prestataire de paiement n'a pas répondu. Réessayez.", start_failed: "Impossible de démarrer le paiement.", attach_failed: "Paiement non initialisé. Réessayez.", real_payments_locked: "Les paiements réels sont verrouillés : ils s'ouvrent seulement après validation des tests sur le vrai projet.", launch_gate_locked: "Le verrou de lancement ne peut être modifié que par le propriétaire de la base.", seller_not_approved: "Votre compte vendeur n'est pas encore validé.",
  rights_not_confirmed: "Confirmez que vous avez le droit de vendre ce produit.", no_file: "Ajoutez d'abord un fichier ou un lien de livraison.", commission_not_configured: "Les commissions ne sont pas encore configurées par l'administrateur.",
  affiliate_bps_out_of_bounds: "La part affilié est en dehors des limites fixées par Glore.", invalid_state: "Cette action n'est plus possible dans l'état actuel.", own_product: "Vous ne pouvez pas acheter votre propre produit.",
  product_unavailable: "Ce produit n'est plus disponible.", payment_method_unavailable: "Ce moyen de paiement n'est pas disponible pour cette devise.", payment_account_missing: "Aucun compte de réception n'est configuré pour ce moyen de paiement.",
  exchange_rate_missing: "Le taux de change n'est pas disponible.", rate_limited: "Trop de tentatives. Réessayez plus tard.", idempotency_conflict: "Cette demande existe déjà avec d'autres données.", invalid_promo: "Ce code promo n'est pas valable pour ce produit.",
  self_affiliation: "Vous ne pouvez pas utiliser votre propre code affilié.", discount_not_allowed: "Cette réduction n'est pas autorisée.", discount_above_affiliate_cap: "La réduction dépasse le plafond autorisé pour un code affilié.",
  provider_ref_already_used: "Cette référence de transaction a déjà été utilisée.", invalid_reference: "Référence de transaction trop courte.", order_expired: "Cette commande a expiré.", insufficient_available_balance: "Solde disponible insuffisant.",
  payout_destination_missing: "Renseignez d'abord vos coordonnées de versement.", not_a_beneficiary: "Ce compte ne peut pas recevoir de versement.", reference_and_proof_required: "La référence et la preuve de paiement sont obligatoires.",
  invalid_refund_amount: "Montant de remboursement invalide.", platform_bps_above_guard: "Cette commission dépasse le plafond de sécurité.", payment_not_confirmed: "Le paiement n'est pas encore confirmé.", access_revoked: "L'accès à ce produit a été retiré.",
  download_limit_reached: "Limite de téléchargements atteinte.", access_expired: "L'accès a expiré.", purchase_not_verified: "Avis possible seulement après un achat confirmé.", already_reviewed: "Vous avez déjà noté cet achat.", not_found: "Introuvable.",
  invalid_amount: "Montant invalide.", invalid_party: "Bénéficiaire invalide.", invalid_status: "Statut invalide.", invalid_owner: "Type de code invalide.", scope_not_allowed: "Portée du code non autorisée.", not_your_product: "Ce produit n'est pas le vôtre.",
  not_an_affiliate: "Vous n'êtes pas affilié.", invalid_visitor: "Visiteur invalide.", no_submitted_payment: "Aucun paiement déclaré pour cette commande.", amount_mismatch: "Le montant déclaré ne correspond pas.", idempotency_key_required: "Clé de protection manquante.",
  blocked: "Action impossible pour ce compte.", preview_same_currency_only: "Aperçu possible seulement dans la devise du produit.", published_product_requires_revision: "Un produit publié se modifie par une demande de révision.",
  invalid_order_transition: "Changement de statut impossible.", invalid_product_transition: "Changement de statut impossible.", paid_requires_reference_and_proof: "La référence et la preuve sont obligatoires pour marquer payé."
};
function errMsg(e) {
  if (!e) return "Une erreur est survenue.";
  var m = String(e.message || e), k = (/^[a-z_]+/.exec(m) || [""])[0];
  if (ERR[k]) return ERR[k];
  if (/invalid login credentials/i.test(m)) return "E-mail ou mot de passe incorrect.";
  if (/already registered|user_already_exists/i.test(m + (e.code || ""))) return "Un compte existe déjà avec cet e-mail.";
  if (/email not confirmed/i.test(m)) return "Confirmez d'abord votre adresse e-mail (lien reçu par e-mail).";
  if (/weak_password|at least 6/i.test(m + (e.code || ""))) return "Mot de passe trop court (6 caractères minimum).";
  if (/invalid format|validate email/i.test(m)) return "Adresse e-mail invalide.";
  if (/invalid totp|mfa_verification_failed/i.test(m + (e.code || ""))) return "Code incorrect. Réessayez avec le code actuel de votre application.";
  if (/row-level security|permission denied|42501/.test(m + (e.code || ""))) return "Accès refusé.";
  if (e.code === "23505" || /duplicate key/.test(m)) return "Cette valeur existe déjà.";
  if (e.code === "23514" || /check constraint|violates check/.test(m)) return "Une valeur ne respecte pas les règles (vérifiez les champs).";
  if (e.code === "23503") return "Cet élément est lié à d'autres données.";
  if (e.network) return "Connexion impossible. Vérifiez votre réseau.";
  return "Une erreur est survenue : " + m.slice(0, 160);
}

/* ---------- messages à l'écran ---------- */
function toast(msg, kind) {
  var box = $("toasts"); if (!box) return; var n = h("div", { class: "toast" + (kind ? " " + kind : ""), role: kind === "bad" ? "alert" : "status", text: msg }); box.appendChild(n);
  setTimeout(function () { if (n.parentNode) n.parentNode.removeChild(n); }, kind === "bad" ? 7000 : 3800);
}
function busy(btn, fn) {  // désactive le bouton pendant l'action ; affiche l'erreur en français
  return function (ev) { if (ev && ev.preventDefault) ev.preventDefault(); if (btn.disabled) return; btn.disabled = true;
    Promise.resolve().then(fn).catch(function (e) { toast(errMsg(e), "bad"); }).then(function () { btn.disabled = false; }); };
}

/* ---------- client API (Supabase : Auth, REST, fonctions SQL, Stockage) ---------- */
function ApiError(msg, code, status) { var e = new Error(msg); e.code = code; e.status = status; return e; }
var API = {
  configured: function () { return !!(GL.cfg.supabaseUrl && GL.cfg.anonKey); },
  ok: function () { return API.configured() || !!window.GLORE_PREVIEW; },   /* aperçu : pages visibles, lectures vides, aucune écriture */
  claims: function () { var s = GL.S.session; if (!s) return {}; try { return JSON.parse(atob(s.access_token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/"))); } catch (e) { return {}; } },
  aal: function () { return API.claims().aal || "aal1"; },
  _h: function (extra) {  /* nouvelles clés Supabase (sb_publishable_…) : uniquement dans « apikey », jamais dans « Authorization » (ce ne sont pas des JWT) */
    var s = GL.S.session, o = { apikey: GL.cfg.anonKey }, k;
    if (s) o.Authorization = "Bearer " + s.access_token; else if (/^eyJ/.test(GL.cfg.anonKey || "")) o.Authorization = "Bearer " + GL.cfg.anonKey;
    for (k in (extra || {})) o[k] = extra[k]; return o;
  },
  _raw: function (method, path, headers, body) {
    if (window.GLORE_PREVIEW) return (method === "GET" && path.indexOf("/rest/v1/") === 0) ? Promise.resolve([]) : Promise.reject(ApiError("Aperçu : la base n'est pas connectée, rien n'est enregistré.", "preview", 0));
    return fetch(GL.cfg.supabaseUrl + path, { method: method, headers: headers, body: body }).catch(function () { var e = ApiError("Réseau indisponible", "network", 0); e.network = true; throw e; }).then(function (r) {
      return r.text().then(function (tx) { var j = null; if (tx) { try { j = JSON.parse(tx); } catch (e) { j = tx; } }
        if (!r.ok) throw ApiError((j && (j.message || j.msg || j.error_description || j.error)) || ("Erreur " + r.status), (j && (j.code || j.error_code)) || "", r.status);
        return j; }); });
  },
  fresh: function () {  // renouvelle le jeton s'il expire dans moins d'une minute
    var s = GL.S.session; if (!s || !s.refresh_token) return Promise.resolve();
    if (s.expires_at - Date.now() / 1000 > 60) return Promise.resolve();
    if (!API._rf) API._rf = API._raw("POST", "/auth/v1/token?grant_type=refresh_token", { apikey: GL.cfg.anonKey, "Content-Type": "application/json" }, JSON.stringify({ refresh_token: s.refresh_token }))
      .then(function (r) { API.setSession(r); }, function () { API.setSession(null); }).then(function () { API._rf = null; });
    return API._rf;
  },
  setSession: function (r) {
    if (r && r.access_token) { GL.S.session = { access_token: r.access_token, refresh_token: r.refresh_token, expires_at: Math.floor(Date.now() / 1000) + (r.expires_in || 3600), user: r.user }; store("glore-session", GL.S.session); }
    else { GL.S.session = null; store("glore-session", null); }
  },
  call: function (method, path, body, extra) { return API.fresh().then(function () { return API._raw(method, path, API._h(Object.assign({ "Content-Type": "application/json" }, extra)), body === undefined ? undefined : JSON.stringify(body)); }); },
  /* Auth */
  signUp: function (email, password, name) { return API._raw("POST", "/auth/v1/signup", { apikey: GL.cfg.anonKey, "Content-Type": "application/json" }, JSON.stringify({ email: email, password: password, data: { name: name } })).then(function (r) { if (r && r.access_token) API.setSession(r); return r; }); },
  signIn: function (email, password) { return API._raw("POST", "/auth/v1/token?grant_type=password", { apikey: GL.cfg.anonKey, "Content-Type": "application/json" }, JSON.stringify({ email: email, password: password })).then(function (r) { API.setSession(r); return r; }); },
  signOut: function () { var p = GL.S.session ? API.call("POST", "/auth/v1/logout").catch(function () {}) : Promise.resolve(); API.setSession(null); return p; },
  recover: function (email) { return API._raw("POST", "/auth/v1/recover", { apikey: GL.cfg.anonKey, "Content-Type": "application/json" }, JSON.stringify({ email: email })); },
  user: function () { return API.call("GET", "/auth/v1/user"); },
  mfaEnroll: function () { return API.call("POST", "/auth/v1/factors", { factor_type: "totp", friendly_name: "GLORE-" + Date.now().toString(36), issuer: "GLORE" }); },
  mfaVerify: function (factorId, code) { return API.call("POST", "/auth/v1/factors/" + factorId + "/challenge", {}).then(function (c) { return API.call("POST", "/auth/v1/factors/" + factorId + "/verify", { challenge_id: c.id, code: code }); }).then(function (r) { API.setSession(r); return r; }); },
  /* Données (REST). filters : { colonne: "eq.valeur" } ; or : "(a.eq.1,b.ilike.*x*)" */
  select: function (table, o) { o = o || {}; var q = ["select=" + encodeURIComponent(o.select || "*")], k;
    for (k in (o.filters || {})) q.push(encodeURIComponent(k) + "=" + encodeURIComponent(o.filters[k]));
    if (o.or) q.push("or=" + encodeURIComponent(o.or)); if (o.order) q.push("order=" + encodeURIComponent(o.order)); if (o.limit) q.push("limit=" + o.limit);
    return API.call("GET", "/rest/v1/" + table + "?" + q.join("&")); },
  one: function (table, o) { o = o || {}; o.limit = 1; return API.select(table, o).then(function (r) { return r && r[0] || null; }); },
  insert: function (table, row, rep) { return API.call("POST", "/rest/v1/" + table, row, rep ? { Prefer: "return=representation" } : {}).then(function (r) { return rep ? (r && r[0]) : null; }); },
  update: function (table, filters, row, rep) { var q = [], k; for (k in filters) q.push(encodeURIComponent(k) + "=" + encodeURIComponent(filters[k])); return API.call("PATCH", "/rest/v1/" + table + "?" + q.join("&"), row, rep ? { Prefer: "return=representation" } : {}); },
  del: function (table, filters) { var q = [], k; for (k in filters) q.push(encodeURIComponent(k) + "=" + encodeURIComponent(filters[k])); return API.call("DELETE", "/rest/v1/" + table + "?" + q.join("&")); },
  rpc: function (name, args) { return API.call("POST", "/rest/v1/rpc/" + name, args || {}); },
  upload: function (bucket, path, file) { return API.fresh().then(function () { return API._raw("POST", "/storage/v1/object/" + bucket + "/" + path.split("/").map(encodeURIComponent).join("/"), API._h({ "Content-Type": file.type || "application/octet-stream", "x-upsert": "false" }), file); }); },
  publicUrl: function (bucket, path) { return GL.cfg.supabaseUrl + "/storage/v1/object/public/" + bucket + "/" + path.split("/").map(encodeURIComponent).join("/"); },
  /* Fonctions serveur (Cloudflare Pages Functions : /api/...) */
  fn: function (name, body) { if (window.GLORE_PREVIEW) return Promise.reject(ApiError("Aperçu : la base n'est pas connectée, rien n'est enregistré.", "preview", 0)); return API.fresh().then(function () { return fetch((GL.cfg.apiBase || "/api") + "/" + name, { method: "POST", headers: { "Content-Type": "application/json", Authorization: "Bearer " + (GL.S.session ? GL.S.session.access_token : "") }, body: JSON.stringify(body || {}) }); })
    .catch(function () { var e = ApiError("Réseau indisponible", "network", 0); e.network = true; throw e; })
    .then(function (r) { return r.json().catch(function () { return {}; }).then(function (j) { if (!r.ok) throw ApiError(j.error || j.message || ("Erreur " + r.status), j.code || "", r.status); return j; }); }); }
};

/* ---------- session et profil ---------- */
function loadSession() { var s = store("glore-session"); if (s && s.access_token) GL.S.session = s; }
function loadMe() {
  var S = GL.S;
  if (!S.session) { S.profile = null; S.roles = []; S.seller = null; S.affiliate = null; return Promise.resolve(); }
  var id = API.claims().sub;
  return Promise.all([API.one("profiles", { filters: { id: "eq." + id } }), API.select("user_roles", { filters: { user_id: "eq." + id } }), API.one("v_my_seller"), API.one("v_my_affiliate")])
    .then(function (r) { S.profile = r[0]; S.roles = (r[1] || []).map(function (x) { return x.role; }); S.seller = r[2]; S.affiliate = r[3]; })
    .then(function () { return API.rpc("payments_status").then(function (g) { S.dbKind = g && g.database_kind; }).catch(function () {}); })   /* nature de la base : production ou projet de test */
    .then(envBanner)   /* on remplace d'un bloc : jamais d'état vide visible pendant le rechargement */
    .catch(function (e) { if (e.status === 401) { API.setSession(null); S.profile = null; S.roles = []; S.seller = null; S.affiliate = null; } });
}
function envBanner() {   /* bandeau permanent sur le projet de test : aucun paiement réel */
  var el = document.getElementById("envbanner");
  if (!el) { el = document.createElement("div"); el.id = "envbanner"; el.className = "banner"; document.body.insertBefore(el, document.body.firstChild); }
  el.textContent = "ENVIRONNEMENT DE TEST — aucun paiement réel, aucune donnée réelle."; el.hidden = GL.S.dbKind !== "staging";
}
function isAdmin() { return GL.S.roles.indexOf("admin") >= 0; }
var SEED_CATS = [["ebooks", "Ebooks"], ["formations", "Formations en ligne"], ["coaching", "Coaching"], ["templates", "Modèles et templates"], ["licences", "Licences et logiciels"], ["packs", "Packs"]];
function loadRefs() {
  if (window.GLORE_PREVIEW) { ["USD", "CDF", "EUR"].forEach(function (c) { GL.S.currencies[c] = { code: c, minor_unit: 2 }; }); GL.S.categories = SEED_CATS.map(function (x, i) { return { id: "seed-" + x[0], slug: x[0], name: { fr: x[1] }, sort: i }; }); return Promise.resolve(); }  // catalogues publics : devises, catégories, moyens de paiement
  return Promise.all([API.select("currencies", { filters: { active: "is.true" } }), API.select("categories", { filters: { active: "is.true" }, order: "sort.asc" }), API.select("payment_methods", { order: "created_at.asc" })])
    .then(function (r) { r[0].forEach(function (c) { GL.S.currencies[c.code] = c; }); GL.S.categories = r[1]; GL.S.methods = r[2]; });
}
function catName(id) { var c = GL.S.categories.filter(function (x) { return x.id === id; })[0]; return c ? loc(c.name) : ""; }
function catBySlug(s) { return GL.S.categories.filter(function (x) { return x.slug === s; })[0]; }
