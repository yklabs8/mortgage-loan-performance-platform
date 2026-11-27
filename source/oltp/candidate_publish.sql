-- Publish one reporting month's candidates and immutable evidence in one transaction.
-- Transaction-local tables supply the ordered digest and the published rows.
create or replace package candidate_publish is
   procedure publish_month(
      in_release_id in varchar2
      , in_reporting_month in date
   );
end candidate_publish;
/

create or replace package body candidate_publish is
   procedure publish_month(
      in_release_id in varchar2
      , in_reporting_month in date
   ) is
      l_rule_version_id number;
      l_version_no number;
      l_min_status number;
      l_lock number;
      l_delivery number;
      l_status varchar2(10);
      l_prior_sha varchar2(64);
      l_sha varchar2(64);
      l_serialized clob;
      l_error varchar2(4000);
      l_rows number;

      function encoded(in_value in varchar2) return varchar2 is
      begin
         if in_value is null then
            return '-1:';
         end if;
         return to_char(length(in_value), 'FM9999990') || ':' || in_value;
      end encoded;

      procedure append_text(in_value in varchar2) is
      begin
         dbms_lob.writeappend(l_serialized, length(in_value), in_value);
      end append_text;

      procedure record_failure is
         pragma autonomous_transaction;
      begin
         select lock_id into l_lock from review_candidate_publish_lock
         where lock_id = 1 for update wait 30;
         merge into review_candidate_delivery d
         using (
            select
               in_release_id as release_id
               , in_reporting_month as reporting_month
               , l_rule_version_id as rule_version_id
            from dual
         ) s
            on (
               d.source_release_id = s.release_id
               and d.reporting_month = s.reporting_month
               and d.rule_version_id = s.rule_version_id
            )
         when matched then
            update
               set
                  d.status = 'FAILED'
                  , d.error_message = l_error
            where d.status != 'PUBLISHED'
         when not matched then insert (
            source_release_id, reporting_month
            , rule_version_id, set_sha256, status, error_message
         )
         values (
            s.release_id, s.reporting_month, s.rule_version_id
            , l_sha, 'FAILED', l_error
         );
         commit;
         exception
            when others then
               rollback;
               raise;
      end record_failure;
   begin
      if in_reporting_month is null
      or in_reporting_month != trunc(in_reporting_month, 'MM') then
         raise_application_error(
            -20601, 'Reporting month must be first of month'
         );
      end if;
      select lock_id into l_lock from review_candidate_publish_lock
      where lock_id = 1 for update wait 30;
      select
         v.rule_version_id
         , v.version_no
         , v.min_delinquency_status
      into l_rule_version_id, l_version_no, l_min_status
      from review_rule_version v
      inner join review_rule r on v.rule_id = r.rule_id  -- noqa: RF01
      where
         r.rule_code = 'DLQ60_ENTRY' and r.is_active = 'Y'
         and v.effective_from <= in_reporting_month  -- noqa: RF02
      order by v.effective_from desc, v.version_no desc fetch first 1 row only;
      select count(*) into l_rows from loan_dw.dwd_loan_monthly_perf
      where
         release_id = in_release_id
         and monthly_reporting_period = in_reporting_month and rownum = 1;
      if l_rows = 0 then
         raise_application_error(-20602, 'No facts for this release and month');
      end if;
      delete from review_candidate_stage;
      delete from review_evidence_month_stage;
      insert into review_candidate_stage (
         rule_version_id
         , data_source
         , loan_identifier
         , reporting_month
         , source_release_id
         , rule_code
         , version_no
         , min_delinquency_status
         , classic_fico
         , original_upb
         , original_loan_to_value_ltv
         , original_interest_rate
         , property_state
         , origination_year
         , first_payment_date
         , current_loan_delinquency_status
         , current_actual_upb
         , current_interest_rate
         , zero_balance_code
         , zero_balance_effective_date
         , modification_flag
         , previous_delinquency_status
         , previous_month_missing
         , missing_months
      )
      with
      two_months as (
         select
            data_source
            , loan_identifier
            , monthly_reporting_period
            , current_loan_delinquency_status
            , dlq_status.dlq_level(current_loan_delinquency_status) as dlq_level
         from loan_dw.dwd_loan_monthly_perf
         where
            release_id = in_release_id
            and monthly_reporting_period in (
               add_months(in_reporting_month, -1), in_reporting_month  -- noqa: RF02
            )
      )

      , candidates as (
         select
            l_rule_version_id as rule_version_id  -- noqa: RF02
            , t.data_source
            , t.loan_identifier
            , t.monthly_reporting_period as reporting_month
            , t.current_loan_delinquency_status as delinquency_status
            , in_release_id as source_release_id  -- noqa: RF02
         from two_months t
         left join two_months p
            on
               t.data_source = p.data_source
               and t.loan_identifier = p.loan_identifier
               and p.monthly_reporting_period
               = add_months(in_reporting_month, -1)  -- noqa: RF02
         where
            t.monthly_reporting_period = in_reporting_month  -- noqa: RF02
            and t.dlq_level >= l_min_status  -- noqa: RF02
            and coalesce(p.dlq_level, 0) < l_min_status  -- noqa: RF02
      )

      , history as (
         select
            c.loan_identifier
            , c.data_source
            , p.monthly_reporting_period
            , p.current_loan_delinquency_status
            , p.current_actual_upb
            , p.current_interest_rate
            , p.zero_balance_code
            , p.zero_balance_effective_date
            , p.modification_flag
         from candidates c
         inner join loan_dw.dwd_loan_monthly_perf p
            on
               c.source_release_id = p.release_id
               and c.data_source = p.data_source
               and c.loan_identifier = p.loan_identifier
               and p.monthly_reporting_period between
               add_months(c.reporting_month, -12) and c.reporting_month
      )

      , expected as (
         select add_months(in_reporting_month, -(level - 1)) as month_start  -- noqa: RF03
         from dual
         connect by level <= 13
      )

      , missing as (
         select
            c.data_source
            , c.loan_identifier
            , listagg(to_char(e.month_start, 'YYYY-MM-DD'), '|')
            within group (order by e.month_start) as missing_months
         from candidates c
         cross join expected e
         where
            not exists (
               select 1
               from history m
               where
                  m.data_source = c.data_source
                  and m.loan_identifier = c.loan_identifier
                  and m.monthly_reporting_period = e.month_start
            )
         group by c.data_source, c.loan_identifier
      )

      , evidence as (
         select
            c.rule_version_id
            , c.data_source
            , c.loan_identifier
            , c.reporting_month
            , c.source_release_id
            , 'DLQ60_ENTRY' as rule_code
            , l_version_no as version_no  -- noqa: RF02
            , l_min_status as min_delinquency_status  -- noqa: RF02
            , d.classic_fico
            , d.original_upb
            , d.original_loan_to_value_ltv
            , d.original_interest_rate
            , d.property_state
            , d.origination_year
            , d.first_payment_date
            , cur.current_loan_delinquency_status
            , cur.current_actual_upb
            , cur.current_interest_rate
            , cur.zero_balance_code
            , cur.zero_balance_effective_date
            , cur.modification_flag
            , prv.current_loan_delinquency_status as previous_delinquency_status
            , ms.missing_months
            , case when prv.loan_identifier is null then 'true' else 'false' end
               as previous_month_missing
         from candidates c
         inner join loan_dw.dim_loan d
            on
               c.source_release_id = d.release_id
               and c.data_source = d.data_source
               and c.loan_identifier = d.loan_identifier
         inner join history cur
            on
               c.data_source = cur.data_source
               and c.loan_identifier = cur.loan_identifier
               and c.reporting_month = cur.monthly_reporting_period
         left join history prv
            on
               c.data_source = prv.data_source
               and c.loan_identifier = prv.loan_identifier
               and prv.monthly_reporting_period
               = add_months(c.reporting_month, -1)
         left join missing ms
            on
               c.data_source = ms.data_source
               and c.loan_identifier = ms.loan_identifier
      )

      select
         e.rule_version_id
         , e.data_source
         , e.loan_identifier
         , e.reporting_month
         , e.source_release_id
         , e.rule_code
         , e.version_no
         , e.min_delinquency_status
         , e.classic_fico
         , e.original_upb
         , e.original_loan_to_value_ltv
         , e.original_interest_rate
         , e.property_state
         , e.origination_year
         , e.first_payment_date
         , e.current_loan_delinquency_status
         , e.current_actual_upb
         , e.current_interest_rate
         , e.zero_balance_code
         , e.zero_balance_effective_date
         , e.modification_flag
         , e.previous_delinquency_status
         , e.previous_month_missing
         , e.missing_months
      from evidence e;

      insert into review_evidence_month_stage (
         data_source
         , loan_identifier
         , monthly_reporting_period
         , current_loan_delinquency_status
         , current_actual_upb
         , current_interest_rate
         , zero_balance_code
         , zero_balance_effective_date
         , modification_flag
      )
      select
         c.data_source
         , c.loan_identifier
         , p.monthly_reporting_period
         , p.current_loan_delinquency_status
         , p.current_actual_upb
         , p.current_interest_rate
         , p.zero_balance_code
         , p.zero_balance_effective_date
         , p.modification_flag
      from review_candidate_stage c
      inner join loan_dw.dwd_loan_monthly_perf p
         on
            c.source_release_id = p.release_id
            and c.data_source = p.data_source
            and c.loan_identifier = p.loan_identifier
            and p.monthly_reporting_period between
            add_months(c.reporting_month, -12) and c.reporting_month;
      select count(*) into l_rows from review_candidate_stage;
      dbms_lob.createtemporary(l_serialized, true);
      append_text('CANDIDATES');
      for r in (
         select
            rule_version_id
            , data_source
            , loan_identifier
            , reporting_month
            , source_release_id
            , rule_code
            , version_no
            , min_delinquency_status
            , classic_fico
            , original_upb
            , original_loan_to_value_ltv
            , original_interest_rate
            , property_state
            , origination_year
            , first_payment_date
            , current_loan_delinquency_status
            , current_actual_upb
            , current_interest_rate
            , zero_balance_code
            , zero_balance_effective_date
            , modification_flag
            , previous_delinquency_status
            , previous_month_missing
            , missing_months
         from review_candidate_stage
         order by data_source, loan_identifier
      ) loop
         append_text(
            'C'
            || encoded(
               to_char(
                  r.rule_version_id, 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,'''
               )
            )
            || encoded(r.data_source)
            || encoded(r.loan_identifier)
            || encoded(to_char(r.reporting_month, 'YYYY-MM-DD'))
            || encoded(r.source_release_id)
            || encoded(r.rule_code)
            || encoded(
               to_char(r.version_no, 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,''')
            )
            || encoded(
               to_char(
                  r.min_delinquency_status
                  , 'TM9'
                  , 'NLS_NUMERIC_CHARACTERS=''.,'''
               )
            )
            || encoded(
               to_char(r.classic_fico, 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,''')
            )
            || encoded(
               to_char(r.original_upb, 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,''')
            )
            || encoded(
               to_char(
                  r.original_loan_to_value_ltv
                  , 'TM9'
                  , 'NLS_NUMERIC_CHARACTERS=''.,'''
               )
            )
            || encoded(
               to_char(
                  r.original_interest_rate
                  , 'TM9'
                  , 'NLS_NUMERIC_CHARACTERS=''.,'''
               )
            )
            || encoded(r.property_state)
            || encoded(
               to_char(
                  r.origination_year, 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,'''
               )
            )
            || encoded(to_char(r.first_payment_date, 'YYYY-MM-DD'))
            || encoded(r.current_loan_delinquency_status)
            || encoded(
               to_char(
                  r.current_actual_upb, 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,'''
               )
            )
            || encoded(
               to_char(
                  r.current_interest_rate
                  , 'TM9'
                  , 'NLS_NUMERIC_CHARACTERS=''.,'''
               )
            )
            || encoded(r.zero_balance_code)
            || encoded(to_char(r.zero_balance_effective_date, 'YYYY-MM-DD'))
            || encoded(r.modification_flag)
            || encoded(r.previous_delinquency_status)
            || encoded(r.previous_month_missing)
            || encoded(r.missing_months)
         );
      end loop;
      for r in (
         select
            data_source
            , loan_identifier
            , monthly_reporting_period
            , current_loan_delinquency_status
            , current_actual_upb
            , current_interest_rate
            , zero_balance_code
            , zero_balance_effective_date
            , modification_flag
         from review_evidence_month_stage
         order by data_source, loan_identifier, monthly_reporting_period
      ) loop
         append_text(
            'M'
            || encoded(r.data_source)
            || encoded(r.loan_identifier)
            || encoded(to_char(r.monthly_reporting_period, 'YYYY-MM-DD'))
            || encoded(r.current_loan_delinquency_status)
            || encoded(
               to_char(
                  r.current_actual_upb, 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,'''
               )
            )
            || encoded(
               to_char(
                  r.current_interest_rate
                  , 'TM9'
                  , 'NLS_NUMERIC_CHARACTERS=''.,'''
               )
            )
            || encoded(r.zero_balance_code)
            || encoded(to_char(r.zero_balance_effective_date, 'YYYY-MM-DD'))
            || encoded(r.modification_flag)
         );
      end loop;
      l_sha := lower(rawtohex(dbms_crypto.hash(
         l_serialized, dbms_crypto.hash_sh256
      )));
      dbms_lob.freetemporary(l_serialized);
      l_serialized := null;
      begin
         select
            delivery_id
            , status
            , set_sha256
         into l_delivery, l_status, l_prior_sha
         from review_candidate_delivery
         where
            source_release_id = in_release_id
            and reporting_month = in_reporting_month
            and rule_version_id = l_rule_version_id;
         exception
            when no_data_found then l_delivery := null;
      end;
      if l_status = 'PUBLISHED' then
         if l_prior_sha != l_sha then
            raise_application_error(-20603, 'Published collection has changed');
         end if;
         commit;
         dbms_output.put_line('Already published delivery ' || l_delivery);
         return;
      end if;

      if l_delivery is null then
         insert into review_candidate_delivery (
            source_release_id
            , reporting_month, rule_version_id, set_sha256, status
         )
         values (
            in_release_id, in_reporting_month, l_rule_version_id
            , l_sha, 'PREPARING'
         ) returning delivery_id into l_delivery;
      else
         update review_candidate_delivery set
            status = 'PREPARING'
            , set_sha256 = l_sha, error_message = null
         where delivery_id = l_delivery;
      end if;
      update review_candidate c set c.candidate_source = 'DW'
      where exists (
         select 1 from review_candidate_stage s
         where
            s.rule_version_id = c.rule_version_id
            and s.data_source = c.data_source
            and s.loan_identifier = c.loan_identifier
            and s.reporting_month = c.reporting_month
      );
      insert into review_candidate (
         rule_version_id, data_source, loan_identifier, reporting_month
         , delinquency_status, source_release_id, candidate_source
      )
      select
         s.rule_version_id
         , s.data_source
         , s.loan_identifier
         , s.reporting_month
         , s.current_loan_delinquency_status
         , s.source_release_id
         , 'DW' as candidate_source
      from review_candidate_stage s
      where not exists (
         select 1 from review_candidate c
         where
            c.rule_version_id = s.rule_version_id
            and c.data_source = s.data_source
            and c.loan_identifier = s.loan_identifier
            and c.reporting_month = s.reporting_month
      );
      insert into review_evidence (
         candidate_id, delivery_id
         , rule_version_id
         , data_source
         , loan_identifier
         , reporting_month
         , source_release_id
         , rule_code
         , version_no
         , min_delinquency_status
         , classic_fico
         , original_upb
         , original_loan_to_value_ltv
         , original_interest_rate
         , property_state
         , origination_year
         , first_payment_date
         , current_loan_delinquency_status
         , current_actual_upb
         , current_interest_rate
         , zero_balance_code
         , zero_balance_effective_date
         , modification_flag
         , previous_delinquency_status
         , previous_month_missing
         , missing_months
      )
      select
         c.candidate_id
         , l_delivery as delivery_id  -- noqa: RF02
         , s.rule_version_id
         , s.data_source
         , s.loan_identifier
         , s.reporting_month
         , s.source_release_id
         , s.rule_code
         , s.version_no
         , s.min_delinquency_status
         , s.classic_fico
         , s.original_upb
         , s.original_loan_to_value_ltv
         , s.original_interest_rate
         , s.property_state
         , s.origination_year
         , s.first_payment_date
         , s.current_loan_delinquency_status
         , s.current_actual_upb
         , s.current_interest_rate
         , s.zero_balance_code
         , s.zero_balance_effective_date
         , s.modification_flag
         , s.previous_delinquency_status
         , s.previous_month_missing
         , s.missing_months
      from review_candidate_stage s
      inner join review_candidate c
         on
            s.rule_version_id = c.rule_version_id
            and s.data_source = c.data_source
            and s.loan_identifier = c.loan_identifier
            and s.reporting_month = c.reporting_month;
      insert into review_evidence_month (
         evidence_id
         , monthly_reporting_period
         , current_loan_delinquency_status
         , current_actual_upb
         , current_interest_rate
         , zero_balance_code
         , zero_balance_effective_date
         , modification_flag
      )
      select
         e.evidence_id
         , m.monthly_reporting_period
         , m.current_loan_delinquency_status
         , m.current_actual_upb
         , m.current_interest_rate
         , m.zero_balance_code
         , m.zero_balance_effective_date
         , m.modification_flag
      from review_evidence_month_stage m
      inner join review_evidence e
         on
            e.delivery_id = l_delivery  -- noqa: RF02
            and m.data_source = e.data_source
            and m.loan_identifier = e.loan_identifier;
      update
         review_candidate_delivery set
         status = 'PUBLISHED'
         , published_at = systimestamp
      where delivery_id = l_delivery;
      commit;
      dbms_output.put_line(
         'Candidates published ' || l_delivery
         || ': ' || l_rows || ' candidates'
      );
      exception
         when others then
            l_error := substr(sqlerrm, 1, 4000);
            rollback;
            if l_serialized is not null
            and dbms_lob.istemporary(l_serialized) = 1 then
               dbms_lob.freetemporary(l_serialized);
            end if;
            if l_rule_version_id is not null and l_sha is not null then
               record_failure;
            end if;
            raise;
   end publish_month;
end candidate_publish;
/
