-- Verify that a decision imported from OLTP cannot spoof a manager's role.
declare
   l_case dwd_review_case.case_id%type;
   l_analyst dim_review_user.user_id%type;
   l_bad number;
   l_time timestamp(6) := systimestamp;
begin
   select case_id into l_case
   from dwd_review_case
   order by case_id fetch first 1 row only;
   select user_id into l_analyst
   from dim_review_user
   where
      username = 'analyst_demo' and is_current = 'Y' and is_manager = 'N'
      and l_time >= valid_from and (valid_to is null or l_time < valid_to);

   insert into review_decision (
      decision_id, case_id, decision_type, decided_by_user_id
      , decided_as_role, decision_note, decided_at
   ) values (
      -1101
      , l_case
      , 'CLOSE'
      , l_analyst
      , 'MANAGER'
      , 'Imported counterexample'
      , l_time
   );

   select count(*) into l_bad
   from review_decision d
   left join dim_review_user u
      on
         d.decided_by_user_id = u.user_id
         and d.decided_at >= u.valid_from
         and (d.decided_at < u.valid_to or u.valid_to is null)
   where coalesce(u.is_manager, 'N') != 'Y' and d.decision_id = -1101;
   if l_bad != 1 then
      raise_application_error(
         -20046, 'DQ011 did not find the analyst decision'
      );
   end if;
   rollback;
   dbms_output.put_line('DQ011 found an analyst decision that bypassed Java');
   exception
      when others then
         rollback;
         raise;
end;
/
