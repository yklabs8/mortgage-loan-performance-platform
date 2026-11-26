-- Name: review_api.sql
-- Purpose: delinquency status conversion (package review_api);
--          public function dlq_level: delinquency status code -> delinquency level (the definition used for candidate selection, also callable from SQL).
--          The four business write operations and the role and status rules live in the Java service layer
-- Requires: oltp_tables.sql and oltp_triggers.sql have run; the warehouse table dwd_loan_monthly_perf is loaded
-- Called by: candidate_publish and test/test_review_workflow.sql
-- Note: procedures do not commit; the caller decides to commit or roll back (one transaction per business operation); errors are always raised, never swallowed

create or replace package review_api is
   -- Map a delinquency status code to a delinquency level (a number, larger is worse) to compare with the rule threshold:
   -- numeric codes as is (00 -> 0, 03 -> 3); RA (REO acquisition) counts as 99, so it is 60+; XX (unknown) and other values are null and never compared
   -- Definition: docs/metric_definitions.md item 1 (User Guide R47 p.10)
   -- deterministic: same input, same output; pragma udf: mainly called from SQL, reducing SQL/PL-SQL context switches
   function dlq_level(in_status in varchar2) return number deterministic;

   

end review_api;
/

create or replace package body review_api is

   function dlq_level(in_status in varchar2) return number deterministic is
      pragma udf;
   begin
      return case
         when in_status = 'RA' then 99
         when regexp_like(in_status, '^[0-9]+$') then to_number(in_status)
      end;
   end dlq_level;

end review_api;
/
