"""Record pipeline name, arguments, status, and start/end timestamps for each run.

Usage: python python/etl_log.py start <pipeline> <args...>
       python python/etl_log.py end <run ID> <SUCCESS|FAILED>
"""

import sys

from db import connect


def start(pipeline, args):
    with connect() as conn, conn.cursor() as cur:
        run_id = cur.var(int)
        cur.execute(
            "insert into etl_run (pipeline, run_args, status) values (:p, :a, 'RUNNING')"
            " returning run_id into :id",
            p=pipeline,
            a=" ".join(args),
            id=run_id,
        )
        conn.commit()
        print(run_id.getvalue()[0])


def end(run_id, status):
    with connect() as conn, conn.cursor() as cur:
        cur.execute(
            "update etl_run set status = :st, ended_at = systimestamp where run_id = :id",
            st=status,
            id=int(run_id),
        )
        conn.commit()


def main(argv):
    if len(argv) < 2:
        sys.exit(__doc__)
    cmd, rest = argv[1], argv[2:]
    if cmd == "start" and len(rest) >= 2:
        start(rest[0], rest[1:])
    elif cmd == "end" and len(rest) == 2 and rest[1] in ("SUCCESS", "FAILED"):
        end(*rest)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv)
