# Setup and load the sample years

Steps 1–8 load the Freddie Mac sample years into the warehouse with archive checks and quality gates and check the results; steps 9–10 select review candidates in Oracle, run the review application, and capture its changes back into the warehouse. The end-to-end test at the end runs all of these steps on an empty database with one script. This version passed it with the 2006, 2007, 2010, and 2015 samples of release R47.

## Source data

The [Freddie Mac Single-Family Loan-Level Dataset page](https://www.freddiemac.com/research/datasets/sf-loanlevel-dataset) provides a sample archive for each origination year. A full vintage year has a random sample of 50,000 loans; a partial year has fewer. Each archive has one origination file and one monthly performance file, both pipe-delimited. A vintage is the year a loan originated. Older vintages usually have more months of observed performance. This version uses four origination years that span the 2008 financial crisis: 2006 and 2007 (originated before it), 2010 (just after it), and 2015. The database tests use their own small fixtures where they can; the candidate selection test and the end-to-end test read the loaded years.

Download the four R47 sample archives (`sample_YYYY.zip`) in the July 2026 layout: `sample_orig_YYYY.txt` and `sample_perf_YYYY.txt`. The File Layout and User Guide on the data page explain the columns and codes. Source data is not distributed in this repository.

The manifest records archive filenames, sizes, and SHA-256 checksums. Verify the exact archives listed in the manifest before loading. For different archives, build a matching manifest outside the raw directory.

## Steps

Run these commands from the repository root in a bash shell. You need Docker and Python 3.11; the review application needs Java 17 and Maven.

1. Start a new Oracle Database Free container, then wait for its health check. If you already created `oracle-db`, skip `docker run` and use the waiting script. The container uses a persistent Docker volume named `oracle-data`.

   ```bash
   docker run -d --name oracle-db -p 1521:1521 -e ENABLE_ARCHIVELOG=false -e ENABLE_FORCE_LOGGING=false -v oracle-data:/opt/oracle/oradata container-registry.oracle.com/database/free:latest
   scripts/0_start_db.sh
   ```

2. Create the `loan_dw` schema once. The creation script asks you to set a database password. After creating the Python environment in step 3, run `.venv/bin/python python/password_store.py set loan_dw` to save that same password to `~/.config/loan-dw/passwords.json`. Later commands read it from this file, which stays outside the repository and is readable only by you.

   ```bash
   scripts/1_create_db_user.sh loan_dw
   ```

3. Create the Python environment and deploy the two ODS tables, staging tables, directory grant, external tables, fingerprint function, and external loader. Deploy once to a new schema.

   ```bash
   python3.11 -m venv .venv
   .venv/bin/python -m pip install -r requirements.txt
   .venv/bin/python python/password_store.py set loan_dw
   scripts/2_create_ods.sh
   ```

4. Put your ZIPs in `../data/raw/<release>/` (outside this repository). In the example below, `RELEASE` is your release label and `YEARS` the origination years; each archive is assumed to be named `sample_YEAR.zip`, so adjust the name if yours differs. Run the assignments and commands in the same shell.

   ```bash
   RELEASE=R47
   YEARS="2006 2007 2010 2015"
   RAW_DIR="../data/raw/$RELEASE"
   mkdir -p "$RAW_DIR"
   # Copy the downloaded ZIPs to "$RAW_DIR/" using your file manager.
   .venv/bin/python python/raw_manifest.py build ../data/raw ../data/my_manifest.csv
   .venv/bin/python python/raw_manifest.py verify ../data/raw ../data/my_manifest.csv
   ```

   `build` records every non-hidden file under `../data/raw` with its release folder; `verify` must finish with “All N files in the manifest match” before loading. Keep the manifest outside that directory so it cannot list itself. To verify the exact archives listed in `docs/raw_manifest.csv`, instead use `../data/raw` as the raw directory and that CSV as the manifest; missing listed archives make verification fail.

5. Inspect and extract each archive with Python's standard library. Choose the table names from the two filenames shown by the listing, not from the origination year. The example commands below assume the July 2026 or later layout.

   ```bash
   for YEAR in $YEARS; do
     EXTRACT_DIR="../data/extracted/$RELEASE/sample_$YEAR"
     .venv/bin/python -m zipfile -l "$RAW_DIR/sample_$YEAR.zip"
     mkdir -p "$EXTRACT_DIR"
     .venv/bin/python -m zipfile -e "$RAW_DIR/sample_$YEAR.zip" "$EXTRACT_DIR"
   done
   ```

6. Load both files of every year through Oracle external tables, then gather optimizer statistics. Step 3's `scripts/2_create_ods.sh` creates `/opt/oracle/ext_data`, grants the ODS directory, and deploys the external tables and loader. The `RELEASE` label must match the extracted archive. A successful rerun replaces only that release and filename's partition.

   ```bash
   for YEAR in $YEARS; do
     EXTRACT_DIR="../data/extracted/$RELEASE/sample_$YEAR"
     scripts/4_load_ods_ext.sh "$RELEASE" ods_orig "$EXTRACT_DIR/sample_orig_$YEAR.txt"
     scripts/4_load_ods_ext.sh "$RELEASE" ods_perf "$EXTRACT_DIR/sample_perf_$YEAR.txt"
   done
   scripts/run_sql.sh source/ods/gather_ods_stats.sql
   ```

   The shell script copies each file into the Oracle container and removes that copy on exit. Oracle validates the file's column and row counts, loads the exchange stage, and compares its fingerprint before and after partition exchange.

7. Create the review accounts and every remaining object: dimensions, facts, summaries, analyses, the review (OLTP) database, change data capture. Save the three account passwords first. The script deploys each file as its owner in dependency order, marks this database as a TEST environment (the write tests refuse to run anywhere else, so use a development database), grows the USERS tablespace file to 8 GB if smaller (the four sample years fill about half of it), creates the least-privilege web account `loan_app`, and finishes with a SQL test that logs in as that account. Run it once on a new database.

   ```bash
   .venv/bin/python python/password_store.py set loan_oltp
   .venv/bin/python python/password_store.py set loan_app
   .venv/bin/python python/password_store.py set loan_test
   scripts/5_create_schema.sh
   ```

8. Check the loaded ODS release, then load the warehouse. HARD failures stop processing. Invalid loan references and invalid months may be excluded only after full row-level quarantine has been recorded. A later successful source reload invalidates the prior gate, so rerun `dq_ods.sql` after reloading.

   ```bash
   scripts/run_sql.sh checks/dq_ods.sql "release_id=$RELEASE"
   RUN_ID=$(.venv/bin/python python/etl_log.py start release "$RELEASE")
   scripts/9_load_dw_release.sh "$RELEASE"
   .venv/bin/python python/etl_log.py end "$RUN_ID" SUCCESS
   ```


   The run log stores the pipeline name, arguments, status, and start/end timestamps for the whole run.

   The warehouse loader validates and exchanges the release fact partition before recomputing summaries. If summary processing fails after exchange, the detail is already new: investigate and rerun.

9. Select review candidates and publish them to the review database. The PL/SQL procedure `candidate_publish.stage_month` applies the review rule in effect for the reporting month to the release: a loan becomes a candidate when it is 60+ days delinquent this month and was not last month. It stages each candidate with its origination fields and up to 13 months of history, and a SHA-256 digest of that evidence. The importer locks publication and merges the selected candidates and evidence in one transaction. The delivery ID is derived from the staged content, so running the same month again changes nothing. Choose a reporting month represented in the fact table.

    ```bash
    MONTH=2009-06-01
    scripts/run_sql.sh source/dim/run_load_dim_review_rule.sql
    .venv/bin/python python/candidate_import.py "$RELEASE" "$MONTH"
    ```

    Candidate tables and indexes share a 32 MiB budget, with at least 500 MiB free in USERS; the importer reserves 4 KiB per evidence row, 1 KiB per monthly row, and 4 MiB overhead before reading staged data.

    With the four sample years of R47 and June 2009, 466 candidates are published (from the 2006 and 2007 vintages; the later two had not yet been originated).

10. Run the review application, then capture its changes into the warehouse. `10_set_demo_passwords.sh` writes random passwords for `analyst_demo` and `manager_demo` to `app/demo-users.local.txt` (not in git). Open `http://localhost:8081`, sign in as the manager, open a case from Review Candidates, assign it to the analyst, sign in as the analyst to add a note, then close or escalate it as the manager. The monthly report is recomputed from the warehouse, so run the extraction after working in the application, then reconcile the warehouse with OLTP.

    ```bash
    scripts/10_set_demo_passwords.sh
    scripts/11_run_app.sh
    # in another terminal, after using the application:
    scripts/run_sql.sh source/dim/run_load_dim_review_rule.sql
    scripts/run_sql.sh source/dwd/run_cdc_review.sql
    scripts/run_sql.sh checks/dq_review_cdc.sql
    ```

    `run_cdc_review.sql` reads cases and status changes modified since the last watermark minus a 10-minute overlap window, merges them into `dwd_review_case` and `dwd_review_case_event`, updates the SCD2 user dimension, recomputes `ads_review_case_monthly`, and records the run in one transaction. `dq_review_cdc.sql` fails if case counts, status-change counts, current statuses, or the report total differ between OLTP and the warehouse.

## End-to-end test

`scripts/run_end_to_end.sh` runs steps 1–10 on an empty database in one go and stops at the first failure: it deploys every object, loads the sample years, builds every layer, publishes candidates for one month and proves a second run changes nothing, starts the web application and walks one case through open, assign, note, escalate, and close over HTTP as the two demo users, captures the review changes into the warehouse, reconciles them with OLTP, checks the monthly review report, and prints the space each layer uses. It commits data, so it runs only against the `E2E` database target: a separate container on port 1524 with its own data volume.

```bash
docker volume create oracle-e2e-data
docker run -d --name oracle-e2e -p 127.0.0.1:1524:1521 -e ENABLE_ARCHIVELOG=false -e ENABLE_FORCE_LOGGING=false -v oracle-e2e-data:/opt/oracle/oradata container-registry.oracle.com/database/free:latest
export LOAN_DW_TARGET=E2E
for user in loan_dw loan_oltp loan_app loan_test; do .venv/bin/python python/password_store.py set $user; done
scripts/run_end_to_end.sh R47 2009-06-01 2006 2007 2010 2015 > logs/e2e.log 2>&1
tail -n 30 logs/e2e.log
```

The run ends with “End-to-end test passed”. It takes about 20 minutes on a laptop. After acceptance, the four-year warehouse account occupies about 5,519 MiB of segments and the review account 4.75 MiB. Segment allocation and allocated database files are different measurements.

Before loading a fresh end-to-end database, bound its undo growth. In `FREEPDB1`, keep `UNDO_RETENTION` at its default and set every undo data file to `AUTOEXTEND ON NEXT 64M MAXSIZE 2G`. Record `DBA_DATA_FILES` and `DBA_SEGMENTS` before and after the run. Allocated data-file size and occupied segment space are different measurements; neither alone defines the edition's internal capacity calculation. If a transaction exhausts undo, investigate its transaction size and divide independent work into bounded batches while preserving validation and publication guarantees; do not raise this undo limit.


## Dashboards

The Tableau workbook `dashboards/loan_risk_dashboards.twb` has four dashboards: roll rates, vintage delinquency, modification outcomes, and cure and final outcome. It reads CSV exports of the analysis tables from `dashboards/data/` (not in git). Export the CSV files for Tableau, then open the workbook in Tableau:

```bash
.venv/bin/python python/export_dashboard_csv.py "$RELEASE" dashboards/data
```

## Tests

The tests write data and roll it back, so they run only on a database marked TEST (step 8). Run step 10's rule sync and extraction once before the SQL tests, so the rule and user dimensions are populated.

Python tests cover ODS loading and exchange, candidate selection, transaction rollback, repeated publication, and concurrent publication.

```bash
.venv/bin/python -m unittest discover -s test -p "test_*.py"
```

Web application tests (security requirements, full workflow from candidate to monthly report, concurrent decisions, password change and lockout, error IDs); they use the test account `loan_test` and roll back:

```bash
scripts/11_run_app.sh test
```

SQL tests. The five suites below use [utPLSQL](https://github.com/utPLSQL/utPLSQL) v3.2.3, installed into the database with grants for `loan_dw`, `loan_oltp`, and `loan_test`; each file is deployed first and then run. The framework installation must also grant `create procedure` to `loan_test`, so this dedicated test account can compile its own test packages. Run `grant create procedure to loan_test;` as an administrator in `FREEPDB1` before deploying the suites:

```bash
ORACLE_USER=loan_oltp scripts/run_sql.sh test/test_review_workflow.sql
ORACLE_USER=loan_oltp scripts/run_sql.sh test/run_utplsql.sql suite_name=test_review_workflow
ORACLE_USER=loan_test scripts/run_sql.sh test/test_dim_review_rule.sql
ORACLE_USER=loan_test scripts/run_sql.sh test/run_utplsql.sql suite_name=test_dim_review_rule
scripts/run_sql.sh test/test_dim_review_user.sql
scripts/run_sql.sh test/run_utplsql.sql suite_name=test_dim_review_user
ORACLE_USER=loan_test scripts/run_sql.sh test/test_review_cdc.sql
ORACLE_USER=loan_test scripts/run_sql.sh test/run_utplsql.sql suite_name=test_review_cdc
ORACLE_USER=loan_test scripts/run_sql.sh test/test_ads_review_case_monthly.sql
ORACLE_USER=loan_test scripts/run_sql.sh test/run_utplsql.sql suite_name=test_ads_review_case_monthly
```

These SQL checks need no framework:

```bash
.venv/bin/python python/check_app_privileges.py
ORACLE_USER=loan_oltp scripts/run_sql.sh test/test_oltp_dw_privileges.sql
scripts/run_sql.sh test/test_dw_oltp_write_privileges.sql
scripts/run_sql.sh test/test_review_reopen_duration.sql
ORACLE_USER=loan_test scripts/run_sql.sh test/test_review_dq011_bypass.sql
```

`test_review_cdc.sql` proves the late-commit case: with no overlap window a change committed after its timestamp was passed is missed, and with the 10-minute window it is caught. `check_app_privileges.py` creates its own candidate, runs `test_app_user_privileges.sql` logged in as the web account, and cleans up; the SQL test and proves it cannot drop or create tables, delete cases, change other columns, or read ODS, underlying analysis tables, or quality results.
