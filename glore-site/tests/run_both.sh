#!/bin/bash
# Lance le test complet deux fois : clés « anciennes » (JWT) puis clés « nouvelles » (sb_publishable_/sb_secret_)
cd $(dirname $0)/..
for MODE in new legacy; do
  ../glore-db/ops/pg_up.sh >/dev/null 2>&1; pkill -f tests/gateway.mjs; sleep 0.5; tests/reset_db.sh
  (KEYSTYLE=$MODE PORT=8787 nohup node tests/gateway.mjs > tests/gw_$MODE.log 2>&1 &); sleep 2
  node tests/e2e.mjs > tests/e2e_$MODE.txt 2>&1
done
for MODE in new legacy; do tests/run_gateway_e2e.sh $MODE >/dev/null 2>&1; done
pkill -f tests/gateway.mjs; echo FINI > tests/run_both.done
