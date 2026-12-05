-- Verify report totals, open and closed cases, and repeatable recomputation.
declare
   l_month date;
   l_dw_cases number;
   l_ads_cases number;
   l_row_count number;
   l_rerun_rows number;
   l_closed number;
   l_escalated number;
   l_days number;
begin
   select trunc(opened_at, 'MM') into l_month
   from dwd_review_case
   where current_status = 'CLOSED' and was_escalated = 'Y'
   order by case_id fetch first 1 row only;

   insert into dwd_review_case (
      case_id, case_number, candidate_id, rule_version_key, data_source
      , loan_identifier, loan_key, reporting_month, reporting_date_key
      , source_release_id, current_status, opened_by_user_id, opened_at
      , opened_date_key, was_escalated, status_change_count, annotation_count
      , source_updated_at, was_reopened
   )
   select
      -801 as case_id
      , 'TEST-OPEN' as case_number
      , -801 as candidate_id
      , rule_version_key
      , data_source
      , loan_identifier
      , loan_key
      , reporting_month
      , reporting_date_key
      , source_release_id
      , 'OPEN' as current_status
      , opened_by_user_id
      , opened_at
      , opened_date_key
      , 'N' as was_escalated
      , 1 as status_change_count
      , 0 as annotation_count
      , source_updated_at
      , 'N' as was_reopened
   from dwd_review_case
   where current_status = 'CLOSED' and was_escalated = 'Y'
   order by case_id fetch first 1 row only;

   load_ads_review_case_monthly;
   select count(*) into l_dw_cases from dwd_review_case;
   select
      count(*) as report_rows
      , sum(case_count) as case_total
   into l_row_count, l_ads_cases
   from ads_review_case_monthly;
   if l_ads_cases != l_dw_cases then
      raise_application_error(-20803, 'The case totals disagree');
   end if;

   select
      sum(closed_count) as closed_count
      , sum(escalated_count) as escalated_count
      , sum(total_days_to_close) as total_days_to_close
   into l_closed, l_escalated, l_days from ads_review_case_monthly
   where opened_month = l_month and current_status = 'CLOSED';
   if l_closed is null or l_closed < 1 or l_escalated < 1 or l_days < 0 then
      raise_application_error(
         -20804, 'The escalated and closed case is missing'
      );
   end if;

   select sum(total_days_to_close) into l_days from ads_review_case_monthly
   where opened_month = l_month and current_status = 'OPEN';
   if l_days is null or l_days != 0 then
      raise_application_error(
         -20805, 'The open case should show zero days to close'
      );
   end if;

   load_ads_review_case_monthly;
   select
      count(*) as report_rows
      , sum(case_count) as case_total
   into l_rerun_rows, l_ads_cases
   from ads_review_case_monthly;
   if l_rerun_rows != l_row_count or l_ads_cases != l_dw_cases then
      raise_application_error(-20806, 'Recomputation changed report totals');
   end if;
   rollback;
   dbms_output.put_line('Monthly report checks passed');
   exception
      when others then
         rollback;
         raise;
end;
/
