"""Exercise publication against real end-to-end facts; restore every changed fact."""

import sys
import threading
import unittest
from concurrent.futures import ThreadPoolExecutor
from datetime import date
from pathlib import Path

import oracledb

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "python"))
from database_target import settings
from db import password

MONTH = date(2009, 7, 1)


def connection(user="loan_oltp"):
    if settings()[0] != "E2E":
        raise RuntimeError("Publication tests require LOAN_DW_TARGET=E2E")
    return oracledb.connect(user=user, password=password(user), dsn=settings()[2])


def publish():
    with connection() as conn, conn.cursor() as cur:
        cur.callproc("candidate_publish.publish_month", ["R47", MONTH])


class CandidatePublicationTest(unittest.TestCase):
    def setUp(self):
        with connection() as conn, conn.cursor() as cur:
            cur.execute(
                "select count(*) from review_candidate_delivery where source_release_id='R47' and reporting_month=:m",
                m=MONTH,
            )
            self.assertEqual(cur.fetchone()[0], 0, "Test month is already published")
            cur.execute(
                """select rule_version_id, min_delinquency_status from review_rule_version
                where rule_id=(select rule_id from review_rule where rule_code='DLQ60_ENTRY')
                and effective_from<=:m order by effective_from desc,version_no desc fetch first 1 row only""",
                m=MONTH,
            )
            self.rule, threshold = cur.fetchone()
            cur.execute(
                """select t.loan_identifier from loan_dw.dwd_loan_monthly_perf t
                left join loan_dw.dwd_loan_monthly_perf p on p.release_id=t.release_id
                and p.loan_identifier=t.loan_identifier and p.data_source=t.data_source
                and p.monthly_reporting_period=add_months(t.monthly_reporting_period,-1)
                where t.release_id='R47' and t.monthly_reporting_period=:m
                and dlq_status.dlq_level(t.current_loan_delinquency_status)>=:threshold
                and coalesce(dlq_status.dlq_level(p.current_loan_delinquency_status),0)<:threshold
                order by t.loan_identifier""",
                m=MONTH,
                threshold=threshold,
            )
            self.loans = [r[0] for r in cur.fetchall()]
            self.assertGreater(len(self.loans), 1)
        self.addCleanup(self.clean)

    def clean(self):
        with connection() as conn, conn.cursor() as cur:
            cur.execute(
                """delete from review_evidence_month where evidence_id in
                (select e.evidence_id from review_evidence e join review_candidate c
                on c.candidate_id=e.candidate_id where c.source_release_id='R47' and c.reporting_month=:m)""",
                m=MONTH,
            )
            cur.execute(
                "delete from review_evidence where source_release_id='R47' and reporting_month=:m",
                m=MONTH,
            )
            cur.execute(
                "delete from review_candidate where source_release_id='R47' and reporting_month=:m",
                m=MONTH,
            )
            cur.execute(
                "delete from review_candidate_delivery where source_release_id in ('R47','R99') and reporting_month=:m",
                m=MONTH,
            )
            conn.commit()

    def snapshot(self):
        with connection() as conn, conn.cursor() as cur:
            result = []
            for sql in [
                "select candidate_id,loan_identifier,candidate_source from review_candidate where source_release_id='R47' and reporting_month=:m order by candidate_id",
                "select evidence_id,candidate_id,delivery_id,current_actual_upb from review_evidence where source_release_id='R47' and reporting_month=:m order by evidence_id",
                "select m.evidence_id,m.monthly_reporting_period,m.current_actual_upb from review_evidence_month m join review_evidence e on e.evidence_id=m.evidence_id where e.source_release_id='R47' and e.reporting_month=:m order by m.evidence_id,m.monthly_reporting_period",
            ]:
                cur.execute(sql, m=MONTH)
                result.append(cur.fetchall())
            return result

    def ledger(self):
        with connection() as conn, conn.cursor() as cur:
            cur.execute(
                "select delivery_id,status,set_sha256,error_message from review_candidate_delivery where source_release_id='R47' and reporting_month=:m",
                m=MONTH,
            )
            return cur.fetchall()

    def test_normal_publication(self):
        publish()
        state = self.snapshot()
        self.assertEqual(len(state[0]), len(self.loans))
        self.assertEqual(sorted(r[1] for r in state[0]), self.loans)
        self.assertEqual(len(state[1]), len(self.loans))
        self.assertGreater(len(state[2]), len(self.loans))
        self.assertEqual(len(self.ledger()), 1)
        self.assertEqual(self.ledger()[0][1], "PUBLISHED")
        self.assertEqual(len(self.ledger()[0][2]), 64)

    def test_identical_publication_returns_without_writes(self):
        publish()
        before, ledger = self.snapshot(), self.ledger()
        publish()
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(self.ledger(), ledger)

    def test_transaction_stages_clear_and_digest_is_locale_independent(self):
        with connection() as conn, conn.cursor() as cur:
            cur.callproc("candidate_publish.publish_month", ["R47", MONTH])
            first = self.ledger()
            for table in ("review_candidate_stage", "review_evidence_month_stage"):
                cur.execute(f"select count(*) from {table}")
                self.assertEqual(cur.fetchone()[0], 0)
            cur.execute("alter session set nls_numeric_characters=',.'")
            cur.callproc("candidate_publish.publish_month", ["R47", MONTH])
            self.assertEqual(self.ledger(), first)
            for table in ("review_candidate_stage", "review_evidence_month_stage"):
                cur.execute(f"select count(*) from {table}")
                self.assertEqual(cur.fetchone()[0], 0)

    def test_changed_fact_rejected_and_restored(self):
        publish()
        before, ledger = self.snapshot(), self.ledger()
        with connection("loan_dw") as conn, conn.cursor() as cur:
            cur.execute(
                "select current_actual_upb from dwd_loan_monthly_perf where release_id='R47' and monthly_reporting_period=:m and loan_identifier=:l",
                m=MONTH,
                l=self.loans[0],
            )
            original = cur.fetchone()[0]
            try:
                cur.execute(
                    "update dwd_loan_monthly_perf set current_actual_upb=coalesce(current_actual_upb,0)+1 where release_id='R47' and monthly_reporting_period=:m and loan_identifier=:l",
                    m=MONTH,
                    l=self.loans[0],
                )
                self.assertEqual(cur.rowcount, 1)
                conn.commit()
                with self.assertRaisesRegex(oracledb.DatabaseError, "ORA-20603"):
                    publish()
                self.assertEqual(self.snapshot(), before)
                self.assertEqual(self.ledger(), ledger)
            finally:
                cur.execute(
                    "update dwd_loan_monthly_perf set current_actual_upb=:u where release_id='R47' and monthly_reporting_period=:m and loan_identifier=:l",
                    u=original,
                    m=MONTH,
                    l=self.loans[0],
                )
                conn.commit()

    def test_insert_failure_rolls_back_and_records_failed(self):
        # An existing immutable evidence row causes a real unique-key failure.
        # Use the last selected loan so the procedure must roll back earlier inserts too.
        with connection() as conn, conn.cursor() as cur:
            cur.execute(
                """insert into review_candidate_delivery
                (source_release_id,reporting_month,rule_version_id,set_sha256,status)
                values ('R99',:m,:r,:sha,'PUBLISHED') returning delivery_id into :d""",
                m=MONTH,
                r=self.rule,
                sha="0" * 64,
                d=(delivery := cur.var(int)),
            )
            cur.execute(
                """insert into review_candidate
                (rule_version_id,data_source,loan_identifier,reporting_month,delinquency_status,source_release_id)
                values (:r,'FRE',:l,:m,'02','R47') returning candidate_id into :c""",
                r=self.rule,
                l=self.loans[-1],
                m=MONTH,
                c=(candidate := cur.var(int)),
            )
            cur.execute(
                """insert into review_evidence
                (candidate_id,delivery_id,rule_version_id,data_source,loan_identifier,reporting_month,source_release_id)
                values (:c,:d,:r,'FRE',:l,:m,'R47')""",
                c=candidate.getvalue()[0],
                d=delivery.getvalue()[0],
                r=self.rule,
                l=self.loans[-1],
                m=MONTH,
            )
            conn.commit()
        before = self.snapshot()
        with self.assertRaisesRegex(oracledb.DatabaseError, "ORA-00001"):
            publish()
        self.assertEqual(self.snapshot(), before)
        rows = self.ledger()
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0][1], "FAILED")
        self.assertIn("ORA-00001", rows[0][3])
        failed_id = rows[0][0]
        with connection() as conn, conn.cursor() as cur:
            cur.execute(
                "delete from review_evidence where source_release_id='R47' and reporting_month=:m",
                m=MONTH,
            )
            cur.execute(
                "delete from review_candidate where source_release_id='R47' and reporting_month=:m",
                m=MONTH,
            )
            cur.execute(
                "delete from review_candidate_delivery where source_release_id='R99' and reporting_month=:m",
                m=MONTH,
            )
            conn.commit()
        publish()
        self.assertEqual(self.ledger()[0][0], failed_id)
        self.assertEqual(self.ledger()[0][1], "PUBLISHED")

    def test_two_sessions_publish_one_collection(self):
        ready = threading.Barrier(3)

        def run():
            ready.wait(timeout=10)
            publish()

        with connection() as lock, lock.cursor() as cur, ThreadPoolExecutor(2) as pool:
            cur.execute(
                "select lock_id from review_candidate_publish_lock where lock_id=1 for update"
            )
            cur.fetchone()
            a, b = pool.submit(run), pool.submit(run)
            ready.wait(timeout=10)
            lock.rollback()
            a.result(timeout=60)
            b.result(timeout=60)
        self.assertEqual(len(self.ledger()), 1)
        self.assertEqual(self.ledger()[0][1], "PUBLISHED")
        state = self.snapshot()
        self.assertEqual(len(state[0]), len(self.loans))
        self.assertEqual(len(state[1]), len(self.loans))
