-- Name: candidate_delivery.sql
-- Purpose: define candidate delivery, immutable evidence, publication locking, and two transaction-local staging tables.
-- Requires: oltp_tables.sql; run once by loan_oltp through scripts/run_sql.sh.
-- Called by: scripts/5_create_schema.sh after source/oltp/oltp_tables.sql.
-- run_sql.sh already exits at the first SQL error.

alter table review_candidate add (
   candidate_source varchar2(6) default 'SAMPLE' not null
);
alter table review_candidate add constraint review_candidate_source_ck
check (candidate_source in ('SAMPLE', 'DW', 'TEST'));

create table review_candidate_delivery (
   delivery_id number generated always as identity
   , source_release_id varchar2(10) not null
   , reporting_month date not null
   , rule_version_id number not null
   , set_sha256 varchar2(64) not null
   , constraint review_candidate_delivery_uk unique (
      source_release_id, reporting_month, rule_version_id
   )
   , status varchar2(10) not null
   , error_message varchar2(4000)
   , created_at timestamp(6) default systimestamp not null
   , published_at timestamp(6)
   , constraint review_candidate_delivery_pk primary key (delivery_id)
   , constraint review_candidate_delivery_status_ck check (
      status in ('PREPARING', 'PUBLISHED', 'FAILED')
   )
);

create table review_evidence (
   evidence_id number generated always as identity
   , candidate_id number not null
   , delivery_id number not null
   , rule_version_id number not null
   , data_source varchar2(3) not null
   , loan_identifier varchar2(12) not null
   , reporting_month date not null
   , source_release_id varchar2(10)
   , rule_code varchar2(50)
   , version_no number
   , min_delinquency_status number
   , classic_fico number
   , original_upb number
   , original_loan_to_value_ltv number
   , original_interest_rate number
   , property_state varchar2(3)
   , origination_year number
   , first_payment_date date
   , current_loan_delinquency_status varchar2(3)
   , current_actual_upb number
   , current_interest_rate number
   , zero_balance_code varchar2(3)
   , zero_balance_effective_date date
   , modification_flag varchar2(3)
   , previous_delinquency_status varchar2(3)
   , previous_month_missing varchar2(5)
   , missing_months varchar2(200)
   , created_at timestamp(6) default systimestamp not null
   , constraint review_evidence_pk primary key (evidence_id)
   , constraint review_evidence_candidate_uk unique (candidate_id)
   , constraint rev_rcd_fk foreign key (
      candidate_id
   ) references review_candidate (candidate_id)
   , constraint rev_delivery_fk foreign key (
      delivery_id
   ) references review_candidate_delivery (delivery_id)
);

create table review_evidence_month (
   evidence_id number not null
   , monthly_reporting_period date
   , current_loan_delinquency_status varchar2(3)
   , current_actual_upb number
   , current_interest_rate number
   , zero_balance_code varchar2(3)
   , zero_balance_effective_date date
   , modification_flag varchar2(3)
   , constraint review_evidence_month_pk primary key (
      evidence_id, monthly_reporting_period
   )
   , constraint rem_rev_fk foreign key (
      evidence_id
   ) references review_evidence (evidence_id)
);

create index review_evidence_delivery_idx on review_evidence (delivery_id);

create table review_candidate_publish_lock (
   lock_id number not null
   , constraint review_candidate_publish_lock_pk primary key (lock_id)
   , constraint review_candidate_publish_lock_id_ck check (lock_id = 1)
);
insert into review_candidate_publish_lock (lock_id) values (1);
commit;

-- Column comments spell out the contract column names and may exceed 80 columns.
-- noqa: disable=LT05
comment on table review_candidate_delivery is 'Publication status and digest for each release, reporting month, and rule version';
comment on column review_candidate_delivery.source_release_id is 'Warehouse release selected for publication';
comment on column review_candidate_delivery.reporting_month is 'Reporting month selected for publication';
comment on column review_candidate_delivery.rule_version_id is 'Review rule version applied to the publication';
comment on column review_candidate_delivery.set_sha256 is 'SHA-256 of the ordered candidate and evidence collection';
comment on column review_candidate_delivery.delivery_id is 'Identity number of the candidate publication';
comment on column review_candidate_delivery.status is 'Publication state: PREPARING, PUBLISHED, or FAILED';
comment on column review_candidate_delivery.error_message is 'Oracle error recorded when candidate publication fails';
comment on column review_candidate_delivery.created_at is 'Timestamp when this record was created';
comment on column review_candidate_delivery.published_at is 'Timestamp when the candidate collection was published';
comment on table review_evidence is 'Immutable loan and rule snapshot supporting one published candidate';
comment on column review_evidence.evidence_id is 'Identity number of the candidate evidence snapshot';
comment on column review_evidence.candidate_id is 'Candidate supported by this evidence snapshot';
comment on column review_evidence.delivery_id is 'Identity number of the candidate publication';
comment on column review_evidence.rule_version_id is 'Review rule version applied when selecting the candidate';
comment on column review_evidence.data_source is 'Loan data provider code copied from warehouse facts';
comment on column review_evidence.loan_identifier is 'Source loan identifier copied from warehouse facts';
comment on column review_evidence.reporting_month is 'Reporting month for which the candidate was selected';
comment on column review_evidence.source_release_id is 'Warehouse source release used to select the candidate';
comment on column review_evidence.rule_code is 'Review rule code used to select the candidate';
comment on column review_evidence.version_no is 'Business version number of the applied review rule';
comment on column review_evidence.min_delinquency_status is 'Minimum delinquency level required by the applied rule';
comment on column review_evidence.classic_fico is 'Credit score at loan origination';
comment on column review_evidence.original_upb is 'Unpaid principal balance at loan origination';
comment on column review_evidence.original_loan_to_value_ltv is 'Loan to property value ratio at origination';
comment on column review_evidence.original_interest_rate is 'Interest rate at loan origination';
comment on column review_evidence.property_state is 'State in which the mortgaged property is located';
comment on column review_evidence.origination_year is 'Calendar year of loan origination';
comment on column review_evidence.first_payment_date is 'Date of the first scheduled loan payment';
comment on column review_evidence.current_loan_delinquency_status is 'Reported delinquency status for this performance month';
comment on column review_evidence.current_actual_upb is 'Actual unpaid principal balance for this performance month';
comment on column review_evidence.current_interest_rate is 'Loan interest rate for this performance month';
comment on column review_evidence.zero_balance_code is 'Reported reason for the loan reaching zero balance';
comment on column review_evidence.zero_balance_effective_date is 'Effective date of the reported zero balance';
comment on column review_evidence.modification_flag is 'Reported loan modification indicator for this performance month';
comment on column review_evidence.previous_delinquency_status is 'Reported delinquency status in the preceding month';
comment on column review_evidence.previous_month_missing is 'Whether the preceding performance month is absent';
comment on column review_evidence.missing_months is 'Missing reporting months in the 13-month evidence window, separated by |';
comment on column review_evidence.created_at is 'Timestamp when this record was created';
comment on table review_evidence_month is 'Monthly loan performance history supporting a published candidate';
comment on column review_evidence_month.evidence_id is 'Identity number of the candidate evidence snapshot';
comment on column review_evidence_month.monthly_reporting_period is 'Reporting month of this loan performance history row';
comment on column review_evidence_month.current_loan_delinquency_status is 'Reported delinquency status for this performance month';
comment on column review_evidence_month.current_actual_upb is 'Actual unpaid principal balance for this performance month';
comment on column review_evidence_month.current_interest_rate is 'Loan interest rate for this performance month';
comment on column review_evidence_month.zero_balance_code is 'Reported reason for the loan reaching zero balance';
comment on column review_evidence_month.zero_balance_effective_date is 'Effective date of the reported zero balance';
comment on column review_evidence_month.modification_flag is 'Reported loan modification indicator for this performance month';
comment on table review_candidate_publish_lock is 'Singleton row serializing candidate publication and failure recording';
comment on column review_candidate_publish_lock.lock_id is 'Singleton publication lock identifier, always 1';
comment on column review_candidate.candidate_source is 'Source: SAMPLE seed candidate, DW published by candidate_publish with evidence, TEST test fixture';
-- noqa: enable=LT05

create global temporary table review_candidate_stage (
   rule_version_id number not null
   , data_source varchar2(3) not null
   , loan_identifier varchar2(12) not null
   , reporting_month date not null
   , source_release_id varchar2(10)
   , rule_code varchar2(50)
   , version_no number
   , min_delinquency_status number
   , classic_fico number
   , original_upb number
   , original_loan_to_value_ltv number
   , original_interest_rate number
   , property_state varchar2(3)
   , origination_year number
   , first_payment_date date
   , current_loan_delinquency_status varchar2(3)
   , current_actual_upb number
   , current_interest_rate number
   , zero_balance_code varchar2(3)
   , zero_balance_effective_date date
   , modification_flag varchar2(3)
   , previous_delinquency_status varchar2(3)
   , previous_month_missing varchar2(5)
   , missing_months varchar2(200)
   , constraint rcs_pk primary key (
      rule_version_id, data_source, loan_identifier, reporting_month
   )
) on commit delete rows;

create global temporary table review_evidence_month_stage (
   data_source varchar2(3) not null
   , loan_identifier varchar2(12) not null
   , monthly_reporting_period date not null
   , current_loan_delinquency_status varchar2(3)
   , current_actual_upb number
   , current_interest_rate number
   , zero_balance_code varchar2(3)
   , zero_balance_effective_date date
   , modification_flag varchar2(3)
   , constraint rems_pk primary key (
      data_source, loan_identifier, monthly_reporting_period
   )
) on commit delete rows;

comment on table review_candidate_stage
is 'Transaction-local candidate and evidence snapshot for one publication';
comment on table review_evidence_month_stage
is 'Transaction-local monthly performance snapshot for one publication';
