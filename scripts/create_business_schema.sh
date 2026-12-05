#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export LOAN_DW_TARGET=E2E_OLTP ORACLE_USER=loan_oltp
scripts/6_create_oltp_user.sh
scripts/7_create_test_user.sh
scripts/setup_exchange.sh
for file in oltp_tables oltp_triggers oltp_seed dlq_status; do
  scripts/run_sql.sh "source/oltp/$file.sql"
done
scripts/run_sql.sh source/oltp/candidate_delivery.sql
scripts/run_sql.sh source/exchange/business_evidence_fk.sql
scripts/run_sql.sh source/exchange/business_report.sql
scripts/run_sql.sh source/exchange/business_exchange.sql
scripts/run_sql.sh source/ops/grant_oltp_to_test.sql
scripts/8_create_app_user.sh
scripts/run_sql.sh checks/check_invalid_objects.sql
