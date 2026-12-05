#!/usr/bin/env bash
# Name: run_end_to_end.sh
# Purpose: end-to-end test on an empty database, all in Oracle:
#          1. deploy every object from scratch (warehouse, review database, change capture)
#          2. load the sample vintages through external tables, run the quality gate, build every layer in PL/SQL
#          3. select review candidates with the PL/SQL procedure and publish them; a repeated run must change nothing
#          4. start the web application and walk one case through open, assign, note, escalate, close over HTTP
#          5. capture the review changes into the warehouse, reconcile them with OLTP, and recompute the monthly review report
# Usage: LOAN_DW_TARGET=E2E scripts/run_end_to_end.sh <release> <reporting month YYYY-MM-01> <year>...
#        for example: LOAN_DW_TARGET=E2E scripts/run_end_to_end.sh R47 2009-06-01 2006 2007 2010 2015
# Requires: a new Oracle container for the target (see docs/setup.md, "End-to-end test"); passwords for loan_dw, loan_oltp, loan_app, loan_bi,
#           and loan_test saved with python/password_store.py; each archive extracted to ../data/extracted/<release>/sample_<year>/
# Note: it creates accounts and commits data, so it refuses any target other than E2E; the web application listens on port 8091
set -euo pipefail

cd "$(dirname "$0")/.."
[ "${LOAN_DW_TARGET:-}" = "E2E" ] || { echo "Set LOAN_DW_TARGET=E2E: this test deploys from scratch and commits data" >&2; exit 1; }
release="${1:?Usage: $0 <release> <reporting month> <year>...}"
month="${2:?Usage: $0 <release> <reporting month> <year>...}"
shift 2
[ "$#" -gt 0 ] || { echo "Give at least one origination year" >&2; exit 1; }
step() { echo "== $(date '+%H:%M:%S') $*"; }
mkdir -p logs
exchange() {
  local flow="$1"
  local batch
  shift
  batch=$(.venv/bin/python scripts/export_exchange.py "$flow" "$@")
  .venv/bin/python scripts/transfer_exchange.py "$flow" "$batch"
  .venv/bin/python scripts/import_exchange.py "$flow" "$batch"
}

step "1. deploy from scratch"
scripts/0_start_db.sh
pw=$(.venv/bin/python python/password_store.py loan_dw)
printf '%s\n%s\n' "$pw" "$pw" | scripts/1_create_db_user.sh loan_dw
unset pw
scripts/2_create_ods.sh
scripts/5_create_schema.sh
LOAN_DW_TARGET=E2E_OLTP scripts/0_start_db.sh
scripts/create_business_schema.sh

step "2. load ${*} of $release and build the warehouse"
for year in "$@"; do
  dir="../data/extracted/$release/sample_$year"
  scripts/4_load_ods_ext.sh "$release" ods_orig "$dir/sample_orig_$year.txt"
  scripts/4_load_ods_ext.sh "$release" ods_perf "$dir/sample_perf_$year.txt"
  step "   ODS loaded: $year"
done
scripts/run_sql.sh source/ods/gather_ods_stats.sql
scripts/run_sql.sh checks/dq_ods.sql "release_id=$release"
scripts/9_load_dw_release.sh "$release"

step "3. select and publish review candidates for $month"
exchange cdc
exchange candidate "$release" "$month"

step "4. review one case in the web application"
scripts/10_set_demo_passwords.sh
SERVER_PORT=8091 scripts/11_run_app.sh > logs/e2e_app.log 2>&1 &
app_pid=$!
trap 'pkill -P "$app_pid" 2>/dev/null || true; kill "$app_pid" 2>/dev/null || true' EXIT
for _ in $(seq 1 120); do
  curl -fs -o /dev/null http://localhost:8091/login && break
  kill -0 "$app_pid" 2>/dev/null || { echo "The web application stopped; see logs/e2e_app.log" >&2; exit 1; }
  sleep 2
done
LOAN_DW_TARGET=E2E_OLTP .venv/bin/python test/end_to_end_review.py http://localhost:8091 "$month"

step "5. capture review changes and rebuild the monthly review report"
exchange cdc
exchange monthly
scripts/run_sql.sh checks/dq_review_cdc.sql
scripts/run_sql.sh test/e2e_review_report.sql

LOAN_DW_TARGET=E2E_OLTP .venv/bin/python test/end_to_end_review.py http://localhost:8091 "$month" report

step "End-to-end test passed"
