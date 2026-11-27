#!/usr/bin/env bash
# Name: 9_load_dw_release.sh
# Purpose: record the run, validate the ODS gate, and load and check one warehouse release.
# Usage: scripts/9_load_dw_release.sh <release>
set -euo pipefail

cd "$(dirname "$0")/.."
release_id="${1:?Usage: $0 release}"
run_id=$(.venv/bin/python python/etl_log.py start release "$release_id")
finish() {
  local result=$?
  trap - EXIT
  if [ "$result" -eq 0 ]; then
    .venv/bin/python python/etl_log.py end "$run_id" SUCCESS
  else
    .venv/bin/python python/etl_log.py end "$run_id" FAILED
  fi
  exit "$result"
}
trap finish EXIT
scripts/run_sql.sh checks/require_dq_ods.sql "release_id=$release_id"
scripts/run_sql.sh source/dwd/run_load_dw_release.sql "release_id=$release_id"
scripts/run_sql.sh checks/dq_dw.sql "release_id=$release_id"
