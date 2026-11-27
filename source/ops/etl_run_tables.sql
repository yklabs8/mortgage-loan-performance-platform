-- Purpose: one row per pipeline run, with arguments, status, and start/end times.
-- Called by: scripts/run_sql.sh source/ops/etl_run_tables.sql (run once)

create table etl_run (
   run_id number generated always as identity
   , pipeline varchar2(30) not null
   , run_args varchar2(200) not null
   , status varchar2(10) not null
   , started_at timestamp(6) default systimestamp not null
   , ended_at timestamp(6)
   , constraint etl_run_pk primary key (run_id)
   , constraint etl_run_status_ck check (
      status in ('RUNNING', 'SUCCESS', 'FAILED')
   )
);

-- Comment lines exceed 80 characters; line-length checks are off for this block (platform convention)
-- noqa: disable=LT05
comment on table etl_run is 'Operations: one row per pipeline run';
comment on column etl_run.run_id is 'Run ID';
comment on column etl_run.pipeline is 'Pipeline name, for example release (from raw files to reports)';
comment on column etl_run.run_args is 'Arguments, for example "R47"';
comment on column etl_run.status is 'RUNNING (stays here if the process is killed) / SUCCESS / FAILED';
comment on column etl_run.started_at is 'Start time';
comment on column etl_run.ended_at is 'End time';
-- noqa: enable=LT05
