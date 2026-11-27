-- Run as loan_oltp; reporting_month is YYYYMMDD.
begin
   candidate_publish.publish_month(
      '&release_id'
      , to_date('&reporting_month', 'YYYYMMDD')
   );
end;
/
