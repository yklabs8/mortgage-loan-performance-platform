-- Name: test_review_workflow.sql
-- Purpose: utPLSQL tests of the risk review system: candidate selection, delinquency levels, and no duplicates on rerun.
--          The four write operations with their workflow, role, and status rules are tested in Java (ReviewServiceTest / ReviewWebTest).
--          Everything is rolled back at the end, leaving no test data in the database
-- Usage: ORACLE_USER=loan_oltp scripts/run_sql.sh test/test_review_workflow.sql; then run the utPLSQL suite
-- Requires: OLTP tables, triggers, reference data, review_api, and utPLSQL deployed; the warehouse has dwd_loan_monthly_perf for R47
-- Called by: run manually
-- Note: steps expected to fail are caught with when others and their error code checked; this is a test pattern, business code never swallows errors this way

create or replace package test_review_workflow as
   --%suite(Risk review business workflow)
   --%rollback(manual)

   --%test(Candidate generation, delinquency levels, and no duplicates on rerun)
   procedure run_case;
end test_review_workflow;
/

create or replace package body test_review_workflow as
   procedure run_case is
      l_created pls_integer;
      l_existing_sample pls_integer;
      l_created_again pls_integer;

      procedure check_true(in_ok in boolean, in_name in varchar2) is
         l_expectation ut_expectation;
      begin
         l_expectation := ut.expect(in_ok, in_name);
         l_expectation.to_be_true();
      end check_true;
   begin
      -- The fixed 2010 sample has 108 June 2020 entries; other vintages are outside this fixture.
      select count(*) into l_existing_sample
      from review_candidate c
      where
         c.reporting_month = date '2020-06-01'
         and c.rule_version_id = 1 and c.data_source = 'FRE'
         and exists (
            select 1 from loan_dw.dwd_loan_monthly_perf p
            where
               p.release_id = 'R47'
               and p.loan_identifier = c.loan_identifier
               and p.monthly_reporting_period = c.reporting_month
               and exists (
                  select 1 from loan_dw.dim_loan d
                  where
                     d.release_id = p.release_id
                     and d.loan_identifier = p.loan_identifier
                     and d.origination_year = 2010
               )
         );
      -- 1. Select candidates: 2020-06 should have some, and a rerun adds none
      insert into loan_oltp.review_candidate (
         rule_version_id, data_source, loan_identifier, reporting_month
         , delinquency_status, source_release_id, candidate_source
      )
      with rule as (
         select
            v.rule_version_id
            , v.min_delinquency_status
         from loan_oltp.review_rule_version v
         inner join loan_oltp.review_rule r on v.rule_id = r.rule_id
         where
            r.rule_code = 'DLQ60_ENTRY' and r.is_active = 'Y'
            and v.effective_from <= date '2020-06-01'
         order by v.effective_from desc, v.version_no desc
         fetch first 1 row only
      )

      select
         r.rule_version_id
         , p.data_source
         , p.loan_identifier
         , p.monthly_reporting_period
         , p.current_loan_delinquency_status
         , p.release_id
         , 'TEST' as candidate_source
      from loan_dw.dwd_loan_monthly_perf p
      cross join rule r
      left join loan_dw.dwd_loan_monthly_perf prev
         on
            p.release_id = prev.release_id
            and p.loan_identifier = prev.loan_identifier
            and prev.monthly_reporting_period
            = add_months(p.monthly_reporting_period, -1)
      where
         p.release_id = 'R47' and p.monthly_reporting_period = date '2020-06-01'
         and exists (
            select 1 from loan_dw.dim_loan d
            where
               d.release_id = p.release_id
               and d.loan_identifier = p.loan_identifier
               and d.origination_year = 2010
         )
         and loan_oltp.review_api.dlq_level(p.current_loan_delinquency_status)
         >= r.min_delinquency_status
         and coalesce(
            loan_oltp.review_api.dlq_level(prev.current_loan_delinquency_status)
            , 0
         )
         < r.min_delinquency_status
         and not exists (
            select 1 from loan_oltp.review_candidate c
            where
               c.rule_version_id = r.rule_version_id
               and c.data_source = p.data_source
               and c.loan_identifier = p.loan_identifier
               and c.reporting_month = p.monthly_reporting_period
         );
      l_created := sql%rowcount;
      -- Keep the fixed 2010 sample expectation unchanged.
      check_true(
         l_created + l_existing_sample = 108
         , '2020-06 sample candidates total ' || (l_created + l_existing_sample)
         || ' (expected 108, including candidates already delivered)'
      );
      check_true(
         review_api.dlq_level('RA') = 99
         and review_api.dlq_level('03') = 3
         and review_api.dlq_level('00') = 0
         and review_api.dlq_level('XX') is null
         , 'dlq_level: RA -> 99, 03 -> 3, 00 -> 0, XX -> null'
      );
      insert into loan_oltp.review_candidate (
         rule_version_id, data_source, loan_identifier, reporting_month
         , delinquency_status, source_release_id, candidate_source
      )
      with rule as (
         select
            v.rule_version_id
            , v.min_delinquency_status
         from loan_oltp.review_rule_version v
         inner join loan_oltp.review_rule r on v.rule_id = r.rule_id
         where
            r.rule_code = 'DLQ60_ENTRY' and r.is_active = 'Y'
            and v.effective_from <= date '2020-06-01'
         order by v.effective_from desc, v.version_no desc
         fetch first 1 row only
      )

      select
         r.rule_version_id
         , p.data_source
         , p.loan_identifier
         , p.monthly_reporting_period
         , p.current_loan_delinquency_status
         , p.release_id
         , 'TEST' as candidate_source
      from loan_dw.dwd_loan_monthly_perf p
      cross join rule r
      left join loan_dw.dwd_loan_monthly_perf prev
         on
            p.release_id = prev.release_id
            and p.loan_identifier = prev.loan_identifier
            and prev.monthly_reporting_period
            = add_months(p.monthly_reporting_period, -1)
      where
         p.release_id = 'R47' and p.monthly_reporting_period = date '2020-06-01'
         and exists (
            select 1 from loan_dw.dim_loan d
            where
               d.release_id = p.release_id
               and d.loan_identifier = p.loan_identifier
               and d.origination_year = 2010
         )
         and loan_oltp.review_api.dlq_level(p.current_loan_delinquency_status)
         >= r.min_delinquency_status
         and coalesce(
            loan_oltp.review_api.dlq_level(prev.current_loan_delinquency_status)
            , 0
         )
         < r.min_delinquency_status
         and not exists (
            select 1 from loan_oltp.review_candidate c
            where
               c.rule_version_id = r.rule_version_id
               and c.data_source = p.data_source
               and c.loan_identifier = p.loan_identifier
               and c.reporting_month = p.monthly_reporting_period
         );
      l_created_again := sql%rowcount;
      check_true(
         l_created_again = 0
         , 'Rerun of the same month added ' || l_created_again || ' rows'
      );

      rollback;
   end run_case;
end test_review_workflow;
/
