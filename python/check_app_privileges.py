"""Create a dedicated TEST candidate, then run the privilege assertions as loan_app; finally clean only this run's candidate.

Usage: .venv/bin/python python/check_app_privileges.py. Called by scripts/run_tests.sh.
The privilege SQL rolls back its own business writes.
"""

import os
import subprocess
import uuid
from pathlib import Path

from db import connect_test_database

ROOT = Path(__file__).resolve().parents[1]


def run():
    os.environ["LOAN_DW_TARGET"] = "E2E_OLTP"
    os.environ["ORACLE_USER"] = "loan_oltp"
    with connect_test_database() as conn, conn.cursor() as cur:
        cur.execute(
            """insert into review_candidate (rule_version_id, data_source,
            loan_identifier, reporting_month, delinquency_status, source_release_id,
            candidate_source) values (1,'FRE',:loan,date '2020-06-01','02','R47','TEST')
            returning candidate_id into :id""",
            loan="T" + uuid.uuid4().hex[:11],
            id=(key := cur.var(int)),
        )
        candidate = key.getvalue()[0]
        conn.commit()
        try:
            subprocess.run(
                [
                    "scripts/run_sql.sh",
                    "test/test_app_user_privileges.sql",
                    "owner=loan_oltp",
                    f"candidate_id={candidate}",
                ],
                cwd=ROOT,
                env=dict(os.environ, ORACLE_USER="loan_app"),
                check=True,
            )
        finally:
            cur.execute(
                "delete from review_candidate where candidate_id=:id and candidate_source='TEST'",
                id=candidate,
            )
            conn.commit()


if __name__ == "__main__":
    run()
