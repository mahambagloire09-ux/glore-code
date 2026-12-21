/* GLORE · routeur, thème, navigation, démarrage */
(function () {
  var APP = $("app");
  var ROUTES = [[/^#?$|^#accueil$/, "home"], [/^#catalogue$/, "catalogue"], [/^#c-(.+)$/, "catalogue"], [/^#p-(.+)$/, "produit"], [/^#v-(.+)$/, "boutique"], [/^#r-(.+)$/, "signaler"], [/^#connexion$/, "connexion"], [/^#compte$/, "compte"], [/^#admin$/, "admin"], [/^#conditions$/, "conditions"]];
  function route() {
    var hash = location.hash || "#accueil", i, m; window.scrollTo(0, 0);
    for (i = 0; i < ROUTES.length; i++) { m = ROUTES[i][0].exec(hash); if (m) { try { GL.views[ROUTES[i][1]](APP, m[1] ? decodeURIComponent(m[1]) : undefined); } catch (e) { clear(APP).appendChild(h("div", { class: "wrap" }, [notice("Erreur d'affichage : " + e.message, "bad")])); } renderNav(hash); return; } }
    clear(APP).appendChild(h("div", { class: "wrap center" }, [h("h1", { text: "Page introuvable" }), link("Retour à l'accueil", "#accueil", "btn")])); renderNav(hash);
  }
  function unread() { return GL.S.unread || 0; }
  function renderNav(hash) {
    var nav = $("menu"); if (!nav) return; hash = hash || location.hash || "#accueil"; clear(nav);
    var S = GL.S, items = [["#catalogue", "Catalogue"]];
    if (S.session) { items.push(["#compte", "Mon compte"]); if (isAdmin()) items.push(["#admin", "Admin"]); } else items.push(["#connexion", "Connexion"]);
    items.forEach(function (it) { var a = h("a", { href: it[0], text: it[1] }); if (hash === it[0] || (it[0] === "#catalogue" && /^#(c|p|v)-/.test(hash))) a.setAttribute("aria-current", "page"); nav.appendChild(a); });
  }
  GL.renderNav = renderNav;
  /* thème clair / sombre */
  function applyTheme(t) { var r = document.documentElement; if (t === "dark" || t === "light") r.setAttribute("data-theme", t); else r.removeAttribute("data-theme"); }
  var th = store("glore-theme"); applyTheme(th);
  $("themeBtn").addEventListener("click", function () { var cur = document.documentElement.getAttribute("data-theme") || (matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light"), nx = cur === "dark" ? "light" : "dark"; store("glore-theme", nx); applyTheme(nx); });
  /* menu mobile */
  var mb = $("menuBtn"); if (mb) mb.addEventListener("click", function () { var o = document.body.classList.toggle("menu-open"); mb.setAttribute("aria-expanded", o ? "true" : "false"); });
  document.addEventListener("click", function (e) { if (e.target.closest && e.target.closest("#menu a")) { document.body.classList.remove("menu-open"); } });

  /* lien affilié ?ref=CODE : enregistre le clic côté serveur (jamais de cookie tiers) puis retire le paramètre de l'adresse */
  function trackRef() {
    var m = /[?&]ref=([A-Za-z0-9]{4,20})/.exec(location.search); if (!m) return Promise.resolve();
    var code = m[1].toUpperCase(); try { history.replaceState(null, "", location.pathname + location.hash); } catch (e) {}
    return fetch((GL.cfg.apiBase || "/api") + "/click", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ code: code }) }).then(function (r) { return r.ok ? r.json() : null; }).then(function (j) { if (j && j.click_id) store("glore-click", { id: j.click_id, at: Date.now(), code: code }); }).catch(function () {});
  }
  /* démarrage */
  loadSession();
  var go = API.ok() ? loadRefs().catch(function () {}).then(function () { return API.fresh(); }).then(loadMe).then(trackRef) : Promise.resolve();
  go.then(function () { if (!API.configured()) { var b = $("banner"); b.hidden = false; } renderNav(); route(); window.addEventListener("hashchange", route); });
})();
