-- Name: grant_oltp_to_app.sql
-- Purpose: the OLTP owner grants the web application role read access plus the minimum writes the Java review service needs.
-- Usage: ORACLE_USER=loan_oltp scripts/run_sql.sh source/ops/grant_oltp_to_app.sql
-- Requires: loan_oltp tables exist; review_app_rw exists
-- Called by: switching the web application to the separate OLTP schema, run by loan_oltp

grant select on app_user to review_app_rw;
grant select on app_role to review_app_rw;
grant select on user_role to review_app_rw;
grant select on review_rule to review_app_rw;
grant select on review_rule_version to review_app_rw;
grant select on review_candidate to review_app_rw;
-- Evidence is read-only; delivery registrations are not granted.
grant select on review_evidence to review_app_rw;
grant select on review_evidence_month to review_app_rw;
grant select on risk_review_case to review_app_rw;
grant select on case_status to review_app_rw;
grant select on case_assignment to review_app_rw;
grant select on case_annotation to review_app_rw;
grant select on case_status_history to review_app_rw;
grant select on review_decision to review_app_rw;

-- The four write operations live in Java: only the target tables and two updatable case columns are granted.
grant insert on risk_review_case to review_app_rw;
grant insert on case_assignment to review_app_rw;
grant insert on case_annotation to review_app_rw;
grant insert on review_decision to review_app_rw;
grant update (current_status, updated_by_user_id) on risk_review_case
to review_app_rw;
-- Self-service password change and login lockout: only these four columns are opened;
-- user name, full name, and active flag still cannot be changed
grant update (
   password_hash, failed_login_count, locked_until, password_changed_at
) on app_user to review_app_rw;
grant select on risk_review_case_seq to review_app_rw;
grant select on case_status_transition to review_app_rw;

grant select on rpt_review_case_monthly to review_app_rw;
grant select on rpt_review_data_until to review_app_rw;
