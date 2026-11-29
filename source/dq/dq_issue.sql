-- dq_issue.sql
-- Purpose: define quality issues and quarantined source rows.
-- Called by: scripts/5_create_schema.sh
create table dq_issue (
   issue_id number generated always as identity
   , run_id number not null
   , release_id varchar2(10) not null
   , rule_id varchar2(10) not null
   , source_table varchar2(30) not null
   , source_file varchar2(100)
   , loan_identifier varchar2(50)
   , raw_period varchar2(20)
   , reason varchar2(200) not null
   , disposition varchar2(12) not null
   , constraint dq_issue_pk primary key (issue_id)
   , constraint dq_issue_run_fk foreign key (run_id) references dq_run (run_id)
   , constraint dq_issue_disposition_ck check (
      disposition in ('REJECT', 'QUARANTINE', 'WARN')
   )
);

create index dq_issue_run_ix on dq_issue (run_id, rule_id);

-- noqa: disable=LT05
comment on table dq_issue is 'Per-row ODS issues for each run; a row violating two rules has two issue records';
comment on column dq_issue.release_id is 'Freddie release identifier, for example R47';
comment on column dq_issue.rule_id is 'Quality rule code identifying the violated check';
comment on column dq_issue.source_table is 'ODS table containing the affected data; ODS_ORIG or ODS_PERF, or ODS for a release-wide issue';
comment on column dq_issue.source_file is 'Source file name recorded during ODS loading';
comment on column dq_issue.loan_identifier is 'Source loan identifier identifying the affected loan';
comment on column dq_issue.raw_period is 'Unparsed source reporting month in YYYYMM form; null when the issue has no reporting month';
comment on column dq_issue.reason is 'Human-readable explanation of the quality rule violation';
comment on column dq_issue.issue_id is 'Generated primary key of the quality issue';
comment on column dq_issue.run_id is 'Quality run ID referencing dq_run';
comment on column dq_issue.disposition is 'REJECT blocks the quality gate; QUARANTINE excludes the affected row from warehouse processing; WARN records a nonblocking issue';
-- noqa: enable=LT05
