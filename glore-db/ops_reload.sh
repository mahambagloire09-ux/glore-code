#!/bin/bash
# Recrée la base de test g0 à vide puis charge stubs + migrations (s'arrête à la première erreur)
S=$(cd "$(dirname "$0")" && pwd)
P="psql -q -h /var/tmp/glore-pg -p 54329 -U postgres"
$P -d postgres -v ON_ERROR_STOP=1 -c "drop database if exists g0" -c "create database g0" || exit 1
for f in test/00_supabase_stubs.sql migrations/001_schema.sql migrations/002_helpers.sql migrations/003_functions.sql migrations/004_security.sql migrations/006_launch_gate.sql migrations/007_payment_gateway.sql "$@"; do
  echo "== $f"; $P -d g0 -v ON_ERROR_STOP=1 -f $S/$f 2>&1 | head -6; [ ${PIPESTATUS[0]} -ne 0 ] && { echo "ERREUR dans $f"; exit 1; }
done; echo "CHARGEMENT OK"
