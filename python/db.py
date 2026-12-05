"""Connect to the platform's Oracle database (FREEPDB1).

Password source: only a private file outside the repository. Stop if an account has no saved password.
Requires: python-oracledb. Called by: scripts in python/ that need the database.
"""

import os  # read environment variables

import oracledb  # official Oracle Python driver

from database_target import settings
from password_store import lookup


def password(
    user,
):  # get the database password; it stays in memory and is never printed
    return lookup(user)


def connect():  # return a database connection
    user = os.environ.get("ORACLE_USER", "loan_dw")  # user name, default loan_dw
    dsn = settings()[2]
    connection = oracledb.connect(user=user, password=password(user), dsn=dsn)
    return connection


def connect_test_database():
    """Write tests use only the end-to-end target."""
    if settings()[0] not in {"E2E", "E2E_OLTP"}:
        raise RuntimeError("Write tests require E2E or E2E_OLTP")
    return connect()
