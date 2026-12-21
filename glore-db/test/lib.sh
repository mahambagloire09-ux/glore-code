#!/bin/bash
# Mini banc de tests : chaque appel ouvre une session psql avec le rôle et le jeton simulés demandés.
PSQL="psql -X -qAt -v ON_ERROR_STOP=1 -h /var/tmp/glore-pg -p 54329 -U postgres -d ${DB:-g0}"
declare -A ID=( [admin]=a0000000-0000-4000-8000-000000000001 [sell1]=b0000000-0000-4000-8000-000000000001 [sell2]=b0000000-0000-4000-8000-000000000002
  [buy1]=c0000000-0000-4000-8000-000000000001 [buy2]=c0000000-0000-4000-8000-000000000002 [buy3]=c0000000-0000-4000-8000-000000000003
  [aff1]=d0000000-0000-4000-8000-000000000001 [aff2]=d0000000-0000-4000-8000-000000000002 [mal]=e0000000-0000-4000-8000-000000000001 [unc]=e0000000-0000-4000-8000-000000000002 )
PASS=0; FAIL=0; FAILED=(); OUT=""; ERR=""; RC=0
# run <qui> <sql>   qui = anon | service | pg | u:<nom>[:aal1|aal2][:forge]
run() {
  local who="$1" sql="$2" pre="" name aal forge claims
  case "$who" in
    anon) pre="set role anon;";;
    service) pre="set role service_role;";;
    pg) pre="";;
    u:*) IFS=: read -r _ name aal forge <<<"$who"; aal=${aal:-aal1}
         claims="{\"sub\":\"${ID[$name]}\",\"role\":\"authenticated\",\"aal\":\"$aal\""
         [ -n "$forge" ] && claims="$claims,\"app_metadata\":{\"role\":\"admin\",\"roles\":[\"admin\"]},\"user_metadata\":{\"role\":\"admin\",\"is_admin\":true}"
         claims="$claims}"; pre="set request.jwt.claims = '$claims'; set role authenticated;";;
  esac
  local ef; ef=$(mktemp)
  OUT=$(printf '%s\n%s\n' "$pre" "$sql" | $PSQL 2>"$ef"); RC=$?; ERR=$(<"$ef"); rm -f "$ef"
}
# V <qui> <sql> : affiche la sortie (valeur) ou ERREUR:...
V() { run "$1" "$2"; if [ $RC -ne 0 ]; then echo "ERREUR:$ERR" | head -c 300; else echo "$OUT"; fi; }
_rec() { if [ "$1" = ok ]; then PASS=$((PASS+1)); printf '  PASS  %s\n' "$2"; else FAIL=$((FAIL+1)); FAILED+=("$2"); printf '  FAIL  %s\n        %s\n' "$2" "$3"; fi; }
# T <nom> <qui> <sql> <attendu> : la sortie doit valoir exactement <attendu>
T() { run "$2" "$3"; if [ $RC -eq 0 ] && [ "$OUT" = "$4" ]; then _rec ok "$1"; else _rec ko "$1" "attendu='$4' obtenu='${OUT:0:200}' err='${ERR:0:200}'"; fi; }
# E <nom> <qui> <sql> <motif> : la commande doit échouer avec un message qui contient le motif (regex)
E() { run "$2" "$3"; if [ $RC -ne 0 ] && grep -qiE "$4" <<<"$ERR"; then _rec ok "$1"; else _rec ko "$1" "rc=$RC motif='$4' err='${ERR:0:200}' out='${OUT:0:100}'"; fi; }
# S <nom> <qui> <sql> : la commande doit réussir
S() { run "$2" "$3"; if [ $RC -eq 0 ]; then _rec ok "$1"; else _rec ko "$1" "err='${ERR:0:250}'"; fi; }
# C <nom> <valeur_obtenue> <valeur_attendue>
C() { if [ "$2" = "$3" ]; then _rec ok "$1"; else _rec ko "$1" "attendu='$3' obtenu='${2:0:200}'"; fi; }
section() { printf '\n=== %s\n' "$1"; }
summary() { printf '\nRÉSULTAT : %d réussis, %d échoués\n' "$PASS" "$FAIL"; [ $FAIL -eq 0 ] || { printf 'Échecs :\n'; printf ' - %s\n' "${FAILED[@]}"; }; }
