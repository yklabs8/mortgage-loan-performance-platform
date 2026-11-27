-- Name: rpt_views.sql
-- Purpose: the review web application's monthly report reads rpt_review_case_monthly.
--          Dashboard exports read the analysis tables directly.
-- Requires: ads_review_case_monthly and dim_case_status.
-- Called by: scripts/run_sql.sh source/rpt/rpt_views.sql.

create or replace view rpt_review_case_monthly as
select
   a.opened_month
   , a.data_source
   , a.rule_code
   , a.current_status
   , s.status_name
   , a.case_count
   , a.escalated_count
   , a.reopened_count
   , a.closed_count
   , a.total_days_to_close
   , a.refreshed_at
   , case
      when a.closed_count > 0
         then round(a.total_days_to_close / a.closed_count, 1)
   end as avg_days_to_close
from ads_review_case_monthly a
inner join dim_case_status s
   on a.current_status = s.status_code;

-- noqa: disable=LT05
comment on table rpt_review_case_monthly is 'Report view: monthly review report (ads_review_case_monthly) plus status name and average days to close per row';
-- noqa: enable=LT05
