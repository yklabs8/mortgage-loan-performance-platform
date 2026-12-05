"""Exercise file validation, batch order, replay, and review database isolation."""

import json
import subprocess
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

import oracledb

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "python"), str(ROOT / "scripts")]

from export_exchange import export
from import_exchange import import_batch
from transfer_exchange import transfer

from exchange_files import (
    BUSINESS,
    EXCHANGE,
    LANDING,
    WAREHOUSE,
    connect,
    container,
    control,
)


class ExchangeTest(unittest.TestCase):
    def snapshot(self, endpoint, statements):
        with connect(endpoint) as conn, conn.cursor() as cur:
            result = []
            for statement in statements:
                cur.execute(statement)
                result.append(cur.fetchall())
            return result

    def test_bad_files_and_batch_replay(self):
        queries = (
            "select * from exchange_import_batch order by flow,batch_id",
            "select * from review_case_monthly order by opened_month,data_source,rule_code,current_status",
        )
        before = self.snapshot(BUSINESS, queries)
        warehouse_report = self.snapshot(
            WAREHOUSE,
            (
                """select opened_month,data_source,rule_code,current_status,status_name,
                          case_count,escalated_count,reopened_count,closed_count,
                          total_days_to_close,refreshed_at from rpt_review_case_monthly
                   order by opened_month,data_source,rule_code,current_status""",
            ),
        )[0]
        batch = export("monthly")
        transfer("monthly", batch)
        receiver = container(BUSINESS)
        stem = f"monthly-{batch}"
        landing = LANDING / "monthly" / str(batch)
        manifest = f"{stem}.ctl"
        data_file = f"{stem}-report.jsonl"

        def upload(path, name):
            subprocess.run(
                ["docker", "cp", str(path), f"{receiver}:{EXCHANGE}/inbound/{name}"],
                check=True,
            )

        with TemporaryDirectory() as folder:
            temp = Path(folder)
            altered_data = temp / data_file
            altered_data.write_bytes((landing / data_file).read_bytes() + b"{}\n")
            upload(altered_data, data_file)
            with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                import_batch("monthly", batch)
            self.assertEqual(self.snapshot(BUSINESS, queries), before)
            upload(landing / data_file, data_file)

            altered_control = temp / manifest
            header, row = (landing / manifest).read_text().splitlines()
            filename, rows, digest = row.split("\t")
            altered_control.write_text(
                f"{header}\n{filename}\t{int(rows) + 1}\t{digest}\n"
            )
            upload(altered_control, manifest)
            with self.assertRaisesRegex(oracledb.DatabaseError, "ORA-20702"):
                import_batch("monthly", batch)
            self.assertEqual(self.snapshot(BUSINESS, queries), before)
            upload(landing / manifest, manifest)

            skipped = batch + 1
            gap_manifest = f"monthly-{skipped}.ctl"
            gap_data = f"monthly-{skipped}-report.jsonl"
            gap_header = header.replace(f"\t{batch}\t", f"\t{skipped}\t")
            altered_control.write_text(f"{gap_header}\n{gap_data}\t{rows}\t{digest}\n")
            upload(landing / data_file, gap_data)
            upload(altered_control, gap_manifest)
            try:
                with self.assertRaisesRegex(oracledb.DatabaseError, "ORA-20701"):
                    import_batch("monthly", skipped)
                self.assertEqual(self.snapshot(BUSINESS, queries), before)
            finally:
                subprocess.run(
                    [
                        "docker",
                        "exec",
                        receiver,
                        "rm",
                        "--",
                        f"{EXCHANGE}/inbound/{gap_data}",
                        f"{EXCHANGE}/inbound/{gap_manifest}",
                    ],
                    check=True,
                )

        import_batch("monthly", batch)
        imported = self.snapshot(BUSINESS, queries)
        self.assertEqual(len(imported[0]), len(before[0]) + 1)
        self.assertEqual(imported[1], warehouse_report)
        import_batch("monthly", batch)
        self.assertEqual(self.snapshot(BUSINESS, queries), imported)
        self.assert_candidate_uses_business_creation_time()

    def assert_candidate_uses_business_creation_time(self):
        # A warehouse row can arrive well after the CDC overlap window.
        with (
            connect(BUSINESS) as conn,
            conn.cursor() as cur,
            TemporaryDirectory() as folder,
        ):
            cur.execute("select min(rule_version_id) from review_rule_version")
            rule = cur.fetchone()[0]
            cur.execute(
                "select max(batch_id) + 1 from exchange_import_batch where flow='candidate'"
            )
            batch = cur.fetchone()[0]
            candidate = {
                "CANDIDATE_ID": 900001,
                "RULE_VERSION_ID": rule,
                "DATA_SOURCE": "FRE",
                "LOAN_IDENTIFIER": "TESTCDCSTAMP",
                "REPORTING_MONTH": "2009-06-01",
                "DELINQUENCY_STATUS": "02",
                "SOURCE_RELEASE_ID": "R47",
                "CREATED_AT": "2000-01-01T00:00:00",
                "CANDIDATE_SOURCE": "DW",
            }
            files = {
                "delivery": "",
                "candidate": json.dumps(candidate) + "\n",
                "evidence": "",
                "evidence_month": "",
            }
            receiver = container(BUSINESS)
            uploaded = []
            try:
                for label, content in files.items():
                    name = f"candidate-{batch}-{label}.jsonl"
                    local = Path(folder) / name
                    local.write_text(content)
                    path = f"{EXCHANGE}/inbound/{name}"
                    subprocess.run(
                        ["docker", "cp", str(local), f"{receiver}:{path}"], check=True
                    )
                    uploaded.append(path)
                cur.execute("select cast(systimestamp as timestamp(6)) from dual")
                import_started = cur.fetchone()[0]
                cutoff = cur.var(oracledb.DB_TYPE_TIMESTAMP)
                cutoff.setvalue(0, import_started)
                cur.callproc(
                    "business_exchange.import_candidates",
                    [
                        batch,
                        cutoff,
                        json.dumps(
                            {key: int(bool(value)) for key, value in files.items()}
                        ),
                    ],
                )
                cur.execute(
                    "select created_at from review_candidate where loan_identifier=:identifier",
                    identifier=candidate["LOAN_IDENTIFIER"],
                )
                self.assertGreaterEqual(cur.fetchone()[0], import_started)
            finally:
                conn.rollback()
                if uploaded:
                    subprocess.run(
                        ["docker", "exec", receiver, "rm", "--", *uploaded], check=True
                    )

    def test_cdc_overlap_rows_are_merged(self):
        queries = (
            "select case_id,current_status from dwd_review_case order by case_id",
            "select status_event_id,case_id,to_status from dwd_review_case_event order by status_event_id",
            "select case_id,updated_at from risk_review_case order by case_id",
        )
        before = self.snapshot(WAREHOUSE, queries)
        self.assertTrue(before[0], "Run the review workflow before testing CDC")
        # Run a second batch containing rows from the overlap window in a transaction
        # that rolls back. The archive and sender registry remain unchanged.
        with connect(WAREHOUSE) as conn, conn.cursor() as cur:
            cur.execute(
                """select batch_id, data_until from exchange_import_batch
                   where flow='cdc' order by batch_id desc fetch first 1 row only"""
            )
            last, cutoff = cur.fetchone()
            for source in sorted(
                (LANDING / "cdc").iterdir(),
                key=lambda path: int(path.name),
                reverse=True,
            ):
                old_batch = int(source.name)
                history = source / f"cdc-{old_batch}-case_status_history.jsonl"
                if old_batch <= last and history.exists() and history.stat().st_size:
                    break
            else:
                self.fail("A CDC batch with status history is required")
            _, files = control(source / f"cdc-{old_batch}.ctl", "cdc", old_batch)
            batch = last + 1
            receiver = container(WAREHOUSE)
            uploaded = []
            try:
                for name in files:
                    target = name.replace(f"cdc-{old_batch}-", f"cdc-{batch}-", 1)
                    path = f"{EXCHANGE}/inbound/{target}"
                    subprocess.run(
                        ["docker", "cp", str(source / name), f"{receiver}:{path}"],
                        check=True,
                    )
                    uploaded.append(path)
                counts = {label: rows for label, rows, _ in files.values()}
                timestamp = cur.var(oracledb.DB_TYPE_TIMESTAMP)
                timestamp.setvalue(0, cutoff)
                cur.callproc(
                    "warehouse_exchange.import_cdc",
                    [batch, timestamp, json.dumps(counts)],
                )
                for query, expected in zip(queries, before):
                    cur.execute(query)
                    self.assertEqual(cur.fetchall(), expected)
            finally:
                conn.rollback()
                if uploaded:
                    subprocess.run(
                        ["docker", "exec", receiver, "rm", "--", *uploaded], check=True
                    )


class IsolationTest(unittest.TestCase):
    def test_database_link_and_grant_isolation(self):
        for endpoint, forbidden in (
            (WAREHOUSE, ("LOAN_OLTP", "LOAN_APP")),
            (BUSINESS, ("LOAN_DW", "LOAN_BI")),
        ):
            statements = (
                ("dba_users", "username"),
                ("dba_tab_privs", "grantee"),
                ("dba_tab_privs", "owner"),
                ("dba_col_privs", "grantee"),
                ("dba_col_privs", "owner"),
            )
            predicates = " and ".join(
                f"(select count(*) from {table} where {column} in ('{forbidden[0]}','{forbidden[1]}'))=0"
                for table, column in statements
            )
            result = subprocess.run(
                [
                    "docker",
                    "exec",
                    "-i",
                    container(endpoint),
                    "sqlplus",
                    "-s",
                    "/",
                    "as",
                    "sysdba",
                ],
                input=f"""whenever sqlerror exit failure
set heading off feedback off
alter session set container=FREEPDB1;
select 'ISOLATED' from dual where
(select count(*) from dba_db_links)=0 and {predicates};
exit
""",
                text=True,
                capture_output=True,
                check=True,
            )
            self.assertIn("ISOLATED", result.stdout)

        with connect(("E2E_OLTP", "loan_app")) as conn, conn.cursor() as cur:
            cur.execute("select user from dual")
            self.assertEqual(cur.fetchone()[0], "LOAN_APP")
            with self.assertRaisesRegex(oracledb.DatabaseError, "ORA-00942"):
                cur.execute("select count(*) from loan_dw.dwd_loan_monthly_perf")

        from database_target import TARGETS
        from password_store import lookup

        with self.assertRaisesRegex(oracledb.DatabaseError, "ORA-01017"):
            oracledb.connect(
                user="loan_app",
                password=lookup("loan_app", "E2E_OLTP"),
                dsn=TARGETS["E2E"][1],
            )
