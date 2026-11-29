# Setup and load the sample years

Steps 1–8 load the Freddie Mac sample years into the warehouse with archive checks and quality gates and check the results; steps 9–10 select review candidates in Oracle, run the review application, and capture its changes back into the warehouse. The end-to-end test at the end runs all of these steps on an empty database with one script. This version passed it with the 2006, 2007, 2010, and 2015 samples of release R47.

## Source data

The [Freddie Mac Single-Family Loan-Level Dataset page](https://www.freddiemac.com/research/datasets/sf-loanlevel-dataset) provides a sample archive for each origination year. A full vintage year has a random sample of 50,000 loans; a partial year has fewer. Each archive has one origination file and one monthly performance file, both pipe-delimited. A vintage is the year a loan originated. Older vintages usually have more months of observed performance. This version uses four origination years that span the 2008 financial crisis: 2006 and 2007 (originated before it), 2010 (just after it), and 2015. The database tests use their own small fixtures where they can; the candidate selection test and the end-to-end test read the loaded years.

Download the four R47 sample archives (`sample_YYYY.zip`) in the July 2026 layout: `sample_orig_YYYY.txt` and `sample_perf_YYYY.txt`. The File Layout and User Guide on the data page explain the columns and codes. Source data is not distributed in this repository.

The manifest records archive filenames, sizes, and SHA-256 checksums. Verify the exact archives listed in the manifest before loading. For different archives, build a matching manifest outside the raw directory.

## Steps

Run these commands from the repository root in a bash shell. You need Docker and Python 3.11; the review application needs Java 17 and Maven.

The pinned Oracle Database image below runs database version `23.26.3.0.0`.

1. Start a new Oracle Database Free container, then wait for its health check. If you already created `oracle-db`, skip `docker run` and use the waiting script. The container uses a persistent Docker volume named `oracle-data`.

   ```bash
   docker run -d --name oracle-db -p 1521:1521 -e ENABLE_ARCHIVELOG=false -e ENABLE_FORCE_LOGGING=false -v oracle-data:/opt/oracle/oradata container-registry.oracle.com/database/free:23.26.3.0@sha256:f988b0c04c4c386cd306a2a914c0d7a9702d83acc31b064a28ad8eb6278a8fba
   scripts/0_start_db.sh
   ```

2. Create the `loan_dw` schema once. The creation script asks you to set a database password. Step 3 saves that same password to `~/.config/loan-dw/passwords.json`. Later commands read it from this file, which stays outside the repository and is readable only by you.

   ```bash
   scripts/1_create_db_user.sh loan_dw
   ```

3. Create the Python environment and deploy the two ODS tables, staging tables, directory grant, external tables, and external loader. Deploy once to a new schema.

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

5. Inspect and extract each archive with Python's standard library. Choose the table names from the two filenames shown by the listing, not from the origination year. The example commands below assume the Release 47 layout.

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

   The shell script copies each file into the Oracle container and removes that copy on exit. Oracle validates the file's column and row counts, loads the exchange stage, and exchanges the file partition only when the stage contains that file alone.

7. Create the review accounts and every remaining object: dimensions, facts, summaries, analyses, the review (OLTP) database, change data capture. Save the review and web account passwords first. The test account is created only in the end-to-end database. The script deploys each file as its owner in dependency order, places warehouse and review objects in their dedicated tablespaces, and creates the least-privilege web account `loan_app`. Run it once on a new database.

   ```bash
   .venv/bin/python python/password_store.py set loan_oltp
   .venv/bin/python python/password_store.py set loan_app
   scripts/5_create_schema.sh
   ```

8. Check the loaded ODS release, then load the warehouse. HARD failures stop processing. Invalid loan references and invalid months may be excluded only after full row-level quarantine has been recorded. A later successful source reload invalidates the prior gate, so rerun `dq_ods.sql` after reloading.

   ```bash
   scripts/run_sql.sh checks/dq_ods.sql "release_id=$RELEASE"
   scripts/9_load_dw_release.sh "$RELEASE"
   ```


   The warehouse loading script records this run and its result in `etl_run`.

   The warehouse loader validates and exchanges the release fact partition before recomputing summaries. If summary processing fails after exchange, the detail is already new: investigate and rerun.

9. Select and publish review candidates with one PL/SQL procedure. `candidate_publish.publish_month` locks publication, applies the review rule effective for the reporting month, and selects loans that are 60+ days delinquent this month and were not last month. The procedure stages candidates with evidence and monthly history in two transaction-local temporary tables, computes one SHA-256 digest from their ordered, length-prefixed values, then inserts the candidates, their origination fields, and up to 13 months of history in one transaction. The delivery ledger assigns an identity number, with a unique key on release, month, and rule version. Repeating identical content returns immediately; changed content for an already published collection is rejected. Failures roll back business writes and record `FAILED` separately. Choose a month represented in the fact table.

    ```bash
    MONTH=2009-06-01
    scripts/run_sql.sh source/dim/run_load_dim_review_rule.sql
    ORACLE_USER=loan_oltp scripts/run_sql.sh source/oltp/run_candidate_publish.sql "release_id=$RELEASE" "reporting_month=${MONTH//-/}"
    ```

    Warehouse and review accounts use dedicated tablespaces capped at 8 GiB and 1 GiB, respectively. Database monitoring owns capacity alerts; this project does not implement them. Temporary publication rows use Oracle temporary storage and are cleared on commit.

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

`scripts/run_end_to_end.sh` runs steps 1–10 on an empty database in one go and stops at the first failure: it deploys every object, loads the sample years, builds every layer, publishes candidates for one month and proves a second run changes nothing, starts the web application and walks one case through open, assign, note, escalate, and close over HTTP as the two demo users, captures the review changes into the warehouse, reconciles them with OLTP, checks the monthly review report. It commits data, so it runs only against the `E2E` database target: a separate container on port 1524 with its own data volume.

```bash
docker volume create oracle-e2e-data
docker run -d --name oracle-e2e -p 127.0.0.1:1524:1521 -e ENABLE_ARCHIVELOG=false -e ENABLE_FORCE_LOGGING=false -v oracle-e2e-data:/opt/oracle/oradata container-registry.oracle.com/database/free:23.26.3.0@sha256:f988b0c04c4c386cd306a2a914c0d7a9702d83acc31b064a28ad8eb6278a8fba
export LOAN_DW_TARGET=E2E
for user in loan_dw loan_oltp loan_app loan_test; do .venv/bin/python python/password_store.py set $user; done
scripts/run_end_to_end.sh R47 2009-06-01 2006 2007 2010 2015 > logs/e2e.log 2>&1
tail -n 30 logs/e2e.log
```

The run ends with “End-to-end test passed” and takes about 20 minutes on a laptop. The warehouse tablespace can grow to 8 GiB and the review tablespace to 1 GiB, in addition to database system files and source-file disk space. In `FREEPDB1`, undo data files use `AUTOEXTEND ON NEXT 64M MAXSIZE 2G`, with default `UNDO_RETENTION`; record allocated file size and occupied segment space separately before and after acceptance.

## Dashboards

The Tableau workbook `dashboards/loan_risk_dashboards.twb` has four dashboards: roll rates, vintage delinquency, modification outcomes, and cure and final outcome. It reads CSV exports of the analysis tables from `dashboards/data/` (not in git). Export the CSV files for Tableau, then open the workbook in Tableau:

```bash
.venv/bin/python python/export_dashboard_csv.py "$RELEASE" dashboards/data
```

## Tests

After the end-to-end run, execute the complete test sequence:

```bash
scripts/run_tests.sh
```

The script sets `LOAN_DW_TARGET=E2E`, writes each step's output to `logs/tests/`, stops at the first failure, and prints `All tests passed` only when every check succeeds. The script never installs utPLSQL. The commands below run individual checks against the same end-to-end database; no tests run on the development database or its demonstration data.

```bash
export LOAN_DW_TARGET=E2E
.venv/bin/ruff check python test
.venv/bin/ruff format --check python test
.venv/bin/sqlfluff lint source checks test
scripts/run_sql.sh source/dim/run_load_dim_review_rule.sql
scripts/run_sql.sh source/dwd/run_cdc_review.sql
.venv/bin/python python/check_app_privileges.py
```

Python tests cover ODS loading and exchange, candidate selection, transaction rollback, repeated publication, and concurrent publication.

```bash
.venv/bin/python -m unittest discover -s test -p "test_*.py"
```

Web application tests (security requirements, full workflow from candidate to monthly report, concurrent decisions, password change and lockout, error IDs); they use the test account `loan_test` and roll back:

```bash
scripts/11_run_app.sh test
```

**utPLSQL installation before deploying suites.** The five suites below use [utPLSQL v.3.2.3](https://github.com/utPLSQL/utPLSQL/releases/tag/v.3.2.3) (runtime version `v.3.2.3.4508`). Install the framework once in `FREEPDB1` on a new end-to-end database before running `scripts/run_tests.sh`. Download the official Release attachments outside the repository and verify their SHA-256 before extracting:

```bash
mkdir -p ../data/tools
curl -fL https://github.com/utPLSQL/utPLSQL/releases/download/v.3.2.3/utPLSQL.zip -o ../data/tools/utPLSQL.zip
curl -fL https://github.com/utPLSQL/utPLSQL/releases/download/v.3.2.3/utPLSQL.zip.sha256 -o ../data/tools/utPLSQL.zip.sha256
(cd ../data/tools && shasum -a 256 -c utPLSQL.zip.sha256)
unzip ../data/tools/utPLSQL.zip -d ../data/tools/utPLSQL-v.3.2.3
```

The verified ZIP SHA-256 is `6e650fc497bce02ae611e185e66c72204f0b984a024a41733b5452e7fb6db47a`.

Run the official `install_headless.sql` as SYSDBA in `FREEPDB1`. This command is for a fresh database without an existing `UT3` account. The installer creates `UT3`, installs the framework, and creates public synonyms and grants. Enter a new framework password when prompted; the shell reads it without echo and passes it through standard input:

```bash
docker cp ../data/tools/utPLSQL-v.3.2.3/utPLSQL oracle-e2e:/tmp/utplsql
read -rs -p 'New UT3 password (letters and digits, at least 12 characters): ' ut3_password
printf '\n'
docker exec -i -w /tmp oracle-e2e sqlplus -s / as sysdba <<SQL
whenever sqlerror exit failure rollback
set echo off verify off
alter session set container=FREEPDB1;
@/tmp/utplsql/source/install_headless.sql UT3 "$ut3_password" USERS
SQL
unset ut3_password
```

The installer runs from the writable `/tmp` directory because its helper scripts create temporary SQL files. Public grants survive deletion and recreation of the four project accounts; rebuilding those accounts requires no utPLSQL grant restoration. `scripts/7_create_test_user.sh` grants `create procedure` to `loan_test` so the test account can compile its own suites. Deploy each suite before running it:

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
ORACLE_USER=loan_oltp scripts/run_sql.sh test/test_oltp_dw_privileges.sql
scripts/run_sql.sh test/test_dw_oltp_write_privileges.sql
scripts/run_sql.sh test/test_review_reopen_duration.sql
ORACLE_USER=loan_test scripts/run_sql.sh test/test_review_dq011_bypass.sql
```

`test_review_cdc.sql` proves the late-commit case: with no overlap window a change committed after its timestamp was passed is missed, and with the 10-minute window it is caught. `check_app_privileges.py` creates its own candidate, runs `test_app_user_privileges.sql` logged in as the web account, and cleans up; the SQL test proves it cannot drop or create tables, delete cases, change other columns, or read ODS, underlying analysis tables, or quality results.
