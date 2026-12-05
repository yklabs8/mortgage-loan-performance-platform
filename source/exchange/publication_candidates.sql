create table pub_review_candidate (
   candidate_id number generated always as identity
   , rule_version_id number not null
   , data_source varchar2(3) not null
   , loan_identifier varchar2(12) not null
   , reporting_month date not null
   , delinquency_status varchar2(3) not null
   , source_release_id varchar2(10) not null
   , created_at timestamp(6) default systimestamp not null
   , candidate_source varchar2(6) default 'SAMPLE' not null
   , constraint pub_review_candidate_pk primary key (candidate_id)
   , constraint pub_review_candidate_loan_month_uk unique (
      rule_version_id, data_source, loan_identifier, reporting_month
   )
   , constraint pub_review_candidate_data_source_ck check (
      data_source in ('FRE')
   )
   , constraint pub_review_candidate_source_ck check (
      candidate_source in ('SAMPLE', 'DW', 'TEST')
   )
   , constraint rcd_rrv_fk foreign key (rule_version_id)
   references review_rule_version (rule_version_id)
);

-- noqa: disable=LT05
comment on table pub_review_candidate is 'Warehouse publication candidates selected from dwd_loan_monthly_perf by review rule. One row per rule version, loan (agency + loan number), and month. Loans are recorded by business key, not by the warehouse surrogate key (which changes on reload). When a new release corrects data, old candidates are kept and not regenerated: they record the evidence the analyst saw at the time (docs/oltp_design.md section 3)';
comment on column pub_review_candidate.candidate_id is 'Candidate ID';
comment on column pub_review_candidate.rule_version_id is 'Rule version that selected it';
comment on column pub_review_candidate.data_source is 'Agency: FRE = Freddie Mac; loan numbers are assigned per agency, so agency and loan number together identify a loan';
comment on column pub_review_candidate.loan_identifier is 'The agency''s own loan number';
comment on column pub_review_candidate.reporting_month is 'Triggering month';
comment on column pub_review_candidate.delinquency_status is 'Delinquency status in the triggering month (as published)';
comment on column pub_review_candidate.source_release_id is 'Warehouse release used for selection (traceable)';
comment on column pub_review_candidate.created_at is 'Creation time (for CDC)';
-- noqa: enable=LT05

create table review_candidate_publish_lock (
   lock_id number not null
   , constraint review_candidate_publish_lock_pk primary key (lock_id)
   , constraint review_candidate_publish_lock_id_ck check (lock_id = 1)
);
insert into review_candidate_publish_lock (lock_id) values (1);
commit;

-- noqa: disable=LT05
comment on table review_candidate_publish_lock is 'Singleton row serializing candidate publication and failure recording';
comment on column review_candidate_publish_lock.lock_id is 'Singleton publication lock identifier, always 1';
-- noqa: enable=LT05

-- noqa: disable=LT05
comment on column pub_review_candidate.candidate_source is 'Source: sample candidate, warehouse publication, or test fixture';
-- noqa: enable=LT05
