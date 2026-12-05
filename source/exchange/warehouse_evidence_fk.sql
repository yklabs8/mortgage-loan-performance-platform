alter table review_evidence add constraint rev_rcd_fk
foreign key (candidate_id) references pub_review_candidate (candidate_id);
