-- Read-only Tableau access to the seven dashboard analysis tables.
grant select on ads_vintage_dlq60_curve to dw_report_read;
grant select on ads_vintage_dlq60_segment to dw_report_read;
grant select on ads_dlq_transition_monthly to dw_report_read;
grant select on ads_modification_outcome to dw_report_read;
grant select on ads_modification_segment to dw_report_read;
grant select on ads_cure_redefault_segment to dw_report_read;
grant select on ads_final_outcome_segment to dw_report_read;
