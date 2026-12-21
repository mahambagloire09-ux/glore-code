# GLORE — base de données : mode d'emploi (version de test locale)

## Ce que contient ce dossier
- `migrations/001_schema.sql` tables · `002_helpers.sql` fonctions internes · `003_functions.sql` fonctions appelables (commandes, paiements, commissions, remboursements, versements…)
- `migrations/004_security.sql` droits, RLS, protections des journaux, garde-fous · `006_launch_gate.sql` verrou strict des paiements réels (fermé par défaut ; testé en local) · `005_storage_policies.sql` stockage privé (**non testé**) · `seed.sql` données neutres (aucun taux de commission)
- `migrations/007_payment_gateway.sql` passerelle de paiement (tentatives, webhooks, faux prestataire de TEST réservé aux bases « staging ») · `staging_declare.sql` à exécuter UNIQUEMENT sur le projet de test (définitif)
- `test/` : suite de tests (`run_tests.sh`), vérifications après restauration (`post_restore_checks.sh`), imitation de Supabase pour tests locaux (`00_supabase_stubs.sql` — **ne jamais exécuter sur Supabase**)
- `ops/` : `backup.sh`, `restore_test.sh`, `fingerprint.sql`, `pre_restore.sql`, `post_restore.sql`, `backup_negative_tests.sh`, `github-workflow-backup.yml` (**non testé**)
- `out/` : rapports de résultats

## Lancer les tests en local (PostgreSQL 16)
`ops/pg_up.sh` puis `ops/run_all.sh` (recrée une base vide, charge tout, exécute les tests : 449). Tests de la passerelle : `test/run_gateway_tests.sh` (crée ses propres bases jetables « production » et « staging » : 142 tests). Test navigateur du paiement de TEST : `glore-site/tests/run_gateway_e2e.sh`.

## Sauvegarde chiffrée
1. Générer une paire de clés **chez vous** : `age-keygen -o cle_privee.txt`. La ligne « Public key: age1… » est la clé publique. **La clé privée ne va jamais dans GitHub ni ne m'est envoyée.** Gardez-la en 2 endroits (sans elle, les sauvegardes sont illisibles).
2. `PGCONN="…" AGE_RECIPIENT="age1…" ops/backup.sh dossier/` → fichier `.tar.age` + `.sha256`.
3. Restaurer : `ops/pre_restore.sql` (INDISPENSABLE : retire les droits par défaut) → `pg_restore` → `ops/post_restore.sql`, puis `ops/restore_test.sh` pour comparer.
**Un test de restauration doit être refait régulièrement, et sur un vrai projet Supabase avant le lancement.**
