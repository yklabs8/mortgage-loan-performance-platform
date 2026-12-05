create or replace package exchange_io is
   procedure start_export(
      in_flow varchar2, out_batch out number, out_prev_cutoff out timestamp
   );
   procedure write_file(
      in_flow varchar2, in_batch number, in_label varchar2, in_query varchar2
      , io_counts in out json_object_t
   );
   function start_import(in_flow varchar2, in_batch number) return boolean;
   function file_rows(
      in_flow varchar2, in_batch number, in_label varchar2
   ) return varchar2;
   procedure check_rows(
      in_flow varchar2, in_batch number, in_label varchar2
      , in_counts json_object_t
   );
   function typed_rows(
      in_flow varchar2, in_batch number, in_label varchar2, in_table varchar2
   ) return varchar2;
   procedure merge_cdc(
      in_batch number, in_label varchar2, in_table varchar2, in_pk varchar2
   );
end exchange_io;
/

-- SQLFluff does not parse the Oracle LOCK TABLE statement in this package.
-- noqa: disable=PRS
create or replace package body exchange_io is
   function file_name(
      in_flow varchar2, in_batch number, in_label varchar2
   ) return varchar2 is
   begin
      return in_flow || '-' || to_char(in_batch, 'TM9')
         || '-' || in_label || '.jsonl';
   end file_name;

   procedure start_export(
      in_flow varchar2, out_batch out number, out_prev_cutoff out timestamp
   ) is
   begin
      lock table exchange_export_batch in exclusive mode;
      select
         coalesce(max(batch_id), 0) + 1
         , max(data_until) keep (dense_rank last order by batch_id)
      into out_batch, out_prev_cutoff
      from exchange_export_batch
      where flow = in_flow;
   end start_export;

   procedure write_file(
      in_flow varchar2, in_batch number, in_label varchar2, in_query varchar2
      , io_counts in out json_object_t
   ) is
      l_file utl_file.file_type;
      l_rows sys_refcursor;
      l_payload clob;
      l_line varchar2(32767);
      l_count number := 0;
   begin
      l_file := utl_file.fopen(
         'EXCHANGE_OUTBOUND', file_name(in_flow, in_batch, in_label), 'w', 32767
      );
      open l_rows for 'select json_object(q.* returning clob) from ('
         || in_query || ') q';
      loop
         fetch l_rows into l_payload;
         exit when l_rows%notfound;
         l_line := l_payload;
         utl_file.put_line(l_file, l_line);
         l_count := l_count + 1;
      end loop;
      close l_rows;
      utl_file.fclose(l_file);
      io_counts.put(in_label, l_count);
   exception
      when others then
         if l_rows%isopen then close l_rows; end if;
         if utl_file.is_open(l_file) then utl_file.fclose(l_file); end if;
         raise;
   end write_file;

   function start_import(in_flow varchar2, in_batch number) return boolean is
      l_last number;
   begin
      lock table exchange_import_batch in exclusive mode;
      select coalesce(max(batch_id), 0)
      into l_last
      from exchange_import_batch
      where flow = in_flow;
      if in_batch = l_last and l_last > 0 then
         return false;
      end if;
      if in_batch != l_last + 1 or in_batch is null then
         raise_application_error(-20701, 'Out-of-sequence ' || in_flow || ' batch');
      end if;
      return true;
   end start_import;

   function file_rows(
      in_flow varchar2, in_batch number, in_label varchar2
   ) return varchar2 is
   begin
      return 'exchange_file external modify (location ('
         || dbms_assert.enquote_literal(file_name(in_flow, in_batch, in_label))
         || '))';
   end file_rows;

   procedure check_rows(
      in_flow varchar2, in_batch number, in_label varchar2
      , in_counts json_object_t
   ) is
      l_rows number;
      l_expected number := in_counts.get_number(in_label);
   begin
      execute immediate 'select count(*) from '
         || file_rows(in_flow, in_batch, in_label) into l_rows;
      if l_expected is null or l_rows != l_expected then
         raise_application_error(-20702, 'Row count mismatch: ' || in_label);
      end if;
   end check_rows;

   function typed_rows(
      in_flow varchar2, in_batch number, in_label varchar2, in_table varchar2
   ) return varchar2 is
      l_columns varchar2(16000);
   begin
      select listagg(
         lower(column_name) || ' ' ||
         case data_type
            when 'VARCHAR2' then 'varchar2(' || data_length || ' byte)'
            else data_type
         end
         || ' path ''$.' || column_name || '''',
         ', '
      ) within group (order by column_id)
      into l_columns
      from user_tab_columns
      where table_name = upper(in_table);
      return 'select j.* from ' || file_rows(in_flow, in_batch, in_label)
         || ' f, json_table(f.payload, ''$'' error on error columns ('
         || l_columns || ')) j';
   end typed_rows;

   procedure merge_cdc(
      in_batch number, in_label varchar2, in_table varchar2, in_pk varchar2
   ) is
      l_columns varchar2(4000);
      l_values varchar2(4000);
      l_updates varchar2(4000);
   begin
      select
         listagg(lower(column_name), ',') within group (order by column_id)
         , listagg('s.' || lower(column_name), ',') within group (order by column_id)
         , listagg(case when column_name != upper(in_pk) then
            't.' || lower(column_name) || '=s.' || lower(column_name)
         end, ',') within group (order by column_id)
      into l_columns, l_values, l_updates
      from user_tab_columns
      where table_name = upper(in_table);
      execute immediate 'merge into ' || dbms_assert.simple_sql_name(in_table)
         || ' t using (' || typed_rows('cdc', in_batch, in_label, in_table)
         || ') s on (t.' || dbms_assert.simple_sql_name(in_pk) || '=s.' || in_pk
         || ') when matched then update set ' || l_updates
         || ' when not matched then insert (' || l_columns || ') values ('
         || l_values || ')';
   end merge_cdc;
end exchange_io;
/
-- noqa: enable=PRS
