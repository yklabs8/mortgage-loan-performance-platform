-- Publish one reporting month's candidates and immutable evidence in one transaction.
-- The ordered JSON snapshot supplies both the collection digest and every inserted row.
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
      l_payload clob;
      l_candidate number;
      l_evidence number;
      l_error varchar2(4000);
      l_rows number;
      l_months number;
      l_used number;
      l_free number;
      l_reserve number;

      procedure record_failure is
         pragma autonomous_transaction;
      begin
         select lock_id into l_lock from review_candidate_import_lock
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
      select lock_id into l_lock from review_candidate_import_lock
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
      with
      two_months as (
         select
            data_source
            , loan_identifier
            , monthly_reporting_period
            , current_loan_delinquency_status
            , review_api.dlq_level(current_loan_delinquency_status) as dlq_level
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
         coalesce(json_arrayagg(json_object(
            'rule_version_id' value e.rule_version_id
            , 'data_source' value e.data_source
            , 'loan_identifier' value e.loan_identifier
            , 'reporting_month' value to_char(e.reporting_month, 'YYYY-MM-DD')
            , 'source_release_id' value e.source_release_id
            , 'rule_code' value e.rule_code
            , 'version_no' value e.version_no
            , 'min_delinquency_status' value e.min_delinquency_status
            , 'classic_fico' value e.classic_fico
            , 'original_upb' value e.original_upb
            , 'original_loan_to_value_ltv' value e.original_loan_to_value_ltv
            , 'original_interest_rate' value e.original_interest_rate
            , 'property_state' value e.property_state
            , 'origination_year' value e.origination_year
            , 'first_payment_date' value to_char(
               e.first_payment_date, 'YYYY-MM-DD'
            )
            , 'current_loan_delinquency_status' value
            e.current_loan_delinquency_status
            , 'current_actual_upb' value e.current_actual_upb
            , 'current_interest_rate' value e.current_interest_rate
            , 'zero_balance_code' value e.zero_balance_code
            , 'zero_balance_effective_date' value to_char(
               e.zero_balance_effective_date, 'YYYY-MM-DD'
            )
            , 'modification_flag' value e.modification_flag
            , 'previous_delinquency_status' value e.previous_delinquency_status
            , 'previous_month_missing' value e.previous_month_missing
            , 'missing_months' value e.missing_months
            , 'months' value (
               select
                  json_arrayagg(json_object(
                     'monthly_reporting_period' value to_char(
                        h.monthly_reporting_period, 'YYYY-MM-DD'
                     )
                     , 'current_loan_delinquency_status' value
                     h.current_loan_delinquency_status
                     , 'current_actual_upb' value h.current_actual_upb
                     , 'current_interest_rate' value h.current_interest_rate
                     , 'zero_balance_code' value h.zero_balance_code
                     , 'zero_balance_effective_date' value to_char(
                        h.zero_balance_effective_date, 'YYYY-MM-DD'
                     )
                     , 'modification_flag' value h.modification_flag
                     returning clob
                  ) order by h.monthly_reporting_period returning clob)  -- noqa: RF02,RF03
               from
                  history h
               where
                  h.loan_identifier = e.loan_identifier
                  and h.data_source = e.data_source
            ) format json
            returning clob
         ) order by e.data_source, e.loan_identifier
         returning clob), to_clob('[]'))  -- noqa: RF02,RF03
      into l_payload
      from evidence e;

      l_sha := lower(rawtohex(dbms_crypto.hash(
         l_payload
         , dbms_crypto.hash_sh256
      )));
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

      -- Reserve the same candidate storage budget before persistent writes.
      select count(
         *) into l_rows from json_table(
         l_payload, '$[*]'
         columns (loan_identifier varchar2(12) path '$.loan_identifier')
      );
      select count(
         *) into l_months from json_table(
         l_payload, '$[*].months[*]'
         columns (
            monthly_reporting_period varchar2(
               10
            ) path '$.monthly_reporting_period'
         )
      );
      select coalesce(sum(bytes), 0) into l_used from user_segments
      where segment_name in (
         select t.table_name from user_tables t
         where
            t.table_name in (
               'REVIEW_CANDIDATE', 'REVIEW_EVIDENCE', 'REVIEW_EVIDENCE_MONTH'
               , 'REVIEW_CANDIDATE_DELIVERY', 'REVIEW_CANDIDATE_IMPORT_LOCK'
            )
         union
         select i.index_name from user_indexes i
         where i.table_name in (
            'REVIEW_CANDIDATE', 'REVIEW_EVIDENCE', 'REVIEW_EVIDENCE_MONTH'
            , 'REVIEW_CANDIDATE_DELIVERY', 'REVIEW_CANDIDATE_IMPORT_LOCK'
         )
      );
      select sum(bytes) into l_free from user_free_space
      where tablespace_name = 'USERS';
      l_reserve := l_rows * 4096 + l_months * 1024 + 4 * 1048576;
      if l_used + l_reserve > 32 * 1048576
      or l_free is null or l_free - l_reserve < 500 * 1048576 then
         raise_application_error(
            -20604, 'Candidate budget or USERS free space'
         );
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
      for r in (
         select
            j.rule_version_id
            , j.data_source
            , j.loan_identifier
            , j.reporting_month
            , j.source_release_id
            , j.rule_code
            , j.version_no
            , j.min_delinquency_status
            , j.classic_fico
            , j.original_upb
            , j.original_loan_to_value_ltv
            , j.original_interest_rate
            , j.property_state
            , j.origination_year
            , j.first_payment_date
            , j.current_loan_delinquency_status
            , j.current_actual_upb
            , j.current_interest_rate
            , j.zero_balance_code
            , j.zero_balance_effective_date
            , j.modification_flag
            , j.previous_delinquency_status
            , j.previous_month_missing
            , j.missing_months
            , j.months
         from
            json_table(
               l_payload  -- noqa: RF02,RF03
               , '$[*]' columns (
                  rule_version_id number path '$.rule_version_id'
                  , data_source varchar2(3) path '$.data_source'
                  , loan_identifier varchar2(12) path '$.loan_identifier'
                  , reporting_month varchar2(10) path '$.reporting_month'
                  , source_release_id varchar2(10) path '$.source_release_id'
                  , rule_code varchar2(50) path '$.rule_code'
                  , version_no number path '$.version_no'
                  , min_delinquency_status number
                  path '$.min_delinquency_status'
                  , classic_fico number path '$.classic_fico'
                  , original_upb number path '$.original_upb'
                  , original_loan_to_value_ltv number
                  path '$.original_loan_to_value_ltv'
                  , original_interest_rate number
                  path '$.original_interest_rate'
                  , property_state varchar2(3) path '$.property_state'
                  , origination_year number path '$.origination_year'
                  , first_payment_date varchar2(10) path '$.first_payment_date'
                  , current_loan_delinquency_status varchar2(
                     3
                  ) path '$.current_loan_delinquency_status'
                  , current_actual_upb number path '$.current_actual_upb'
                  , current_interest_rate number path '$.current_interest_rate'
                  , zero_balance_code varchar2(3) path '$.zero_balance_code'
                  , zero_balance_effective_date varchar2(
                     10
                  ) path '$.zero_balance_effective_date'
                  , modification_flag varchar2(3) path '$.modification_flag'
                  , previous_delinquency_status varchar2(
                     3
                  ) path '$.previous_delinquency_status'
                  , previous_month_missing varchar2(
                     5
                  ) path '$.previous_month_missing'
                  , missing_months varchar2(200) path '$.missing_months'
                  , months clob format json path '$.months'
               )
            ) j
      ) loop
         merge into review_candidate c
         using (
            select
               r.rule_version_id as rule_version_id  -- noqa: RF01,AL09
               , r.data_source as data_source  -- noqa: RF01,AL09
               , r.loan_identifier as loan_identifier  -- noqa: RF01,AL09
               , to_date(r.reporting_month, 'YYYY-MM-DD') as reporting_month  -- noqa: RF01
            from dual
         ) s
            on (
               c.rule_version_id = s.rule_version_id
               and c.data_source = s.data_source
               and c.loan_identifier = s.loan_identifier
               and c.reporting_month = s.reporting_month
            )
         when matched then update set c.candidate_source = 'DW'
         when not matched then insert (
            rule_version_id, data_source
            , loan_identifier, reporting_month, delinquency_status
            , source_release_id, candidate_source
         )
         values (
            s.rule_version_id, s.data_source, s.loan_identifier
            , s.reporting_month, r.current_loan_delinquency_status
            , r.source_release_id, 'DW'  -- noqa: RF01
         );
         select review_candidate.candidate_id into l_candidate
         from review_candidate
         where
            review_candidate.rule_version_id = r.rule_version_id  -- noqa: RF01
            and review_candidate.data_source = r.data_source  -- noqa: RF01
            and review_candidate.loan_identifier = r.loan_identifier  -- noqa: RF01
            and review_candidate.reporting_month
            = to_date(r.reporting_month, 'YYYY-MM-DD');  -- noqa: RF01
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
         ) values (
            l_candidate, l_delivery
            , r.rule_version_id  -- noqa: RF01
            , r.data_source  -- noqa: RF01
            , r.loan_identifier  -- noqa: RF01
            , to_date(r.reporting_month, 'YYYY-MM-DD')  -- noqa: RF01
            , r.source_release_id  -- noqa: RF01
            , r.rule_code  -- noqa: RF01
            , r.version_no  -- noqa: RF01
            , r.min_delinquency_status  -- noqa: RF01
            , r.classic_fico  -- noqa: RF01
            , r.original_upb  -- noqa: RF01
            , r.original_loan_to_value_ltv  -- noqa: RF01
            , r.original_interest_rate  -- noqa: RF01
            , r.property_state  -- noqa: RF01
            , r.origination_year  -- noqa: RF01
            , to_date(r.first_payment_date, 'YYYY-MM-DD')
            , r.current_loan_delinquency_status  -- noqa: RF01
            , r.current_actual_upb  -- noqa: RF01
            , r.current_interest_rate  -- noqa: RF01
            , r.zero_balance_code  -- noqa: RF01
            , to_date(r.zero_balance_effective_date, 'YYYY-MM-DD')
            , r.modification_flag  -- noqa: RF01
            , r.previous_delinquency_status  -- noqa: RF01
            , r.previous_month_missing  -- noqa: RF01
            , r.missing_months  -- noqa: RF01
         ) returning evidence_id into l_evidence;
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
            l_evidence  -- noqa: RF02,RF03
            , to_date(m.monthly_reporting_period, 'YYYY-MM-DD') as month_start  -- noqa: RF03
            , m.current_loan_delinquency_status
            , m.current_actual_upb
            , m.current_interest_rate
            , m.zero_balance_code
            , to_date(m.zero_balance_effective_date, 'YYYY-MM-DD') as exit_date
            , m.modification_flag
         from json_table(r.months, '$[*]' columns (  -- noqa: RF01
            monthly_reporting_period varchar2(
               10
            ) path '$.monthly_reporting_period'
            , current_loan_delinquency_status varchar2(
               3
            ) path '$.current_loan_delinquency_status'
            , current_actual_upb number path '$.current_actual_upb'
            , current_interest_rate number path '$.current_interest_rate'
            , zero_balance_code varchar2(3) path '$.zero_balance_code'
            , zero_balance_effective_date varchar2(
               10
            ) path '$.zero_balance_effective_date'
            , modification_flag varchar2(3) path '$.modification_flag'
         )) m;
      end loop;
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
            if l_rule_version_id is not null and l_sha is not null then
               record_failure;
            end if;
            raise;
   end publish_month;
end candidate_publish;
/
