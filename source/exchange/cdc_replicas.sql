-- Business records imported by timestamp CDC and matched by source primary key.
create table review_rule (
   rule_id number
   , rule_code varchar2(30) not null
   , rule_name varchar2(200) not null
   , is_active varchar2(1) not null
   , created_at timestamp(6) not null
   , updated_at timestamp(6) not null
   , constraint review_rule_pk primary key (rule_id)
);

create table review_rule_version (
   rule_version_id number
   , rule_id number not null
   , version_no number not null
   , min_delinquency_status number not null
   , rule_desc varchar2(1000) not null
   , effective_from date not null
   , created_at timestamp(6) not null
   , constraint review_rule_version_pk primary key (rule_version_id)
);

create table review_candidate (
   candidate_id number
   , rule_version_id number not null
   , data_source varchar2(3) not null
   , loan_identifier varchar2(12) not null
   , reporting_month date not null
   , delinquency_status varchar2(3) not null
   , source_release_id varchar2(10) not null
   , created_at timestamp(6) not null
   , candidate_source varchar2(6) not null
   , constraint review_candidate_pk primary key (candidate_id)
);

create table case_status (
   status_code varchar2(20) not null
   , status_name varchar2(100) not null
   , is_terminal varchar2(1) not null
   , constraint case_status_pk primary key (status_code)
);

create table user_change_event (
   event_id number
   , user_id number not null
   , event_at timestamp(6) not null
   , username varchar2(30) not null
   , full_name varchar2(100) not null
   , is_active varchar2(1) not null
   , role_list varchar2(100)
   , is_manager varchar2(1) not null
   , constraint user_change_event_pk primary key (event_id)
);

create table risk_review_case (
   case_id number
   , case_number varchar2(20) not null
   , candidate_id number not null
   , current_status varchar2(20) not null
   , opened_by_user_id number not null
   , updated_by_user_id number not null
   , opened_at timestamp(6) not null
   , closed_at timestamp(6)
   , created_at timestamp(6) not null
   , updated_at timestamp(6) not null
   , constraint risk_review_case_pk primary key (case_id)
);

create table case_assignment (
   assignment_id number
   , case_id number not null
   , assignee_user_id number not null
   , assigned_by_user_id number not null
   , assigned_at timestamp(6) not null
   , constraint case_assignment_pk primary key (assignment_id)
);

create table case_annotation (
   annotation_id number
   , case_id number not null
   , author_user_id number not null
   , note_text varchar2(4000) not null
   , created_at timestamp(6) not null
   , constraint case_annotation_pk primary key (annotation_id)
);

create table case_status_history (
   status_event_id number
   , case_id number not null
   , from_status varchar2(20)
   , to_status varchar2(20) not null
   , changed_by_user_id number
   , changed_at timestamp(6) not null
   , constraint case_status_history_pk primary key (status_event_id)
);

create table review_decision (
   decision_id number
   , case_id number not null
   , decision_type varchar2(20) not null
   , decided_by_user_id number not null
   , decided_as_role varchar2(20) not null
   , decision_note varchar2(4000) not null
   , decided_at timestamp(6) not null
   , constraint review_decision_pk primary key (decision_id)
);

-- noqa: disable=LT05
comment on table user_change_event is 'Full snapshot after each change of user attributes and roles; event_at is when the change happened, and CDC builds user dimension versions from it';
comment on column user_change_event.event_id is 'Event sequence number for events with the same timestamp';
comment on column user_change_event.user_id is 'ID of the changed user; no foreign key, so history of deleted users is kept';
comment on column user_change_event.event_at is 'Business change time recorded by the database, not the CDC observation time';
comment on column user_change_event.username is 'Login name after the change';
comment on column user_change_event.full_name is 'Full name after the change';
comment on column user_change_event.is_active is 'Active status after the change';
comment on column user_change_event.role_list is 'Role codes after the change';
comment on column user_change_event.is_manager is 'Manager role after the change';
comment on table review_rule is 'Warehouse replica of review_rule, imported from the review database by CDC and merged by source primary key. Review rules (which loans enter manual review); rule parameters are in review_rule_version, and changing a rule adds a new version instead of overwriting the old one';
comment on column review_rule.rule_id is 'Rule ID';
comment on column review_rule.rule_code is 'Rule code, unique';
comment on column review_rule.rule_name is 'Rule name';
comment on column review_rule.is_active is 'Active: Y / N';
comment on column review_rule.created_at is 'Creation time (for CDC)';
comment on column review_rule.updated_at is 'Last modification time, maintained by trigger (for CDC)';
comment on table review_rule_version is 'Warehouse replica of review_rule_version, imported from the review database by CDC and merged by source primary key. Versions of review rules. Append-only, so every candidate can be traced to the rule parameters used at the time';
comment on column review_rule_version.rule_version_id is 'Rule version ID';
comment on column review_rule_version.rule_id is 'Rule it belongs to';
comment on column review_rule_version.version_no is 'Version number, unique within a rule';
comment on column review_rule_version.min_delinquency_status is 'Triggers when the delinquency status reaches this value (or higher, RA included); 2 means 60+ days (User Guide p.10). This is a demonstration rule, not a real bank policy';
comment on column review_rule_version.rule_desc is 'Text description of the rule';
comment on column review_rule_version.effective_from is 'Effective date';
comment on column review_rule_version.created_at is 'Creation time';
comment on table review_candidate is 'Warehouse replica of review_candidate, imported from the review database by CDC and merged by source primary key. Review candidates selected from the warehouse (dwd_loan_monthly_perf) by rule. One row per rule version, loan (agency + loan number), and month. Loans are recorded by business key, not by the warehouse surrogate key (which changes on reload). When a new release corrects data, old candidates are kept and not regenerated: they record the evidence the analyst saw at the time (docs/oltp_design.md section 3)';
comment on column review_candidate.candidate_id is 'Candidate ID';
comment on column review_candidate.rule_version_id is 'Rule version that selected it';
comment on column review_candidate.data_source is 'Agency: FRE = Freddie Mac; loan numbers are assigned per agency, so agency and loan number together identify a loan';
comment on column review_candidate.loan_identifier is 'The agency''s own loan number';
comment on column review_candidate.reporting_month is 'Triggering month';
comment on column review_candidate.delinquency_status is 'Delinquency status in the triggering month (as published)';
comment on column review_candidate.source_release_id is 'Warehouse release used for selection (traceable)';
comment on column review_candidate.created_at is 'Creation time (for CDC)';
comment on table case_status is 'Warehouse replica of case_status, imported from the review database by CDC and merged by source primary key. Case status reference table';
comment on column case_status.status_code is 'Status code';
comment on column case_status.status_name is 'Status name';
comment on column case_status.is_terminal is 'Terminal status: Y / N';
comment on table risk_review_case is 'Warehouse replica of risk_review_case, imported from the review database by CDC and merged by source primary key. Review cases. A candidate opens at most one case; status changes only as case_status_transition allows, and each change is written to case_status_history by trigger';
comment on column risk_review_case.case_id is 'Case ID (internal)';
comment on column risk_review_case.case_number is 'Human-readable case number such as RRC-000001';
comment on column risk_review_case.candidate_id is 'Candidate the case was opened from';
comment on column risk_review_case.current_status is 'Current status';
comment on column risk_review_case.opened_by_user_id is 'Who opened the case';
comment on column risk_review_case.opened_at is 'Time the case was opened';
comment on column risk_review_case.updated_by_user_id is 'Last person who changed the case; the trigger writes it to case_status_history on a status change';
comment on column risk_review_case.closed_at is 'Close time, empty if not closed';
comment on column risk_review_case.created_at is 'Creation time (for CDC)';
comment on column risk_review_case.updated_at is 'Last modification time, maintained by trigger (for CDC)';
comment on table case_assignment is 'Warehouse replica of case_assignment, imported from the review database by CDC and merged by source primary key. Case assignments, append-only. The assigner must be a manager and the assignee an analyst (checked in the Java service layer)';
comment on column case_assignment.assignment_id is 'Assignment ID';
comment on column case_assignment.case_id is 'Case';
comment on column case_assignment.assignee_user_id is 'Assigned to (analyst)';
comment on column case_assignment.assigned_by_user_id is 'Assigned by (manager)';
comment on column case_assignment.assigned_at is 'Assignment time';
comment on table case_annotation is 'Warehouse replica of case_annotation, imported from the review database by CDC and merged by source primary key. Notes written by analysts (reasons for the judgment)';
comment on column case_annotation.annotation_id is 'Note ID';
comment on column case_annotation.case_id is 'Case';
comment on column case_annotation.author_user_id is 'Author';
comment on column case_annotation.note_text is 'Note text';
comment on column case_annotation.created_at is 'Creation time (for CDC)';
comment on table case_status_history is 'Warehouse replica of case_status_history, imported from the review database by CDC and merged by source primary key. Case status change history, append-only, written by trigger; records from, to, and time for every change';
comment on column case_status_history.status_event_id is 'Event ID';
comment on column case_status_history.case_id is 'Case';
comment on column case_status_history.from_status is 'Previous status; empty when the case is opened';
comment on column case_status_history.to_status is 'New status';
comment on column case_status_history.changed_by_user_id is 'Who made the change';
comment on column case_status_history.changed_at is 'Change time';
comment on table review_decision is 'Warehouse replica of review_decision, imported from the review database by CDC and merged by source primary key. Manager decisions (close, escalate, or reopen), append-only. Only managers can decide (checked in the Java service layer, verified afterwards by DQ011)';
comment on column review_decision.decision_id is 'Decision ID';
comment on column review_decision.case_id is 'Case';
comment on column review_decision.decision_type is 'CLOSE = close; ESCALATE = escalate; REOPEN = reopen';
comment on column review_decision.decided_by_user_id is 'Who decided (must be a manager)';
comment on column review_decision.decided_as_role is 'Role code written after the Java service layer verifies manager eligibility, always MANAGER; not used for historical role verification';
comment on column review_decision.decision_note is 'Reason for the decision';
comment on column review_decision.decided_at is 'Decision time';
comment on column review_candidate.candidate_source is 'Origin of the candidate in the review database';
-- noqa: enable=LT05
