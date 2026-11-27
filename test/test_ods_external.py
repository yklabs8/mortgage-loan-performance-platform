"""Verify real ODS loaders in E2E using isolated R99 partitions and files."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import oracledb

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "python"))
from database_target import settings
from db import connect_test_database as connect


class ExternalLoadTest(unittest.TestCase):
    table = "ods_orig"
    value_column = "classic_fico"

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.container = settings()[1]
        self.files = set()
        self.stage = self.table + "_stage"
        with connect() as conn, conn.cursor() as cur:
            cur.execute(
                "select column_name,data_type,data_length from user_tab_columns where table_name=upper(:t) order by column_id",
                t=self.table,
            )
            self.cols = cur.fetchall()[:-2]
            cur.execute(f"select count(*) from {self.stage}")
            self.assertEqual(cur.fetchone()[0], 0, "An earlier exchange needs recovery")
        self.addCleanup(self.clean)

    def clean(self):
        with connect() as conn, conn.cursor() as cur:
            cur.execute(f"select count(*) from {self.stage} where release_id!='R99'")
            self.assertEqual(cur.fetchone()[0], 0, "Stage contains another run's data")
            cur.execute(f"truncate table {self.stage}")
            cur.execute(f"alter index {self.stage}_pk rebuild")
            for name in self.files:
                cur.execute(
                    "select 'P_' || substr(rawtohex(standard_hash('R99' || chr(0) || :f, 'SHA256')),1,24) from dual",
                    f=name,
                )
                part = cur.fetchone()[0]
                cur.execute(
                    "select count(*) from user_tab_partitions where table_name=upper(:t) and partition_name=:p",
                    t=self.table,
                    p=part,
                )
                if cur.fetchone()[0]:
                    cur.execute(
                        f"alter table {self.table} drop partition {part} update global indexes"
                    )
                cur.execute(
                    "delete from ods_load_event where release_id='R99' and source_table=:t and source_file=:f",
                    t=self.table,
                    f=name,
                )
            conn.commit()
            cur.execute(f"select count(*) from {self.table} where release_id='R99'")
            self.assertEqual(cur.fetchone()[0], 0)
            cur.execute(
                "select count(*) from ods_load_event where release_id='R99' and source_table=:t",
                t=self.table,
            )
            self.assertEqual(cur.fetchone()[0], 0)
        for name in self.files:
            subprocess.run(
                [
                    "docker",
                    "exec",
                    self.container,
                    "rm",
                    "-f",
                    "/opt/oracle/ext_data/" + name,
                ],
                check=True,
                capture_output=True,
            )
        self.tmp.cleanup()

    def line(self, loan="T00000000001", value="1"):
        values = {c[0]: "1" for c in self.cols}
        values.update(LOAN_IDENTIFIER=loan, MONTHLY_REPORTING_PERIOD="202001")
        values[self.value_column.upper()] = value
        return "|".join(values[c[0]] for c in self.cols)

    def write(self, name, lines):
        name = "zz_ext_" + self.table + "_" + name
        path = Path(self.tmp.name) / name
        path.write_text("".join(line + "\n" for line in lines))
        self.files.add(name)
        subprocess.run(
            [
                "docker",
                "cp",
                str(path),
                self.container + ":/opt/oracle/ext_data/" + name,
            ],
            check=True,
            capture_output=True,
        )
        return name

    def load(self, name, table=None, release="R99"):
        with connect() as conn, conn.cursor() as cur:
            cur.callproc("load_ods_from_ext", [release, table or self.table, name])

    def rows(self):
        with connect() as conn, conn.cursor() as cur:
            cur.execute(
                f"select loan_identifier,{self.value_column},source_file from {self.table} where release_id='R99' order by loan_identifier"
            )
            return cur.fetchall()

    def stage_rows(self):
        with connect() as conn, conn.cursor() as cur:
            cur.execute(f"select count(*) from {self.stage}")
            return cur.fetchone()[0]

    def test_normal_and_repeat(self):
        name = self.write("a.txt", [self.line(), self.line("T00000000002")])
        self.load(name)
        before = self.rows()
        self.assertEqual(len(before), 2)
        self.load(name)
        self.assertEqual(self.rows(), before)
        self.assertEqual(self.stage_rows(), 0)

    def test_other_file_same_release_kept(self):
        a = self.write("a.txt", [self.line()])
        b = self.write("b.txt", [self.line("T00000000002")])
        self.load(a)
        self.load(b)
        self.load(self.write("a.txt", [self.line(value="4")]))
        self.assertEqual(
            self.rows(), [("T00000000001", "4", a), ("T00000000002", "1", b)]
        )

    def test_empty_file_preserves_old_data(self):
        name = self.write("a.txt", [self.line()])
        self.load(name)
        before = self.rows()
        with self.assertRaisesRegex(oracledb.DatabaseError, "ORA-20024"):
            self.load(self.write("a.txt", []))
        self.assertEqual(self.rows(), before)
        self.assertEqual(self.stage_rows(), 0)

    def test_missing_file(self):
        with self.assertRaises(oracledb.DatabaseError):
            self.load("zz_ext_missing.txt")
        self.assertEqual(self.rows(), [])
        result = subprocess.run(
            [
                "scripts/4_load_ods_ext.sh",
                "R99",
                self.table,
                self.tmp.name + "/none.txt",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("File not found", result.stderr)

    def test_wrong_column_count(self):
        for bad in (self.line() + "|extra", "z", ""):
            with (
                self.subTest(bad=bad),
                self.assertRaisesRegex(oracledb.DatabaseError, "ORA-20025"),
            ):
                self.load(self.write("a.txt", [self.line(), bad]))
            self.assertEqual(self.rows(), [])
            self.assertEqual(self.stage_rows(), 0)

    def test_bad_value_preserves_partition(self):
        name = self.write("a.txt", [self.line()])
        self.load(name)
        before = self.rows()
        with self.assertRaises(oracledb.DatabaseError):
            self.load(
                self.write("a.txt", [self.line("T00000000002"), self.line("X" * 13)])
            )
        self.assertEqual(self.rows(), before)
        self.assertEqual(self.stage_rows(), 0)

    def test_bad_table_name(self):
        name = self.write("a.txt", [self.line()])
        for table in (
            "dim_loan",
            "ods_missing",
            "ods_x;drop table x",
            "ods_load_event",
        ):
            with (
                self.subTest(table=table),
                self.assertRaisesRegex(oracledb.DatabaseError, "ORA-20021"),
            ):
                self.load(name, table=table)
        self.assertEqual(self.rows(), [])

    def test_bad_release_and_filename(self):
        with self.assertRaisesRegex(oracledb.DatabaseError, "ORA-20022"):
            self.load("../a.txt")
        with self.assertRaisesRegex(oracledb.DatabaseError, "ORA-20023"):
            self.load("a.txt", release="R99'")

    def test_duplicate_in_other_file(self):
        self.load(self.write("a.txt", [self.line()]))
        before = self.rows()
        with self.assertRaisesRegex(oracledb.DatabaseError, "ORA-00001"):
            self.load(self.write("b.txt", [self.line(value="2")]))
        self.assertEqual(self.rows(), before)
        self.assertEqual(self.stage_rows(), 1)

    def insert_stage(self, name, new_loan=None):
        cols = ",".join(c[0] for c in self.cols)
        selected = ",".join(
            ":loan" if new_loan and c[0] == "LOAN_IDENTIFIER" else c[0]
            for c in self.cols
        )
        binds = {"f": name}
        if new_loan:
            binds["loan"] = new_loan
        with connect() as conn, conn.cursor() as cur:
            cur.execute(
                f"insert into {self.stage} ({cols},release_id,source_file) select {selected},'R99',:f from {self.table} where release_id='R99'",
                binds,
            )
            conn.commit()

    def test_nonempty_stage_rejects_load(self):
        name = self.write("a.txt", [self.line()])
        self.load(name)
        before = self.rows()
        self.insert_stage(name)
        with self.assertRaisesRegex(oracledb.DatabaseError, "ORA-20027"):
            self.load(name)
        self.assertEqual(self.rows(), before)
        self.assertEqual(self.stage_rows(), 1)

    def test_empty_and_mixed_stage_reject_exchange(self):
        name = self.write("a.txt", [self.line()])
        self.load(name)
        before = self.rows()
        with connect() as conn, conn.cursor() as cur:
            with self.assertRaisesRegex(oracledb.DatabaseError, "ORA-20065"):
                cur.callproc("ods_exchange_file", [self.table, "R99", name])
            self.insert_stage(name)
            # One row matches the requested file; another belongs to a different file.
            self.insert_stage("other.txt", new_loan="T00000000002")
            with self.assertRaisesRegex(oracledb.DatabaseError, "ORA-20065"):
                cur.callproc("ods_exchange_file", [self.table, "R99", name])
        self.assertEqual(self.rows(), before)
        self.assertEqual(self.stage_rows(), 2)

    def test_layout_matches_real_external_table(self):
        with connect() as conn, conn.cursor() as cur:
            cur.execute(
                "select column_name,data_type,data_length from user_tab_columns where table_name=upper(:t) order by column_id",
                t="ext_" + self.table,
            )
            self.assertEqual(cur.fetchall(), self.cols)
            cur.execute(
                "select column_name from user_part_key_columns where name=upper(:t) order by column_position",
                t=self.table,
            )
            self.assertEqual(cur.fetchall(), [("RELEASE_ID",), ("SOURCE_FILE",)])
        name = self.write("a.txt", [self.line(value=" 1 ")])
        self.load(name)
        self.assertEqual(self.rows()[0][1], " 1 ")

    def test_interrupted_swap_can_be_reversed(self):
        name = self.write("a.txt", [self.line()])
        self.load(name)
        before = self.rows()
        self.insert_stage(name)
        with connect() as conn, conn.cursor() as cur:
            cur.execute(f"update {self.stage} set {self.value_column}='2'")
            conn.commit()
            cur.execute(
                "select 'P_' || substr(rawtohex(standard_hash('R99' || chr(0) || :f, 'SHA256')),1,24) from dual",
                f=name,
            )
            part = cur.fetchone()[0]
            swap = f"alter table {self.table} exchange partition {part} with table {self.stage} excluding indexes with validation update global indexes"
            cur.execute(swap)
            self.assertEqual(self.rows()[0][1], "2")
            cur.execute(f"alter index {self.stage}_pk rebuild")
            cur.execute(swap)
            self.assertEqual(self.rows(), before)


class PerformanceExternalLoadTest(ExternalLoadTest):
    table = "ods_perf"
    value_column = "current_actual_upb"


class ServicerDimensionTest(unittest.TestCase):
    def test_repeated_source_name_maps_to_one_dimension_row(self):
        with connect() as conn, conn.cursor() as cur:
            cur.execute(
                "select count(*) from ods_perf where release_id='R47' and servicer_name='OTHER'"
            )
            self.assertGreater(cur.fetchone()[0], 1)
            try:
                cur.callproc("load_dim_servicer", ["R47"])
                cur.execute(
                    "select count(*) from dim_servicer where servicer_name='OTHER'"
                )
                self.assertEqual(cur.fetchone()[0], 1)
            finally:
                conn.rollback()
