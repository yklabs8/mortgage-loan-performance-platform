-- Exercise CDC snapshot and status-event processing with rollback-only warehouse fixtures.
declare
   l_case risk_review_case.case_id%type;
   l_user risk_review_case.updated_by_user_id%type;
   l_cutoff timestamp(6);
   l_count number;

   procedure check_count(in_expected number, in_message varchar2) is
   begin
      if l_count != in_expected or l_count is null then
         raise_application_error(-20802, in_message);
      end if;
   end check_count;

   procedure count_late_events is
   begin
      select count(*) into l_count
      from dwd_review_case_event
      where status_event_id in (-201, -202);
   end count_late_events;
begin
   select
      case_id
      , updated_by_user_id
   into l_case, l_user
   from risk_review_case
   where current_status = 'CLOSED'
   order by case_id fetch first 1 row only;

   select max(data_until) into l_cutoff
   from exchange_import_batch
   where flow = 'cdc';
   update etl_watermark
   set watermark_ts = l_cutoff - interval '1' second
   where source_name = 'REVIEW_CASE';
   update risk_review_case set updated_at = l_cutoff
   where case_id = l_case;
   cdc_review(0);
   select extracted_rows into l_count
   from etl_cdc_run
   where source_name = 'REVIEW_CASE'
   order by run_id desc fetch first 1 row only;
   check_count(1, 'A zero-overlap run must read the one changed case');

   insert into case_status_history
   values (
      -201, l_case, 'CLOSED', 'CLOSED', l_user, l_cutoff - interval '1' minute
   );
   insert into case_status_history
   values (
      -202, l_case, 'CLOSED', 'CLOSED', l_user, l_cutoff - interval '1' minute
   );
   cdc_review(0);
   count_late_events;
   check_count(0, 'Without overlap the late events must be missed');

   cdc_review(10);
   count_late_events;
   check_count(2, 'Overlap must import both events with the same timestamp');
   cdc_review(10);
   count_late_events;
   check_count(2, 'Re-reading the events must keep one row per event ID');

   update risk_review_case
   set current_status = 'IN_REVIEW', closed_at = null, updated_at = l_cutoff
   where case_id = l_case;
   insert into case_status_history
   values (-203, l_case, 'CLOSED', 'IN_REVIEW', l_user, l_cutoff);
   cdc_review(10);
   select count(*) into l_count
   from dwd_review_case
   where
      case_id = l_case and current_status = 'IN_REVIEW'
      and closed_at is null and was_reopened = 'Y';
   check_count(1, 'Reopening clears the close time and keeps the reopen flag');
   select count(*) into l_count
   from dwd_review_case_event
   where
      status_event_id = -203
      and from_status = 'CLOSED' and to_status = 'IN_REVIEW';
   check_count(1, 'The reopen event must appear exactly once');
   rollback;
   dbms_output.put_line('CDC snapshot and overlap checks passed');
   exception
      when others then
         rollback;
         raise;
end;
/
