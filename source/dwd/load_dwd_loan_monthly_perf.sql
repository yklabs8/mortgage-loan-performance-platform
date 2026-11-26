-- load_dwd_loan_monthly_perf.sql
-- Require a fresh successful ODS gate. Quarantined rows remain in ODS and are excluded here. Reconcile inserted plus quarantined rows against source counts.
create or replace procedure load_dwd_loan_monthly_perf(
   in_release_id in varchar2
   , in_source_file in varchar2 default null
) is
   l_ods_rows pls_integer;
   l_ods_new pls_integer;
   l_quarantined pls_integer;
   l_dq_run_id number;
   l_inserted pls_integer;
begin
   select max(run_id)
   into l_dq_run_id
   from dq_ods_ready_run
   where release_id = in_release_id;
   if l_dq_run_id is null then
      raise_application_error(
         -20001, 'No successful dq_ods run: ' || in_release_id
      );
   end if;
   insert into dwd_loan_monthly_perf_stage (
      loan_identifier
      , monthly_reporting_period
      , current_actual_upb
      , current_loan_delinquency_status
      , loan_age
      , remaining_months_to_legal_maturity
      , defect_settlement_date
      , modification_flag
      , zero_balance_code
      , zero_balance_effective_date
      , current_interest_rate
      , current_non_interest_bearing_upb
      , due_date_of_last_paid_installment_ddlpi
      , mi_recoveries
      , net_sales_proceeds
      , non_mi_recoveries
      , total_expenses
      , legal_costs
      , maintenance_and_preservation_costs
      , taxes_and_insurance
      , miscellaneous_expenses
      , actual_loss
      , cumulative_modification_costs
      , interest_rate_step_indicator
      , payment_deferral_flag
      , estimated_loan_to_value_eltv
      , zero_balance_removal_upb
      , delinquent_accrued_interest
      , delinquency_due_to_disaster
      , borrower_assistance_plan
      , current_period_modification_costs
      , current_interest_bearing_upb
      , mortgage_insurance_cancellation_indicator
      , servicer_name
      , bankruptcy_cramdown_costs
      , data_source
      , release_id
      , loan_key
      , period_date_key
      , servicer_key
   )
   select
      loan_identifier
      , to_date(monthly_reporting_period, 'YYYYMM') as monthly_reporting_period
      , to_number(current_actual_upb) as current_actual_upb
      , current_loan_delinquency_status
      , to_number(loan_age) as loan_age
      , to_number(
         remaining_months_to_legal_maturity
      ) as remaining_months_to_legal_maturity
      , to_date(
         underwriting_defect_and_major_servicing_defect_settlement_date
         , 'YYYYMM'
      ) as defect_settlement_date
      , modification_flag
      , zero_balance_code
      , to_date(
         zero_balance_effective_date
         , 'YYYYMM'
      ) as zero_balance_effective_date
      , to_number(current_interest_rate) as current_interest_rate
      , to_number(
         current_non_interest_bearing_upb
      ) as current_non_interest_bearing_upb
      , to_date(
         due_date_of_last_paid_installment_ddlpi
         , 'YYYYMM'
      ) as due_date_of_last_paid_installment_ddlpi
      , to_number(mi_recoveries) as mi_recoveries
      , net_sales_proceeds
      , to_number(non_mi_recoveries) as non_mi_recoveries
      , to_number(total_expenses) as total_expenses
      , to_number(legal_costs) as legal_costs
      , to_number(
         maintenance_and_preservation_costs
      ) as maintenance_and_preservation_costs
      , to_number(taxes_and_insurance) as taxes_and_insurance
      , to_number(miscellaneous_expenses) as miscellaneous_expenses
      , to_number(actual_loss) as actual_loss
      , to_number(
         cumulative_modification_costs
      ) as cumulative_modification_costs
      , interest_rate_step_indicator
      , payment_deferral_flag
      , to_number(estimated_loan_to_value_eltv) as estimated_loan_to_value_eltv
      , to_number(zero_balance_removal_upb) as zero_balance_removal_upb
      , to_number(delinquent_accrued_interest) as delinquent_accrued_interest
      , delinquency_due_to_disaster
      , borrower_assistance_plan
      , to_number(
         current_period_modification_costs
      ) as current_period_modification_costs
      , to_number(current_interest_bearing_upb) as current_interest_bearing_upb
      , mortgage_insurance_cancellation_indicator
      , servicer_name
      , to_number(bankruptcy_cramdown_costs) as bankruptcy_cramdown_costs
      , 'FRE' as data_source
      , release_id
      , (
         select dl.loan_key
         from dim_loan dl
         where
            dl.release_id = ods_perf.release_id
            and dl.loan_identifier = ods_perf.loan_identifier
      ) as loan_key
      , to_number(
         to_char(to_date(monthly_reporting_period, 'YYYYMM'), 'YYYYMMDD')
      ) as period_date_key
      , case
         when servicer_name is null then 0
         else (
            select ds.servicer_key
            from dim_servicer ds
            where ds.servicer_name = ods_perf.servicer_name
         )
      end as servicer_key
   from ods_perf
   where
      release_id = in_release_id
      and (in_source_file is null or source_file = in_source_file)
      and not exists (
         select 1 from dq_ods_quarantine_keys q
         where
            q.release_id = ods_perf.release_id
            and q.source_table = 'ODS_PERF'
            and q.source_file = ods_perf.source_file
            and q.loan_identifier = ods_perf.loan_identifier
            and q.raw_period = ods_perf.monthly_reporting_period
      );
   l_inserted := sql%rowcount;

   select count(*)
   into l_ods_new
   from ods_perf
   where
      release_id = in_release_id
      and (in_source_file is null or source_file = in_source_file);
   select count(*)
   into l_quarantined
   from dq_ods_quarantine_keys
   where
      release_id = in_release_id
      and (in_source_file is null or source_file = in_source_file);
   l_ods_rows := l_ods_new;
   if (in_source_file is null and l_inserted = 0)
   or l_inserted + l_quarantined != l_ods_rows then
      raise_application_error(
         -20001
         , 'dwd_loan_monthly_perf_stage row count mismatch: inserted '
         || l_inserted
         || ', quarantined ' || l_quarantined || ', ODS ' || l_ods_rows
      );
   end if;
end load_dwd_loan_monthly_perf;
/
