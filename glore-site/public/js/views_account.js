/* GLORE · espace personnel : achats, profil, vendeur, affilié, notifications */
var NOTIF = { seller_rejected: "Votre demande vendeur a été refusée.", seller_approved: "Votre compte vendeur est approuvé.", product_published: "Un de vos produits est publié.", product_rejected: "Un de vos produits a été refusé.", product_removed: "Un de vos produits a été retiré.",
  sale: "Nouvelle vente.", affiliate_sale: "Une vente est passée avec votre code ou lien affilié.", payment_confirmed: "Votre paiement est confirmé : le téléchargement est disponible.", payment_rejected: "Votre paiement a été refusé. Vérifiez la référence.",
  refund: "Un remboursement a été effectué.", payout_approved: "Votre demande de versement est approuvée.", payout_rejected: "Votre demande de versement est refusée.", payout_paid: "Votre versement a été effectué.",
  report_decided: "Un signalement visant un de vos produits a été traité.", report_received: "Un signalement vise un de vos produits." };
function afterReload(root) { return loadMe().then(function () { V.compte(root, true); }); }
function dlOpen(url) { var a = h("a", { href: url, target: "_blank", rel: "noopener noreferrer" }); document.body.appendChild(a); a.click(); document.body.removeChild(a); }

V.compte = function (root, keep) {
  if (needBase(root)) return;
  if (!GL.S.session) return needLogin(root);
  var S = GL.S, tab = S.tab || "achats";
  var items = [["achats", "Achats"], ["notifs", "Notifications"], ["vendeur", "Vendeur"], ["affilie", "Affilié"], ["profil", "Profil"]]; if (isAdmin()) items.push(["admin", "Administration"]);
  var body = h("div", { class: "stack" });
  function pick(k) { if (k === "admin") { location.hash = "#admin"; return; } S.tab = k; V.compte(root, true); }
  clear(root).appendChild(h("div", { class: "wrap stack" }, [h("h1", { text: "Mon compte" }), h("p", { class: "sub", text: (S.profile && S.profile.display_name) || API.claims().email || "" }), tabs(items, tab, pick), body]));
  if (S.profile && S.profile.status !== "active") { body.appendChild(notice("Ce compte n'est pas actif (" + S.profile.status + ").", "bad")); return; }
  ({ achats: tabAchats, notifs: tabNotifs, vendeur: tabVendeur, affilie: tabAffilie, profil: tabProfil })[tab](body, root);
};

/* ---------- Achats ---------- */
function tabAchats(box) {
  box.appendChild(loading());
  API.select("orders", { order: "created_at.desc", limit: 50 }).then(function (os) {
    if (!os.length) { clear(box).appendChild(empty("Vous n'avez pas encore commandé.", link("Voir le catalogue", "#catalogue", "btn"))); return; }
    var ids = os.map(function (o) { return o.id; }).join(",");
    return Promise.all([API.select("order_items", { filters: { order_id: "in.(" + ids + ")" } }), API.select("payments", { filters: { order_id: "in.(" + ids + ")" } }), API.select("downloads", { order: "created_at.asc" }), API.select("payment_accounts", { select: ACCT_COLS })]).then(function (r) {
      var items = r[0], pays = r[1], dls = r[2], accts = {}; r[3].forEach(function (a) { accts[a.id] = a; });
      clear(box).appendChild(h("div", { class: "list" }, os.map(function (o) { return orderCard(o, items.filter(function (i) { return i.order_id === o.id; }), pays.filter(function (p) { return p.order_id === o.id; }), dls, accts[o.payment_account_id]); })));
    });
  }).catch(function (e) { clear(box).appendChild(notice(errMsg(e), "bad")); });
}
function orderCard(o, items, pays, dls, acct) {
  var title = items.map(function (i) { return i.title_snapshot; }).join(", "), acts = h("div", { class: "acts" }), extra = h("div", { class: "stack" });
  var card = h("div", { class: "item" }, [h("div", { class: "head" }, [h("b", { text: title }), badge(o.status)]), h("div", { class: "meta" }, [h("span", { text: "Réf. " + o.ref }), h("span", { text: money(o.paid_amount, o.pay_currency) }), h("span", { text: dt(o.created_at) })]), acts, extra]);
  function rerender() { V.compte(document.getElementById("app"), true); }
  if (o.status === "awaiting_payment") {
    var pm = GL.S.methods.filter(function (m) { return m.id === o.payment_method_id; })[0];
    acts.appendChild(btn("Payer", function () { if (pm && pm.mode === "automatic") { clear(extra); var ab = h("div"); extra.appendChild(ab); autoPay(ab, o.id, rerender); } else showPay(extra, o, acct, rerender); }, "sm")); acts.appendChild(btn2("Annuler", "Confirmer l'annulation", function () { return API.rpc("cancel_order", { p_order: o.id }).then(function () { toast("Commande annulée"); rerender(); }); }, "sm danger"));
    extra.appendChild(h("p", { class: "small", text: "Valable jusqu'au " + dt(o.expires_at) }));
  }
  if (o.status === "payment_submitted") extra.appendChild(notice("Paiement déclaré. Il sera vérifié par l'équipe Glore."));
  var pr = pays.filter(function (p) { return p.status === "rejected"; })[0]; if (o.status === "awaiting_payment" && pr) extra.appendChild(notice("Dernier paiement refusé" + (pr.reject_reason ? " : " + pr.reject_reason : "") + ". Vous pouvez soumettre une nouvelle référence.", "bad"));
  if (["paid", "partially_refunded", "refunded"].indexOf(o.status) >= 0) acts.appendChild(btn("Reçu", function () { showReceipt(extra, o, items); }, "sm ghost"));
  if (o.status === "paid" || o.status === "partially_refunded") items.forEach(function (it) {
    var mine = dls.filter(function (d) { return d.order_item_id === it.id; });
    mine.forEach(function (d, n) { var left = d.max_uses - d.use_count, off = d.revoked_at || left <= 0;
      acts.appendChild(btn("Télécharger" + (mine.length > 1 ? " (" + (n + 1) + ")" : "") + " · " + (d.revoked_at ? "retiré" : left + " restant" + (left > 1 ? "s" : "")), function () { return API.fn("download", { order_item_id: it.id, file_id: d.product_file_id }).then(function (r) { dlOpen(r.url); toast("Téléchargement lancé"); rerender(); }); }, "sm", off ? { disabled: true } : {})); });
    var rate = sel([["5", "5 ★"], ["4", "4 ★"], ["3", "3 ★"], ["2", "2 ★"], ["1", "1 ★"]], "5"), txt = inp({ placeholder: "Votre avis (facultatif)", maxlength: "2000" });
    extra.appendChild(h("div", { class: "rowx" }, [field("Noter", rate), field("Avis", txt), btn("Publier l'avis", function () { return API.rpc("submit_review", { p_order_item: it.id, p_rating: parseInt(rate.value, 10), p_body: txt.value.trim() || null }).then(function () { toast("Merci pour votre avis", "ok"); }); }, "sm ghost")]));
  });
  return card;
}
/* Reçu imprimable : reprend uniquement des données déjà enregistrées. Sur le projet de test il est clairement marqué « TEST ». */
function showReceipt(box, o, items) {
  var pm = GL.S.methods.filter(function (m) { return m.id === o.payment_method_id; })[0], test = (pm && pm.environment === "sandbox") || GL.S.dbKind === "staging";
  clear(box).appendChild(h("div", { class: "stack receipt" }, [h("h3", { text: test ? "REÇU DE TEST — sans valeur, aucun argent réel" : "Reçu de paiement" }),
    kv([["Référence", o.ref], ["Date", dt(o.created_at)], ["Statut", (STATUS[o.status] || [o.status])[0]], ["Moyen de paiement", pm ? loc(pm.name) : "—"],
      ["Articles", items.map(function (i) { return i.title_snapshot; }).join(", ")], ["Montant payé", h("b", { text: money(o.paid_amount, o.pay_currency) })]]),
    h("p", { class: "small", text: "Livraison : produit numérique, aucun frais. Frais de paiement et de conversion : voir le récapitulatif affiché avant la commande." }),
    btn("Imprimer / enregistrer en PDF", function () { window.print(); }, "sm ghost")]));
}
function showPay(box, o, acct, done) {
  clear(box); if (!acct) { box.appendChild(notice("Coordonnées de réception indisponibles. Contactez Glore.", "bad")); return; }
  var ref = inp({ placeholder: "Référence de la transaction" }), ph = inp({ type: "tel", placeholder: "Numéro utilisé (facultatif)" });
  box.appendChild(h("div", { class: "stack" }, [kv([["Montant", h("b", { text: money(o.paid_amount, o.pay_currency) })], ["Opérateur", acct.operator], ["Numéro", h("span", {}, [acct.account_number, " ", copyBtn(acct.account_number)])], ["Nom", acct.holder_name]]), field("Référence", ref), field("Votre numéro", ph),
    btn("J'ai payé", function () { return API.rpc("submit_payment", { p_order: o.id, p_provider_ref: ref.value.trim(), p_payer_phone: ph.value.trim() || null }).then(function (r) { if (r && r.ok === false) throw new Error(r.error); toast("Paiement déclaré", "ok"); done(); }); }, "block")]));
}

/* ---------- Notifications ---------- */
function tabNotifs(box) {
  box.appendChild(loading());
  API.select("notifications", { order: "created_at.desc", limit: 50 }).then(function (ns) {
    clear(box).appendChild(ns.length ? h("div", { class: "list" }, [h("div", { class: "acts" }, [btn("Tout marquer comme lu", function () { return API.update("notifications", { read_at: "is.null" }, { read_at: new Date().toISOString() }).then(function () { return loadMe(); }).then(function () { V.compte(document.getElementById("app"), true); }); }, "sm ghost")])].concat(ns.map(function (n) {
      return h("div", { class: "item" }, [h("div", { class: "head" }, [h("b", { text: NOTIF[n.type] || "Notification" }), n.read_at ? null : h("span", { class: "st warn", text: "Nouveau" })]), h("div", { class: "meta" }, [h("span", { text: dt(n.created_at) }), n.payload && n.payload.order_ref ? h("span", { text: "Réf. " + n.payload.order_ref }) : null])]); }))) : empty("Aucune notification."));
  }).catch(function (e) { clear(box).appendChild(notice(errMsg(e), "bad")); });
}

/* ---------- Profil ---------- */
function tabProfil(box, root) {
  var p = GL.S.profile || {}, nm = inp({ value: p.display_name || "", maxlength: "80" }), ct = sel([["", "—"]], ""), lg = sel([["fr", "Français"], ["en", "English (traduction en cours)"]], p.lang || "fr");
  var dEmail = inp({ type: "email", placeholder: "Retapez votre e-mail pour confirmer" });
  box.appendChild(section("Profil", [field("Nom affiché", nm), field("Pays", ct), field("Langue", lg),
    btn("Enregistrer", function () { return API.update("profiles", { id: "eq." + p.id }, { display_name: nm.value.trim(), country: ct.value || null, lang: lg.value }).then(function () { toast("Profil enregistré", "ok"); return loadMe(); }); }, "")]));
  API.select("countries", { filters: { active: "is.true" }, order: "name_fr.asc", limit: 300 }).then(function (cs) { cs.forEach(function (c) { ct.appendChild(h("option", { value: c.code, text: c.name_fr })); }); ct.value = p.country || ""; }).catch(function () {});
  box.appendChild(section("Session", [h("p", { text: "Connecté : " + (API.claims().email || "") }), btn("Se déconnecter", function () { return API.signOut().then(function () { GL.S.tab = null; return loadMe(); }).then(function () { GL.renderNav(); location.hash = "#accueil"; }); }, "ghost")]));
  box.appendChild(section("Supprimer mon compte", [h("p", { class: "muted", text: "Vos données personnelles sont effacées. Les écritures financières (ventes, versements) sont conservées sans lien avec votre identité lorsque la loi l'exige. La suppression est refusée s'il reste un solde ou un versement en cours." }), field("Confirmation", dEmail),
    btn2("Supprimer mon compte", "Cliquez encore pour supprimer définitivement", function () {
      if (norm(dEmail.value.trim()) !== norm(API.claims().email || "")) throw new Error("Retapez votre adresse e-mail exacte pour confirmer.");
      return API.fn("delete-account", {}).then(function (r) { if (r && r.ok === false) throw new Error(r.error || "Suppression refusée"); return API.signOut(); }).then(function () { return loadMe(); }).then(function () { GL.renderNav(); toast("Compte supprimé", "ok"); location.hash = "#accueil"; });
    }, "danger")]));
}

/* ---------- Soldes et versements (vendeur et affilié) ---------- */
function balancesPanel(party, box) {
  var wrap = h("div", { class: "stack" }, [loading()]); box.appendChild(wrap);
  var pm = party === "seller" ? GL.S.seller : GL.S.affiliate;
  Promise.all([API.rpc("my_balances"), API.select("payouts", { filters: { party: "eq." + party }, order: "requested_at.desc", limit: 30 })]).then(function (r) {
    var bal = r[0].filter(function (b) { return b.party === party; }), po = r[1];
    clear(wrap);
    wrap.appendChild(bal.length ? h("div", { class: "stack" }, bal.map(function (b) { return h("div", { class: "kpis" }, [h("div", { class: "kpi" }, [h("span", { text: "Disponible (" + b.currency + ")" }), h("b", { text: money(b.net_available, b.currency) })]), h("div", { class: "kpi" }, [h("span", { text: "En attente de sécurité" }), h("b", { text: money(b.pending, b.currency) })]), h("div", { class: "kpi" }, [h("span", { text: "Versement en cours" }), h("b", { text: money(b.committed, b.currency) })])]); })) : empty("Aucun gain pour le moment."));
    var cur = sel(Object.keys(GL.S.currencies).map(function (c) { return [c, c]; })), amt = inp({ inputmode: "decimal", placeholder: "Montant" });
    wrap.appendChild(h("div", { class: "rowx" }, [field("Devise", cur), field("Montant à retirer", amt), btn("Demander un versement", function () {
      var m = toMinor(amt.value, cur.value); if (!(m > 0)) throw new Error("invalid_amount");
      return API.rpc("request_payout", { p_party: party, p_currency: cur.value, p_amount: m }).then(function () { toast("Demande envoyée", "ok"); V.compte(document.getElementById("app"), true); }); }, "")]));
    if (!pm || !pm.payout_details) wrap.appendChild(notice("Renseignez d'abord vos coordonnées de versement (onglet « Coordonnées »).", "warn"));
    wrap.appendChild(h("h3", { text: "Mes demandes de versement" }));
    wrap.appendChild(table(["Date", "Montant", "Statut", "Référence"], po.map(function (p) { return [dd(p.requested_at), money(p.amount, p.currency), badge(p.status, "payout"), p.reference || (p.reject_reason ? "Refus : " + p.reject_reason : "")]; }), "Aucune demande."));
  }).catch(function (e) { clear(wrap).appendChild(notice(errMsg(e), "bad")); });
}
function payoutDetailsForm(table_, id, row) {
  var m = inp({ value: row.payout_method || "", placeholder: "Ex. M-Pesa, Airtel Money, Orange Money, banque…", maxlength: "60" }), d = area({ value: row.payout_details || "", placeholder: "Numéro et nom du titulaire", rows: "3", maxlength: "300" });
  return section("Coordonnées de versement", [field("Moyen", m), field("Détails", d, "Ces informations ne sont visibles que par vous et l'administrateur."), btn("Enregistrer", function () { return API.update(table_, { id: "eq." + id }, { payout_method: m.value.trim() || null, payout_details: d.value.trim() || null }).then(function () { toast("Enregistré", "ok"); return loadMe(); }); }, "")]);
}

/* ---------- Promos (vendeur / affilié) ---------- */
function promoPanel(ownerType, box, products) {
  var wrap = h("div", { class: "stack" }, [loading()]); box.appendChild(wrap);
  API.select("promo_codes", { filters: { owner_type: "eq." + ownerType }, order: "created_at.desc", limit: 50 }).then(function (cs) {
    var code = inp({ placeholder: "CODE (lettres, chiffres, _ ou -)", maxlength: "30" }), pc = inp({ inputmode: "decimal", placeholder: "Réduction en %" }), scope = sel([["all", ownerType === "seller" ? "Tous mes produits" : "Tous les produits"]].concat(ownerType === "seller" ? (products || []).filter(function (p) { return p.status === "published"; }).map(function (p) { return [p.id, loc(p.title)]; }) : []), "all"), mx = inp({ inputmode: "numeric", placeholder: "Utilisations max (facultatif)" });
    clear(wrap).appendChild(h("div", { class: "stack" }, [table(["Code", "Réduction", "Portée", "État", ""], cs.map(function (c) { return [h("code", { class: "k", text: c.code }), c.discount_type === "percent" ? pct(c.percent_bps) : money(c.fixed_amount, c.fixed_currency), c.scope_type === "all" ? "Tous" : c.scope_type, badge(c.active ? "active" : "closed"),
      btn(c.active ? "Désactiver" : "Activer", function () { return API.update("promo_codes", { id: "eq." + c.id }, { active: !c.active }).then(function () { V.compte(document.getElementById("app"), true); }); }, "sm ghost")]; }), "Aucun code."),
      h("div", { class: "rowx" }, [field("Code", code), field("Réduction %", pc), ownerType === "seller" ? field("Produit", scope) : null, field("Limite", mx), btn("Créer le code", function () {
        var bps = Math.round(parseFloat(String(pc.value).replace(",", ".")) * 100); if (!(bps > 0)) throw new Error("Pourcentage invalide.");
        return API.rpc("create_promo", { p_code: code.value.trim().toUpperCase(), p_owner_type: ownerType, p_percent_bps: bps, p_scope_type: scope.value === "all" ? "all" : "product", p_scope_id: scope.value === "all" ? null : scope.value, p_max_uses: mx.value ? parseInt(mx.value, 10) : null, p_max_per_user: 1, p_valid_until: null }).then(function () { toast("Code créé", "ok"); V.compte(document.getElementById("app"), true); }); }, "")])]));
  }).catch(function (e) { clear(wrap).appendChild(notice(errMsg(e), "bad")); });
}

/* ---------- Vendeur ---------- */
function tabVendeur(box) {
  var s = GL.S.seller;
  if (!s) {
    var sn = inp({ maxlength: "80", placeholder: "Nom de votre boutique" }), sg = inp({ maxlength: "60", placeholder: "adresse-de-ma-boutique" }), bio = area({ placeholder: "Présentez votre activité", maxlength: "1000" }), co = inp({ maxlength: "2", placeholder: "CD" }), ci = inp({ maxlength: "60", placeholder: "Lubumbashi" });
    sn.addEventListener("input", function () { if (!sg.dataset.t) sg.value = slugify(sn.value); }); sg.addEventListener("input", function () { sg.dataset.t = "1"; });
    box.appendChild(section("Devenir vendeur", [h("p", { class: "muted", text: "Votre demande est examinée par l'équipe Glore. Vous pourrez ensuite publier des produits (eux aussi examinés)." }), field("Nom de la boutique", sn), field("Adresse", sg, "Lettres minuscules, chiffres et tirets."), field("Présentation", bio), h("div", { class: "grid2" }, [field("Pays (code, ex. CD)", co), field("Ville", ci)]),
      btn("Envoyer ma demande", function () { return API.rpc("apply_seller", { p_shop_name: sn.value.trim(), p_slug: sg.value.trim(), p_bio: { fr: bio.value.trim() }, p_country: co.value.trim().toUpperCase() || null, p_city: ci.value.trim() || null }).then(function () { toast("Demande envoyée", "ok"); return afterReload(document.getElementById("app")); }); }, "")]));
    return;
  }
  if (s.status !== "approved") { box.appendChild(notice(s.status === "pending" ? "Votre demande est en cours d'examen." : "Votre compte vendeur est : " + (STATUS[s.status] || [s.status])[0] + ".", s.status === "pending" ? "warn" : "bad")); return; }
  var st = GL.S.stab || "produits", sub = h("div", { class: "stack" });
  box.appendChild(tabs([["produits", "Produits"], ["ventes", "Ventes"], ["soldes", "Soldes"], ["coord", "Boutique et versement"], ["promos", "Promos"], ["signal", "Signalements"]], st, function (k) { GL.S.stab = k; V.compte(document.getElementById("app"), true); })); box.appendChild(sub);
  ({ produits: sellerProducts, ventes: sellerSales, soldes: function (b) { balancesPanel("seller", b); }, coord: sellerShop, promos: sellerPromos, signal: sellerReports })[st](sub);
}
function sellerSales(box) {
  box.appendChild(loading());
  Promise.all([API.select("v_seller_sales", { order: "created_at.desc", limit: 100 }), API.select("commission_ledger", { filters: { party: "eq.seller" }, order: "created_at.desc", limit: 200 })]).then(function (r) {
    var gain = {}; r[1].forEach(function (l) { gain[l.order_item_id] = (gain[l.order_item_id] || 0) + Number(l.amount); });
    clear(box).appendChild(table(["Date", "Réf.", "Produit", "Payé par l'acheteur", "Votre part", "Statut"], r[0].map(function (v) { return [dd(v.paid_at || v.created_at), v.ref, v.title_snapshot, money(v.paid_amount, v.pay_currency), gain[v.order_item_id] !== undefined ? money(gain[v.order_item_id], v.pay_currency) : "—", badge(v.status)]; }), "Aucune vente pour le moment."));
  }).catch(function (e) { clear(box).appendChild(notice(errMsg(e), "bad")); });
}
function sellerShop(box) {
  var s = GL.S.seller, sn = inp({ value: s.shop_name, maxlength: "80" }), bio = area({ value: loc(s.bio), maxlength: "1000" }), ci = inp({ value: s.city || "" });
  box.appendChild(section("Ma boutique", [field("Nom", sn), field("Présentation", bio), field("Ville", ci), h("p", { class: "small" }, ["Page publique : ", link("#v-" + s.slug, "#v-" + s.slug)]),
    btn("Enregistrer", function () { return API.update("sellers", { id: "eq." + s.id }, { shop_name: sn.value.trim(), bio: { fr: bio.value.trim() }, city: ci.value.trim() || null }).then(function () { toast("Enregistré", "ok"); return loadMe(); }); }, "")]));
  box.appendChild(payoutDetailsForm("sellers", s.id, s));
}
function sellerPromos(box) {
  var w = h("div", { class: "stack" }); box.appendChild(section("Mes codes promo", [w])); 
  API.select("products", { filters: { seller_id: "eq." + GL.S.seller.id }, limit: 200 }).then(function (ps) { promoPanel("seller", w, ps); });
  var join = inp({ placeholder: "Code promo Glore", maxlength: "30" }); box.appendChild(section("Participer à une promotion Glore", [h("p", { class: "muted", text: "Si Glore vous communique un code promotionnel de plateforme, saisissez-le pour y inscrire vos produits." }), h("div", { class: "rowx" }, [field("Code", join), btn("Participer", function () { return API.rpc("join_platform_promo", { p_code: join.value.trim().toUpperCase() }).then(function () { toast("Inscrit à la promotion", "ok"); }); }, "")])]));
}
function sellerReports(box) {
  box.appendChild(loading());
  API.select("v_seller_reports", { order: "created_at.desc", limit: 50 }).then(function (rs) {
    clear(box).appendChild(rs.length ? h("div", { class: "list" }, rs.map(function (r) {
      var tx = area({ placeholder: "Votre réponse (contestation)", maxlength: "2000", rows: "3" });
      return h("div", { class: "item" }, [h("div", { class: "head" }, [h("b", { text: { copyright: "Droit d'auteur", rules: "Contenu interdit", fraud: "Fraude", other: "Autre" }[r.type] || r.type }), badge(r.status)]), h("p", { class: "pre", text: r.description }), h("div", { class: "meta" }, [h("span", { text: dt(r.created_at) })]),
        r.status === "upheld" ? h("div", { class: "stack" }, [tx, btn("Envoyer une contestation", function () { return API.rpc("submit_counter_notice", { p_report: r.id, p_text: tx.value.trim() }).then(function () { toast("Contestation envoyée", "ok"); V.compte(document.getElementById("app"), true); }); }, "sm")]) : null]); })) : empty("Aucun signalement."));
  }).catch(function (e) { clear(box).appendChild(notice(errMsg(e), "bad")); });
}

/* ----- produits du vendeur ----- */
function sellerProducts(box) {
  box.appendChild(loading());
  API.select("products", { filters: { seller_id: "eq." + GL.S.seller.id }, order: "created_at.desc", limit: 200 }).then(function (ps) {
    clear(box).appendChild(h("div", { class: "stack" }, [h("div", { class: "acts" }, [btn("+ Nouveau produit", function () { productForm(box, null); }, "sm")]), ps.length ? h("div", { class: "list" }, ps.map(function (p) {
      return h("div", { class: "item" }, [h("div", { class: "head" }, [h("b", { text: loc(p.title) }), badge(p.status)]), h("div", { class: "meta" }, [h("span", { text: money(p.price, p.currency) }), p.rejection_reason ? h("span", { text: "Motif : " + p.rejection_reason }) : null]),
        h("div", { class: "acts" }, [btn(p.status === "published" ? "Proposer une modification" : "Modifier", function () { productForm(box, p); }, "sm ghost"), p.status === "published" ? link("Voir", "#p-" + p.slug, "btn sm ghost") : null])]); })) : empty("Aucun produit. Créez le premier.")]));
  }).catch(function (e) { clear(box).appendChild(notice(errMsg(e), "bad")); });
}
function productForm(box, p) {
  var pub = p && p.status === "published", locked = p && !pub && ["in_review", "removed", "archived"].indexOf(p.status) >= 0;
  var back = function () { V.compte(document.getElementById("app"), true); };
  if (locked) { clear(box).appendChild(h("div", { class: "stack" }, [btn("← Retour", back, "sm ghost"), notice("Ce produit est « " + (STATUS[p.status] || [p.status])[0] + " » : il ne peut pas être modifié maintenant.", "warn")])); return; }
  var ti = inp({ value: p ? loc(p.title) : "", maxlength: "120" }), de = area({ value: p ? loc(p.description) : "", rows: "6", maxlength: "5000" }), ca = sel(GL.S.categories.map(function (c) { return [c.id, loc(c.name)]; }), p ? p.category_id : undefined), cu = sel(Object.keys(GL.S.currencies).map(function (c) { return [c, c]; }), p ? p.currency : "USD"),
    pr = inp({ inputmode: "decimal", value: p ? fromMinor(p.price, p.currency) : "" }), lg = sel([["fr", "Français"], ["en", "Anglais"], ["sw", "Swahili"], ["ln", "Lingala"], ["other", "Autre"]], p ? p.language || "fr" : "fr"), dl = sel([["pdf", "PDF"], ["file", "Fichier"], ["link", "Lien"], ["call", "Appel / coaching"], ["msg", "Message"], ["other", "Autre"]], p ? p.delivery_type || "pdf" : "pdf"),
    af = inp({ inputmode: "decimal", value: p ? String(p.affiliate_bps / 100) : "0" }), rc = h("input", { type: "checkbox", checked: p && p.rights_confirmed ? true : null }), cov = h("input", { type: "file", accept: "image/png,image/jpeg,image/webp" });
  var hint = h("span", { class: "hint", text: "" });
  API.select("commission_settings", { filters: { scope: "eq.global" }, order: "created_at.desc", limit: 1 }).then(function (r) { hint.textContent = r[0] ? "Part autorisée : " + pct(r[0].affiliate_min_bps) + " à " + pct(r[0].affiliate_max_bps) + " du net après commission Glore." : "Les commissions ne sont pas encore configurées : vous pourrez enregistrer un brouillon mais pas le soumettre."; });
  var files = h("div", { class: "stack" });
  function loadFiles() { if (!p) { clear(files).appendChild(h("p", { class: "small", text: "Enregistrez d'abord le brouillon pour ajouter des fichiers." })); return; }
    API.select("product_files", { filters: { product_id: "eq." + p.id }, order: "created_at.asc" }).then(function (fs) {
      var up = h("input", { type: "file" }), lk = inp({ type: "url", placeholder: "https://… (lien de livraison)" }), canEdit = !pub;
      clear(files).appendChild(h("div", { class: "stack" }, [fs.length ? h("div", { class: "list" }, fs.map(function (f) { return h("div", { class: "item" }, [h("div", { class: "head" }, [h("b", { text: f.file_name || f.external_url || "Fichier" }), f.kind === "link" ? h("span", { class: "st", text: "Lien" }) : h("span", { class: "st", text: Math.round((f.size_bytes || 0) / 1024) + " Ko" })]), canEdit ? h("div", { class: "acts" }, [btn2("Retirer", "Confirmer", function () { return API.del("product_files", { id: "eq." + f.id }).then(loadFiles); }, "sm danger")]) : null]); })) : h("p", { class: "small", text: "Aucun fichier." }),
        canEdit ? h("div", { class: "stack" }, [field("Ajouter un fichier (PDF, ZIP, EPUB, MP4, MP3, image — 50 Mo max)", up), btn("Téléverser", function () {
          var f = up.files[0]; if (!f) throw new Error("Choisissez un fichier."); if (f.size > 52428800) throw new Error("Fichier trop lourd (50 Mo maximum).");
          var path = GL.S.seller.id + "/" + uid8() + "-" + slugify(f.name.replace(/\.[^.]+$/, "")) + (/\.[A-Za-z0-9]{1,5}$/.exec(f.name) || [""])[0].toLowerCase();
          return API.upload("product-files", path, f).then(function () { return API.insert("product_files", { product_id: p.id, kind: "storage", storage_path: path, file_name: f.name, size_bytes: f.size }); }).then(function () { toast("Fichier ajouté", "ok"); loadFiles(); }); }, "sm"),
          field("… ou un lien de livraison", lk), btn("Ajouter le lien", function () { return API.insert("product_files", { product_id: p.id, kind: "link", external_url: lk.value.trim(), file_name: "Lien" }).then(function () { toast("Lien ajouté", "ok"); loadFiles(); }); }, "sm ghost")]) : null])); }); }
  loadFiles();
  function payload() {
    var price = toMinor(pr.value, cu.value), bps = Math.round(parseFloat(String(af.value).replace(",", ".") || "0") * 100); if (!(price > 0)) throw new Error("Prix invalide."); if (!(bps >= 0 && bps <= 10000)) throw new Error("Part affilié invalide.");
    return { price: price, bps: bps };
  }
  function uploadCover() { var f = cov.files[0]; if (!f) return Promise.resolve(null); if (f.size > 3145728) throw new Error("Image trop lourde (3 Mo maximum)."); var path = GL.S.seller.id + "/" + uid8() + ".jpg".replace(".jpg", /png$/.test(f.type) ? ".png" : /webp$/.test(f.type) ? ".webp" : ".jpg"); return API.upload("covers", path, f).then(function () { return path; }); }
  var acts = [];
  if (pub) acts.push(btn("Envoyer la demande de modification", function () { var x = payload(); return uploadCover().then(function (cp) { var pr_ = { title: { fr: ti.value.trim() }, description: { fr: de.value.trim() }, price: x.price, affiliate_bps: x.bps }; if (cp) pr_.cover_path = cp; return API.rpc("submit_revision", { p_product: p.id, p_proposed: pr_ }); }).then(function () { toast("Demande envoyée à l'administrateur", "ok"); back(); }); }, ""));
  else {
    var saveDraft = function () { var x = payload(); if (ti.value.trim().length < 3) throw new Error("Donnez un titre au produit."); return uploadCover().then(function (cp) {
      var row = { category_id: ca.value, title: { fr: ti.value.trim() }, description: { fr: de.value.trim() }, price: x.price, currency: cu.value, language: lg.value, delivery_type: dl.value, rights_confirmed: rc.checked, affiliate_bps: x.bps };
      if (cp) row.cover_path = cp;
      if (p) return API.update("products", { id: "eq." + p.id }, row, true).then(function () { return p; });
      row.seller_id = GL.S.seller.id; row.slug = slugify(ti.value) + "-" + uid8().slice(0, 4); return API.insert("products", row, true); }); };
    acts.push(btn("Enregistrer le brouillon", function () { return saveDraft().then(function (np) { toast("Brouillon enregistré", "ok"); if (!p && np) productForm(box, np); else back(); }); }, "ghost"));
    acts.push(btn("Soumettre pour examen", function () { return saveDraft().then(function (np) { return API.rpc("submit_product", { p_product: (np || p).id }); }).then(function () { toast("Produit soumis pour examen", "ok"); back(); }); }, ""));
  }
  clear(box).appendChild(h("div", { class: "stack" }, [btn("← Retour", back, "sm ghost"), h("h2", { text: p ? (pub ? "Modifier « " + loc(p.title) + " »" : "Modifier le brouillon") : "Nouveau produit" }), pub ? notice("Produit publié : seuls le titre, la description, le prix, la couverture et la part affilié peuvent être modifiés, après validation de l'administrateur.", "warn") : null,
    field("Titre", ti), field("Description", de), h("div", { class: "grid2" }, [field("Catégorie", ca, null), pub ? null : field("Devise", cu), field("Prix", pr)]), pub ? null : h("div", { class: "grid2" }, [field("Langue", lg), field("Type de livraison", dl)]), field("Part affilié (%)", af, null), hint, field("Image de couverture (facultatif)", cov),
    pub ? null : h("label", { class: "ck" }, [rc, h("span", { text: "Je confirme avoir le droit de vendre ce produit (je suis l'auteur ou j'ai les droits)." })]), pub ? null : h("div", {}, [h("h3", { text: "Fichiers livrés" }), files]), h("div", { class: "acts" }, acts)]));
}

/* ---------- Affilié ---------- */
function tabAffilie(box) {
  var a = GL.S.affiliate;
  if (!a) { var c = inp({ maxlength: "20", placeholder: "Code souhaité (facultatif)" }); box.appendChild(section("Devenir affilié", [h("p", { class: "muted", text: "Recevez une commission sur chaque vente que vous apportez avec votre lien ou votre code. Vous ne pouvez pas gagner de commission sur vos propres achats." }), field("Votre code (4 à 20 lettres/chiffres)", c), btn("Devenir affilié", function () { return API.rpc("become_affiliate", { p_code: c.value.trim().toUpperCase() || null }).then(function () { toast("Compte affilié créé", "ok"); return afterReload(document.getElementById("app")); }); }, "")])); return; }
  var st = GL.S.atab || "lien", sub = h("div", { class: "stack" });
  box.appendChild(tabs([["lien", "Mon lien"], ["gains", "Gains"], ["soldes", "Soldes"], ["coord", "Coordonnées"], ["promos", "Mon code promo"]], st, function (k) { GL.S.atab = k; V.compte(document.getElementById("app"), true); })); box.appendChild(sub);
  var url = location.origin + "/?ref=" + a.code;
  ({
    lien: function (b) {
      b.appendChild(section("Mon lien affilié", [h("p", { class: "muted", text: "Toute personne qui arrive par ce lien est associée à vous pendant la durée d'attribution (dernier lien cliqué)." }), h("div", { class: "rowx" }, [h("code", { class: "k", text: url }), copyBtn(url, "Copier le lien")]), h("p", { class: "small" }, ["Votre code : ", h("code", { class: "k", text: a.code })])]));
      var st_ = h("div", {}, [loading()]); b.appendChild(section("Clics", [st_]));
      API.rpc("my_affiliate_stats").then(function (rs) { var tot = rs.reduce(function (s, r) { return s + Number(r.clicks); }, 0), byDay = {}; rs.forEach(function (r) { byDay[r.day] = (byDay[r.day] || 0) + Number(r.clicks); });
        clear(st_).appendChild(h("div", { class: "stack" }, [h("div", { class: "kpis" }, [h("div", { class: "kpi" }, [h("span", { text: "Clics comptés" }), h("b", { text: String(tot) })])]), table(["Jour", "Clics"], Object.keys(byDay).sort().reverse().slice(0, 30).map(function (d) { return [dd(d), String(byDay[d])]; }), "Aucun clic pour le moment.")])); }).catch(function (e) { clear(st_).appendChild(notice(errMsg(e), "bad")); });
    },
    gains: function (b) { b.appendChild(loading()); API.select("v_affiliate_sales", { order: "created_at.desc", limit: 100 }).then(function (rs) { clear(b).appendChild(table(["Date", "Réf.", "Type", "Montant", "Disponible le", "Commande"], rs.map(function (r) { return [dd(r.created_at), r.ref, r.entry_type === "reversal" ? "Remboursement" : "Vente", money(r.amount, r.currency), dd(r.available_at), badge(r.status)]; }), "Aucune commission pour le moment.")); }).catch(function (e) { clear(b).appendChild(notice(errMsg(e), "bad")); }); },
    soldes: function (b) { balancesPanel("affiliate", b); },
    coord: function (b) { b.appendChild(payoutDetailsForm("affiliates", a.id, a)); },
    promos: function (b) { b.appendChild(section("Mon code promo affilié", [h("p", { class: "muted", text: "Offrez une réduction à vos acheteurs. Si un acheteur utilise votre code, la vente vous est attribuée. La réduction est plafonnée par Glore." }), h("div", { id: "ap" })])); promoPanel("affiliate", b.querySelector("#ap")); }
  })[st](sub);
}
