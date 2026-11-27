"""Select review candidates in Oracle and publish them as loan_oltp in a single transaction; called from the command line.

Usage: .venv/bin/python python/candidate_import.py <release> <reporting month, first day: YYYY-MM-01>
Requires: source/oltp/candidate_delivery.sql and candidate_publish.sql. Reads only the private password file and never uses the caller's account.
Steps: the PL/SQL procedure candidate_publish.stage_month applies the review rule to the warehouse and fills this session's stage tables;
this program publishes the staged candidates and evidence in the same transaction.
The delivery ID is derived from the manifest, so identical content is published once and a repeated run changes nothing.
PREPARING, business rows and PUBLISHED share one transaction; FAILED is recorded after rollback.
"""

import hashlib
import json
import re
import sys
from datetime import date, datetime

import oracledb

from db import password

MIB = 1048576
RULE_CODE = "DLQ60_ENTRY"
KEY = ["rule_version_id", "data_source", "loan_identifier", "reporting_month"]
ORIGIN = [
    "classic_fico",
    "original_upb",
    "original_loan_to_value_ltv",
    "original_interest_rate",
    "property_state",
    "origination_year",
    "first_payment_date",
]
PERFORMANCE = [
    "current_loan_delinquency_status",
    "current_actual_upb",
    "current_interest_rate",
    "zero_balance_code",
    "zero_balance_effective_date",
    "modification_flag",
]
# Column order of each stage table; the evidence digest uses this order (source/oltp/candidate_publish.sql)
CANDIDATE_COLUMNS = {
    "review_candidate": KEY + ["delinquency_status", "source_release_id"],
    "review_evidence": KEY
    + ["source_release_id", "rule_code", "version_no", "min_delinquency_status"]
    + ORIGIN
    + PERFORMANCE
    + [
        "previous_delinquency_status",
        "previous_month_missing",
        "missing_months",
        "content_sha256",
    ],
    "review_evidence_month": KEY + ["monthly_reporting_period"] + PERFORMANCE,
}
BUSINESS_TABLES = [
    "review_candidate",
    "review_evidence",
    "review_evidence_month",
    "review_candidate_stage",
    "review_evidence_stage",
    "review_evidence_month_stage",
]


def connection():
    """Fixed review database account; unaffected by ORACLE_USER."""
    import os

    from database_target import require_test, settings

    conn = oracledb.connect(
        user="loan_oltp", password=password("loan_oltp"), dsn=settings()[2]
    )
    if os.environ.get("LOAN_DW_REQUIRE_TEST") == "1":
        try:
            require_test(conn)
        except Exception:
            conn.close()
            raise
    return conn


def first_of_month(reporting_month):
    month = date.fromisoformat(reporting_month)
    if month.day != 1 or month.isoformat() != reporting_month:
        raise ValueError(
            "The reporting month must be the first day of a month (YYYY-MM-01)"
        )
    return month


def usage(cur):
    names = BUSINESS_TABLES + [
        "review_candidate_delivery",
        "review_candidate_import_lock",
    ]
    binds = {"n" + str(i): t.upper() for i, t in enumerate(names)}
    placeholders = ",".join(":" + n for n in binds)
    cur.execute(
        f"""select coalesce(sum(bytes),0) from user_segments where segment_name in
        (select table_name from user_tables where table_name in ({placeholders})
         union select index_name from user_indexes where table_name in ({placeholders})
         union select segment_name from user_lobs where table_name in ({placeholders})
         union select index_name from user_lobs where table_name in ({placeholders}))""",
        binds,
    )
    return cur.fetchone()[0]


def guard(cur, reserve=0):
    cur.execute("select sum(bytes) from user_free_space where tablespace_name='USERS'")
    free = cur.fetchone()[0]
    used = usage(cur)
    # All candidate objects (including registration LOBs) are conservatively counted against 32 MiB.
    if used + reserve > 32 * MIB or free is None or free - reserve < 500 * MIB:
        raise ValueError(
            "Not enough room: candidate 32 MiB budget or at least 500 MiB free in USERS"
        )
    return {"candidate_bytes": used, "users_free_bytes": free}


def merge(cur, delivery, after_merge):
    match = " and ".join("c." + c + "=s." + c for c in KEY)
    cur.execute(f"""select count(*) from review_evidence_stage s
        join review_candidate c on ({match})
        join review_evidence e on e.candidate_id=c.candidate_id
        where e.content_sha256!=s.content_sha256""")
    if cur.fetchone()[0]:
        raise ValueError("Candidate already has different evidence")
    cur.execute(f"""merge into review_candidate c using review_candidate_stage s on ({match})
        when matched then update set c.candidate_source='DW'
        when not matched then insert ({",".join(CANDIDATE_COLUMNS["review_candidate"])},candidate_source)
        values ({",".join("s." + c for c in CANDIDATE_COLUMNS["review_candidate"])},'DW')""")
    after_merge("review_candidate")
    cols = CANDIDATE_COLUMNS["review_evidence"]
    cur.execute(
        f"""insert into review_evidence (candidate_id,delivery_id,{",".join(cols)})
        select c.candidate_id,:d,{",".join("s." + c for c in cols)}
        from review_evidence_stage s join review_candidate c on {match}
        where not exists (select 1 from review_evidence e where e.candidate_id=c.candidate_id)""",
        d=delivery,
    )
    after_merge("review_evidence")
    # Only months of new evidence are added; a delivery with identical content reuses existing evidence and months.
    monthcols = [c for c in CANDIDATE_COLUMNS["review_evidence_month"] if c not in KEY]
    cur.execute(f"""insert into review_evidence_month (evidence_id,{",".join(monthcols)})
        select e.evidence_id,{",".join("s." + c for c in monthcols)}
        from review_evidence_month_stage s join review_candidate c on {match}
        join review_evidence_stage v on {" and ".join("v." + c + "=s." + c for c in KEY)}
        join review_evidence e on e.candidate_id=c.candidate_id and e.content_sha256=v.content_sha256
        where not exists (select 1 from review_evidence_month m where m.evidence_id=e.evidence_id and m.monthly_reporting_period=s.monthly_reporting_period)""")
    after_merge("review_evidence_month")


def stage(cur, release, reporting_month):
    """Run the PL/SQL selection in this session and return the manifest text."""
    manifest = cur.var(oracledb.DB_TYPE_VARCHAR, 4000)
    cur.callproc(
        "candidate_publish.stage_month",
        [release, datetime.fromisoformat(reporting_month), RULE_CODE, manifest],
    )
    return manifest.getvalue()


def publish(release, reporting_month, after_merge=lambda _table: None):
    """Publish Oracle-selected candidates atomically; after_merge injects test failures."""
    if not re.fullmatch(r"R[0-9]+", release):
        raise ValueError("Invalid release label")
    first_of_month(reporting_month)
    with connection() as conn, conn.cursor() as cur:
        # Hold the database lock from staging through the publication commit.
        cur.execute(
            "select lock_id from review_candidate_import_lock where lock_id=1 for update wait 30"
        )
        cur.fetchone()
        text = stage(cur, release, reporting_month)
        sha = hashlib.sha256(text.encode()).hexdigest()
        delivery_hex = sha[:32]
        delivery = bytes.fromhex(delivery_hex)
        cur.execute(
            "select status,manifest_sha256 from review_candidate_delivery where delivery_id=:d",
            d=delivery,
        )
        prior = cur.fetchone()
        if prior and prior[1] != sha:
            raise ValueError("Same delivery ID with different content")
        if prior and prior[0] == "PUBLISHED":
            conn.rollback()
            return delivery_hex
        m = json.loads(text)
        try:
            # Allow stage and persistent rows plus indexes and registration overhead.
            reserve = (
                m["rows"]["review_evidence"] * 4096
                + m["rows"]["review_evidence_month"] * 1024
                + 4 * MIB
            )
            guard(cur, reserve)
            if prior:
                cur.execute(
                    "update review_candidate_delivery set status='PREPARING',error_message=null where delivery_id=:d",
                    d=delivery,
                )
            else:
                cur.execute(
                    "insert into review_candidate_delivery (delivery_id,manifest_sha256,manifest_json,status) values (:d,:h,:j,'PREPARING')",
                    d=delivery,
                    h=sha,
                    j=text,
                )
            merge(cur, delivery, after_merge)
            cur.execute(
                "update review_candidate_delivery set status='PUBLISHED',published_at=systimestamp where delivery_id=:d",
                d=delivery,
            )
            conn.commit()
        except Exception as error:
            conn.rollback()
            # Record failure separately, after business rows and the lock rolled back.
            with connection() as ledger, ledger.cursor() as lcur:
                lcur.execute(
                    "select lock_id from review_candidate_import_lock where lock_id=1 for update wait 30"
                )
                lcur.fetchone()
                lcur.execute(
                    """merge into review_candidate_delivery d using (select :d as id from dual) s
                    on (d.delivery_id=s.id)
                    when matched then update set status='FAILED',error_message=:e
                    where d.status!='PUBLISHED' and d.manifest_sha256=:h
                    when not matched then insert (delivery_id,manifest_sha256,manifest_json,status,error_message)
                    values (:d,:h,:j,'FAILED',:e)""",
                    d=delivery,
                    h=sha,
                    j=text,
                    e=str(error).encode()[:3900].decode("utf-8", errors="ignore"),
                )
                ledger.commit()
            raise
    return delivery_hex


if __name__ == "__main__":
    if len(sys.argv) == 3:
        delivery_id = publish(sys.argv[1], sys.argv[2])
        with connection() as conn, conn.cursor() as cur:
            cur.execute(
                "select json_value(manifest_json, '$.rows.review_candidate') from review_candidate_delivery where delivery_id=:d",
                d=bytes.fromhex(delivery_id),
            )
            print(f"Candidates published {delivery_id}: {cur.fetchone()[0]} candidates")
    else:
        sys.exit(__doc__)
