"""Verify Tableau can read analysis tables while warehouse writes stay forbidden."""

import sys
import unittest
from pathlib import Path

import oracledb

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "python"))
from database_target import settings
from db import password

TABLES = (
    "ADS_VINTAGE_DLQ60_CURVE",
    "ADS_VINTAGE_DLQ60_SEGMENT",
    "ADS_DLQ_TRANSITION_MONTHLY",
    "ADS_MODIFICATION_OUTCOME",
    "ADS_MODIFICATION_SEGMENT",
    "ADS_CURE_REDEFAULT_SEGMENT",
    "ADS_FINAL_OUTCOME_SEGMENT",
)


class BiPrivilegesTest(unittest.TestCase):
    def test_read_only_analysis_access(self):
        self.assertEqual(settings()[0], "E2E")
        with (
            oracledb.connect(
                user="loan_bi", password=password("loan_bi"), dsn=settings()[2]
            ) as conn,
            conn.cursor() as cur,
        ):
            for table in TABLES:
                cur.execute(f"select * from loan_dw.{table} where rownum <= 1")
                cur.fetchall()
                for sql in (
                    f"insert into loan_dw.{table} select * from loan_dw.{table} where 1=0",
                    f"update loan_dw.{table} set release_id=release_id where 1=0",
                    f"delete from loan_dw.{table} where 1=0",
                ):
                    with self.assertRaises(oracledb.DatabaseError) as denied:
                        cur.execute(sql)
                    self.assertIn(denied.exception.args[0].code, (1031, 41900))
            for table in ("ODS_ORIG", "ODS_PERF", "DWD_LOAN_MONTHLY_PERF"):
                with self.assertRaises(oracledb.DatabaseError) as denied:
                    cur.execute(f"select * from loan_dw.{table} where 1=0")
                self.assertIn(denied.exception.args[0].code, (942, 1031))
            cur.execute("select privilege from user_sys_privs")
            self.assertEqual({row[0] for row in cur}, {"CREATE SESSION"})
            cur.execute("select granted_role, default_role from user_role_privs")
            self.assertEqual(cur.fetchall(), [("DW_REPORT_READ", "YES")])
            cur.execute("select role from session_roles")
            self.assertEqual(cur.fetchall(), [("DW_REPORT_READ",)])
            cur.execute("select * from user_tab_privs_recd")
            self.assertEqual(cur.fetchall(), [])
            cur.execute("select * from user_col_privs_recd")
            self.assertEqual(cur.fetchall(), [])
            cur.execute("select * from role_sys_privs")
            self.assertEqual(cur.fetchall(), [])
            cur.execute(
                "select owner, table_name, column_name, privilege from role_tab_privs"
                " where role = 'DW_REPORT_READ'"
            )
            self.assertEqual(
                set(cur.fetchall()),
                {("LOAN_DW", table, None, "SELECT") for table in TABLES},
            )
            conn.rollback()
