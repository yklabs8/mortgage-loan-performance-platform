#!/usr/bin/env bash
# Name: 8_create_app_user.sh
# Purpose: provision loan_app in the business database with direct CREATE SESSION and the default role review_app_rw.
# Usage: scripts/8_create_app_user.sh
# Requires: oracle-oltp is running, loan_oltp owns the review objects, and the loan_app password is in the private store.
# Called by: scripts/create_business_schema.sh after the review objects are deployed.
set -euo pipefail  # stop immediately if any step fails

cd "$(dirname "$0")/.."
export LOAN_DW_TARGET=E2E_OLTP
container=$("$(dirname "$0")/../.venv/bin/python" "$(dirname "$0")/../python/database_target.py" container)  # container name
app_user="loan_app"
role="review_app_rw"

pw=$(.venv/bin/python python/password_store.py "$app_user")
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

   select count(*) into l_count from dba_users where username = upper('$app_user');
   if l_count = 0 then
      execute immediate 'create user $app_user identified by "$pw"';
   else
      execute immediate 'alter user $app_user identified by "$pw"';
   end if;
   execute immediate 'grant create session to $app_user';
end;
/
exit
SQL
export ORACLE_USER=loan_oltp
scripts/run_sql.sh source/ops/grant_oltp_to_app.sql
docker exec -i "$container" sqlplus -s / as sysdba <<SQL
whenever sqlerror exit sql.sqlcode
alter session set container = FREEPDB1;
grant $role to $app_user;
alter user $app_user default role $role;
exit
SQL
echo "User $app_user has default role $role"
