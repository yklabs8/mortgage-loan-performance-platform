#!/usr/bin/env python3
"""Export a registered batch and publish its control file on the sending container."""

import argparse
import json
import sys
from datetime import date
from pathlib import Path
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "python"))
from exchange_files import (
    EXCHANGE,
    FLOWS,
    checksum,
    connect,
    container,
    control_name,
    data_name,
    docker,
)


def export(flow, release=None, month=None):
    sender, _, labels = FLOWS[flow]
    source = container(sender)
    with connect(sender) as conn, conn.cursor() as cur, TemporaryDirectory() as temp:
        if flow == "candidate":
            cur.callproc("warehouse_exchange.export_candidates", [release, month])
        elif flow == "cdc":
            cur.execute("set transaction isolation level serializable")
            cur.callproc("business_exchange.export_cdc")
        else:
            cur.callproc("warehouse_exchange.export_monthly")
        cur.execute(
            """select batch_id, data_until, file_counts from exchange_export_batch
               where flow = :flow order by batch_id desc fetch first 1 row only""",
            flow=flow,
        )
        batch, cutoff, counts = cur.fetchone()
        counts = json.loads(counts)
        folder = Path(temp)
        lines = [f"{flow}\t{batch}\t{cutoff.isoformat(timespec='microseconds')}Z"]
        for label in labels:
            name = data_name(flow, batch, label)
            docker("cp", f"{source}:{EXCHANGE}/outbound/{name}", str(folder / name))
            lines.append(f"{name}\t{counts[label]}\t{checksum(folder / name)}")
        manifest = control_name(flow, batch)
        (folder / manifest).write_text("\n".join(lines) + "\n", encoding="ascii")
        docker("cp", str(folder / manifest), f"{source}:{EXCHANGE}/outbound/{manifest}")
        conn.commit()
        return batch


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    flows = parser.add_subparsers(dest="flow", required=True)
    candidate = flows.add_parser("candidate")
    candidate.add_argument("release")
    candidate.add_argument("month", type=date.fromisoformat)
    flows.add_parser("cdc")
    flows.add_parser("monthly")
    args = parser.parse_args()
    print(
        export(args.flow, getattr(args, "release", None), getattr(args, "month", None))
    )
