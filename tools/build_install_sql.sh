#!/bin/bash
# Reconstruit glore-db/migrations/GLORE_installation_complete.sql à partir des migrations (même ordre que le chargement testé).
# Usage : tools/build_install_sql.sh [fichier_sortie]   (sans argument : écrit le fichier officiel)
set -e
R=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd); M=$R/glore-db/migrations; OUT=${1:-$M/GLORE_installation_complete.sql}
{ cat <<'HDR'
-- GLORE · installation complète en UN fichier (001 → 004 + 006 verrou + 007 passerelle de paiement + pays + données de départ). À coller dans Supabase > SQL Editor puis « Run ».
-- INCLUT LE VERROU DES PAIEMENTS RÉELS (006) : fermé par défaut ; aucun moyen de paiement réel ne peut être activé tant qu'il n'est pas ouvert par le propriétaire de la base.
-- INCLUT LA PASSERELLE DE PAIEMENT (007) : base « production » par défaut (aucun moyen de test). Le projet de TEST se déclare ensuite avec staging_declare.sql.
-- Le fichier 005_storage_policies.sql (stockage des fichiers) reste séparé et n'a jamais été testé hors Supabase.
HDR
for f in 001_schema 002_helpers 003_functions 004_security 006_launch_gate 007_payment_gateway countries_seed seed; do printf '\n-- ====================== %s.sql ======================\n' $f; cat $M/$f.sql; done; } > "$OUT"
echo "écrit : $OUT"
