-- Name: run_cdc_review.sql
-- Purpose: run one incremental extraction of the review system (cdc_review, 10-minute overlap window), recompute the monthly review report (load_ads_review_case_monthly), commit, and list the latest extraction runs
-- Usage: scripts/run_sql.sh source/dwd/run_cdc_review.sql
-- Requires: cdc_review and load_ads_review_case_monthly exist
-- Called by: run manually or by a scheduler

begin
   cdc_review(10);
   -- The report and extraction commit together.
   load_ads_review_case_monthly;
   commit;
end;
/

select
   run_id
   , source_name
   , extracted_rows
   , to_char(from_ts, 'yyyy-mm-dd hh24:mi:ss') as from_ts
   , to_char(to_ts, 'yyyy-mm-dd hh24:mi:ss') as to_ts
from etl_cdc_run
order by run_id desc
fetch first 4 rows only;
