-- Name: candidate_delivery.sql
-- Purpose: add the candidate source and one evidence record per candidate; create the candidate delivery tables and the publication lock.
-- Requires: oltp_tables.sql; run once by loan_oltp through scripts/run_sql.sh.
-- Called by: candidate migration; a fresh install runs this file after oltp_tables.sql.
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

create table review_candidate_import_lock (
   lock_id number not null
   , constraint review_candidate_import_lock_pk primary key (lock_id)
   , constraint review_candidate_import_lock_id_ck check (lock_id = 1)
);
insert into review_candidate_import_lock (lock_id) values (1);
commit;

-- Column comments spell out the contract column names and may exceed 80 columns.
-- noqa: disable=LT05
comment on table review_candidate_delivery is 'Candidate delivery: review_candidate_delivery';
comment on column review_candidate_delivery.source_release_id is 'Warehouse release selected for publication';
comment on column review_candidate_delivery.reporting_month is 'Reporting month selected for publication';
comment on column review_candidate_delivery.rule_version_id is 'Review rule version applied to the publication';
comment on column review_candidate_delivery.set_sha256 is 'SHA-256 of the ordered candidate and evidence collection';
comment on column review_candidate_delivery.delivery_id is 'Candidate delivery: delivery_id';
comment on column review_candidate_delivery.status is 'Candidate delivery: status';
comment on column review_candidate_delivery.error_message is 'Candidate delivery: error_message';
comment on column review_candidate_delivery.created_at is 'Candidate delivery: created_at';
comment on column review_candidate_delivery.published_at is 'Candidate delivery: published_at';
comment on table review_evidence is 'Candidate delivery: review_evidence';
comment on column review_evidence.evidence_id is 'Candidate delivery: evidence_id';
comment on column review_evidence.candidate_id is 'Candidate delivery: candidate_id';
comment on column review_evidence.delivery_id is 'Candidate delivery: delivery_id';
comment on column review_evidence.rule_version_id is 'Candidate delivery: rule_version_id';
comment on column review_evidence.data_source is 'Candidate delivery: data_source';
comment on column review_evidence.loan_identifier is 'Candidate delivery: loan_identifier';
comment on column review_evidence.reporting_month is 'Candidate delivery: reporting_month';
comment on column review_evidence.source_release_id is 'Candidate delivery: source_release_id';
comment on column review_evidence.rule_code is 'Candidate delivery: rule_code';
comment on column review_evidence.version_no is 'Candidate delivery: version_no';
comment on column review_evidence.min_delinquency_status is 'Candidate delivery: min_delinquency_status';
comment on column review_evidence.classic_fico is 'Candidate delivery: classic_fico';
comment on column review_evidence.original_upb is 'Candidate delivery: original_upb';
comment on column review_evidence.original_loan_to_value_ltv is 'Candidate delivery: original_loan_to_value_ltv';
comment on column review_evidence.original_interest_rate is 'Candidate delivery: original_interest_rate';
comment on column review_evidence.property_state is 'Candidate delivery: property_state';
comment on column review_evidence.origination_year is 'Candidate delivery: origination_year';
comment on column review_evidence.first_payment_date is 'Candidate delivery: first_payment_date';
comment on column review_evidence.current_loan_delinquency_status is 'Candidate delivery: current_loan_delinquency_status';
comment on column review_evidence.current_actual_upb is 'Candidate delivery: current_actual_upb';
comment on column review_evidence.current_interest_rate is 'Candidate delivery: current_interest_rate';
comment on column review_evidence.zero_balance_code is 'Candidate delivery: zero_balance_code';
comment on column review_evidence.zero_balance_effective_date is 'Candidate delivery: zero_balance_effective_date';
comment on column review_evidence.modification_flag is 'Candidate delivery: modification_flag';
comment on column review_evidence.previous_delinquency_status is 'Candidate delivery: previous_delinquency_status';
comment on column review_evidence.previous_month_missing is 'Candidate delivery: previous_month_missing';
comment on column review_evidence.missing_months is 'Candidate delivery: missing_months';
comment on column review_evidence.created_at is 'Candidate delivery: created_at';
comment on table review_evidence_month is 'Candidate delivery: review_evidence_month';
comment on column review_evidence_month.evidence_id is 'Candidate delivery: evidence_id';
comment on column review_evidence_month.monthly_reporting_period is 'Candidate delivery: monthly_reporting_period';
comment on column review_evidence_month.current_loan_delinquency_status is 'Candidate delivery: current_loan_delinquency_status';
comment on column review_evidence_month.current_actual_upb is 'Candidate delivery: current_actual_upb';
comment on column review_evidence_month.current_interest_rate is 'Candidate delivery: current_interest_rate';
comment on column review_evidence_month.zero_balance_code is 'Candidate delivery: zero_balance_code';
comment on column review_evidence_month.zero_balance_effective_date is 'Candidate delivery: zero_balance_effective_date';
comment on column review_evidence_month.modification_flag is 'Candidate delivery: modification_flag';
comment on table review_candidate_import_lock is 'Candidate delivery: review_candidate_import_lock';
comment on column review_candidate_import_lock.lock_id is 'Candidate delivery: lock_id';
comment on column review_candidate.candidate_source is 'Source: SAMPLE seed candidate, DW published by candidate_publish with evidence, TEST test fixture';
-- noqa: enable=LT05
