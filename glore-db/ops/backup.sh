#!/usr/bin/env bash
# GLORE · Sauvegarde chiffrée. Aucune donnée en clair ne quitte ce script : tout est chiffré avec la CLÉ PUBLIQUE age.
# La clé PRIVÉE de déchiffrement n'est jamais utilisée ici et ne doit jamais être placée dans un dépôt.
# Usage : PGCONN="<chaîne de connexion libpq>" AGE_RECIPIENT="age1..." ops/backup.sh <dossier_sortie>
set -euo pipefail
: "${PGCONN:?chaîne de connexion requise (PGCONN)}"
: "${AGE_RECIPIENT:?clé publique age requise (AGE_RECIPIENT)}"
case "$AGE_RECIPIENT" in age1*) ;; *) echo "AGE_RECIPIENT doit être une clé PUBLIQUE age (age1...)"; exit 2;; esac
OUT=${1:?dossier de sortie}; mkdir -p "$OUT"
TS=$(date -u +%Y%m%dT%H%M%SZ); W=$(mktemp -d); umask 077; trap 'rm -rf "$W"' EXIT
# 1) Schéma + règles + données de l'application (public + app) ; 2) comptes d'authentification (table auth.users, données seules)
pg_dump "$PGCONN" -Fc --no-owner --schema=public --schema=app -f "$W/main.dump"
pg_dump "$PGCONN" -Fc --no-owner --data-only --table=auth.users -f "$W/auth_users.dump"
# 3) Manifeste (à l'intérieur de l'archive chiffrée) : version, dates, nombre de lignes par table, tête des chaînes de hachage
{
  echo "glore-backup-manifest-v1"; echo "created_utc=$TS"; psql "$PGCONN" -qAt -c "select 'server='||version()"
  psql "$PGCONN" -qAt -c "select format('select %L||count(*) from public.%I;', 'rows|'||tablename||'|', tablename) from pg_tables where schemaname='public' order by tablename" | psql "$PGCONN" -qAt
  for t in commission_ledger audit_log payout_events exchange_rates platform_transfers report_events; do
    psql "$PGCONN" -qAt -c "select 'head|$t|'||coalesce((select seq||':'||row_hash from public.$t order by seq desc limit 1),'vide')"; done
} > "$W/manifest.txt"
tar -C "$W" -cf "$W/bundle.tar" main.dump auth_users.dump manifest.txt
age -r "$AGE_RECIPIENT" -o "$OUT/glore-$TS.tar.age" "$W/bundle.tar"
( cd "$OUT" && sha256sum "glore-$TS.tar.age" > "glore-$TS.tar.age.sha256" )
echo "$OUT/glore-$TS.tar.age"
