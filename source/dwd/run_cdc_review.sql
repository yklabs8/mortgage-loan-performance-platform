-- Name: run_cdc_review.sql
-- Purpose: recompute the case snapshot and monthly report from the imported warehouse replicas, commit, and list the latest application runs
-- Usage: scripts/run_sql.sh source/dwd/run_cdc_review.sql
-- Requires: cdc_review and load_ads_review_case_monthly exist
-- Called by: run manually or by a scheduler

begin
   cdc_review(10);
   -- The case snapshots, status events, and monthly report commit together.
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
