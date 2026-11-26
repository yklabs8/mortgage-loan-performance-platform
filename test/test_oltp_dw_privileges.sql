-- Verify the active candidate selector and its exact warehouse read boundary.
-- Usage: ORACLE_USER=loan_oltp scripts/run_sql.sh test/test_oltp_dw_privileges.sql
-- Requires: candidate_publish compiled; input grants and environment guard deployed.
declare
   l_needed pls_integer;
   l_unused pls_integer;
   l_extra pls_integer;
begin
   select count(distinct referenced_name) into l_needed
   from user_dependencies
   where
      name = 'CANDIDATE_PUBLISH'
      and referenced_owner = 'LOAN_DW'
      and referenced_name in ('DWD_LOAN_MONTHLY_PERF', 'DIM_LOAN');
   select count(*) into l_unused
   from user_dependencies
   where
      name in ('CANDIDATE_PUBLISH', 'REVIEW_API')
      and referenced_owner = 'LOAN_DW'
      and (
         name = 'REVIEW_API'
         or referenced_name not in ('DWD_LOAN_MONTHLY_PERF', 'DIM_LOAN')
      );
   if l_needed != 2 or l_unused != 0 then
      raise_application_error(
         -20082, 'Candidate selector warehouse dependencies are incorrect'
      );
   end if;

   select count(*) into l_extra
   from all_tab_privs
   where
      table_schema = 'LOAN_DW'
      and grantee = 'LOAN_OLTP'
      and privilege = 'SELECT'
      and table_name not in (
         'DWD_LOAN_MONTHLY_PERF', 'DIM_LOAN', 'DATABASE_ENVIRONMENT'
      );
   if l_extra != 0 then
      raise_application_error(
         -20083, 'Unexpected warehouse read privileges: ' || l_extra
      );
   end if;
   dbms_output.put_line(
      'Candidate selector reads only DWD_LOAN_MONTHLY_PERF and DIM_LOAN'
   );
end;
/
