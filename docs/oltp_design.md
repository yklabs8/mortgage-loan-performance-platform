# Loan-Review System (OLTP) Design

The warehouse selects loans for review. A separate Oracle review database stores the candidates, their evidence, and the resulting cases and decisions.

The review database runs in its own Oracle container. `source/oltp/oltp_tables.sql` defines the core review tables, and `source/oltp/oltp_triggers.sql` maintains timestamps, enforces allowed transitions, and writes status history. `source/oltp/candidate_delivery.sql` defines the delivery and evidence tables with one evidence record per candidate. Spring Boot handles case operations, role checks, and login. The warehouse receives timestamp CDC data as files. See the README's Data models section for the coverage of the logical and relational diagrams.

## 1. Where the business process comes from

This workflow is a simplified demonstration designed for this platform; it is not a bank operating procedure. Its design uses two patterns:

- **Case management:** Salesforce's official object reference includes [Case](https://developer.salesforce.com/docs/atlas.en-us.api.meta/api/sforce_api_objects_case.htm), CaseComment, CaseHistory, and CaseStatus. They provide a reference pattern for this design's case, annotation, status-history, and status tables; the schema and workflow here are independently designed.
- **Four-eyes / maker-checker:** one person prepares a transaction and another independently approves it, a common authorization pattern in financial systems, including credit approval ([maker-checker](https://en.wikipedia.org/wiki/Maker-checker), [four-eyes principle](https://openriskmanual.org/wiki/Four_Eyes_Principle)). Here an Analyst records the review and a Manager makes the decision. This is a simplified internal role split, not a claim about a particular institution's policy.

Salesforce also documents [CaseHistory](https://developer.salesforce.com/docs/atlas.en-us.264.0.object_reference.meta/object_reference/sforce_api_objects_casehistory2.htm). These references inform the case-management pattern; they are not a specification for this application's behavior. Specific regulatory and servicer rules would need to be checked against their original texts before being added.

The candidate rule in the design compares successive monthly delinquency statuses and selects loans that newly reach 60 or more days delinquent. The monthly file provides the status field; the threshold is an internal business rule, not an official rule. Candidate selection and publication run in `candidate_publish.publish_month(release, reporting_month)` (`source/exchange/candidate_publish.sql`). The procedure holds the publication lock and checks the delivery ledger using its unique release, reporting month, and rule version key. A PUBLISHED delivery returns its existing identity number immediately. A new or FAILED delivery writes PREPARING, candidates, immutable evidence, and up to 13 months of evidence history inside the warehouse transaction, then marks the delivery PUBLISHED and commits. The warehouse exports this delivery for a separate import transaction in the review database. An error rolls back business writes; an autonomous transaction records FAILED and the error while preserving any published delivery, and the original error is raised again.

## 2. Business process

```
Select loans that newly reach 60+ days delinquent (review_candidate)
  → a review case is opened for a candidate (risk_review_case, status OPEN)
  → a Manager assigns the case to an Analyst (case_assignment, status ASSIGNED)
  → the Analyst adds notes and the basis for a judgment (case_annotation, status IN_REVIEW)
  → the Manager decides: close (CLOSED), or escalate (ESCALATED → closed later)
  → after closure, a Manager may reopen a case for further review (CLOSED → IN_REVIEW)
Every status change is recorded in case_status_history by trigger
```

The design has two roles: the **Analyst** reviews cases and writes notes; the **Manager** assigns cases and makes decisions.

## 3. Entity-relationship model

![OLTP entity-relationship model](img/oltp_er.png)

The diagram shows the core review entities and their columns. PK = primary key, FK = foreign key, UK = unique key, `*` = mandatory (NOT NULL). Crow's-foot notation: `|` one, `o` zero (optional), `<` many. Where a table has several foreign keys to the same table, the line is labeled with the column (for example `assignee` and `assigned_by`).

## 4. Logical and relational model

The review database stores candidates, their evidence, case activity, the imported monthly report, and the exchange batches it sends or receives. The candidate publication lock belongs to the warehouse.

| Table | Primary key | Business unique key | Description |
|---|---|---|---|
| `app_user` | user_id | username | Application user |
| `app_role` | role_id | role_code | Reference: ANALYST, MANAGER |
| `user_role` | (user_id, role_id) | — | Users and roles are many-to-many |
| `review_rule` | rule_id | rule_code | Review rule |
| `review_rule_version` | rule_version_id | (rule_id, version_no) | Rule parameters; changing a rule adds a new version instead of overwriting |
| `review_candidate` | candidate_id | (rule_version_id, data_source, loan_identifier, reporting_month) | Candidate selected from the warehouse, with its data source and release |
| `case_status` | status_code | — | Reference: OPEN, ASSIGNED, IN_REVIEW, ESCALATED, CLOSED |
| `case_status_transition` | (from_status, to_status) | — | Allowed status changes |
| `risk_review_case` | case_id | case_number; candidate_id | Review case; at most one per candidate |
| `case_assignment` | assignment_id | — | Assignment records, append-only |
| `case_annotation` | annotation_id | — | Notes |
| `case_status_history` | status_event_id | — | Status history, append-only |
| `review_decision` | decision_id | — | Manager decisions, append-only |
| `user_change_event` | event_id | — | Append-only user changes for warehouse user history |
| `review_candidate_delivery` | delivery_id | (source_release_id, reporting_month, rule_version_id) | Publication status, error, and timestamps |
| `review_evidence` | evidence_id | candidate_id | Immutable loan and rule snapshot; references candidate and delivery |
| `review_evidence_month` | (evidence_id, monthly_reporting_period) | — | Monthly performance history; references evidence |
| `review_case_monthly` | (opened_month, data_source, rule_code, current_status) | — | Latest monthly review report delivered by the warehouse |
| `exchange_export_batch` | (flow, batch_id) | — | Outbound batch cutoff and data file row counts |
| `exchange_import_batch` | (flow, batch_id) | — | Accepted inbound batch and its source data cutoff |

## 5. Design rationale

- **Third normal form (3NF):** the design separates roles, status labels, and rule parameters from cases so each fact has one home instead of being repeated across case rows.
- **Audit history:** separate assignment, note, decision, and status-history tables preserve the sequence and authors of review actions. The application only inserts into these tables, and the web account has no update or delete privilege on them, so earlier decisions remain inspectable.
- **Versioned rules:** thresholds have versions and each candidate records the version that selected it, so changing a rule does not change the basis for earlier candidates.
- **Status transitions:** a table lists permitted changes, including a Manager reopening a closed case (`CLOSED` → `IN_REVIEW`). A trigger enforces the table, so a case cannot jump from `OPEN` to `CLOSED` without review.
- **Stable loan reference:** a candidate records data source, loan identifier, and source release instead of a warehouse-generated surrogate key, because that key can be regenerated when the warehouse is reloaded. A case retrieves its evidence through its candidate; the evidence table has a unique candidate key.

## 6. Limitations

- It is a demonstration of a review process, not any bank's actual procedure.
- It covers review and decision only: borrower contact and workout evaluation are out of scope.
- The two demo users are seeded for demonstration; there is no workload balancing or deadline (SLA) tracking.

## 7. File exchange with the warehouse

| Flow | Sender → receiver | Contents and import |
|---|---|---|
| Candidate publication | Warehouse → review database | Delivery record, candidates, evidence, and evidence months. The review database links the incoming evidence to its local candidate and delivery keys and timestamps new candidates at import. |
| Review CDC | Review database → warehouse | Case, assignment, note, status, decision, candidate, rule, and user-event records. The sender exports a 10-minute overlap and records the export-start cutoff. The warehouse merges repeated primary keys, maintains the review facts and dimensions, and recomputes the monthly report. |
| Monthly report | Warehouse → review database | The monthly review report and the corresponding CDC data cutoff. The website reads both from the review database. |

Each batch has one or more JSON Lines data files and a tab-separated control file. The first line contains the flow, batch number, and UTC data cutoff. Each subsequent line contains a data filename, the sending database's row count, and the SHA-256 digest. The sender places the files in `/opt/oracle/exchange/outbound/`. The transfer script copies them through `../data/exchange/` on the host and places the control file last in the receiver's `inbound/` directory.

The receiver checks every SHA-256 digest and reads the data through Oracle external tables to verify the row counts. Batch numbers advance by one per flow. The latest accepted batch can be delivered again without writing any data. Other sequence gaps or regressions are rejected. The import transaction includes the data and its inbound registration. On failure, the batch remains in `inbound/` and the script exits with a nonzero status. Accepted files move into `/opt/oracle/exchange/archive/`.
