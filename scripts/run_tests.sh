#!/usr/bin/env bash
# Run after run_end_to_end.sh has populated the end-to-end database.
set -euo pipefail
cd "$(dirname "$0")/.."
export LOAN_DW_TARGET=E2E
mkdir -p logs/tests
step() {
  local name="$1"
  shift
  echo "== $name"
  if "$@" > "logs/tests/$name.log" 2>&1; then
    return
  else
    local result=$?
    tail -n 15 "logs/tests/$name.log" >&2
    exit "$result"
  fi
}
step ruff .venv/bin/ruff check python test
step ruff_format .venv/bin/ruff format --check python test
step sqlfluff .venv/bin/sqlfluff lint source checks test
step dw_comments scripts/run_sql.sh checks/check_comments.sql
step oltp_comments env LOAN_DW_TARGET=E2E_OLTP ORACLE_USER=loan_oltp scripts/run_sql.sh checks/check_comments.sql
step rule_sync scripts/run_sql.sh source/dim/run_load_dim_review_rule.sql
step cdc scripts/run_sql.sh source/dwd/run_cdc_review.sql
step app_privileges .venv/bin/python python/check_app_privileges.py
step python .venv/bin/python -m unittest discover -s test -p 'test_*.py'
step java scripts/11_run_app.sh test
step utplsql_available .venv/bin/python -c '
import sys
sys.path.insert(0, "python")
from db import connect_test_database
with connect_test_database() as conn, conn.cursor() as cur:
    cur.execute("select count(*) from all_objects where owner=\x27UT3\x27 and object_name=\x27UT\x27 and object_type=\x27PACKAGE\x27 and status=\x27VALID\x27")
    if cur.fetchone()[0] != 1:
        sys.exit("utPLSQL is not installed or not granted to this account; see docs/setup.md, Tests: utPLSQL installation before deploying suites")
'
for suite in test_review_workflow test_dim_review_rule test_dim_review_user; do
  step "${suite}_deploy" scripts/run_sql.sh "test/$suite.sql"
  step "$suite" scripts/run_sql.sh test/run_utplsql.sql "suite_name=$suite"
done
step test_case_status_trigger env LOAN_DW_TARGET=E2E_OLTP ORACLE_USER=loan_oltp \
  scripts/run_sql.sh test/test_case_status_trigger.sql
step test_review_cdc scripts/run_sql.sh test/test_review_cdc.sql
step test_ads_review_case_monthly scripts/run_sql.sh test/test_ads_review_case_monthly.sql
step reopen_duration scripts/run_sql.sh test/test_review_reopen_duration.sql
step dq011_bypass scripts/run_sql.sh test/test_review_dq011_bypass.sql
echo 'All tests passed'
