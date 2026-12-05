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
step oltp_comments env ORACLE_USER=loan_oltp scripts/run_sql.sh checks/check_comments.sql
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
for entry in 'loan_oltp test_review_workflow' 'loan_oltp test_case_status_trigger' \
  'loan_test test_dim_review_rule' \
  'loan_dw test_dim_review_user' 'loan_test test_review_cdc' \
  'loan_test test_ads_review_case_monthly'; do
  read -r owner suite <<< "$entry"
  step "${suite}_deploy" env ORACLE_USER="$owner" scripts/run_sql.sh "test/$suite.sql"
  step "$suite" env ORACLE_USER="$owner" scripts/run_sql.sh test/run_utplsql.sql "suite_name=$suite"
done
step oltp_read_privileges env ORACLE_USER=loan_oltp scripts/run_sql.sh test/test_oltp_dw_privileges.sql
step dw_write_privileges scripts/run_sql.sh test/test_dw_oltp_write_privileges.sql
step reopen_duration scripts/run_sql.sh test/test_review_reopen_duration.sql
step dq011_bypass env ORACLE_USER=loan_test scripts/run_sql.sh test/test_review_dq011_bypass.sql
echo 'All tests passed'
