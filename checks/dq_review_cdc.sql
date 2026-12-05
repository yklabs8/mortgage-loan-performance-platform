-- Name: dq_review_cdc.sql
-- Purpose: compare the warehouse CDC replicas with dwd_review_case and dwd_review_case_event by row count and current case status.
--          The total in ads_review_case_monthly must equal the case count in dwd_review_case. Any mismatch raises an error.
--          The control file validates exchanged row counts. CDC does not carry deletions.
-- Usage: scripts/run_sql.sh checks/dq_review_cdc.sql
-- Requires: warehouse_exchange.import_cdc has applied the batch and rebuilt the monthly report
-- Called by: run manually

declare
   l_oltp_cases pls_integer;
   l_dw_cases pls_integer;
   l_oltp_events pls_integer;
   l_dw_events pls_integer;
   l_status_diff pls_integer;
   l_ads_cases pls_integer;
begin
   select count(*)
   into l_oltp_cases
   from risk_review_case;
   select count(*)
   into l_dw_cases
   from dwd_review_case;
   select count(*)
   into l_oltp_events
   from case_status_history;
   select count(*)
   into l_dw_events
   from dwd_review_case_event;
   -- Imported cases whose snapshot is missing or has a different current status.
   select count(*)
   into l_status_diff
   from risk_review_case rrc
   left join dwd_review_case drc
      on rrc.case_id = drc.case_id
   where drc.case_id is null or drc.current_status != rrc.current_status;
   select coalesce(sum(case_count), 0)
   into l_ads_cases
   from ads_review_case_monthly;

   dbms_output.put_line(
      'Cases: OLTP ' || l_oltp_cases || ', warehouse ' || l_dw_cases
      || '; status changes: OLTP '
      || l_oltp_events
      || ', warehouse '
      || l_dw_events
      || '; cases with different current status ' || l_status_diff
      || '; cases in the monthly report ' || l_ads_cases
   );
   if
   l_oltp_cases != l_dw_cases
   or l_oltp_events != l_dw_events
   or l_status_diff > 0
   or l_ads_cases != l_dw_cases
   then
      raise_application_error(
         -20043
         , 'Review system and warehouse disagree (run cdc_review once first?)'
      );
   end if;
end;
/
