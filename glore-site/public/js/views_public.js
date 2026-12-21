/* GLORE · pages publiques : accueil, catalogue, produit, boutique, signalement, connexion, conditions */
var V = GL.views;
var cache = { sellers: {} };
function pubFilter(f) { f = f || {}; if (GL.S.session) f.status = "eq.published"; return f; }  /* visiteur : la base ne montre déjà que les produits publiés ; filtrer sur « status » lui est interdit */
var PROD_COLS = "id,category_id,seller_id,slug,title,description,price,currency,cover_path,language,delivery_type,published_at,created_at";  // colonnes visibles par un visiteur non connecté

function loadSellers(ids) {
  var need = ids.filter(function (i) { return i && !cache.sellers[i]; }).filter(function (v, i, a) { return a.indexOf(v) === i; });
  if (!need.length) return Promise.resolve();
  return API.select("sellers", { select: "id,slug,shop_name,bio,logo_path,country,city,status", filters: { id: "in.(" + need.join(",") + ")" } }).then(function (r) { r.forEach(function (s) { cache.sellers[s.id] = s; }); });
}
function productCard(p) {
  var s = cache.sellers[p.seller_id];
  return h("a", { class: "pcard", href: "#p-" + p.slug }, [coverImg(p), h("div", { class: "pbody" }, [
    h("span", { class: "tag", text: catName(p.category_id) || "Produit" }), h("h3", { text: loc(p.title) }), h("span", { class: "by", text: s ? s.shop_name : "" }), h("span", { class: "price", text: money(p.price, p.currency) })])]);
}

/* ---------- Accueil ---------- */
V.home = function (root) {
  if (needBase(root)) return;
  var grid = h("div", { class: "pgrid" }, [loading()]);
  clear(root).appendChild(h("div", {}, [
    h("section", { class: "hero" }, [h("div", { class: "wrap" }, [
      h("h1", { text: "Vendez et achetez des produits numériques." }),
      h("p", { class: "sub", text: "Ebooks, formations, coaching, modèles et licences. Les vendeurs gardent l'essentiel de chaque vente ; les affiliés sont rémunérés sur les ventes qu'ils apportent." }),
      h("div", { class: "btns2" }, [link("Voir le catalogue", "#catalogue", "btn"), " ", link("Devenir vendeur", GL.S.session ? "#compte" : "#connexion", "btn ghost")])])]),
    h("div", { class: "wrap stack" }, [
      h("h2", { text: "Derniers produits" }), grid,
      h("h2", { text: "Comment ça marche" }),
      h("ol", { class: "steps" }, [h("li", {}, [h("b", { text: "Choisissez un produit." }), h("p", { text: "Le prix est affiché dans la devise du vendeur ; vous payez dans l'une des devises acceptées par le moyen de paiement choisi." })]),
        h("li", {}, [h("b", { text: "Payez et déclarez votre paiement." }), h("p", { text: "Vous recevez les coordonnées de réception, puis vous indiquez la référence de la transaction. Une personne de l'équipe Glore vérifie le paiement." })]),
        h("li", {}, [h("b", { text: "Téléchargez." }), h("p", { text: "Dès que le paiement est confirmé, le fichier est disponible dans votre compte (liens de courte durée, nombre de téléchargements limité)." })])])])]));
  Promise.all([API.select("products", { select: PROD_COLS, filters: pubFilter(), order: "published_at.desc", limit: 6 })]).then(function (r) {
    return loadSellers(r[0].map(function (p) { return p.seller_id; })).then(function () {
      clear(grid); if (!r[0].length) grid.appendChild(empty("Aucun produit publié pour le moment.")); r[0].forEach(function (p) { grid.appendChild(productCard(p)); }); });
  }).catch(function (e) { clear(grid).appendChild(notice(errMsg(e), "bad")); });
};

/* ---------- Catalogue ---------- */
V.catalogue = function (root, arg) {
  if (needBase(root)) return;
  var q = h("input", { type: "search", placeholder: "Rechercher un produit", "aria-label": "Rechercher" }), grid = h("div", { class: "pgrid" }, [loading()]), chips = h("div", { class: "chips" }), all = [], cat = arg || "";
  function draw() {
    var nq = norm(q.value), c = cat && catBySlug(cat);
    var rows = all.filter(function (p) { return (!c || p.category_id === c.id) && (!nq || norm(loc(p.title) + " " + loc(p.description)).indexOf(nq) >= 0); });
    clear(grid); if (!rows.length) grid.appendChild(empty(all.length ? "Aucun produit ne correspond à votre recherche." : "Aucun produit publié pour le moment.")); rows.forEach(function (p) { grid.appendChild(productCard(p)); });
    clear(chips); chips.appendChild(h("a", { class: "chip" + (!cat ? " on" : ""), href: "#catalogue", text: "Tout" }));
    GL.S.categories.forEach(function (k) { chips.appendChild(h("a", { class: "chip" + (cat === k.slug ? " on" : ""), href: "#c-" + k.slug, text: loc(k.name) })); });
  }
  q.addEventListener("input", draw);
  clear(root).appendChild(h("div", { class: "wrap stack" }, [h("h1", { text: "Catalogue" }), h("div", { class: "search" }, [q]), chips, grid]));
  API.select("products", { select: PROD_COLS, filters: pubFilter(), order: "published_at.desc", limit: 500 }).then(function (r) { all = r; return loadSellers(r.map(function (p) { return p.seller_id; })); }).then(draw).catch(function (e) { clear(grid).appendChild(notice(errMsg(e), "bad")); });
};

/* ---------- Produit + commande ---------- */
V.produit = function (root, slug) {
  if (needBase(root)) return;
  clear(root).appendChild(h("div", { class: "wrap" }, [loading()]));
  API.one("products", { select: PROD_COLS, filters: { slug: "eq." + slug } }).then(function (p) {
    if (!p) { clear(root).appendChild(h("div", { class: "wrap" }, [h("h1", { text: "Produit introuvable" }), link("Retour au catalogue", "#catalogue", "btn")])); return; }
    return Promise.all([loadSellers([p.seller_id]), API.select("reviews", { select: "id,rating,body,created_at", filters: { product_id: "eq." + p.id, status: "eq.published" }, order: "created_at.desc", limit: 20 })]).then(function (r) { drawProduct(root, p, r[1]); });
  }).catch(function (e) { clear(root).appendChild(h("div", { class: "wrap" }, [notice(errMsg(e), "bad")])); });
};
function drawProduct(root, p, reviews) {
  var s = cache.sellers[p.seller_id], box = h("div", { class: "orderbox" });
  var avg = reviews.length ? (reviews.reduce(function (a, r) { return a + r.rating; }, 0) / reviews.length) : 0;
  clear(root).appendChild(h("div", { class: "wrap pp stack" }, [
    link("← Catalogue", "#catalogue", "back"), coverImg(p), h("span", { class: "tag", text: catName(p.category_id) }), h("h1", { text: loc(p.title) }),
    h("div", { class: "price", text: money(p.price, p.currency) }),
    s ? h("div", { class: "sellerrow" }, [h("div", {}, [h("span", { text: "Vendeur" }), h("a", { href: "#v-" + s.slug }, [h("b", { text: s.shop_name })])])]) : null,
    h("p", { class: "desc pre", text: loc(p.description) }),
    kv([p.language ? ["Langue", p.language.toUpperCase()] : null, p.delivery_type ? ["Livraison", { pdf: "PDF", file: "Fichier", link: "Lien", call: "Appel / coaching", msg: "Message", other: "Autre" }[p.delivery_type] || p.delivery_type] : null]),
    box,
    h("section", { class: "panel" }, [h("h2", { text: "Avis" }), reviews.length ? h("p", {}, [stars(Math.round(avg)), " " + avg.toFixed(1).replace(".", ",") + " · " + reviews.length + " avis"]) : h("p", { text: "Aucun avis pour le moment. Seuls les acheteurs d'un achat confirmé peuvent noter." }),
      h("div", { class: "revlist list" }, reviews.map(function (r) { return h("div", { class: "item" }, [stars(r.rating), r.body ? h("p", { class: "pre", text: r.body }) : null, h("span", { class: "meta", text: dd(r.created_at) })]); }))]),
    h("p", { class: "small" }, [link("Signaler ce produit", "#r-" + p.slug)])]));
  drawOrderBox(box, p);
}
function drawOrderBox(box, p) {
  clear(box);
  if (!GL.S.session) { box.appendChild(h("div", {}, [h("h2", { text: "Acheter" }), h("p", { text: "Connectez-vous pour commander." }), link("Se connecter", "#connexion", "btn")])); return; }
  var country = GL.S.profile && GL.S.profile.country;
  var methods = GL.S.methods.filter(function (m) { return m.enabled && (!country || !m.countries || !m.countries.length || m.countries.indexOf(country) >= 0); });   /* seulement les moyens réellement disponibles pour le pays du client */
  if (!methods.length) { box.appendChild(h("div", {}, [h("h2", { text: "Acheter" }), notice("Aucun moyen de paiement n'est actif pour le moment. Revenez bientôt.", "warn")])); return; }
  if (GL.S.seller && GL.S.seller.id === p.seller_id) { box.appendChild(notice("C'est votre produit : vous ne pouvez pas l'acheter.")); return; }
  var mSel = sel(methods.map(function (m) { return [m.id, loc(m.name)]; })), cSel = sel([]), promo = inp({ placeholder: "Code promo (facultatif)", "aria-label": "Code promo" }), pv = h("div", { class: "small" });
  function curs() { var m = methods.filter(function (x) { return x.id === mSel.value; })[0]; var list = (m && m.currencies || []).filter(function (c) { return GL.S.currencies[c]; }); clear(cSel); list.forEach(function (c) { cSel.appendChild(h("option", { value: c, text: c })); }); if (list.indexOf(p.currency) >= 0) cSel.value = p.currency; }
  var qbox = h("div", { class: "quote" });
  function refreshQuote() {   /* devis : tous les frais détaillés AVANT de commander (calculé par la base, jamais par le navigateur) */
    if (!mSel.value || !cSel.value) { clear(qbox); return Promise.resolve(); }
    return API.rpc("checkout_quote", { p_product: p.id, p_method: mSel.value, p_pay_currency: cSel.value, p_promo: promo.value.trim() || null }).then(function (q) {
      var c = q.pay_currency;
      clear(qbox).appendChild(h("div", { class: "stack" }, [h("h3", { text: "Récapitulatif" }), kv([
        ["Prix du produit", money(q.product_amount, q.product_currency)],
        q.product_currency !== c ? ["Taux de change", "1 " + q.product_currency + " = " + q.fx_rate + " " + c] : null,
        ["Sous-total", money(q.list_amount, c)],
        q.discount > 0 ? ["Réduction", "− " + money(q.discount, c)] : null,
        ["Livraison (produit numérique)", "Aucun frais"],
        ["Frais de paiement", money(q.payment_fee, c)],
        ["Frais de conversion", money(q.conversion_fee, c)],
        ["Total à payer", h("b", { text: money(q.total, c) })],
        ["Règlement du vendeur en", q.settlement_currency]]),
        q.method_environment === "sandbox" ? notice("Paiement de TEST : aucun argent réel ne sera débité.", "warn") : null]));
    }).catch(function (e) { clear(qbox).appendChild(notice(errMsg(e), "bad")); });
  }
  mSel.addEventListener("change", function () { curs(); refreshQuote(); }); cSel.addEventListener("change", refreshQuote); curs();
  var pb = btn("Appliquer", function () {
    if (!promo.value.trim()) { clear(pv); return; }
    return API.rpc("preview_promo", { p_code: promo.value.trim(), p_product: p.id, p_pay_currency: p.currency }).then(function (r) { clear(pv).appendChild(h("span", { class: "ok", text: "Code appliqué : " + money(r.discount, r.currency) + " de réduction (dans la devise du produit). Voir le total ci-dessous." })); return refreshQuote(); });
  }, "sm ghost");
  var go = btn("Commander", function () {
    var ck = store("glore-click"), click = ck && ck.id && Date.now() - ck.at < 30 * 864e5 ? ck.id : null;
    return API.rpc("create_order", { p_product: p.id, p_method: mSel.value, p_pay_currency: cSel.value, p_idem: "ord-" + uid8(), p_promo: promo.value.trim() || null, p_click: click }).then(function (o) { drawPay(box, p, o); toast("Commande créée"); });
  }, "block");
  box.appendChild(h("div", { class: "stack" }, [h("h2", { text: "Acheter" }), field("Moyen de paiement", mSel), field("Devise de paiement", cSel, "Le montant est converti avec le taux affiché au moment de la commande."),
    h("div", { class: "rowx" }, [field("Code promo", promo), pb]), pv, qbox, go, h("p", { class: "small", text: "Votre commande reste valable un temps limité. L'accès est donné après vérification de votre paiement." })]));
  refreshQuote();
}
function drawPay(box, p, o) {
  if (o.method_mode === "automatic") {
    clear(box); var ap = h("div");
    box.appendChild(h("div", { class: "stack" }, [h("h2", { text: "Payez maintenant" }), notice("Commande " + o.ref + " · valable jusqu'au " + dt(o.expires_at)), kv([["Montant à payer", h("b", { text: money(o.amount_to_pay, o.currency) })]]), ap, link("Voir mes commandes", "#compte", "back")]));
    autoPay(ap, o.order_id, function () { location.hash = "#compte"; }); return;
  }
  clear(box); var ref = inp({ placeholder: "Référence de la transaction", "aria-label": "Référence" }), ph = inp({ placeholder: "Numéro utilisé pour payer (facultatif)", type: "tel" });
  box.appendChild(h("div", { class: "stack" }, [h("h2", { text: "Payez maintenant" }), notice("Commande " + o.ref + " · valable jusqu'au " + dt(o.expires_at)),
    kv([["Montant à payer", h("b", { text: money(o.amount_to_pay, o.currency) })], o.discount > 0 ? ["Réduction", money(o.discount, o.currency)] : null, ["Opérateur", o.pay_to.operator], ["Numéro", h("span", {}, [o.pay_to.account_number, " ", copyBtn(o.pay_to.account_number)])], ["Nom du compte", o.pay_to.holder_name]]),
    h("p", { text: "Envoyez exactement ce montant, puis saisissez ci-dessous la référence reçue." }), field("Référence de la transaction", ref), field("Votre numéro", ph),
    btn("J'ai payé", function () { return API.rpc("submit_payment", { p_order: o.order_id, p_provider_ref: ref.value.trim(), p_payer_phone: ph.value.trim() || null }).then(function (r) { if (r && r.ok === false) throw new Error(r.error); toast("Paiement déclaré : en cours de vérification", "ok"); location.hash = "#compte"; }); }, "block"),
    link("Voir mes commandes", "#compte", "back")]));
}

/* ---------- Boutique ---------- */
V.boutique = function (root, slug) {
  if (needBase(root)) return;
  clear(root).appendChild(h("div", { class: "wrap" }, [loading()]));
  API.one("sellers", { select: "id,slug,shop_name,bio,logo_path,country,city,status", filters: { slug: "eq." + slug } }).then(function (s) {
    if (!s) { clear(root).appendChild(h("div", { class: "wrap" }, [h("h1", { text: "Boutique introuvable" })])); return; }
    cache.sellers[s.id] = s;
    return API.select("products", { select: PROD_COLS, filters: pubFilter({ seller_id: "eq." + s.id }), order: "published_at.desc", limit: 100 }).then(function (ps) {
      var g = h("div", { class: "pgrid" }, ps.map(productCard)); if (!ps.length) g = empty("Cette boutique n'a pas encore de produit publié.");
      clear(root).appendChild(h("div", { class: "wrap stack" }, [link("← Catalogue", "#catalogue", "back"), h("h1", { text: s.shop_name }), h("p", { class: "sub", text: [s.city, s.country].filter(Boolean).join(", ") }), loc(s.bio) ? h("p", { class: "pre", text: loc(s.bio) }) : null, g]));
    });
  }).catch(function (e) { clear(root).appendChild(h("div", { class: "wrap" }, [notice(errMsg(e), "bad")])); });
};

/* ---------- Signalement ---------- */
V.signaler = function (root, slug) {
  if (needBase(root)) return;
  API.one("products", { select: "id,slug,title", filters: { slug: "eq." + slug } }).then(function (p) {
    if (!p) { clear(root).appendChild(h("div", { class: "wrap" }, [h("h1", { text: "Produit introuvable" })])); return; }
    var type = sel([["copyright", "Atteinte au droit d'auteur"], ["rules", "Contenu interdit"], ["fraud", "Fraude / arnaque"], ["other", "Autre"]], "copyright"), desc = area({ placeholder: "Décrivez le problème (10 caractères minimum)", maxlength: "4000" }),
      nm = inp({ placeholder: "Votre nom", maxlength: "80", value: GL.S.profile ? GL.S.profile.display_name : "" }), ct = inp({ placeholder: "E-mail ou téléphone", maxlength: "120" }), ev = inp({ placeholder: "Lien vers une preuve (facultatif)", type: "url", maxlength: "500" }), hp = h("input", { class: "hp", name: "website", tabindex: "-1", autocomplete: "off", "aria-hidden": "true" });
    clear(root).appendChild(h("div", { class: "wrap narrow stack" }, [link("← " + loc(p.title), "#p-" + p.slug, "back"), h("h1", { text: "Signaler ce produit" }), h("p", { class: "sub", text: "Votre signalement est examiné par l'équipe Glore. Le vendeur peut répondre." }),
      field("Motif", type), field("Description", desc), field("Votre nom", nm), field("Contact", ct, "Pour que nous puissions vous répondre."), field("Preuve", ev), hp,
      btn("Envoyer le signalement", function () {
        return API.fn("report", { product_id: p.id, type: type.value, description: desc.value.trim(), name: nm.value.trim(), contact: ct.value.trim(), evidence: ev.value.trim() || null, website: hp.value }).then(function () { toast("Signalement envoyé. Merci.", "ok"); location.hash = "#p-" + p.slug; });
      }, "block")]));
  }).catch(function (e) { clear(root).appendChild(h("div", { class: "wrap" }, [notice(errMsg(e), "bad")])); });
};

/* ---------- Connexion / inscription ---------- */
V.connexion = function (root) {
  if (needBase(root)) return;
  if (GL.S.session) { location.hash = "#compte"; return; }
  var mode = "in";
  function draw() {
    var em = inp({ type: "email", autocomplete: "email", placeholder: "vous@exemple.com", "aria-label": "E-mail" }), pw = inp({ type: "password", autocomplete: mode === "up" ? "new-password" : "current-password", "aria-label": "Mot de passe" }), nm = inp({ placeholder: "Votre nom", maxlength: "80", autocomplete: "name" }), ck = h("input", { type: "checkbox", id: "cgu" });
    var body = [tabs([["in", "Connexion"], ["up", "Inscription"], ["rec", "Mot de passe oublié"]], mode, function (m) { mode = m; draw(); })];
    if (mode === "up") body.push(field("Nom affiché", nm));
    body.push(field("Adresse e-mail", em)); if (mode !== "rec") body.push(field("Mot de passe", pw, mode === "up" ? "6 caractères minimum." : null));
    if (mode === "up") body.push(h("label", { class: "ck" }, [ck, h("span", {}, ["J'accepte les ", link("conditions d'utilisation", "#conditions"), "."])]));
    var go = btn(mode === "in" ? "Se connecter" : mode === "up" ? "Créer mon compte" : "Envoyer le lien", function () {
      if (mode === "in") return API.signIn(em.value.trim(), pw.value).then(afterLogin);
      if (mode === "up") { if (!ck.checked) throw new Error("Acceptez les conditions pour continuer."); store("glore-pending-terms", true);
        return API.signUp(em.value.trim(), pw.value, nm.value.trim()).then(function (r) { if (r && r.access_token) return afterLogin(); toast("Compte créé. Confirmez votre adresse e-mail via le lien reçu, puis connectez-vous.", "ok"); mode = "in"; draw(); }); }
      return API.recover(em.value.trim()).then(function () { toast("Si un compte existe, un e-mail vient d'être envoyé.", "ok"); });
    }, "block"); body.push(go);
    clear(root).appendChild(h("div", { class: "wrap narrow authbox stack" }, [h("h1", { text: "Mon compte" }), body]));
  }
  draw();
};
function afterLogin() {
  return loadMe().then(function () {
    var p = store("glore-pending-terms"); if (p && GL.S.session) { store("glore-pending-terms", null); return API.rpc("accept_terms", { p_document: "cgu", p_version: "brouillon-0.1" }).catch(function () {}); }
  }).then(function () { GL.renderNav(); location.hash = "#compte"; });
}

/* ---------- Conditions ---------- */
V.conditions = function (root) {
  clear(root).appendChild(h("div", { class: "wrap narrow stack" }, [h("h1", { text: "Conditions d'utilisation" }),
    notice("Texte juridique à rédiger et à faire valider avant le lancement public. Cette page est volontairement vide de promesses : aucune clause n'est affichée tant qu'elle n'a pas été relue.", "warn"),
    h("p", { text: "Points déjà appliqués par le système : un produit est publié seulement après examen ; les ventes sont créditées aux vendeurs après un délai de sécurité ; les remboursements sont déduits des gains futurs de chaque bénéficiaire ; un compte peut être supprimé sur demande, sauf obligation de conservation des écritures financières." })]));
};

/* ---------- Paiement automatique (prestataire) : démarrage, suivi du statut, simulateur de TEST ---------- */
function autoPay(box, orderId, done) {
  var timer = null, idem = "pay-" + uid8(), shown = null;
  var op = inp({ placeholder: "Opérateur, ex. M-Pesa (facultatif)", maxlength: "40", "aria-label": "Opérateur" }), ph = inp({ type: "tel", placeholder: "Numéro de téléphone (facultatif)", "aria-label": "Numéro" });
  function stop() { if (timer) { clearInterval(timer); timer = null; } }
  function latest() { return API.select("payment_attempts", { filters: { order_id: "eq." + orderId }, order: "created_at.desc", limit: 1 }).then(function (r) { return r[0] || null; }); }
  function startForm(msg) {
    shown = "form";
    clear(box).appendChild(h("div", { class: "stack" }, [msg ? notice(msg, "bad") : null, field("Opérateur", op), field("Votre numéro", ph, "Utilisé seulement pour envoyer la demande au prestataire ; il n'est pas conservé."),
      btn("Payer maintenant", function () { return API.fn("pay/start", { order_id: orderId, idem: idem, operator: op.value.trim() || null, phone: ph.value.trim() || null }).then(function () { shown = null; return refresh(); }); }, "block")]));
  }
  function paint(a) {
    var k = a.status; shown = k + ":" + (a.failure_code || "");
    var kids = [h("div", { class: "head" }, [h("b", { text: "Paiement " }), pbadge(k)]),
      kv([["Montant", money(a.amount, a.currency)], ["Référence", a.provider_reference || "—"], k === "PENDING" || k === "PROCESSING" ? ["Valable jusqu'au", dt(a.expires_at)] : null])];
    if (a.environment === "sandbox") kids.push(notice("Paiement de TEST : aucun argent réel.", "warn"));
    if (k === "PENDING") kids.push(notice("En attente de la confirmation du prestataire. Cette page se met à jour toute seule."));
    if (k === "PROCESSING") kids.push(notice("Le prestataire vérifie votre paiement…"));
    if (k === "PAID") kids.push(notice("Paiement confirmé. Vos téléchargements sont disponibles dans « Mon compte ».", "ok"), btn("Mes achats", function () { done && done(); }, "block"));
    if (k === "FAILED" || k === "EXPIRED" || k === "CANCELLED") {
      kids.push(notice(FAILMSG[a.failure_code] || (k === "EXPIRED" ? "Le délai de paiement est dépassé." : "Le paiement n'a pas abouti."), "bad"));
      kids.push(btn("Réessayer", function () { idem = "pay-" + uid8(); startForm(); }, "block"));
    }
    if (k === "REFUNDED" || k === "PARTIALLY_REFUNDED") kids.push(notice("Ce paiement a été remboursé" + (k === "PARTIALLY_REFUNDED" ? " en partie" : "") + "."));
    if (a.environment === "sandbox" && (k === "PENDING" || k === "PROCESSING")) {
      var simBox = h("div", { class: "acts" });
      [["success", "Simuler : paiement réussi"], ["failure", "Simuler : échec"], ["underpaid", "Simuler : montant insuffisant"], ["overpaid", "Simuler : montant excédentaire"], ["processing", "Simuler : en cours"]].forEach(function (x) {
        simBox.appendChild(btn(x[1], function () { return API.fn("sandbox/simulate", { attempt_id: a.id, outcome: x[0] }).then(function () { shown = null; return refresh(); }); }, "sm ghost")); });
      kids.push(h("p", { class: "small", text: "Outils de TEST (présents seulement sur le projet de test) :" }), simBox);
    }
    clear(box).appendChild(h("div", { class: "stack" }, kids));
  }
  function refresh() {
    return latest().then(function (a) {
      if (!a) { if (shown !== "form") startForm(); return; }
      if (a.status === "FAILED" && shown === "form") return;   /* l'acheteur a demandé à réessayer : on garde le formulaire */
      var sig = a.status + ":" + (a.failure_code || "");
      if (sig !== shown && !(shown === "form" && ["FAILED", "EXPIRED", "CANCELLED"].indexOf(a.status) >= 0)) paint(a);
      if (["PENDING", "PROCESSING"].indexOf(a.status) >= 0) { if (!timer) timer = setInterval(function () { if (!document.body.contains(box)) { stop(); return; } refresh().catch(function () {}); }, 2500); }
      else stop();
    });
  }
  box.appendChild(loading()); refresh().catch(function (e) { clear(box).appendChild(notice(errMsg(e), "bad")); });
}
