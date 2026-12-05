-- Allocate the segment before the first SERIALIZABLE CDC export.
create table exchange_export_batch (
   flow varchar2(10) not null
   , batch_id number not null
   , data_until timestamp(6) not null
   , file_counts varchar2(4000) not null
   , exported_at timestamp(6) default systimestamp not null
   , constraint exchange_export_batch_pk primary key (flow, batch_id)
) segment creation immediate;

create table exchange_import_batch (
   flow varchar2(10) not null
   , batch_id number not null
   , data_until timestamp(6) not null
   , imported_at timestamp(6) default systimestamp not null
   , constraint exchange_import_batch_pk primary key (flow, batch_id)
);

-- noqa: disable=LT05
comment on table exchange_export_batch is 'Completed outbound file batches and database row counts';
comment on column exchange_export_batch.flow is 'Candidate, CDC, or monthly report exchange';
comment on column exchange_export_batch.batch_id is 'Consecutive batch number within the flow';
comment on column exchange_export_batch.data_until is 'Data cutoff for the batch in UTC';
comment on column exchange_export_batch.file_counts is 'JSON object mapping file labels to exported row counts';
comment on column exchange_export_batch.exported_at is 'Time when the export was registered';
comment on table exchange_import_batch is 'Inbound batches accepted after file and row validation';
comment on column exchange_import_batch.flow is 'Candidate, CDC, or monthly report exchange';
comment on column exchange_import_batch.batch_id is 'Consecutive batch number within the flow';
comment on column exchange_import_batch.data_until is 'Source data cutoff in UTC';
comment on column exchange_import_batch.imported_at is 'Time when the import was registered';
-- noqa: enable=LT05

-- SQLFluff does not parse this Oracle external table declaration.
-- noqa: disable=PRS
create table exchange_file (payload clob)
organization external (
   type oracle_loader
   default directory exchange_inbound
   access parameters (
      records delimited by newline
      characterset AL32UTF8
      nobadfile nodiscardfile nologfile
      fields terminated by x'09' (payload char(32767))
   )
   location ('unused.jsonl')
)
reject limit 0;
-- noqa: enable=PRS
