#!/usr/bin/env bash
# Name: 6_create_oltp_user.sh
# Purpose: create the separate OLTP user loan_oltp, granted only what it needs to create business objects.
# Usage: scripts/6_create_oltp_user.sh
# Requires: Oracle container started; the administrator can log in to FREEPDB1 as sysdba inside the container.
#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
container=$("$(dirname "$0")/../.venv/bin/python" "$(dirname "$0")/../python/database_target.py" container)
oltp_user="loan_oltp"

pw=$(.venv/bin/python python/password_store.py "$oltp_user")
if [[ ! "$pw" =~ ^[A-Za-z0-9_#@!%+.,:-]{12,30}$ ]]; then
  echo "Password must be 12-30 characters using letters, digits, or _#@!%+.,:-" >&2
  exit 1
fi


docker exec -i "$container" sqlplus -s / as sysdba <<SQL
whenever sqlerror exit sql.sqlcode
alter session set container = FREEPDB1;
declare
   l_count pls_integer;
   l_directory varchar2(1000);
begin
   select count(*) into l_count from dba_tablespaces
   where tablespace_name = 'LOAN_OLTP_DATA';
   if l_count = 0 then
      select regexp_replace(file_name, '[^/]+$', '') into l_directory
      from dba_data_files where tablespace_name = 'USERS' and rownum = 1;
      execute immediate 'create tablespace LOAN_OLTP_DATA datafile '
         || dbms_assert.enquote_literal(l_directory || 'loan_oltp_data01.dbf')
         || ' size 32m autoextend on next 32m maxsize 1g';
   end if;
end;
/

declare
   l_count pls_integer;
begin
   select count(*) into l_count from dba_users where username = upper('$oltp_user');
   if l_count = 0 then
      execute immediate 'create user $oltp_user identified by "$pw"';
   else
      execute immediate 'alter user $oltp_user identified by "$pw"';
   end if;
   -- Schema owners receive their privileges directly because roles are disabled in definer-rights PL/SQL.
   execute immediate 'grant create session, create table, create sequence, create procedure, create trigger, create view to $oltp_user';
   execute immediate 'alter user $oltp_user default tablespace LOAN_OLTP_DATA';
   execute immediate 'alter user $oltp_user quota unlimited on LOAN_OLTP_DATA';
   execute immediate 'alter user $oltp_user quota 0 on USERS';
end;
/
exit
SQL
echo "$oltp_user  is ready for review database schema deployment"
