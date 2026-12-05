create or replace package warehouse_exchange is
   procedure export_candidates(in_release varchar2, in_month date);
   procedure import_cdc(
      in_batch number, in_cutoff timestamp, in_counts varchar2
   );
   procedure export_monthly;
end warehouse_exchange;
/

-- SQLFluff does not parse the Oracle LOCK TABLE statement in this package.
-- noqa: disable=PRS
create or replace package body warehouse_exchange is
   procedure export_candidates(in_release varchar2, in_month date) is
      l_batch number;
      l_cutoff timestamp(6);
      l_previous timestamp(6);
      l_delivery number;
      l_batch_filter varchar2(200);
      l_counts json_object_t := json_object_t();
      l_serialized_counts varchar2(4000);
   begin
      candidate_publish.publish_month(in_release, in_month);
      exchange_io.start_export('candidate', l_batch, l_previous);
      l_cutoff := sys_extract_utc(systimestamp);
      select delivery_id
      into l_delivery
      from review_candidate_delivery
      where source_release_id = in_release
         and reporting_month = in_month and status = 'PUBLISHED'
         and rule_version_id = (
            select v.rule_version_id
            from review_rule_version v
            join review_rule r on v.rule_id = r.rule_id
            where r.rule_code = 'DLQ60_ENTRY' and r.is_active = 'Y'
               and v.effective_from <= in_month
            order by v.effective_from desc, v.version_no desc
            fetch first 1 row only
         );
      l_batch_filter := ' where delivery_id = ' || to_char(l_delivery, 'TM9');
      exchange_io.write_file(
         'candidate', l_batch, 'delivery'
         , 'select * from review_candidate_delivery' || l_batch_filter, l_counts
      );
      exchange_io.write_file(
         'candidate', l_batch, 'candidate'
         , 'select c.* from pub_review_candidate c join review_evidence e'
         || ' on e.candidate_id=c.candidate_id' || l_batch_filter, l_counts
      );
      exchange_io.write_file(
         'candidate', l_batch, 'evidence'
         , 'select * from review_evidence' || l_batch_filter, l_counts
      );
      exchange_io.write_file(
         'candidate', l_batch, 'evidence_month'
         , 'select m.* from review_evidence_month m join review_evidence e'
         || ' on e.evidence_id=m.evidence_id' || l_batch_filter, l_counts
      );
      l_serialized_counts := l_counts.to_string();
      insert into exchange_export_batch (flow, batch_id, data_until, file_counts)
      values ('candidate', l_batch, l_cutoff, l_serialized_counts);
   end export_candidates;

   procedure import_cdc(
      in_batch number, in_cutoff timestamp, in_counts varchar2
   ) is
      l_counts json_object_t := json_object_t.parse(in_counts);

      procedure load_file(in_table varchar2, in_pk varchar2) is
      begin
         exchange_io.check_rows('cdc', in_batch, in_table, l_counts);
         exchange_io.merge_cdc(in_batch, in_table, in_table, in_pk);
      end load_file;
   begin
      if not exchange_io.start_import('cdc', in_batch) then return; end if;
      load_file('review_rule', 'rule_id');
      load_file('review_rule_version', 'rule_version_id');
      load_file('case_status', 'status_code');
      load_file('review_candidate', 'candidate_id');
      load_file('user_change_event', 'event_id');
      load_file('risk_review_case', 'case_id');
      load_file('case_assignment', 'assignment_id');
      load_file('case_annotation', 'annotation_id');
      load_file('case_status_history', 'status_event_id');
      load_file('review_decision', 'decision_id');
      insert into exchange_import_batch (flow, batch_id, data_until)
      values ('cdc', in_batch, in_cutoff);
      cdc_review(10);
      load_ads_review_case_monthly;
   end import_cdc;

   procedure export_monthly is
      l_batch number;
      l_cutoff timestamp(6);
      l_previous timestamp(6);
      l_counts json_object_t := json_object_t();
      l_serialized_counts varchar2(4000);
   begin
      exchange_io.start_export('monthly', l_batch, l_previous);
      lock table exchange_import_batch in share mode;
      select max(data_until) keep (dense_rank last order by batch_id)
      into l_cutoff from exchange_import_batch where flow = 'cdc';
      if l_cutoff is null then
         raise_application_error(-20703, 'Import a CDC batch before exporting the report');
      end if;
      exchange_io.write_file(
         'monthly', l_batch, 'report'
         , 'select opened_month, data_source, rule_code, current_status,'
         || ' status_name, case_count, escalated_count, reopened_count, closed_count,'
         || ' total_days_to_close, refreshed_at from rpt_review_case_monthly'
         , l_counts
      );
      l_serialized_counts := l_counts.to_string();
      insert into exchange_export_batch (flow, batch_id, data_until, file_counts)
      values ('monthly', l_batch, l_cutoff, l_serialized_counts);
   end export_monthly;
end warehouse_exchange;
/
-- noqa: enable=PRS
