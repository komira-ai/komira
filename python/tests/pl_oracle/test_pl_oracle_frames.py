"""komira.pl's group_by, join, unique and windows on the real libkomira:
the edges beside the oracle. The programs held to polars itself, one test per
capability, are the polars cells of the surface capability matrix
(src/tests/e2e/polars_e2e: group_by, the join cells, distinct, window).

What no polars answer can check: unique(subset, keep="any") keeps one row of
each value, any of them; and collect() of a frame of all of these calls the
plan entry and never the SQL one, whose explain() holds no SQL text.

The left file has nulls in every column but `id`, a string key `g` whose null
is a group of its own and a key with ties `t`; the right file has a
duplicated key, keys the left lacks, a null key, and columns named like the
left's.

    test_pl_oracle_frames.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import argparse
import os
import sys
import tempfile

import pyarrow as pa
import pyarrow.parquet as pq

import komira.pl as kpl
from komira import Session
from komira import _native


# ---- the files -----------------------------------------------------------------

LEFT = {
    "id": (pa.int64(), [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]),
    "g": (pa.string(), ["a", "b", "a", None, "c", "b", "a", "c", None, "b"]),
    "t": (pa.int64(), [3, 1, 3, None, 2, 1, 3, 2, None, 5]),
    "x": (pa.int64(), [5, -3, None, 7, 0, -8, 2, None, 9, 4]),
    "y": (pa.float64(), [1.5, None, -2.25, 4.0, 0.5, None, 3.75, -1.0, 2.0, 0.0]),
    "flag": (pa.bool_(), [True, False, None, True, True, False, None, False, True, True]),
    "i32": (pa.int32(), [1, 2, None, -4, 5, 6, 7, None, 9, 10]),
    "f32": (pa.float32(), [0.5, 1.5, None, -2.0, 4.0, None, 0.25, 8.0, 1.0, -0.5]),
    "u16": (pa.uint16(), [1, 2, 3, None, 65535, 6, 7, 8, None, 10]),
}

RIGHT = {
    "rid": (pa.int64(), [0, 2, 2, 4, 11, 6]),
    "g": (pa.string(), ["a", "b", "d", None, "a", "c"]),
    "w": (pa.float64(), [10.0, 20.0, None, 40.0, 50.0, 60.0]),
    "x": (pa.int64(), [1, -3, 3, 4, 5, None]),
}


def table(columns):
    return pa.table({name: pa.array(values, type=t) for name, (t, values) in columns.items()})


# ---- the edges ---------------------------------------------------------------


def test_unique_keep_any_keeps_one_row_of_each_value(session, left):
    """polars' keep="any" promises no particular row of a value, so the
    answer is checked for what it promises: one row of each value of the
    subset, null included, and each a row of the frame."""
    got = kpl.scan_parquet(left, session=session).unique(subset="g").collect().to_arrow().to_pylist()
    rows = table(LEFT).to_pylist()
    assert sorted((r["g"] is None, r["g"] or "") for r in got) == [
        (False, "a"),
        (False, "b"),
        (False, "c"),
        (True, ""),
    ], got
    for row in got:
        assert row in rows, row


class Spy:
    """The library's calls, recording the name of each one made."""

    def __init__(self, native):
        self.native = native
        self.calls = []

    def __getattr__(self, name):
        self.calls.append(name)
        return getattr(self.native, name)


def test_collect_calls_the_plan_entry_and_never_sql(left, right):
    s = Session()
    spy = Spy(s._native)
    s._native = spy
    lf = kpl.scan_parquet(left, session=s)
    rf = kpl.scan_parquet(right, session=s)
    frame = (
        lf.select("id", "g", "t", "x")
        .join(rf.select("g", "w"), on="g")
        .with_columns(kpl.col("x").sum().over("g").alias("gs"), kpl.col("t").rank("dense").alias("r"))
        .unique()
        .group_by("g")
        .agg(kpl.col("gs").max(), kpl.len())
    )
    text = frame.explain()
    for word in ("SELECT", "FROM", "GROUP BY", "JOIN", "OVER", "PARTITION BY"):
        assert word not in text, (word, text)
    got = frame.collect().to_arrow()
    assert sorted(got["g"].to_pylist()) == ["a", "b", "c"], got
    assert "sql_stream" not in spy.calls, spy.calls
    assert spy.calls == [
        "parquet_schema",
        "parquet_schema",
        "plan_render",
        "has",
        "_fn",
        "run_new",
        "plan_stream_run",
        "run_progress",
        "run_free",
    ], spy.calls
    s.close()


def main(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--lib-dir", required=True)
    parser.add_argument("--runtime-dir", required=True)
    args = parser.parse_args(argv)
    _native.load(os.path.join(args.lib_dir, "libkomira"))
    with tempfile.TemporaryDirectory() as work:
        left = os.path.join(work, "left.parquet")
        right = os.path.join(work, "right.parquet")
        pq.write_table(table(LEFT), left)
        pq.write_table(table(RIGHT), right)
        with Session() as session:
            test_unique_keep_any_keeps_one_row_of_each_value(session, left)
            test_collect_calls_the_plan_entry_and_never_sql(left, right)
    print("pl_oracle_frames: the edge cases passed")


if __name__ == "__main__":
    main(sys.argv[1:])
