"""Database targets and connection addresses.

E2E selects the warehouse (default). E2E_OLTP selects the business database.
"""

import os

TARGETS = {
    "E2E": ("oracle-e2e", "localhost:1524/FREEPDB1"),
    "E2E_OLTP": ("oracle-oltp", "localhost:1525/FREEPDB1"),
}


def settings():
    target = os.environ.get("LOAN_DW_TARGET", "E2E").upper()
    if target not in TARGETS:
        raise ValueError("LOAN_DW_TARGET must be E2E or E2E_OLTP")
    container, dsn = TARGETS[target]
    return target, container, dsn


if __name__ == "__main__":
    import sys

    target, container, dsn = settings()
    print({"target": target, "container": container, "dsn": dsn}[sys.argv[1]])
