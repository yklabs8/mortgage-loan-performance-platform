-- Name: ods_exchange_stages.sql
-- Purpose: create permanent exchange staging tables for the four file-partitioned ODS tables; the staging tables keep
--          the original primary keys.
-- Usage: scripts/run_sql.sh source/ods/ods_exchange_stages.sql
-- Requires: the four partitioned ODS tables created
-- Called by: deployment from scratch (see docs/setup.md)

-- The format checker cannot parse "for exchange with table" yet.
-- noqa: disable=all
create table ods_orig_stage for exchange with table ods_orig;
alter table ods_orig_stage add constraint ods_orig_stage_pk
   primary key (release_id, loan_identifier);

create table ods_perf_stage for exchange with table ods_perf;
alter table ods_perf_stage add constraint ods_perf_stage_pk
   primary key (release_id, loan_identifier, monthly_reporting_period);

comment on table ods_orig_stage is 'Origination partition staging table; load_ods_from_ext writes rows, validates them, and exchanges the staged partition into ods_orig';
comment on table ods_perf_stage is 'Monthly performance partition staging table; load_ods_from_ext writes rows, validates them, and exchanges the staged partition into ods_perf';
-- noqa: enable=all
