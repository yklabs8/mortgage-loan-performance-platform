# Mortgage Loan Performance Data Platform

A bank-style loan risk data platform built on Freddie Mac loan-level mortgage data. It turns raw monthly loan files into a layered warehouse and three risk analyses, with data-quality controls  and feeds a loan-review application where analysts work on loans that turn delinquent.

The data are four origination years from the Freddie Mac sample files, 2006, 2007, 2010, and 2015, chosen to span the 2008 financial crisis: each year is a random sample of 50,000 loans with its complete monthly history. All processing runs in Oracle.

## Architecture

```text
Freddie Mac archives ──► checksum manifest
        │
        ▼
ODS (raw text, per release) ──► quality gate: stop / quarantine / warn
        │
        ▼
DIM + DWD (monthly facts) ──► DWS (per-loan summaries) ──► ADS (three analyses)
        │                                                      │
        ▼                                                      ▼
review candidates (PL/SQL) ──► review application         Tableau dashboards
        ▲                         (Spring Boot, OLTP)
        └── review report ◄── CDC ◄──┘
```

Every layer is built in Oracle: external tables read the source files into ODS, and PL/SQL procedures load the dimensions, the monthly fact table, the per-loan summaries, and the analysis tables. A PL/SQL procedure applies the review rule to the monthly facts and stages the loans that newly reached 60+ days delinquent, with their evidence; the importer publishes the selected candidates and evidence idempotently to the review (OLTP) database in one transaction. Analysts and managers work the cases in the review application. Change data capture copies the case changes back into the warehouse, which builds the monthly review report. The Tableau dashboards read the analysis tables. The run log records each pipeline name, arguments, status, and start/end timestamps.

## Components

| Component | What it does | Status |
|---|---|---|
| Raw archive | SHA-256 manifest; downloaded archives are verified with a manual command before loading. | Done |
| ODS layer | Loads origination and monthly files as text, tagged with release and source file; a reload replaces one file's partition as a single step. | Done |
| Analytical star schema | Date, geography, servicer, loan, and code dimensions; release-partitioned monthly facts; per-loan summaries; eight analysis tables. | Done |
| Data quality | Rule results and offending rows are recorded; HARD failures stop the load, invalid loan references and months can be quarantined, warnings are kept. | Done |
| Data models | Database design and checked table DDL; logical and relational diagram images need a refresh from the trimmed schema. | Done |
| Review application | Spring Boot pages for analysts and managers: candidate list with evidence, open, assign, note, close, escalate, reopen, monthly report, password change. Roles are checked against the database on every action; a decision made from an outdated page is refused. | Done |
| Review candidates | A PL/SQL procedure applies the review rule to the monthly facts and stages each new 60+ loan with its origination fields and 13 months of history; the importer locks publication and merges the selected candidates and evidence idempotently in one transaction. Identical content is published once, and each case reads the single evidence record of its candidate. | Done |
| Change data capture | Timestamp-based extraction of review changes from OLTP into case fact tables with an overlap window for late commits, a user dimension kept as SCD2, and a monthly review report reconciled against OLTP. | Done |
| End-to-end test | One script deploys an empty database, loads the four sample years, builds every layer, publishes candidates, walks one case through the web application over HTTP, captures the changes, and checks the monthly review report. | Done |
| Distributed processing for the full history | Extension beyond this version: processing the full Freddie Mac history on a distributed engine, with scheduling. | Planned |
| Dashboards — first chart | Cumulative 60+ curve by origination quarter (below). | Done |
| Dashboards — full set | Four Tableau dashboards with eight charts; representative numerators and denominators match independent database queries, and native dashboard images match the checked CSV exports. | Done |

## Analyses

1. **Delinquency roll rates**: how loans move between delinquency states month to month, including cures and repeat delinquency.
2. **Vintage curves**: cumulative 60+ day delinquency by origination quarter and months on book.
3. **Payment modifications**: outcomes in the 12 months after a loan's first modification.

Each analysis is also split by nine loan attributes such as credit score and loan-to-value. Rates are computed from summed counts, never by averaging subgroup rates. Definitions are in `docs/metric_definitions.md`.

## Engineering highlights

- **Reloads are all-or-nothing.** A file is loaded into a staging table, its row count and content fingerprint are checked, and then it replaces the live partition in one step, so readers never see a half-loaded file.
- **Bounded warehouse loading.** Initial detail staging commits by source file and reconciles the complete release before partition exchange. Summaries and analyses commit in a later transaction; a failure there requires investigation and a rerun.

- **Quality gate before loading.** Recorded HARD failures stop loading; invalid loan references or months can be quarantined, and warnings remain visible. A source reload invalidates the previous quality gate.

- **Least privilege.** The web application logs in as its own account, which reads the review tables and one report view, inserts review records, and updates only two case columns and its own password columns. It cannot delete rows, read ODS or the underlying analysis tables, or create objects; a SQL test proves this by logging in as that account.
- **Safe web input.** All SQL uses bound parameters, all page output is escaped, a Content Security Policy blocks inline scripts, every form carries a CSRF token, and critical decisions need an explicit confirmation checked on the server. Passwords are stored as BCrypt hashes, and five wrong attempts lock an account for 15 minutes.
- **No lost updates.** Two managers deciding from the same page state cannot both succeed: the service locks the case and compares the state the page showed with the current state before writing.
- **Change capture that does not miss late commits.** The watermark is the time a run started, and each run re-reads an overlap window; writes are merges, so re-read rows never duplicate. A test proves a late-committed change is missed with no overlap and caught with it.

## Data models

The table DDL in `docs/model/` documents the isolated database: 43 warehouse tables and 21 review tables, including staging and operational tables. The application and test accounts own no tables. Column names, types, nullability, primary and unique keys, checks, and foreign keys match the database. These DDL files document table structures; the installation scripts also deploy views, procedures, triggers, grants, and seed data.

The six logical and relational diagram images below need a refresh from the current DDL. The warehouse model has 43 tables. The review model has one evidence record per candidate, with a unique candidate key; cases retrieve evidence through their candidates. Keep staging and operational tables in their separate relational views.

Review application (OLTP):

![OLTP logical model](docs/model/oltp_logical.png)

![OLTP relational model](docs/model/oltp_relational.png)

![OLTP staging and operational relational model](docs/model/oltp_relational_operational.png)

Warehouse:

![Warehouse logical model](docs/model/dw_logical.png)

![Warehouse relational model](docs/model/dw_relational.png)

![Warehouse staging and operational relational model](docs/model/dw_relational_operational.png)

Vintage delinquency dashboard with quarter curves and the month-36 attribute comparison (Tableau):

![Vintage delinquency dashboard](docs/img/dlq60_curve.png)

## Status

Updated at each milestone. As of November 26, 2026, Milestones 1–6 are Done. The empty-database rerun passed with exit code 0 in 18 minutes 30.2 seconds, and the eight dashboard checks passed. The table DDL matches the trimmed schema; the logical and relational images need a refresh in Data Modeler.

| # | Milestone | Main deliverables | Target date | Status |
|---|---|---|---|---|
| 1 | Project Proposal | Proposal submitted | 09/19/2026 | Done |
| 2 | Environment, Source Data, and OLTP Design | Oracle in Docker; source data with checksum manifest; ODS loaded; OLTP conceptual, logical, and relational design (3NF) | 10/03/2026 | Done |
| 3 | Thin End-to-End Path | One vintage through every layer: ODS → first fact table with DIM_DATE → one delinquency metric → one Tableau chart; OLTP models in Data Modeler, DDL, core tables; review candidates from the warehouse shown on one web page | 10/17/2026 | Done |
| 4 | Thicken the Databases and ETL | OLTP: all tables, indexes, triggers, functions, procedures, sample data, constraint and trigger tests, rule-mapping additions, Data Modeler models and DDL. Warehouse: full star schema with DIM_DATE, Enterprise / Logical / Relational models and DDL; ETL with external tables and PL/SQL; data quality rules and reconciliation; all three analyses | 10/31/2026 | Done |
| 5 | Thicken the Application and Change Processing | Analyst and Manager pages with menus; role-based grants and password management; validation, confirmations, SQL-injection and XSS protection; timestamp-based CDC from OLTP to the warehouse | 11/14/2026 | Done |
| 6 | Reports and Testing | Tableau dashboards for roll-rate, vintage, and payment-modification analysis; end-to-end tests | 11/28/2026 | Done |
| 7 | Final Deliverables | Final project report; presentation; demo rehearsal and recording | 12/06/2026 | In progress |

## Future work

The official sample workload is small enough for Oracle to perform the complete processing pipeline. Distributed processing remains an option for a substantially larger historical workload, after measuring its resource and throughput requirements. No comparative scale benchmark is claimed. The samples use one release; comparing corrected releases, recomputing changed loans, and calculation-level lineage are deferred until multiple releases are needed.

## Repository layout

```text
scripts/       Oracle setup, ODS deployment, warehouse loads, external-table loading, accounts, web application, end-to-end test
python/        Database access, archive checks, run logs, candidate publication, dashboard export
source/ods/    Two source tables, stages, exchange procedure, load-event ledger, external tables
source/dim/    Date, loan, durable keys, geography, servicer, status/code, review rule (SCD2) and review user (SCD2) dimensions
source/dwd/    Partitioned monthly fact, release loading, review case facts and CDC procedure
source/dws/    Per-loan performance and modification summaries
source/ads/    Three analyses, five segmented outputs, monthly review report
source/rpt/    Read-only report views
source/oltp/   Review tables, triggers, seed data, candidate delivery tables, candidate selection procedure
source/ops/    Account grants, environment marker, run log
app/           Review web application (Spring Boot, Thymeleaf, Spring Security) and its tests
checks/        Source/detail quality, issue/quarantine records, freshness gate, CDC reconciliation, object checks, space by layer
test/          Database tests for loaders, review workflow, CDC, report, dimensions, privileges, candidate selection and publication; end-to-end review walk-through
docs/          Setup steps, metric definitions, source-field map, review design, manifest, images
docs/model/    Enterprise, logical, and relational diagrams and checked table DDL
dashboards/    Tableau workbook of the three analyses
```

## Run it locally

You need Docker, Python 3.11, Java 17 with Maven, and the four free sample years 2006, 2007, 2010, and 2015 from the [Freddie Mac Single-Family Loan-Level Dataset](https://www.freddiemac.com/research/datasets/sf-loanlevel-dataset). ODS loading uses Oracle external tables for the July 2026 file layout. Step-by-step commands and tests are in `docs/setup.md`; `scripts/run_end_to_end.sh` runs the whole path on an empty database, and this version passed it.
