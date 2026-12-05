"""File names, Oracle endpoint selection, and control files for review exchanges."""

import hashlib
import re
import subprocess
from datetime import datetime
from pathlib import Path

import oracledb

from database_target import TARGETS
from password_store import lookup

EXCHANGE = "/opt/oracle/exchange"
LANDING = Path(__file__).resolve().parents[2] / "data" / "exchange"
WAREHOUSE = ("E2E", "loan_dw")
BUSINESS = ("E2E_OLTP", "loan_oltp")
FLOWS = {
    "candidate": (
        WAREHOUSE,
        BUSINESS,
        ("delivery", "candidate", "evidence", "evidence_month"),
    ),
    "cdc": (
        BUSINESS,
        WAREHOUSE,
        (
            "review_rule",
            "review_rule_version",
            "case_status",
            "review_candidate",
            "user_change_event",
            "risk_review_case",
            "case_assignment",
            "case_annotation",
            "case_status_history",
            "review_decision",
        ),
    ),
    "monthly": (WAREHOUSE, BUSINESS, ("report",)),
}


def docker(*args):
    subprocess.run(["docker", *args], check=True, stdout=subprocess.DEVNULL)


def connect(endpoint):
    target, user = endpoint
    return oracledb.connect(
        user=user, password=lookup(user, target), dsn=TARGETS[target][1]
    )


def container(endpoint):
    return TARGETS[endpoint[0]][0]


def checksum(path):
    with path.open("rb") as stream:
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
        return digest.hexdigest()


def data_name(flow, batch, label):
    return f"{flow}-{batch}-{label}.jsonl"


def control_name(flow, batch):
    return f"{flow}-{batch}.ctl"


def batch_number(value):
    if not re.fullmatch(r"[1-9][0-9]{0,17}", value):
        raise ValueError("Batch number must be a positive integer of up to 18 digits")
    return int(value)


def control(path, flow, batch):
    lines = path.read_text(encoding="ascii").splitlines()
    header = lines[0].split("\t") if lines else []
    if (
        len(header) != 3
        or header[:2] != [flow, str(batch)]
        or not header[2].endswith("Z")
    ):
        raise ValueError("Control file batch does not match the requested batch")
    cutoff = datetime.strptime(header[2], "%Y-%m-%dT%H:%M:%S.%f%z")
    labels = {data_name(flow, batch, label): label for label in FLOWS[flow][2]}
    expected = {}
    for line in lines[1:]:
        name, count, digest = line.split("\t")
        if (
            name not in labels
            or name in expected
            or not re.fullmatch(r"[0-9]+", count)
            or not re.fullmatch(r"[0-9a-f]{64}", digest)
        ):
            raise ValueError(f"Invalid control file entry: {name}")
        expected[name] = (labels[name], int(count), digest)
    if expected.keys() != labels.keys():
        raise ValueError("Control file has missing data files")
    return cutoff, expected
