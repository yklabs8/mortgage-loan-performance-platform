-- Name: test_case_status_trigger.sql
-- Purpose: Exercise case status and history triggers directly with SQL and roll back the test data.
-- Usage: ORACLE_USER=loan_oltp scripts/run_sql.sh test/test_case_status_trigger.sql; then run the utPLSQL suite
-- Requires: OLTP tables, triggers, seeded rules and users, and utPLSQL
-- Called by: scripts/run_tests.sh

create or replace package test_case_status_trigger as
   --%suite(Case status triggers)
   --%rollback(manual)

   --%test(Case creation, all 20 status changes, history, and close times)
   procedure run_case;
end test_case_status_trigger;
/

create or replace package body test_case_status_trigger as
   procedure run_case is
      l_statuses sys.odcivarchar2list := sys.odcivarchar2list(
         'OPEN', 'ASSIGNED', 'IN_REVIEW', 'ESCALATED', 'CLOSED'
      );
      l_candidate_id review_candidate.candidate_id%type;
      l_case_id risk_review_case.case_id%type;
      l_analyst app_user.user_id%type;
      l_manager app_user.user_id%type;
      l_error pls_integer;

      procedure check_true(in_ok in boolean, in_name in varchar2) is
         l_expectation ut_expectation;
      begin
         l_expectation := ut.expect(in_ok, in_name);
         l_expectation.to_be_true();
      end check_true;

      procedure insert_candidate is
      begin
         insert into review_candidate (
            rule_version_id, data_source, loan_identifier, reporting_month
            , delinquency_status, source_release_id, candidate_source
         ) values (
            1, 'FRE', 'TESTSTATUS', date '2099-01-01', '02', 'R47', 'TEST'
         ) returning candidate_id into l_candidate_id;
      end insert_candidate;

      procedure insert_case(in_status in varchar2) is
      begin
         insert into risk_review_case (
            case_number, candidate_id, current_status
            , opened_by_user_id, updated_by_user_id
         ) values (
            'TEST-STATUS', l_candidate_id, in_status, l_analyst, l_analyst
         ) returning case_id into l_case_id;
      end insert_case;

      function history_count return pls_integer is
         l_count pls_integer;
      begin
         select count(*) into l_count
         from case_status_history
         where case_id = l_case_id;
         return l_count;
      end history_count;

      procedure check_history(
         in_count in pls_integer, in_from in varchar2
         , in_to in varchar2, in_user in number
      ) is
         l_from case_status_history.from_status%type;
         l_to case_status_history.to_status%type;
         l_user case_status_history.changed_by_user_id%type;
         l_name varchar2(60) := coalesce(in_from, 'Insert') || ' -> ' || in_to;
      begin
         check_true(history_count = in_count, l_name || ': history count');
         select
            from_status
            , to_status
            , changed_by_user_id
         into l_from, l_to, l_user
         from case_status_history
         where case_id = l_case_id
         order by status_event_id desc
         fetch first 1 row only;
         check_true(
            l_from = in_from or (l_from is null and in_from is null)
            , l_name || ': from_status'
         );
         check_true(l_to = in_to, l_name || ': to_status');
         check_true(l_user = in_user, l_name || ': changed_by_user_id');
      end check_history;

      procedure change_status(in_status in varchar2, in_user in number) is
      begin
         update risk_review_case
         set current_status = in_status, updated_by_user_id = in_user
         where case_id = l_case_id;
      end change_status;

      procedure prepare_case(in_status in varchar2) is
      begin
         insert_case('OPEN');
         if in_status != 'OPEN' then
            change_status('ASSIGNED', l_analyst);
         end if;
         if in_status in ('IN_REVIEW', 'ESCALATED', 'CLOSED') then
            change_status('IN_REVIEW', l_analyst);
         end if;
         if in_status in ('ESCALATED', 'CLOSED') then
            change_status(in_status, l_analyst);
         end if;
      end prepare_case;

      procedure test_transition(in_from in varchar2, in_to in varchar2) is
         l_name varchar2(60) := in_from || ' -> ' || in_to;
         -- Keep the expected routes independent of the database configuration.
         l_allowed boolean := l_name in (
            'OPEN -> ASSIGNED', 'ASSIGNED -> IN_REVIEW'
            , 'IN_REVIEW -> CLOSED', 'IN_REVIEW -> ESCALATED'
            , 'ESCALATED -> CLOSED', 'CLOSED -> IN_REVIEW'
         );
         l_before pls_integer;
         l_code pls_integer := 0;
         l_status risk_review_case.current_status%type;
         l_closed_at risk_review_case.closed_at%type;
      begin
         insert_candidate;
         prepare_case(in_from);
         l_before := history_count;
         begin
            change_status(in_to, l_manager);
            exception
               when others then
                  l_code := sqlcode;
         end;
         select
            current_status
            , closed_at
         into l_status, l_closed_at
         from risk_review_case
         where case_id = l_case_id;
         if l_allowed then
            check_true(
               l_code = 0, l_name || ': expected success, got ' || l_code
            );
            if l_code != 0 then
               return;
            end if;
            check_history(l_before + 1, in_from, in_to, l_manager);
            if in_to = 'CLOSED' then
               check_true(l_closed_at is not null, l_name || ': set closed_at');
            elsif in_from = 'CLOSED' then
               check_true(l_closed_at is null, l_name || ': clear closed_at');
            end if;
         else
            check_true(
               l_code = -20010, l_name || ': expected -20010, got ' || l_code
            );
            check_true(l_status = in_from, l_name || ': unchanged status');
            check_true(history_count = l_before, l_name || ': no new history');
         end if;
      end test_transition;
   begin
      select user_id into l_analyst
      from app_user
      where username = 'analyst_demo';
      select user_id into l_manager
      from app_user
      where username = 'manager_demo';

      for i in 1..l_statuses.count loop
         if l_statuses(i) != 'OPEN' then
            insert_candidate;
            l_error := 0;
            begin
               insert_case(l_statuses(i));
               exception
                  when others then
                     l_error := sqlcode;
            end;
            check_true(
               l_error = -20010
               , 'Insert ' || l_statuses(i)
               || ': expected -20010, got ' || l_error
            );
            rollback;
         end if;
      end loop;

      insert_candidate;
      insert_case('OPEN');
      check_history(1, null, 'OPEN', l_analyst);
      update risk_review_case
      set updated_by_user_id = l_manager
      where case_id = l_case_id;
      check_true(history_count = 1, 'Updater change adds no history');
      rollback;

      for i in 1..l_statuses.count loop
         for j in 1..l_statuses.count loop
            if i != j then
               test_transition(l_statuses(i), l_statuses(j));
               rollback;
            end if;
         end loop;
      end loop;
      exception
         when others then
            rollback;
            raise;
   end run_case;
end test_case_status_trigger;
/
