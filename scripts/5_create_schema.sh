#!/usr/bin/env bash
# Name: 5_create_schema.sh
# Purpose: deploy the warehouse dimensions, facts, reports, file exchange, and Tableau read access
# Usage: scripts/5_create_schema.sh
# Requires: oracle-e2e started, the loan_dw account and ODS deployed, and the loan_bi password saved
set -euo pipefail

cd "$(dirname "$0")/.."
export LOAN_DW_TARGET=E2E ORACLE_USER=loan_dw
scripts/setup_exchange.sh
scripts/run_sql.sh source/exchange/cdc_replicas.sql
scripts/run_sql.sh source/exchange/publication_candidates.sql
scripts/run_sql.sh source/oltp/candidate_delivery.sql
scripts/run_sql.sh source/exchange/warehouse_evidence_fk.sql

steps=(
  "source/oltp/dlq_status.sql"
  "source/dq/dq_check_result.sql"
  "source/dq/dq_issue.sql"
  "source/dq/dq_ods_ready.sql"
  "source/dim/dim_date.sql"
  "source/dim/dim_geography.sql"
  "source/dim/dim_servicer.sql"
  "source/dim/dim_delinquency_status.sql"
  "source/dim/dim_zero_balance_code.sql"
  "source/dim/dim_loan.sql"
  "source/dim/dim_case_status.sql"
  "source/dim/dim_review_rule.sql"
  "source/dim/dim_review_user.sql"
  "source/dwd/dwd_loan_monthly_perf.sql"
  "source/dwd/dwd_loan_monthly_perf_stage.sql"
  "source/dwd/dwd_review_case.sql"
  "source/dwd/dwd_review_case_event.sql"
  "source/dwd/etl_cdc_tables.sql"
  "source/dwd/etl_user_event_watermark.sql"
  "source/dws/dws_perf_loan_td.sql"
  "source/dws/dws_mod_loan_td.sql"
  "source/ads/ads_vintage_dlq60_curve.sql"
  "source/ads/ads_dlq_transition_monthly.sql"
  "source/ads/ads_modification_outcome.sql"
  "source/ads/ads_review_case_monthly.sql"
  "source/ads/ads_vintage_dlq60_segment.sql"
  "source/ads/ads_modification_segment.sql"
  "source/ads/ads_cure_redefault_segment.sql"
  "source/ads/ads_final_outcome_segment.sql"
  "source/ops/etl_run_tables.sql"
  "source/dim/load_dim_date.sql"
  "source/dim/load_dim_delinquency_status.sql"
  "source/dim/load_dim_geography.sql"
  "source/dim/load_dim_loan.sql"
  "source/dim/load_dim_review_rule.sql"
  "source/dim/load_dim_review_user.sql"
  "source/dim/load_dim_servicer.sql"
  "source/dim/load_dim_zero_balance_code.sql"
  "source/dim/v_loan_segment.sql"
  "source/dwd/cdc_review.sql"
  "source/dwd/gather_dw_stats.sql"
  "source/dwd/load_dw_release.sql"
  "source/dwd/load_dwd_loan_monthly_perf.sql"
  "source/dws/load_dws_mod_loan_td.sql"
  "source/dws/load_dws_perf_loan_td.sql"
  "source/ads/load_ads_cure_redefault_segment.sql"
  "source/ads/load_ads_dlq_transition_monthly.sql"
  "source/ads/load_ads_final_outcome_segment.sql"
  "source/ads/load_ads_modification_outcome.sql"
  "source/ads/load_ads_modification_segment.sql"
  "source/ads/load_ads_review_case_monthly.sql"
  "source/ads/load_ads_vintage_dlq60_curve.sql"
  "source/ads/load_ads_vintage_dlq60_segment.sql"
  "source/rpt/rpt_views.sql"
  "source/exchange/candidate_publish.sql"
  "source/exchange/warehouse_exchange.sql"
)

for step in "${steps[@]}"; do
  echo "== $step"
  scripts/run_sql.sh "$step" >/dev/null
done
scripts/12_create_bi_user.sh
scripts/run_sql.sh checks/check_invalid_objects.sql
echo "Warehouse schema created"
