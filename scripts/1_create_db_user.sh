#!/usr/bin/env bash
# Name: 1_create_db_user.sh
# Purpose: create the platform's database user in FREEPDB1 and grant its privileges
# Usage: scripts/1_create_db_user.sh <user name>, for example scripts/1_create_db_user.sh loan_dw
# Requires: database started (run 0_start_db.sh first)
# Called by: run manually, only once
# Note: you type the password at run time; it is not shown on screen and never written to any file
set -euo pipefail  # stop immediately if any step fails

container=$("$(dirname "$0")/../.venv/bin/python" "$(dirname "$0")/../python/database_target.py" container)  # container name
user="${1:?Usage: $0 <user name>}"  # user name from the argument; error if missing
[[ "$user" =~ ^[A-Za-z][A-Za-z0-9_]*$ ]] || { echo "User name may only contain letters, digits and underscores, and must start with a letter" >&2; exit 1; }
read -rs -p "Set a password for $user: " pw1; echo  # read the password without echo
read -rs -p "Enter it again: " pw2; echo  # read it a second time
[ "$pw1" = "$pw2" ] || { echo "The two passwords do not match" >&2; exit 1; }  # stop if they differ
[[ "$pw1" != *'"'* && -n "$pw1" ]] || { echo "Password must not be empty or contain double quotes" >&2; exit 1; }

# Log in with the container's internal OS authentication (no SYSTEM password needed); the password goes through stdin, never the command line
docker exec -i -e NLS_LANG=AMERICAN_AMERICA.AL32UTF8 "$container" sqlplus -s / as sysdba <<SQL
whenever sqlerror exit sql.sqlcode
alter session set container = FREEPDB1;
declare
   l_count pls_integer;
   l_directory varchar2(1000);
begin
   select count(*) into l_count from dba_tablespaces
   where tablespace_name = 'LOAN_DW_DATA';
   if l_count = 0 then
      select regexp_replace(file_name, '[^/]+$', '') into l_directory
      from dba_data_files where tablespace_name = 'USERS' and rownum = 1;
      execute immediate 'create tablespace LOAN_DW_DATA datafile '
         || dbms_assert.enquote_literal(l_directory || 'loan_dw_data01.dbf')
         || ' size 128m autoextend on next 128m maxsize 8g';
   end if;
end;
/
create user $user identified by "$pw1" default tablespace LOAN_DW_DATA quota unlimited on LOAN_DW_DATA;
alter user $user quota 0 on USERS;
-- Schema owners receive their privileges directly because roles are disabled in definer-rights PL/SQL.
grant create session, create table, create view, create procedure, create sequence, create trigger to $user;
exit
SQL
echo "User $user created"  # success message
