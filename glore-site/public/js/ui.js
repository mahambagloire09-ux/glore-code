/* GLORE · composants d'interface réutilisables */
var STATUS = {
  awaiting_payment: ["En attente de paiement", "warn"], payment_submitted: ["Paiement à vérifier", "warn"], paid: ["Payée", "ok"], cancelled: ["Annulée", ""], expired: ["Expirée", ""],
  refunded: ["Remboursée", ""], partially_refunded: ["Remboursée en partie", "warn"], disputed: ["Litige", "bad"],
  draft: ["Brouillon", ""], in_review: ["En examen", "warn"], published: ["Publié", "ok"], rejected: ["Refusé", "bad"], removed: ["Retiré", "bad"], archived: ["Archivé", ""],
  pending: ["En attente", "warn"], approved: ["Approuvé", "ok"], suspended: ["Suspendu", "bad"], closed: ["Fermé", ""], active: ["Actif", "ok"], deleted: ["Supprimé", ""],
  requested: ["Demandé", "warn"], paid_out: ["Versé", "ok"], submitted: ["À vérifier", "warn"], verified: ["Confirmé", "ok"],
  received: ["Reçu", "warn"], under_review: ["En examen", "warn"], upheld: ["Retenu", "bad"], counter_notice: ["Contestation", "warn"],
  open: ["Ouvert", "warn"], cleared: ["Classé", ""], confirmed: ["Confirmé", "bad"], published_review: ["Publié", "ok"], hidden: ["Masqué", ""]
};
function badge(s, ctx) { var k = (ctx === "payout" && s === "paid") ? "paid_out" : s, v = STATUS[k] || [s, ""]; return h("span", { class: "st " + v[1], text: v[0] }); }
function field(label, input, hint) { return h("label", { class: "fld" }, [h("span", { class: "lbl", text: label }), input, hint ? h("span", { class: "hint", text: hint }) : null]); }
function inp(o) { o = o || {}; return h("input", Object.assign({ type: "text", class: "inp", autocomplete: "off" }, o)); }
function sel(opts, val, attrs) { var s = h("select", Object.assign({ class: "inp" }, attrs || {}), opts.map(function (o) { return h("option", { value: o[0], selected: String(o[0]) === String(val) ? true : null, text: o[1] }); })); if (val !== undefined) s.value = val; return s; }
function area(o) { return h("textarea", Object.assign({ class: "inp", rows: "4" }, o || {})); }
function empty(msg, action) { return h("div", { class: "empty" }, [h("p", { text: msg }), action || null]); }
function notice(msg, kind) { return h("div", { class: "notice " + (kind || ""), role: kind === "bad" ? "alert" : "note", text: msg }); }
function loading() { return h("div", { class: "loading", text: "Chargement…" }); }
function btn(label, fn, cls, attrs) { var b = h("button", Object.assign({ type: "button", class: "btn " + (cls || "") }, attrs || {}), [label]); b.addEventListener("click", busy(b, fn)); return b; }
/* Confirmation en deux temps (pas de boîte alert/confirm) : un premier clic arme le bouton, un second confirme */
function btn2(label, confirmLabel, fn, cls) {
  var b = h("button", { type: "button", class: "btn " + (cls || "") }, [label]), armed = false, tm;
  b.addEventListener("click", function () {
    if (b.disabled) return;
    if (!armed) { armed = true; b.textContent = confirmLabel; clearTimeout(tm); tm = setTimeout(function () { armed = false; b.textContent = label; }, 4000); return; }
    armed = false; clearTimeout(tm); b.textContent = label; b.disabled = true;
    Promise.resolve().then(fn).catch(function (e) { toast(errMsg(e), "bad"); }).then(function () { b.disabled = false; });
  });
  return b;
}
function link(label, href, cls) { return h("a", { href: href, class: cls || "" , text: label }); }
function section(title, kids, right) { return h("section", { class: "panel" }, [h("div", { class: "panel-h" }, [h("h2", { text: title }), right || null]), kids]); }
function kv(pairs) { return h("dl", { class: "kv" }, pairs.filter(Boolean).map(function (p) { return [h("dt", { text: p[0] }), h("dd", {}, [p[1]])]; }).reduce(function (a, b) { return a.concat(b); }, [])); }
function table(cols, rows, emptyMsg) {
  if (!rows.length) return empty(emptyMsg || "Rien à afficher.");
  return h("div", { class: "tw" }, [h("table", { class: "t" }, [h("thead", {}, [h("tr", {}, cols.map(function (c) { return h("th", { text: c }); }))]), h("tbody", {}, rows.map(function (r) { return h("tr", {}, r.map(function (c) { return h("td", {}, [c === null || c === undefined ? "" : c]); })); }))])]);
}
function tabs(items, cur, onPick) { return h("div", { class: "tabs", role: "tablist" }, items.map(function (i) { var b = h("button", { type: "button", role: "tab", class: "tab" + (i[0] === cur ? " on" : ""), "aria-selected": i[0] === cur ? "true" : "false", text: i[1] }); b.addEventListener("click", function () { onPick(i[0]); }); return b; })); }
function coverImg(p, cls) { return p && p.cover_path ? h("img", { src: API.publicUrl("covers", p.cover_path), alt: "", class: cls || "cover", loading: "lazy" }) : h("div", { class: (cls || "cover") + " ph", "aria-hidden": "true" }, [h("span", { text: "GLORE" })]); }
function stars(n) { return h("span", { class: "stars", "aria-label": n + " sur 5", text: "★".repeat(n) + "☆".repeat(5 - n) }); }
function copyBtn(text, label) { return btn(label || "Copier", function () { if (navigator.clipboard) return navigator.clipboard.writeText(text).then(function () { toast("Copié"); }, function () { toast("Copie impossible", "bad"); }); toast("Copie impossible", "bad"); }, "sm"); }
function needBase(root) { if (API.ok()) return false; clear(root).appendChild(h("div", { class: "wrap" }, [h("h1", { text: "Base non connectée" }), notice("Ce site n'est pas encore relié à sa base de données. Après la création du projet Supabase, renseignez son URL et sa clé publique dans js/config.js (voir le guide de déploiement). Aucune donnée n'est affichée tant que la base n'est pas connectée.", "warn")])); return true; }
function needLogin(root, msg) { clear(root).appendChild(h("div", { class: "wrap narrow" }, [h("h1", { text: "Connexion requise" }), h("p", { class: "sub", text: msg || "Connectez-vous pour continuer." }), link("Se connecter", "#connexion", "btn primary")])); }
