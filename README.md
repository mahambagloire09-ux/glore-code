# GLORE · place de marché de produits numériques

Dépôt **privé**. Budget 0 $ : GitHub + Supabase + Cloudflare Pages, offres gratuites.

| Dossier | Contenu |
|---|---|
| `glore-db/` | Base de données : migrations SQL, tests, sauvegardes chiffrées. Fichier à coller dans Supabase : `glore-db/migrations/GLORE_installation_complete.sql` |
| `glore-site/` | Site (`public/`), fonctions serveur Cloudflare (`functions/`), tests navigateur (`tests/`), guide (`DEPLOIEMENT.md`) |
| `tools/` | Outils de contrôle : `scan_secrets.sh`, `check_syntax.sh`, `build_install_sql.sh` |
| `.github/workflows/` | `ci.yml` (contrôles), `cron.yml` (tâche horaire), `import-zip.yml` (envoi du code depuis un téléphone) |

## Réglages Cloudflare Pages (le dépôt contient deux dossiers)
- **Root directory : `glore-site`** (indispensable : le dossier `functions/` doit se trouver à la racine du projet Cloudflare)
- Framework : None · Build command : vide · Build output directory : `public`
- Variables secrètes : voir `glore-site/DEPLOIEMENT.md`

## Règles
- Aucun secret dans le dépôt (`tools/scan_secrets.sh`). La clé « secret » de Supabase ne va que dans les variables de Cloudflare.
- Après toute modification d'une migration : `tools/build_install_sql.sh` pour régénérer `GLORE_installation_complete.sql`.
- Paiements réels : verrouillés en base (migration 006). Voir `glore-site/DEPLOIEMENT.md`.
