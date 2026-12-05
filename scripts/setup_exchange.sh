#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
container=$(.venv/bin/python python/database_target.py container)
case "$container" in
  oracle-e2e) owner=loan_dw ;;
  oracle-oltp) owner=loan_oltp ;;
  *) echo 'Exchange requires E2E or E2E_OLTP' >&2; exit 1 ;;
esac

docker exec "$container" mkdir -p /opt/oracle/exchange/{inbound,outbound,archive}
docker exec -i "$container" sqlplus -s / as sysdba <<SQL
whenever sqlerror exit sql.sqlcode
alter session set container = FREEPDB1;
create or replace directory exchange_inbound as '/opt/oracle/exchange/inbound';
create or replace directory exchange_outbound as '/opt/oracle/exchange/outbound';
-- Exchange procedures need direct directory grants because roles are disabled in definer-rights PL/SQL.
grant read on directory exchange_inbound to $owner;
grant write on directory exchange_outbound to $owner;
exit
SQL

export ORACLE_USER="$owner"
scripts/run_sql.sh source/exchange/exchange_tables.sql
scripts/run_sql.sh source/exchange/exchange_io.sql
