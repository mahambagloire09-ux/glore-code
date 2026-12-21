#!/bin/bash
# Test navigateur du paiement de TEST (base « staging » jetable g_stage). Usage : tests/run_gateway_e2e.sh [new|legacy]
cd $(dirname $0)/..
MODE=${1:-new}
../glore-db/ops/pg_up.sh >/dev/null 2>&1; pkill -f tests/gateway.mjs; sleep 0.5; tests/reset_db.sh g_stage staging
(DB=g_stage KEYSTYLE=$MODE PORT=8787 nohup node tests/gateway.mjs > tests/gwg_$MODE.log 2>&1 &); sleep 2
DB=g_stage PLAYWRIGHT_BROWSERS_PATH=/opt/pw-browsers node tests/e2e_gateway.mjs > tests/e2e_gateway_$MODE.txt 2>&1
pkill -f tests/gateway.mjs; tail -3 tests/e2e_gateway_$MODE.txt
