"""Database targets and connection addresses.

Usage: LOAN_DW_TARGET=E2E for the end-to-end database; default DEMO. Shared by shell, Python, and the web application.
"""

import os

TARGETS = {
    "DEMO": ("oracle-db", "localhost:1521/FREEPDB1"),
    "E2E": ("oracle-e2e", "localhost:1524/FREEPDB1"),
}


def settings():
    target = os.environ.get("LOAN_DW_TARGET", "DEMO").upper()
    if target not in TARGETS:
        raise ValueError("LOAN_DW_TARGET must be DEMO or E2E")
    container, dsn = TARGETS[target]
    return target, container, dsn


if __name__ == "__main__":
    import sys

    target, container, dsn = settings()
    print({"target": target, "container": container, "dsn": dsn}[sys.argv[1]])
