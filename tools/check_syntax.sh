#!/bin/bash
# Vérifie que tous les fichiers JavaScript du site sont syntaxiquement valides. Usage : tools/check_syntax.sh
R=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd); N=0; BAD=0
while IFS= read -r f; do N=$((N+1)); node --check "$f" 2>/tmp/syn.err || { echo "ERREUR : $f"; head -3 /tmp/syn.err; BAD=1; }; done < <(find "$R/glore-site/public/js" "$R/glore-site/functions" "$R/glore-site/tests" -name "*.js" -o -name "*.mjs" | sort)
echo "$N fichiers JavaScript vérifiés"; exit $BAD
