create or replace package business_exchange is
   procedure export_cdc;
   procedure import_candidates(
      in_batch number, in_cutoff timestamp, in_counts varchar2
   );
   procedure import_monthly(
      in_batch number, in_cutoff timestamp, in_counts varchar2
   );
end business_exchange;
/

create or replace package body business_exchange is
   procedure export_cdc is
      l_batch number;
      l_cutoff timestamp(6);
      l_previous timestamp(6);
      l_counts json_object_t := json_object_t();
      l_serialized_counts varchar2(4000);

      procedure send(
         in_table varchar2, in_timestamp varchar2 default null
      ) is
         l_query varchar2(4000) := 'select * from ' || in_table;
         l_format constant varchar2(40) := 'YYYY-MM-DD HH24:MI:SS.FF6';
      begin
         if in_timestamp is not null then
            l_query := l_query || ' where ' || in_timestamp || ' > timestamp '''
            || to_char(l_previous, l_format) || ''' and ' || in_timestamp
            || ' <= timestamp ''' || to_char(l_cutoff, l_format) || '''';
         end if;
         exchange_io.write_file('cdc', l_batch, in_table, l_query, l_counts);
      end send;
   begin
      exchange_io.start_export('cdc', l_batch, l_previous);
      l_cutoff := sys_extract_utc(systimestamp);
      l_previous := coalesce(l_previous, timestamp '1900-01-01 00:00:00')
      - interval '10' minute;
      -- Status and candidate lookup rows must be available before applying cases.
      send('case_status');
      send('review_candidate', 'created_at');
      send('review_rule', 'updated_at');
      send('review_rule_version', 'created_at');
      send('user_change_event', 'event_at');
      send('risk_review_case', 'updated_at');
      send('case_assignment', 'assigned_at');
      send('case_annotation', 'created_at');
      send('case_status_history', 'changed_at');
      send('review_decision', 'decided_at');
      l_serialized_counts := l_counts.to_string();
      insert into exchange_export_batch (
         flow, batch_id, data_until, file_counts
      )
      values ('cdc', l_batch, l_cutoff, l_serialized_counts);
   end export_cdc;

   procedure import_candidates(
      in_batch number, in_cutoff timestamp, in_counts varchar2
   ) is
      l_counts json_object_t := json_object_t.parse(in_counts);
      l_delivery varchar2(16000);
      l_candidates varchar2(16000);
      l_evidence varchar2(16000);
      l_months varchar2(16000);
   begin
      if not exchange_io.start_import('candidate', in_batch) then
         return;
      end if;
      exchange_io.check_rows('candidate', in_batch, 'delivery', l_counts);
      exchange_io.check_rows('candidate', in_batch, 'candidate', l_counts);
      exchange_io.check_rows('candidate', in_batch, 'evidence', l_counts);
      exchange_io.check_rows('candidate', in_batch, 'evidence_month', l_counts);

      l_delivery := exchange_io.typed_rows(
         'candidate', in_batch, 'delivery', 'review_candidate_delivery'
      );
      l_candidates := exchange_io.typed_rows(
         'candidate', in_batch, 'candidate', 'review_candidate'
      );
      l_evidence := exchange_io.typed_rows(
         'candidate', in_batch, 'evidence', 'review_evidence'
      );
      l_months := exchange_io.typed_rows(
         'candidate', in_batch, 'evidence_month', 'review_evidence_month'
      );

      -- noqa: disable=LT01
      execute immediate q'[
         insert into review_candidate_delivery (
            source_release_id, reporting_month, rule_version_id, status,
            created_at, published_at
         )
         select source_release_id, reporting_month, rule_version_id, status,
            created_at, published_at from (]' || l_delivery || q'[) s
         where not exists (
            select 1 from review_candidate_delivery d
            where d.source_release_id=s.source_release_id
               and d.reporting_month=s.reporting_month
               and d.rule_version_id=s.rule_version_id
         )]';

      execute immediate q'[
         merge into review_candidate t using (]' || l_candidates || q'[) s
         on (t.rule_version_id=s.rule_version_id and t.data_source=s.data_source
            and t.loan_identifier=s.loan_identifier
            and t.reporting_month=s.reporting_month)
         when matched then update set t.candidate_source=s.candidate_source
         when not matched then insert (
            rule_version_id, data_source, loan_identifier, reporting_month,
            delinquency_status, source_release_id, created_at, candidate_source
         ) values (
            s.rule_version_id,s.data_source,s.loan_identifier,s.reporting_month,
            s.delinquency_status,s.source_release_id,s.created_at,s.candidate_source
         )]';

      -- The two databases allocate their own identities. Match by candidate and delivery keys.
      execute immediate q'[
         insert into review_evidence (
            candidate_id, delivery_id, rule_version_id, data_source, loan_identifier,
            reporting_month, source_release_id, rule_code, version_no, min_delinquency_status,
            classic_fico, original_upb, original_loan_to_value_ltv, original_interest_rate,
            property_state, origination_year, first_payment_date, current_loan_delinquency_status,
            current_actual_upb, current_interest_rate, zero_balance_code, zero_balance_effective_date,
            modification_flag, previous_delinquency_status, previous_month_missing,
            missing_months, created_at
         )
         select c.candidate_id, d.delivery_id, s.rule_version_id, s.data_source,
            s.loan_identifier, s.reporting_month, s.source_release_id, s.rule_code, s.version_no,
            s.min_delinquency_status, s.classic_fico, s.original_upb, s.original_loan_to_value_ltv,
            s.original_interest_rate, s.property_state, s.origination_year, s.first_payment_date,
            s.current_loan_delinquency_status, s.current_actual_upb, s.current_interest_rate,
            s.zero_balance_code, s.zero_balance_effective_date, s.modification_flag,
            s.previous_delinquency_status, s.previous_month_missing, s.missing_months, s.created_at
         from (]' || l_evidence || q'[) s
         join review_candidate c on c.rule_version_id=s.rule_version_id and c.data_source=s.data_source
            and c.loan_identifier=s.loan_identifier and c.reporting_month=s.reporting_month
         join review_candidate_delivery d on d.rule_version_id=s.rule_version_id
            and d.source_release_id=s.source_release_id and d.reporting_month=s.reporting_month
         where not exists (select 1 from review_evidence e where e.candidate_id=c.candidate_id)]';

      execute immediate q'[
         insert into review_evidence_month (
            evidence_id, monthly_reporting_period, current_loan_delinquency_status,
            current_actual_upb, current_interest_rate, zero_balance_code,
            zero_balance_effective_date, modification_flag
         )
         select e.evidence_id, m.monthly_reporting_period, m.current_loan_delinquency_status,
            m.current_actual_upb, m.current_interest_rate, m.zero_balance_code,
            m.zero_balance_effective_date, m.modification_flag
         from (]' || l_months || ') m join (' || l_evidence || q'[) s on s.evidence_id=m.evidence_id
         join review_candidate c on c.rule_version_id=s.rule_version_id and c.data_source=s.data_source
            and c.loan_identifier=s.loan_identifier and c.reporting_month=s.reporting_month
         join review_evidence e on e.candidate_id=c.candidate_id
         where not exists (
            select 1 from review_evidence_month p where p.evidence_id=e.evidence_id
            and p.monthly_reporting_period=m.monthly_reporting_period
         )]';

      -- noqa: enable=LT01
      insert into exchange_import_batch (flow, batch_id, data_until)
      values ('candidate', in_batch, in_cutoff);
   end import_candidates;

   procedure import_monthly(
      in_batch number, in_cutoff timestamp, in_counts varchar2
   ) is
      l_counts json_object_t := json_object_t.parse(in_counts);
   begin
      if not exchange_io.start_import('monthly', in_batch) then
         return;
      end if;
      exchange_io.check_rows('monthly', in_batch, 'report', l_counts);
      delete from review_case_monthly;
      execute immediate
         'insert into review_case_monthly '
         || exchange_io.typed_rows(
            'monthly', in_batch, 'report', 'review_case_monthly'
         );
      insert into exchange_import_batch (flow, batch_id, data_until)
      values ('monthly', in_batch, in_cutoff);
   end import_monthly;
end business_exchange;
/
