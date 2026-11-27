-- Name: dlq_status.sql
-- Purpose: delinquency status conversion (package dlq_status);
--          public function dlq_level: delinquency status code -> delinquency level (the definition used for candidate selection, also callable from SQL).
--          The four business write operations and the role and status rules live in the Java service layer
-- Requires: Oracle PL/SQL; the function has no table dependencies.
-- Called by: candidate_publish and test/test_review_workflow.sql

create or replace package dlq_status is
   -- Map a delinquency status code to a delinquency level (a number, larger is worse) to compare with the rule threshold:
   -- numeric codes as is (00 -> 0, 03 -> 3); RA (REO acquisition) counts as 99, so it is 60+; XX (unknown) and other values are null and never compared
   -- Definition: docs/metric_definitions.md item 1 (User Guide R47 p.10)
   -- deterministic: same input, same output; pragma udf: mainly called from SQL, reducing SQL/PL-SQL context switches
   function dlq_level(in_status in varchar2) return number deterministic;

end dlq_status;
/

create or replace package body dlq_status is

   function dlq_level(in_status in varchar2) return number deterministic is
      pragma udf;
   begin
      return case
         when in_status = 'RA' then 99
         when regexp_like(in_status, '^[0-9]+$') then to_number(in_status)
      end;
   end dlq_level;

end dlq_status;
/
