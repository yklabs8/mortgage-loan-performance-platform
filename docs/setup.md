# Setup and load the sample years

Steps 1–8 load the Freddie Mac sample years into the warehouse with row-count checks and quality gates and check the results; steps 9–10 select review candidates in Oracle, run the review application, and capture its changes back into the warehouse. The end-to-end test at the end runs all of these steps on two empty databases with one script. This version passed it with the 2006, 2007, 2010, and 2015 samples of release R47.

## Source data

The [Freddie Mac Single-Family Loan-Level Dataset page](https://www.freddiemac.com/research/datasets/sf-loanlevel-dataset) provides a sample archive for each origination year. A full vintage year has a random sample of 50,000 loans; a partial year has fewer. Each archive has one origination file and one monthly performance file, both pipe-delimited. A vintage is the year a loan originated. Older vintages usually have more months of observed performance. This version uses four origination years that span the 2008 financial crisis: 2006 and 2007 (originated before it), 2010 (just after it), and 2015. The database tests use their own small fixtures where they can; the candidate selection test and the end-to-end test read the loaded years.

Download the four R47 sample archives (`sample_YYYY.zip`) in the July 2026 layout: `sample_orig_YYYY.txt` and `sample_perf_YYYY.txt`. The File Layout and User Guide on the data page explain the columns and codes. Source data is not distributed in this repository.

## Steps

Run these commands from the repository root in a Bash shell. You need Docker and Python 3.11. The review application uses Java 17 and Maven. Set up the Python environment before running the deployment scripts.

```bash
python3.11 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
```

Both containers use the same local Oracle Database Free image (version `23.26.3.0.0`), with ARCHIVELOG and FORCE LOGGING enabled. Assign about 16 GiB of memory to Docker.

1. Create the warehouse container `oracle-e2e` on `127.0.0.1:1524` and the review container `oracle-oltp` on `127.0.0.1:1525`. Create each container only once. Existing containers can be started with the waiting commands at the end of this block. Each database uses its own persistent volume.

   ```bash
   oracle_image='container-registry.oracle.com/database/free@sha256:f988b0c04c4c386cd306a2a914c0d7a9702d83acc31b064a28ad8eb6278a8fba'
   docker volume create oracle-e2e-data-20261127-final
   docker volume create oracle-oltp-data
   docker run --pull=never -d --name oracle-e2e -p 127.0.0.1:1524:1521 \
     -e ENABLE_ARCHIVELOG=true -e ENABLE_FORCE_LOGGING=true \
     -v oracle-e2e-data-20261127-final:/opt/oracle/oradata "$oracle_image"
   docker run --pull=never -d --name oracle-oltp -p 127.0.0.1:1525:1521 \
     -e ENABLE_ARCHIVELOG=true -e ENABLE_FORCE_LOGGING=true \
     -v oracle-oltp-data:/opt/oracle/oradata "$oracle_image"
   export LOAN_DW_TARGET=E2E
   scripts/0_start_db.sh
   LOAN_DW_TARGET=E2E_OLTP scripts/0_start_db.sh
   ```

   In each `FREEPDB1`, configure the UNDO data file to autoextend up to 2 GiB and use the default `UNDO_RETENTION`. Record file and occupied segment sizes separately before and after an end-to-end run.

2. Create the `loan_dw` schema once. The creation script asks you to set a database password. Step 3 saves that same password to `~/.config/loan-dw/passwords.json`. Later commands read it from this file, which stays outside the repository and is readable only by you.

   ```bash
   scripts/1_create_db_user.sh loan_dw
   ```

3. Save the warehouse credentials and deploy the staging tables, exchange tables, file-directory grant, external tables, and loader. Run the deployment once per fresh warehouse schema.

   ```bash
   .venv/bin/python python/password_store.py set loan_dw
   .venv/bin/python python/password_store.py set loan_bi
   scripts/2_create_ods.sh
   ```

4. Put your ZIPs in `../data/raw/<release>/` (outside this repository). In the example below, `RELEASE` is your release label and `YEARS` the origination years; each archive is assumed to be named `sample_YEAR.zip`, so adjust the name if yours differs. Run the assignments and commands in the same shell.

   ```bash
   RELEASE=R47
   YEARS="2006 2007 2010 2015"
   RAW_DIR="../data/raw/$RELEASE"
   mkdir -p "$RAW_DIR"
   # Copy the downloaded ZIPs to "$RAW_DIR/" using your file manager.
   ```

5. Inspect and extract each archive with Python's standard library. Choose the table names from the two filenames shown by the listing, not from the origination year. The example commands below assume the Release 47 layout.

   ```bash
   for YEAR in $YEARS; do
     EXTRACT_DIR="../data/extracted/$RELEASE/sample_$YEAR"
     .venv/bin/python -m zipfile -l "$RAW_DIR/sample_$YEAR.zip"
     mkdir -p "$EXTRACT_DIR"
     .venv/bin/python -m zipfile -e "$RAW_DIR/sample_$YEAR.zip" "$EXTRACT_DIR"
   done
   ```

6. Load both files of every year through Oracle external tables, then gather optimizer statistics. Step 3's `scripts/2_create_ods.sh` creates `/opt/oracle/ext_data`, grants the source-file directory, and deploys the external tables and loader. The `RELEASE` label must match the extracted archive. A successful rerun replaces only that release and filename's partition.

   ```bash
   for YEAR in $YEARS; do
     EXTRACT_DIR="../data/extracted/$RELEASE/sample_$YEAR"
     scripts/4_load_ods_ext.sh "$RELEASE" ods_orig "$EXTRACT_DIR/sample_orig_$YEAR.txt"
     scripts/4_load_ods_ext.sh "$RELEASE" ods_perf "$EXTRACT_DIR/sample_perf_$YEAR.txt"
   done
   scripts/run_sql.sh source/ods/gather_ods_stats.sql
   ```

   The shell script copies each file into the Oracle container and removes that copy on exit. Oracle validates the file's column and row counts, loads the exchange stage, and exchanges the file partition only when the stage contains that file alone.

7. Deploy the warehouse tables and Tableau read access in `oracle-e2e`. Deploy the review tables and accounts in `oracle-oltp`. Save the three review passwords under target `E2E_OLTP` before deployment. The Spring Boot application logs in as `loan_app` and uses the default `review_app_rw` role for access to review objects. The web tests use `loan_test`. Run each deployment once per fresh schema.

   ```bash
   scripts/5_create_schema.sh
   for user in loan_oltp loan_app loan_test; do
     LOAN_DW_TARGET=E2E_OLTP .venv/bin/python python/password_store.py set "$user"
   done
   scripts/create_business_schema.sh
   ```

   Both client accounts receive `CREATE SESSION` directly. The schema owners and `loan_test` retain their direct grants because roles are disabled in definer-rights PL/SQL.

8. Check the loaded staging release, then load the warehouse. HARD failures stop processing. Invalid loan references and invalid months may be excluded only after full row-level quarantine has been recorded. A later successful source reload invalidates the prior gate, so rerun `dq_ods.sql` after reloading.

   ```bash
   scripts/run_sql.sh checks/dq_ods.sql "release_id=$RELEASE"
   scripts/9_load_dw_release.sh "$RELEASE"
   ```


   The warehouse loading script records this run and its result in `etl_run`.

   The warehouse loader validates and exchanges the release fact partition before recomputing summaries. If summary processing fails after exchange, the detail is already new: investigate and rerun.

9. Exchange the review database's initial reference data, then publish candidates for a reporting month present in the warehouse. The procedure `candidate_publish.publish_month` applies the rule effective for that month, selects new 60+ day delinquency entries, and records a delivery keyed by release, reporting month, and rule version. The review database imports the candidates and their evidence in one transaction. For R47 and June 2009, the four sample years produce 466 candidates.

   ```bash
   exchange_batch() {
     local flow="$1" batch
     shift
     batch=$(.venv/bin/python scripts/export_exchange.py "$flow" "$@") || return
     .venv/bin/python scripts/transfer_exchange.py "$flow" "$batch" &&
       .venv/bin/python scripts/import_exchange.py "$flow" "$batch"
   }

   exchange_batch cdc
   exchange_batch candidate "$RELEASE" 2009-06-01
   ```

   The warehouse and review tablespaces have limits of 8 GiB and 1 GiB, respectively. See [the file interface](oltp_design.md#7-file-exchange-with-the-warehouse) for the data and control files.

10. Run the review application. `10_set_demo_passwords.sh` writes the local demo credentials to `app/demo-users.local.txt`. At `http://localhost:8081`, open a case, assign it as the manager, add a note as the analyst, and record a decision as the manager. After the review, export the changes to the warehouse and return the recomputed report to the review database. Run the exchange commands in the shell where you defined `exchange_batch`.

    ```bash
    scripts/10_set_demo_passwords.sh
    scripts/11_run_app.sh
    ```

    ```bash
    exchange_batch cdc
    scripts/run_sql.sh checks/dq_review_cdc.sql
    exchange_batch monthly
    ```

    The business database reads changes through its export-start timestamp, with a 10-minute overlap before the previous cutoff. The warehouse merges the incoming records, updates the case and user data, and recomputes the monthly review report. The website reads the published report and data cutoff in the review database.

## End-to-end test

`scripts/run_end_to_end.sh` deploys the warehouse and review schemas, loads the four source years, exchanges candidates, walks one case through the application over HTTP, and verifies the delivered report on the website. Use empty project schemas in the two containers from step 1. Save the credentials from steps 3 and 7 for their respective targets first. The application uses port 8091 during this test.

```bash
mkdir -p logs
LOAN_DW_TARGET=E2E scripts/run_end_to_end.sh R47 2009-06-01 2006 2007 2010 2015 > logs/e2e.log 2>&1
tail -n 30 logs/e2e.log
```

The successful run ends with “End-to-end test passed.” The load time depends on disk throughput and the resources available to Oracle.

## Dashboards

The Tableau workbook `dashboards/loan_risk_dashboards.twb` has four dashboards: roll rates, vintage delinquency, modification outcomes, and cure and final outcome. Tableau connects directly to the seven `loan_dw.ADS_*` analysis tables as `loan_bi`. `scripts/5_create_schema.sh` calls `scripts/12_create_bi_user.sh` to make `dw_report_read` the account’s default role. The warehouse owner grants that role `SELECT` on the seven tables listed in `source/ops/grant_dw_to_bi.sql`.

Save the `loan_bi` password with `python/password_store.py set loan_bi` before deploying the schema. Open the workbook in Tableau Desktop and enter that password when prompted. The workbook stores the server `127.0.0.1`, port `1524`, service `FREEPDB1`, and username `loan_bi`; it stores no password. The Oracle JDBC driver must be available to Tableau. In the data source, select schema `LOAN_DW`; Oracle column names are uppercase, and the workbook calculations use those names.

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

Python tests cover staging loads and partition exchange, candidate selection, transaction rollback, repeated publication, and concurrent publication.

```bash
.venv/bin/python -m unittest discover -s test -p "test_*.py"
```

Web application tests (security requirements, full workflow from candidate to monthly report, concurrent decisions, password change and lockout, error IDs); they use the test account `loan_test` and roll back:

```bash
scripts/11_run_app.sh test
```

**utPLSQL installation before deploying suites.** The three warehouse suites below use [utPLSQL v.3.2.3](https://github.com/utPLSQL/utPLSQL/releases/tag/v.3.2.3) (runtime version `v.3.2.3.4508`). Install the framework once in `FREEPDB1` on a new end-to-end database before running `scripts/run_tests.sh`. Download the official Release attachments outside the repository and verify their SHA-256 before extracting:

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

The installer runs from the writable `/tmp` directory. Run the warehouse suites as `loan_dw` in `oracle-e2e`:

```bash
export LOAN_DW_TARGET=E2E
for suite in test_review_workflow test_dim_review_rule test_dim_review_user; do
  scripts/run_sql.sh "test/$suite.sql"
  scripts/run_sql.sh test/run_utplsql.sql "suite_name=$suite"
done
```

The status trigger check runs as `loan_oltp` in `oracle-oltp`; the remaining SQL checks run in the warehouse as `loan_dw`.

```bash
LOAN_DW_TARGET=E2E_OLTP ORACLE_USER=loan_oltp scripts/run_sql.sh test/test_case_status_trigger.sql
scripts/run_sql.sh test/test_review_cdc.sql
scripts/run_sql.sh test/test_ads_review_case_monthly.sql
scripts/run_sql.sh test/test_review_reopen_duration.sql
scripts/run_sql.sh test/test_review_dq011_bypass.sql
```

The exchange tests cover file validation, batch ordering, duplicate delivery, and CDC overlap. The privilege tests connect to each database with the account being checked.
