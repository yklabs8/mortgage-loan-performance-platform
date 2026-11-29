-- Read-only Tableau access to the seven dashboard analysis tables.
grant select on ads_vintage_dlq60_curve to loan_bi;
grant select on ads_vintage_dlq60_segment to loan_bi;
grant select on ads_dlq_transition_monthly to loan_bi;
grant select on ads_modification_outcome to loan_bi;
grant select on ads_modification_segment to loan_bi;
grant select on ads_cure_redefault_segment to loan_bi;
grant select on ads_final_outcome_segment to loan_bi;
