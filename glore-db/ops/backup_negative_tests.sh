#!/usr/bin/env bash
# Cas d'échec de la sauvegarde. Usage : ops/backup_negative_tests.sh <fichier.tar.age> <clé_privée_correcte> <autre_clé_privée>
S=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)
F=$1; GOOD=$2; BAD=$3; W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; ok=0; ko=0
res() { if [ "$1" = ok ]; then ok=$((ok+1)); echo "  PASS  $2"; else ko=$((ko+1)); echo "  FAIL  $2"; fi; }
age -d -i "$GOOD" -o "$W/good.tar" "$F" 2>/dev/null && res ok "la bonne clé déchiffre" || res ko "la bonne clé déchiffre"
if age -d -i "$BAD" -o "$W/bad.tar" "$F" 2>/dev/null; then res ko "une AUTRE clé ne doit pas déchiffrer"; else res ok "une autre clé ne peut PAS déchiffrer"; fi
cp "$F" "$W/t.age"; printf '\xff' | dd of="$W/t.age" bs=1 seek=2000 conv=notrunc 2>/dev/null
if age -d -i "$GOOD" -o "$W/t.tar" "$W/t.age" 2>/dev/null; then res ko "fichier falsifié accepté"; else res ok "un octet modifié : le déchiffrement échoue (authentifié)"; fi
cp "$F.sha256" "$W/t.age.sha256"; sed -i 's/glore-[0-9TZ]*\.tar\.age/t.age/' "$W/t.age.sha256"
if (cd "$W" && sha256sum -c t.age.sha256 >/dev/null 2>&1); then res ko "empreinte non vérifiée"; else res ok "un octet modifié : l'empreinte sha256 ne correspond plus"; fi
head -c 1000 "$F" > "$W/trunc.age"
if age -d -i "$GOOD" -o "$W/x.tar" "$W/trunc.age" 2>/dev/null; then res ko "fichier tronqué accepté"; else res ok "fichier tronqué refusé"; fi
n=$(grep -a -c -E 'GL-[0-9A-F]{6}|Boutique|243970|PAY-00|@test\.local|admin@|payout_details|MP-A-0001|Ebook P2' "$F" || true)
[ "$n" = 0 ] && res ok "aucune donnée lisible dans le fichier chiffré (noms, références, téléphones, e-mails)" || res ko "données lisibles trouvées ($n)"
# contrôle : le même motif EST présent dans la sauvegarde déchiffrée (le test de recherche fonctionne)
tar -C "$W" -xf "$W/good.tar" main.dump; m=$(pg_restore -f - "$W/main.dump" | grep -a -c -E 'Boutique|MP-A-0001' || true); [ "$m" -gt 0 ] && res ok "contrôle : ces mots existent bien dans la version déchiffrée ($m lignes) → le test précédent est valable" || res ko "contrôle du test"
if AGE_RECIPIENT="$(grep -o 'AGE-SECRET-''KEY-[0-9A-Z]*' "$GOOD" | head -1)" PGCONN="host=/var/tmp/glore-pg port=54329 user=postgres dbname=g0" "$S/ops/backup.sh" "$W/out" >/dev/null 2>&1; then res ko "clé privée acceptée comme destinataire"; else res ok "le script refuse une clé PRIVÉE à la place de la clé publique"; fi
leak=$(grep -r -l "AGE-SECRET-""KEY" "$S/ops" "$S/migrations" "$S/test" "$S/ops_reload.sh" 2>/dev/null | wc -l); [ "$leak" = 0 ] && res ok "aucune clé privée dans les fichiers destinés au dépôt (ops, migrations, test)" || res ko "clé privée trouvée dans le code"
d=$(dirname "$F"); leak2=$(grep -r -l -a "AGE-SECRET-""KEY" "$d" 2>/dev/null | wc -l); [ "$leak2" = 0 ] && res ok "aucune clé privée dans le dossier des sauvegardes" || res ko "clé privée dans le dossier des sauvegardes"
echo "RÉSULTAT : $ok réussis, $ko échoués"
