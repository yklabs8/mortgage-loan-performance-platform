# Mortgage Loan Performance Data Platform

A bank-style loan risk data platform built on Freddie Mac loan-level mortgage data. It turns raw monthly loan files into a layered warehouse and three risk analyses, with data-quality controls, and feeds a loan-review application where analysts work on loans that turn delinquent.

The data are four origination years from the Freddie Mac sample files, 2006, 2007, 2010, and 2015, chosen to span the 2008 financial crisis: each year is a random sample of 50,000 loans with its complete monthly history. All processing runs in Oracle.

## Architecture

```text
Freddie Mac archives
  → Warehouse Oracle database: staging → quality gate → dimensions and monthly facts
      → loan-level and report aggregates → Tableau
      → candidate and evidence files → Review Oracle database
      ← timestamp CDC files ← Review Oracle database ← Spring Boot
      → monthly review report files → Review Oracle database → Spring Boot
```

Each Oracle database runs in its own container. External tables load source files into the warehouse staging layer, and PL/SQL builds the dimensions, monthly facts, loan-level aggregates, and report aggregates. A PL/SQL procedure selects loans that newly reached 60+ days delinquent and prepares their evidence. The warehouse exports candidates and evidence to the review database, which imports the batch in one transaction. The review application connects only to the review database. The review database sends case changes back to the warehouse, which builds the monthly report and sends it to the review database for the website. Each exchange uses data files and one control file. Tableau connects directly to seven warehouse analysis tables as `loan_bi` using the `dw_report_read` role. The run log records the pipeline name, arguments, outcome, and start and finish times.

## Components

| Component | What it does | Status |
|---|---|---|
| Staging layer | Loads origination and monthly files as text, tagged with release and source file; a reload replaces one file's partition as a single step. | Done |
| Analytical star schema | Date, geography, servicer, loan, and code dimensions; release-partitioned monthly facts; per-loan summaries; eight analysis tables. | Done |
| Data quality | Rule results and offending rows are recorded; HARD failures stop the load, invalid loan references and months can be quarantined, warnings are kept. | Done |
| Data models | Database design complete; model artifacts are being aligned with the installed schema (see Data models). | In progress |
| Review application | Spring Boot pages for analysts and managers: candidate list with evidence, open, assign, note, close, escalate, reopen, monthly report, password change. Roles are checked against the database on every action; a decision made from an outdated page is refused. | Done |
| Review candidates | The warehouse procedure applies the effective rule and records the delivery by release, month, and rule version. The review database imports each candidate with immutable evidence and up to 13 months of history. | Done |
| Change data capture | The review database exports timestamped changes with an overlap for late commits. The warehouse merges the incoming rows, maintains user SCD2 history, and returns the monthly report as a file batch. | Done |
| End-to-end test | One script deploys both databases, loads the four sample years, exchanges candidates, reviews a case over HTTP, and verifies the monthly report on the website. | Done |
| Dashboards | Four Tableau dashboards with eight charts, connected directly to Oracle analysis tables as `loan_bi` through `dw_report_read`. | Done |

## Analyses

1. **Delinquency roll rates**: how loans move between delinquency states month to month, including cures and repeat delinquency.
2. **Vintage curves**: cumulative 60+ day delinquency by origination quarter and months on book.
3. **Payment modifications**: outcomes in the 12 months after a loan's first modification.

Each analysis is also split by nine loan attributes such as credit score and loan-to-value. Rates are computed from summed counts, never by averaging subgroup rates. Definitions are in `docs/metric_definitions.md`.

## Engineering highlights

- **Reloads are all-or-nothing.** A file is loaded into an exchange table, its row count is checked against the file, and then it replaces the live partition in one step, so readers never see a half-loaded file.
- **Bounded warehouse loading.** Initial fact-table loading commits by source file and reconciles the complete release before partition exchange. Summaries and analyses commit in a later transaction; a failure there requires investigation and a rerun.

- **Quality gate before loading.** Recorded HARD failures stop loading; invalid loan references or months can be quarantined, and warnings remain visible. A source reload invalidates the previous quality gate.

- **Least privilege.** The web application logs in as `loan_app` and uses its default `review_app_rw` role to read the review tables, monthly report view, and data cutoff view. The role allows inserts only into `risk_review_case`, `case_assignment`, `case_annotation`, and `review_decision`. The role allows updates only to `current_status` and `updated_by_user_id` on `risk_review_case` and to the four `app_user` columns for self-service password changes and login lockout. The account cannot delete rows or create objects, and a SQL test logs in as `loan_app` and proves this.
- **Safe web input.** All SQL uses bound parameters, all page output is escaped, a Content Security Policy blocks inline scripts, every form carries a CSRF token, and critical decisions need an explicit confirmation checked on the server. Passwords are stored as BCrypt hashes, and five wrong attempts lock an account for 15 minutes.
- **No lost updates.** Two managers deciding from the same page state cannot both succeed: the service locks the case and compares the state the page showed with the current state before writing.
- **Change capture that does not miss late commits.** The watermark is the time a run started, and each run re-reads an overlap window; writes are merges, so re-read rows never duplicate. A test proves a late-committed change is missed with no overlap and caught with it.

## Data models

The warehouse and review databases each have their own tables, procedures, views, accounts, and file exchange objects. The application and test accounts own no tables.

The logical and relational diagrams in `docs/model/` are exported from SQL Developer Data Modeler. The warehouse diagrams cover the three detailed fact tables and ten dimensions. Their pending additions are the incoming review records, candidate publication tables, and exchange batch tables. The review diagrams cover the case, rule, user, and evidence relationships. Their pending additions are the monthly review report and exchange batch tables. Cases retrieve one immutable evidence record through the candidate's unique key.

Review application (OLTP):

![OLTP logical model](docs/model/oltp_logical.png)

![OLTP relational model](docs/model/oltp_relational.png)


Warehouse:

![Warehouse logical model](docs/model/dw_logical.png)

![Warehouse relational model](docs/model/dw_relational.png)


Vintage delinquency dashboard with quarter curves and the month-36 attribute comparison (Tableau):

![Vintage delinquency dashboard](docs/img/dlq60_curve.png)

## Status

As of November 29, 2026, Milestones 1–6 are Done and Milestone 7 is in progress.

| # | Milestone | Main deliverables | Target date | Status |
|---|---|---|---|---|
| 1 | Project Proposal | Proposal submitted | 09/19/2026 | Done |
| 2 | Environment, Source Data, and OLTP Design | Oracle in Docker; source data; staging tables loaded; OLTP conceptual, logical, and relational design (3NF) | 10/03/2026 | Done |
| 3 | Thin End-to-End Path | One vintage through every layer: staging → first fact table with DIM_DATE → one delinquency metric → one Tableau chart; OLTP models in Data Modeler, DDL, core tables; review candidates from the warehouse shown on one web page | 10/17/2026 | Done |
| 4 | Thicken the Databases and ETL | OLTP: all tables, indexes, triggers, functions, procedures, sample data, constraint and trigger tests, rule-mapping additions, Data Modeler models and DDL. Warehouse: full star schema with DIM_DATE, Enterprise / Logical / Relational models and DDL; ETL with external tables and PL/SQL; data quality rules and reconciliation; all three analyses | 10/31/2026 | Done |
| 5 | Thicken the Application and Change Processing | Analyst and Manager pages with menus; role-based grants and password management; validation, confirmations, SQL-injection and XSS protection; timestamp-based CDC from OLTP to the warehouse | 11/14/2026 | Done |
| 6 | Reports and Testing | Tableau dashboards for roll-rate, vintage, and payment-modification analysis; end-to-end tests | 11/28/2026 | Done |
| 7 | Final Deliverables | Final project report; presentation; demo rehearsal and recording | 12/06/2026 | In progress |

## Future work

Distributed processing remains an option for a substantially larger historical workload, after measuring its resource and throughput requirements. The samples use one release; cross-release persistent keys, comparing corrected releases, recomputing changed loans, and calculation-level lineage are deferred until multiple releases are needed.

## Repository layout

```text
scripts/       Oracle setup, staging deployment, warehouse loads, external-table loading, accounts, web application, end-to-end test
python/        Database access, archive checks, run logs, dashboard export
source/ods/    Two source tables, stages, exchange procedure, load-event ledger, external tables
source/dim/    Date, loan, geography, servicer, status/code, review rule (SCD2) and review user (SCD2) dimensions
source/dwd/    Partitioned monthly fact, release loading, review case facts and CDC procedure
source/dws/    Per-loan performance and modification summaries
source/ads/    Three analyses, five segmented outputs, monthly review report
source/dq/     Quality run/results and issue table, staging readiness view
source/rpt/    Read-only report views
source/oltp/   Review tables, triggers, seed data, evidence tables, delinquency conversion
source/exchange/ Candidate publication, CDC, monthly reports, and file exchange
source/ops/    Account grants and pipeline run log
app/           Review web application (Spring Boot, Thymeleaf, Spring Security) and its tests
checks/        Source/detail quality, load gate, CDC reconciliation, invalid-object checks
test/          Database tests for loaders, review workflow, CDC, report, dimensions, privileges, candidate selection and publication; end-to-end review walk-through
docs/          Setup steps, metric definitions, source-field map, review design, images
docs/model/    Logical and relational diagrams and table DDL
dashboards/    Tableau workbook with four dashboards and eight charts
```

## Run it locally

You need Docker, Python 3.11, Java 17 with Maven, and the four free sample years 2006, 2007, 2010, and 2015 from the [Freddie Mac Single-Family Loan-Level Dataset](https://www.freddiemac.com/research/datasets/sf-loanlevel-dataset). Staging loads use Oracle external tables for the July 2026 file layout. Step-by-step commands and tests are in `docs/setup.md`; `scripts/run_end_to_end.sh` runs the whole path on two empty databases, and this version passed it.
