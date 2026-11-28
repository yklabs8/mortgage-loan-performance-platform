-- Purpose: require table comments and column comments on permanent business tables.
-- Usage: run as each schema owner after deployment.
-- External tables have no dictionary comments and are excluded entirely.
declare
   l_missing pls_integer := 0;
begin
   for r in (
      select t.table_name
      from user_tables t
      left join user_tab_comments c
         on t.table_name = c.table_name and c.table_type = 'TABLE'
      where
         t.table_name not like 'BIN$%'
         and not exists (
            select 1 from user_external_tables e
            where e.table_name = t.table_name
         )
         and trim(c.comments) is null
      order by t.table_name
   ) loop
      dbms_output.put_line('Missing table comment: ' || r.table_name);
      l_missing := l_missing + 1;
   end loop;

   for r in (
      select
         c.table_name
         , c.column_name
      from user_tab_columns c
      inner join user_tables t on c.table_name = t.table_name
      left join user_col_comments cc
         on c.table_name = cc.table_name and c.column_name = cc.column_name
      where
         t.table_name not like 'BIN$%'
         and t.temporary = 'N'
         and t.table_name not like '%\_STAGE' escape '\'
         and not exists (
            select 1 from user_external_tables e
            where e.table_name = t.table_name
         )
         and trim(cc.comments) is null
      order by c.table_name, c.column_name
   ) loop
      dbms_output.put_line(
         'Missing column comment: ' || r.table_name || '.' || r.column_name
      );
      l_missing := l_missing + 1;
   end loop;

   if l_missing > 0 then
      raise_application_error(
         -20003, l_missing || ' missing dictionary comments'
      );
   end if;
   dbms_output.put_line(
      'Dictionary comments passed: ' || user || ', 0 missing'
   );
end;
/
