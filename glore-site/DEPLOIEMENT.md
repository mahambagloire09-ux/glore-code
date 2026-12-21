# GLORE · mise en ligne (offres gratuites Supabase + Cloudflare Pages + GitHub)

La procédure pas à pas pour Android est dans le document « Procédure Android GLORE ». Ce fichier résume les points techniques.

## GitHub : structure du dépôt et envoi du code
- Le dépôt contient, à sa racine : `glore-db/`, `glore-site/`, `tools/`, `.github/workflows/`, `README.md`, `.gitignore`, `.gitattributes`. Un fichier `.gitignore` empêche d'envoyer par erreur des clés, des sauvegardes ou des fichiers de test temporaires.
- **Cloudflare Pages : « Root directory » = `glore-site`** (réglage avancé), sortie `public`. Sans cela, le dossier `functions/` n'est pas trouvé. Réglage jamais essayé sur un vrai Cloudflare.
- **Workflows** (dossier `.github/workflows/`) : `ci.yml` (recherche de secrets, syntaxe JavaScript, SQL complet à jour), `cron.yml` (tâche horaire ; ne fait rien tant que les secrets `SITE_URL` et `CRON_SECRET` sont absents), `import-zip.yml` (envoi depuis un téléphone). Aucun n'a été exécuté sur GitHub ; les scripts qu'ils appellent (`tools/`) et la logique d'import ont été essayés en local, y compris sur de faux secrets.
- **Envoi depuis un téléphone sans envoyer de dossiers :** (1) dans le dépôt, « Add file → Create new file », taper le nom `.github/workflows/import-zip.yml` (les « / » créent les dossiers) et coller le texte du fichier ; (2) « Add file → Upload files » : déposer **un seul fichier**, renommé `import.zip` (le zip du projet) ; (3) l'onglet Actions montre l'import : il refuse le zip s'il contient une clé ou un chemin dangereux, ignore le dossier `.github/`, puis enregistre les fichiers. Les deux autres workflows (`ci.yml`, `cron.yml`) se créent de la même façon, en collant leur texte. GitHub interdit à un workflow de modifier les workflows : c'est pourquoi ils sont créés à la main.
- Le dépôt reste **privé**. Le second dépôt privé `glore-backups` (sauvegardes chiffrées) est séparé : il ne reçoit jamais le code ni les clés.

## Clés Supabase
- Nouveaux projets : clé **publishable** (publique, dans `public/js/config.js`) et clé **secret** (seulement dans les variables secrètes Cloudflare : `SERVICE_KEY`). Ces clés ne sont PAS des JWT : le site les envoie dans l'en-tête `apikey` uniquement.
- Anciennes clés `anon` / `service_role` (JWT) : toujours acceptées par le site ; Supabase annonce leur abandon d'ici fin 2026.
- Variables Cloudflare (type Secret) : `SUPABASE_URL`, `ANON_KEY` (= clé publishable), `SERVICE_KEY` (= clé secret), `VISITOR_SALT`, `CRON_SECRET`, facultatif `TELEGRAM_TOKEN`, `TELEGRAM_CHAT_ID`.

## Base de données
1. SQL Editor : `glore-db/migrations/GLORE_installation_complete.sql` (001 à 004 + 006 verrou des paiements + 007 passerelle de paiement + pays + données neutres, chargé sans erreur sur la copie locale), puis `005_storage_policies.sql` (jamais testé hors Supabase).
2. Authentication : e-mail activé, MFA TOTP activé. « Confirm email » : sans service d'e-mail personnalisé, Supabase n'envoie qu'aux membres de l'équipe (2 messages/heure) ; à 0 $ il faut désactiver cette option. **Décision validée (2026-11-20) : désactivée UNIQUEMENT pendant les tests privés ; elle doit être réactivée, avec une solution d'e-mail fiable, avant toute ouverture publique et avant tout paiement réel** (le verrou de paiement l'exige, voir ci-dessous).
3. Premier administrateur : voir l'étape 4 de la procédure (jamais depuis le site).

## Tâches planifiées
`ops/cron.yml` → `.github/workflows/cron.yml` (secrets GitHub `SITE_URL`, `CRON_SECRET`). Non testé. Cette tâche interroge la base chaque heure, ce qui devrait aussi éviter la mise en pause du projet gratuit après une semaine sans activité (non vérifié).

## Sauvegardes
`glore-db/README_OPS.md`. Chiffrement et restauration testés en local. Le modèle GitHub Actions n'a jamais été exécuté ; utiliser l'adresse « Session pooler » de Supabase (la connexion directe est en IPv6, les machines GitHub n'ont que l'IPv4). Ne contient ni les fichiers vendus ni les facteurs de double authentification.

## Verrou strict des paiements réels (migration 006)
- Fermé par défaut. Tant qu'il est fermé : aucun moyen de paiement ne peut être activé (ni par l'admin du site, ni par l'API, ni par la clé service, ni même par le propriétaire de la base) et `create_order` refuse toute commande (`real_payments_locked`).
- Seul le propriétaire de la base peut l'ouvrir, depuis l'éditeur SQL Supabase, avec : référence du projet (20 lettres), empreinte SHA-256 du rapport de tests réels, confirmation d'e-mail réactivée, justification. Chaque ouverture/fermeture est journalisée (journal non effaçable).
- Avant d'ouvrir, vérifier dans l'éditeur SQL : `select session_user, current_setting('request.jwt.claims', true);` → doit afficher `postgres` et une valeur vide. Sinon l'ouverture sera refusée (comportement sûr).
- Ouverture : `select app.unlock_real_payments('<réf. projet>', '<sha256 du rapport>', true, '<justification>');` — Fermeture d'urgence : `select app.relock_real_payments('<raison>');` (désactive aussitôt tous les moyens).
- Une base restaurée depuis une sauvegarde repart TOUJOURS verrouillée.
- Limite : la base ne peut pas vérifier elle-même que les tests réels ont eu lieu ; elle impose un geste volontaire, des preuves nommées et une trace. Testé en local (38 tests dédiés) ; jamais sur un vrai Supabase.

## Passerelle de paiement (migration 007) — état réel
**Ce qui existe et est testé en local :** noyau de la passerelle (tentatives de paiement avec 8 statuts, idempotence, webhooks signés + revérifiés auprès du prestataire, rejeu sans effet, sous/sur-paiement jamais confirmé automatiquement, journal des faux appels plafonné), devis détaillé avant commande (prix, taux de change, réduction, livraison numérique, frais de paiement et de conversion, total, devise de règlement du vendeur), suivi du paiement, reçu, vues d'administration (prestataires, paiements récents, webhooks). Seul prestataire écrit : un **faux prestataire de TEST (sandbox)**.
**Ce qui n'existe PAS :** aucun vrai prestataire (mobile money, cartes, PayPal, Stripe, crypto) : ils sont listés « Prévu — non disponible » et ne peuvent pas être activés. Pas de versements automatiques, pas de produits physiques/livraison. Frais de paiement et de conversion : toujours 0 pour l'instant (à décider : qui supporte les frais du prestataire). Les taux de change restent saisis à la main (source fiable à choisir). Les devises XAF, XOF, NGN, GHS, KES, ZAR, GBP, CAD existent mais sont inactives.
**Deux projets Supabase séparés (recommandé) :**
- *Production* : installer `GLORE_installation_complete.sql` tel quel. Base de nature « production » : le bac à sable n'y existe pas et n'y peut pas exister. Ne PAS définir `GLORE_SANDBOX` ni `SANDBOX_WEBHOOK_SECRET`.
- *Test (staging)* : même installation, puis exécuter `glore-db/migrations/staging_declare.sql` (propriétaire de la base, éditeur SQL). **Définitif** : une base staging ne peut plus jamais ouvrir les paiements réels. Dans le projet Cloudflare de test seulement : `GLORE_SANDBOX=1` et `SANDBOX_WEBHOOK_SECRET` (valeur aléatoire longue, variable secrète). Un bandeau « ENVIRONNEMENT DE TEST » s'affiche alors sur tout le site.
- Dans l'administration (Réglages) du projet de test : activer le prestataire « Test (sandbox) », puis le moyen « Paiement de TEST ». Les boutons de simulation (réussi, échec, insuffisant, excédentaire, en cours) apparaissent sur la page de paiement.
- Après une restauration d'une base staging, les moyens de paiement sont désactivés (sécurité) : réactiver le moyen de test.
**Webhooks :** adresse `/api/webhook/<prestataire>` (Cloudflare Pages Function). Elle est publique par nature : ajouter une règle de limitation de débit Cloudflare (gratuite) sur ce chemin. La base plafonne déjà le journal des faux appels à 200 par heure. Aucun statut « payé » n'est jamais accepté sur la seule foi du message reçu : le serveur interroge le prestataire, puis la base applique le résultat une seule fois.
**Limites :** jamais exécuté sur un vrai Supabase ni sur Cloudflare Pages réel ; fonctions testées via une passerelle locale équivalente.
**Écueil de la passerelle de test :** la page d'achat charge les moyens de paiement au démarrage ; après activation par l'admin, l'acheteur doit recharger la page.

## Avant l'ouverture publique (liste de contrôle)
1. Tests réels sur un vrai projet Supabase effectués et rapport conservé (empreinte SHA-256).
2. « Confirm email » réactivé + solution d'envoi d'e-mails fiable compatible 0 $ (à étudier : aucune n'est validée à ce jour).
3. Textes juridiques rédigés (page « Conditions » vide aujourd'hui).
4. Bornes de commission affiliée (5–50 % proposées) confirmées par vous.
5. Sauvegarde chiffrée réalisée et restauration testée sur le vrai projet.
6. Seulement ensuite : ouverture du verrou (paiements réels).

## Non vérifié
Vrai Supabase (règles de sécurité via PostgREST, vrai TOTP, vrai Storage, déclaration staging dans l'éditeur SQL), vrais prestataires de paiement, Cloudflare Pages Functions en production, GitHub Actions, envoi d'e-mails, deux paiements simultanés, textes juridiques (page « Conditions » vide), traductions anglaises.
