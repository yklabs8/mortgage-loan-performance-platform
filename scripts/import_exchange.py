#!/usr/bin/env python3
"""Verify the received files, import the batch transactionally, and archive it."""

import argparse
import json
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

import oracledb

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "python"))
from exchange_files import (
    EXCHANGE,
    FLOWS,
    batch_number,
    checksum,
    connect,
    container,
    control,
    control_name,
    docker,
)

IMPORT = {
    "candidate": "business_exchange.import_candidates",
    "cdc": "warehouse_exchange.import_cdc",
    "monthly": "business_exchange.import_monthly",
}


def received_file(destination, name, folder):
    inbound = f"{EXCHANGE}/inbound/{name}"
    archive = f"{EXCHANGE}/archive/{name}"
    result = subprocess.run(
        ["docker", "exec", destination, "test", "-f", inbound], check=False
    )
    path = inbound if result.returncode == 0 else archive
    docker("cp", f"{destination}:{path}", str(folder / name))
    return path


def import_batch(flow, batch):
    _, receiver, _ = FLOWS[flow]
    destination = container(receiver)
    manifest = control_name(flow, batch)
    with TemporaryDirectory() as temp:
        folder = Path(temp)
        received = {manifest: received_file(destination, manifest, folder)}
        cutoff, files = control(folder / manifest, flow, batch)
        counts = {}
        for name, (label, rows, digest) in files.items():
            received[name] = received_file(destination, name, folder)
            if checksum(folder / name) != digest:
                raise ValueError(f"SHA-256 mismatch: {name}")
            counts[label] = rows

    with connect(receiver) as conn, conn.cursor() as cur:
        cutoff_bind = cur.var(oracledb.DB_TYPE_TIMESTAMP)
        cutoff_bind.setvalue(0, cutoff.replace(tzinfo=None))
        cur.callproc(IMPORT[flow], [batch, cutoff_bind, json.dumps(counts)])
        conn.commit()

    for name in (*files, manifest):
        if received[name].startswith(f"{EXCHANGE}/inbound/"):
            docker(
                "exec", destination, "mv", received[name], f"{EXCHANGE}/archive/{name}"
            )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("flow", choices=FLOWS)
    parser.add_argument("batch", type=batch_number)
    args = parser.parse_args()
    import_batch(args.flow, args.batch)
