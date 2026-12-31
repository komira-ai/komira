"""Sorting and bucketing by a DATE column through the pandas-shaped frame, held
to DuckDB (`frame_order_by_date_duckdb_test`, CPython 3.13, the real libkomira).

Each frame program runs in komira over the files below, and the SQL that means
the same thing runs in DuckDB over the same files; both answers must equal the
rows written here:

- a CSV file (orders.csv: six orders of January and February 2024, every date
  distinct), whose `order_date` reads as a DATE;
- a Parquet file (days.parquet) whose DATE column `d` holds 2024-01-03,
  NULL, 1969-12-31 (a day before the epoch), 2024-01-05, 1970-01-01, NULL and
  2024-02-29, by `id` 0 to 6;
- `resample("MS", on="order_date")` and `resample("W", on="order_date")` then
  `sort_values` on the bucket, ascending and descending, against
  `date_trunc('month', order_date)` grouped and ordered, and a week labelled
  by its Sunday (pandas' `W-SUN`) against DuckDB's Monday `date_trunc('week')`
  plus six days;
- `sort_values("order_date", ascending=False).head(2)`;
- `sort_values("d")` and `sort_values("d", ascending=False)`, NULLs last in both
  directions (pandas' default, and DuckDB's), `na_position="first"` in both
  directions, a head that cuts before the NULLs, one that cuts between the two
  NULLs and one that keeps only NULLs, and `["d", "id"]` as two keys with
  mixed directions;
- every DATE column comes back as pyarrow `date32`, its values as
  `datetime.date`;
- `groupby("order_date")` with its default `sort=True`: the groups in date
  order.

DuckDB sorts are not stable, so no program here orders rows that tie on every
key and differ in another column.

    test_frame_order_by_date_duckdb.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` (`--runtime-dir`, which the
rule passes, is not read).
"""

import datetime
import os
import sys
import tempfile

import komira
from komira import _native

D = datetime.date

ORDERS_CSV = (
    "order_id,order_date,amount\n"
    "1,2024-01-03,10\n"
    "2,2024-01-15,20\n"
    "3,2024-01-16,5\n"
    "4,2024-02-05,40\n"
    "5,2024-02-07,15\n"
    "6,2024-02-29,30\n"
)

DAYS = [D(2024, 1, 3), None, D(1969, 12, 31), D(2024, 1, 5), D(1970, 1, 1), None, D(2024, 2, 29)]

BY_MONTH = (
    "SELECT date_trunc('month', order_date) AS month_start, count(*) AS n"
    " FROM orders GROUP BY 1 ORDER BY month_start"
)

BY_WEEK = (
    "SELECT date_trunc('week', order_date)::DATE + 6 AS week_end, count(*) AS n"
    " FROM orders GROUP BY 1 ORDER BY week_end"
)

LATEST_TWO = "SELECT order_id, order_date FROM orders ORDER BY order_date DESC LIMIT 2"

ASCENDING = [D(1969, 12, 31), D(1970, 1, 1), D(2024, 1, 3), D(2024, 1, 5), D(2024, 2, 29)]
DESCENDING = list(reversed(ASCENDING))


def monthly(orders, days):
    return orders.resample("MS", on="order_date").agg(n=("amount", "size"))


def weekly(orders, days):
    return orders.resample("W", on="order_date").agg(n=("amount", "size"))


# (frame program over the frames of orders.csv and days.parquet, the SQL
# DuckDB answers over the views `orders` and `days`, the rows both must
# answer, the names of the DATE columns of the answer).
CASES = [
    (
        lambda orders, days: monthly(orders, days).sort_values("order_date"),
        BY_MONTH,
        [(D(2024, 1, 1), 3), (D(2024, 2, 1), 3)],
        ["order_date"],
    ),
    (
        lambda orders, days: monthly(orders, days).sort_values("order_date", ascending=False),
        BY_MONTH + " DESC",
        [(D(2024, 2, 1), 3), (D(2024, 1, 1), 3)],
        ["order_date"],
    ),
    (
        lambda orders, days: weekly(orders, days).sort_values("order_date"),
        BY_WEEK,
        [(D(2024, 1, 7), 1), (D(2024, 1, 21), 2), (D(2024, 2, 11), 2), (D(2024, 3, 3), 1)],
        ["order_date"],
    ),
    (
        lambda orders, days: orders.sort_values("order_date", ascending=False).head(2)[["order_id", "order_date"]],
        LATEST_TWO,
        [(6, D(2024, 2, 29)), (5, D(2024, 2, 7))],
        ["order_date"],
    ),
    (
        lambda orders, days: orders.groupby("order_date").agg(n=("amount", "size")),
        "SELECT order_date, count(*) AS n FROM orders GROUP BY order_date ORDER BY order_date",
        [(D(2024, 1, 3), 1), (D(2024, 1, 15), 1), (D(2024, 1, 16), 1), (D(2024, 2, 5), 1), (D(2024, 2, 7), 1), (D(2024, 2, 29), 1)],
        ["order_date"],
    ),
    (
        lambda orders, days: days[["d"]].sort_values("d"),
        "SELECT d FROM days ORDER BY d",
        [(d,) for d in ASCENDING + [None, None]],
        ["d"],
    ),
    (
        lambda orders, days: days[["d"]].sort_values("d", ascending=False),
        "SELECT d FROM days ORDER BY d DESC",
        [(d,) for d in DESCENDING + [None, None]],
        ["d"],
    ),
    (
        lambda orders, days: days[["d"]].sort_values("d", na_position="last"),
        "SELECT d FROM days ORDER BY d ASC NULLS LAST",
        [(d,) for d in ASCENDING + [None, None]],
        ["d"],
    ),
    (
        lambda orders, days: days[["d"]].sort_values("d", na_position="first"),
        "SELECT d FROM days ORDER BY d NULLS FIRST",
        [(d,) for d in [None, None] + ASCENDING],
        ["d"],
    ),
    (
        lambda orders, days: days[["d"]].sort_values("d", ascending=False, na_position="first"),
        "SELECT d FROM days ORDER BY d DESC NULLS FIRST",
        [(d,) for d in [None, None] + DESCENDING],
        ["d"],
    ),
    (
        lambda orders, days: days.sort_values("d").head(2),
        "SELECT id, d FROM days ORDER BY d LIMIT 2",
        [(2, D(1969, 12, 31)), (4, D(1970, 1, 1))],
        ["d"],
    ),
    (
        lambda orders, days: days[["d"]].sort_values("d", ascending=False).head(6),
        "SELECT d FROM days ORDER BY d DESC LIMIT 6",
        [(d,) for d in DESCENDING + [None]],
        ["d"],
    ),
    (
        lambda orders, days: days[["d"]].sort_values("d", na_position="first").head(2),
        "SELECT d FROM days ORDER BY d NULLS FIRST LIMIT 2",
        [(None,), (None,)],
        ["d"],
    ),
    (
        lambda orders, days: days.sort_values("d", ascending=False, na_position="first").head(3),
        "SELECT id, d FROM days ORDER BY d DESC NULLS FIRST LIMIT 3",
        None,
        ["d"],
    ),
    (
        lambda orders, days: days.sort_values(["d", "id"], ascending=[False, True]),
        "SELECT id, d FROM days ORDER BY d DESC, id",
        [(6, D(2024, 2, 29)), (3, D(2024, 1, 5)), (0, D(2024, 1, 3)), (4, D(1970, 1, 1)), (2, D(1969, 12, 31)), (1, None), (5, None)],
        ["d"],
    ),
]


def write_files(work):
    import pyarrow as pa
    import pyarrow.parquet as pq

    orders = os.path.join(work, "orders.csv")
    with open(orders, "w") as f:
        f.write(ORDERS_CSV)
    days = os.path.join(work, "days.parquet")
    table = pa.table({"id": pa.array(range(len(DAYS)), pa.int64()), "d": pa.array(DAYS, pa.date32())})
    pq.write_table(table, days)
    return orders, days


def as_date(v):
    """DuckDB answers some date_trunc calls as a TIMESTAMP at midnight; the
    rows here are dates."""
    if isinstance(v, datetime.datetime):
        assert v.time() == datetime.time(0), v
        return v.date()
    return v


def frame_rows(frame, date_columns, label):
    import pyarrow as pa

    t = frame.materialize().to_arrow()
    for name in date_columns:
        assert t.schema.field(name).type == pa.date32(), (label, t.schema)
    return [tuple(row[name] for name in t.schema.names) for row in t.to_pylist()]


def duckdb_rows(con, sql):
    return [tuple(as_date(v) for v in row) for row in con.execute(sql).fetchall()]


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    # The library is loaded before pyarrow and DuckDB are imported.
    _native.load(os.path.join(lib_dir, "libkomira"))
    import duckdb

    with tempfile.TemporaryDirectory() as work:
        orders, days = write_files(work)
        quoted = "'{}'".format(orders.replace("'", "''"))
        con = duckdb.connect()
        con.execute("CREATE VIEW orders AS SELECT * FROM read_csv({})".format(quoted))
        con.execute("CREATE VIEW days AS SELECT * FROM read_parquet('{}')".format(days.replace("'", "''")))
        with komira.Session() as s:
            orders_frame = komira.read_csv(orders, session=s)
            days_frame = komira.read_parquet(days, session=s)
            for program, sql, want, date_columns in CASES:
                got = frame_rows(program(orders_frame, days_frame), date_columns, sql)
                oracle = duckdb_rows(con, sql)
                if want is None:
                    # The two NULLs first, then the latest day: the NULL rows
                    # tie on the key, so their ids may come in either order.
                    for rows in (got, oracle):
                        assert sorted(rows[:2]) == [(1, None), (5, None)], (sql, rows)
                        assert rows[2:] == [(6, D(2024, 2, 29))], (sql, rows)
                    continue
                assert got == want, (sql, got, want)
                assert oracle == want, ("duckdb", sql, oracle, want)
    print("frame order by date: {} programs equal DuckDB's answer over libkomira {}".format(
        len(CASES), komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
