#!/bin/bash
# Recrée la base de test g_site (copie fidèle des migrations 001-004 + 006 + données de départ neutres)
D=$(cd "$(dirname "$0")/../../glore-db" && pwd)   # le dossier glore-db doit être à côté de glore-site
P="psql -q -h /var/tmp/glore-pg -p 54329 -U postgres"
DBN=${1:-g_site}
$P -d postgres -v ON_ERROR_STOP=1 -c "drop database if exists $DBN with (force)" -c "create database $DBN" || exit 1
for f in test/00_supabase_stubs.sql migrations/001_schema.sql migrations/002_helpers.sql migrations/003_functions.sql migrations/004_security.sql migrations/006_launch_gate.sql migrations/007_payment_gateway.sql migrations/countries_seed.sql migrations/seed.sql; do
  $P -d $DBN -v ON_ERROR_STOP=1 -f $D/$f >/dev/null 2>&1 || { echo "ERREUR dans $f"; exit 1; }
done; [ "$2" = "staging" ] && $P -d $DBN -v ON_ERROR_STOP=1 -c "select app.set_database_kind('staging')" >/dev/null
echo "$DBN prête ${2:-}"
