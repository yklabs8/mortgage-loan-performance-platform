#!/usr/bin/env python3
"""Move a batch through the host exchange directory, with the control file last."""

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "python"))
from exchange_files import (
    EXCHANGE,
    FLOWS,
    LANDING,
    batch_number,
    container,
    control,
    control_name,
    docker,
)


def transfer(flow, batch):
    sender, receiver, _ = FLOWS[flow]
    source, destination = container(sender), container(receiver)
    manifest = control_name(flow, batch)
    landing = LANDING / flow / str(batch)
    landing.mkdir(parents=True, exist_ok=True)
    marker = landing / manifest

    # The marker is inspected first in temporary storage; it is published last.
    temporary = landing / f".{manifest}"
    docker("cp", f"{source}:{EXCHANGE}/outbound/{manifest}", str(temporary))
    _, files = control(temporary, flow, batch)
    for name in files:
        docker("cp", f"{source}:{EXCHANGE}/outbound/{name}", str(landing / name))
    temporary.replace(marker)
    for name in (*files, manifest):
        docker("cp", str(landing / name), f"{destination}:{EXCHANGE}/inbound/.{name}")
        docker(
            "exec",
            destination,
            "mv",
            f"{EXCHANGE}/inbound/.{name}",
            f"{EXCHANGE}/inbound/{name}",
        )
    docker(
        "exec",
        source,
        "rm",
        "--",
        *(f"{EXCHANGE}/outbound/{name}" for name in (*files, manifest)),
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("flow", choices=FLOWS)
    parser.add_argument("batch", type=batch_number)
    args = parser.parse_args()
    transfer(args.flow, args.batch)
