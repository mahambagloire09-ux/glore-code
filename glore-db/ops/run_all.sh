#!/bin/bash
# Recrée la base de test à vide, charge les migrations, exécute toute la suite. Usage : ops/run_all.sh [fichier_sortie]
S=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)
OUT=${1:-$S/out/tests_latest.txt}
$S/ops_reload.sh > $S/out/reload.txt 2>&1 || { cat $S/out/reload.txt; exit 1; }
DB=g0 bash $S/test/run_tests.sh > "$OUT" 2>&1
grep -c "  PASS" "$OUT" | sed 's/^/réussis: /'; grep -c "  FAIL" "$OUT" | sed 's/^/échoués: /'
