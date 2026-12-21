#!/usr/bin/env bash
# GLORE · Test de restauration. Usage : ops/restore_test.sh <fichier.tar.age> <clé_privée_age> <base_source_pour_comparaison> [base_cible]
# La clé privée n'est lue que sur cette machine, jamais copiée dans un dépôt.
set -euo pipefail
S=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)
FILE=${1:?fichier .age}; KEY=${2:?clé privée}; SRC=${3:?base source}; DST=${4:-g_restore}
P="psql -X -q -h /var/tmp/glore-pg -p 54329 -U postgres"; W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
echo "1) Vérification de l'empreinte du fichier chiffré"; ( cd "$(dirname "$FILE")" && sha256sum -c "$(basename "$FILE").sha256" )
echo "2) Déchiffrement avec la clé privée"; age -d -i "$KEY" -o "$W/bundle.tar" "$FILE"; tar -C "$W" -xf "$W/bundle.tar"
echo "3) Création d'une base VIDE et restauration"
$P -d postgres -v ON_ERROR_STOP=1 -c "drop database if exists $DST" -c "create database $DST"
$P -d $DST -v ON_ERROR_STOP=1 -f $S/test/00_supabase_stubs.sql         # TEST UNIQUEMENT : imite rôles/auth de Supabase (déjà présents sur Supabase)
$P -d $DST -v ON_ERROR_STOP=1 -f $S/ops/pre_restore.sql   # indispensable : retire les droits par défaut avant de recréer les objets
pg_restore -l "$W/main.dump" | grep -v -E '^[0-9]+; [0-9]+ [0-9]+ SCHEMA - public ' > "$W/restore.list"   # le schéma public existe déjà dans une base vide
pg_restore -h /var/tmp/glore-pg -p 54329 -U postgres -d $DST --no-owner --exit-on-error -L "$W/restore.list" "$W/main.dump"
pg_restore -h /var/tmp/glore-pg -p 54329 -U postgres -d $DST --no-owner --exit-on-error --data-only "$W/auth_users.dump"
$P -d $DST -v ON_ERROR_STOP=1 -f $S/ops/post_restore.sql
echo "4) Comparaison données + règles (empreinte base source / base restaurée)"
$P -d $SRC -f $S/ops/fingerprint.sql > "$W/fp_src.txt"; $P -d $DST -f $S/ops/fingerprint.sql > "$W/fp_dst.txt"
N=$(wc -l < "$W/fp_src.txt"); echo "   lignes d'empreinte comparées : $N"
for k in data func policy trigger acl colacl schemaacl defacl con idx view rls chain bal; do
  a=$(grep -c "^$k|" "$W/fp_src.txt" || true); b=$(grep -c "^$k|" "$W/fp_dst.txt" || true); printf '   %-9s source=%-4s restaurée=%-4s\n' "$k" "$a" "$b"; done
if diff -u "$W/fp_src.txt" "$W/fp_dst.txt" > "$W/diff.txt"; then echo "   RÉSULTAT : empreintes IDENTIQUES (données et règles)"; else echo "   RÉSULTAT : DIFFÉRENCES :"; head -40 "$W/diff.txt"; exit 1; fi
echo "5) Contenu du manifeste"; head -3 "$W/manifest.txt"; grep -c '^rows|' "$W/manifest.txt" | sed 's/^/   tables listées : /'
