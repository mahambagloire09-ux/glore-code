#!/bin/bash
# Cherche des secrets dans le dépôt (ou un dossier). Code de sortie 1 si quelque chose est trouvé. Usage : tools/scan_secrets.sh [dossier]
D=${1:-$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)}; BAD=0
chk() { local out; out=$(grep -rIEn --exclude-dir=.git --exclude-dir=node_modules --exclude=scan_secrets.sh --exclude=import-zip.yml -e "$2" "$D" 2>/dev/null | grep -v -E "$3" | cut -c1-160 | head -5); [ -n "$out" ] && { echo "TROUVÉ ($1) :"; echo "$out"; BAD=1; }; true; }
chk "clé privée" "AGE-SECRET-KEY-[0-9A-Z]{10,}|BEGIN [A-Z ]*PRIVATE KEY" "^$"
chk "jeton JWT" "eyJ[A-Za-z0-9_-]{15,}\.[A-Za-z0-9_-]{10,}" "^$"
chk "clé Supabase sb_*" "sb_(secret|publishable)_[A-Za-z0-9_-]{8,}" "clef-de-test"
chk "jeton GitHub" "gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{20,}" "^$"
chk "clé Stripe/PayPal" "sk_live_[A-Za-z0-9]{10,}|rk_live_[A-Za-z0-9]{10,}" "^$"
chk "chaîne de connexion PostgreSQL avec mot de passe" "postgres(ql)?://[^:@/ ]+:[^@ ]{4,}@" "exemple|VOTRE|<"
[ $BAD -eq 0 ] && echo "analyse des secrets : rien trouvé" || echo "ÉCHEC : retirer ces valeurs avant de continuer"
exit $BAD
