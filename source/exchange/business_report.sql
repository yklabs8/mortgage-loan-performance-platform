create table review_case_monthly (
   opened_month date not null
   , data_source varchar2(3) not null
   , rule_code varchar2(30) not null
   , current_status varchar2(20) not null
   , status_name varchar2(100) not null
   , case_count number not null
   , escalated_count number not null
   , reopened_count number default 0 not null
   , closed_count number not null
   , total_days_to_close number not null
   , refreshed_at timestamp(6) not null
   , constraint review_case_monthly_pk primary key (
      opened_month
      , data_source
      , rule_code
      , current_status
   )
);

create or replace view rpt_review_case_monthly as
select
   a.opened_month
   , a.data_source
   , a.rule_code
   , a.current_status
   , a.status_name
   , a.case_count
   , a.escalated_count
   , a.reopened_count
   , a.closed_count
   , a.total_days_to_close
   , a.refreshed_at
   , case
      when a.closed_count > 0
         then round(a.total_days_to_close / a.closed_count, 1)
   end as avg_days_to_close
from review_case_monthly a;


-- noqa: disable=LT05
comment on column review_case_monthly.opened_month is 'Opening month (first day of the month)';
comment on column review_case_monthly.data_source is 'Agency: FRE = Freddie Mac';
comment on column review_case_monthly.rule_code is 'Rule that selected the candidate (all versions)';
comment on column review_case_monthly.current_status is 'Current case status (dim_case_status)';
comment on column review_case_monthly.case_count is 'Number of cases';
comment on column review_case_monthly.escalated_count is 'Cases ever escalated (including those closed after escalation)';
comment on column review_case_monthly.reopened_count is 'Cases ever reopened from CLOSED, regardless of current status';
comment on column review_case_monthly.closed_count is 'Closed cases';
comment on column review_case_monthly.total_days_to_close is 'Sum of days from opening to first close for currently closed cases; average days = sum(total_days_to_close) / sum(closed_count)';
comment on column review_case_monthly.refreshed_at is 'When this row was recomputed';
comment on table review_case_monthly is 'Latest monthly review case report accepted from the warehouse';
comment on column review_case_monthly.status_name is 'Display name for the current case status';
comment on table rpt_review_case_monthly is 'Monthly review report with average time to close';
-- noqa: enable=LT05

create or replace view rpt_review_data_until as
select
   max(data_until) keep (
      dense_rank last
      order by batch_id
   ) as data_until
from exchange_import_batch
where flow = 'monthly';

-- noqa: disable=LT05
comment on table rpt_review_data_until is 'Data cutoff for the latest monthly review report';
-- noqa: enable=LT05
