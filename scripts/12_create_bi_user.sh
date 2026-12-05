#!/usr/bin/env bash
# Create the read-only Tableau account from a password saved with password_store.py.
# Called by scripts/5_create_schema.sh after the analysis tables are deployed.
set -euo pipefail  # stop immediately if any step fails

cd "$(dirname "$0")/.."
export LOAN_DW_TARGET=E2E
container=$("$(dirname "$0")/../.venv/bin/python" "$(dirname "$0")/../python/database_target.py" container)  # container name
bi_user="loan_bi"
role="dw_report_read"

pw=$(.venv/bin/python python/password_store.py "$bi_user")
if [[ ! "$pw" =~ ^[A-Za-z0-9_#@!%+.,:-]{12,30}$ ]]; then
  echo "Password must be 12-30 characters using letters, digits, or _#@!%+.,:-" >&2
  exit 1
fi


docker exec -i "$container" sqlplus -s / as sysdba <<SQL
whenever sqlerror exit sql.sqlcode
alter session set container = FREEPDB1;
declare
   l_count pls_integer;
begin
   select count(*) into l_count from dba_roles where role = upper('$role');
   if l_count = 0 then
      execute immediate 'create role $role';
   end if;

   select count(*) into l_count from dba_users where username = upper('$bi_user');
   if l_count = 0 then
      execute immediate 'create user $bi_user identified by "$pw"';
   else
      execute immediate 'alter user $bi_user identified by "$pw"';
   end if;
   execute immediate 'grant create session to $bi_user';
end;
/
exit
SQL
export ORACLE_USER=loan_dw
scripts/run_sql.sh source/ops/grant_dw_to_bi.sql
docker exec -i "$container" sqlplus -s / as sysdba <<SQL
whenever sqlerror exit sql.sqlcode
alter session set container = FREEPDB1;
grant $role to $bi_user;
alter user $bi_user default role $role;
exit
SQL
echo "User $bi_user has default role $role"
