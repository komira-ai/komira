"""Filling gaps in a calendar through frames on the real libkomira, read as
pyarrow: a Parquet file of every day of a week (a `day` DATE column, written
here) is merged with the per-day count of a CSV of events (its `day` read as a
DATE) by a left merge, and `fillna(0)` gives every day with its count, 0 where
the CSV has none:

- the days come back in order as `datetime.date` with counts 0, 2, 1, 0, 0, 1,
  0, and the column `day` is `date32`, `n` int64;
- a calendar of two days the CSV has no row for is two rows with count 0, and
  a calendar of the one day 2024-01-03 is one row with count 1.

    test_frame_gap_fill.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import datetime
import os
import sys
import tempfile

import pyarrow as pa
import pyarrow.parquet as pq

import komira
from komira import _native


def day(n):
    return datetime.date(2024, 1, n)


def counts_by_day(session, calendar_path, events_path):
    calendar = komira.read_parquet(calendar_path, session=session)
    events = komira.read_csv(events_path, session=session)
    per_day = events.groupby("day").agg(n=("amount", "size"))
    return (
        calendar.merge(per_day, on="day", how="left")
        .fillna({"n": 0})
        .sort_values("day")
        .materialize()
        .to_arrow()
    )


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    _native.load(os.path.join(lib_dir, "libkomira"))

    with tempfile.TemporaryDirectory() as scratch:
        events = os.path.join(scratch, "events.csv")
        with open(events, "w") as f:
            f.write("day,amount\n2024-01-02,5\n2024-01-02,7\n2024-01-03,2\n2024-01-06,9\n")
        week = os.path.join(scratch, "week.parquet")
        pq.write_table(pa.table({"day": pa.array([day(n) for n in range(1, 8)], pa.date32())}), week)
        one = os.path.join(scratch, "one.parquet")
        pq.write_table(pa.table({"day": pa.array([day(3)], pa.date32())}), one)
        empty_week = os.path.join(scratch, "empty_week.parquet")
        pq.write_table(pa.table({"day": pa.array([day(20), day(21)], pa.date32())}), empty_week)

        with komira.Session() as s:
            t = counts_by_day(s, week, events)
            assert t.schema.field("day").type == pa.date32(), t.schema
            assert t.schema.field("n").type == pa.int64(), t.schema
            assert t.to_pylist() == [
                {"day": day(n), "n": count} for n, count in zip(range(1, 8), [0, 2, 1, 0, 0, 1, 0])
            ], t.to_pylist()

            t = counts_by_day(s, empty_week, events)
            assert t.to_pylist() == [{"day": day(20), "n": 0}, {"day": day(21), "n": 0}], t.to_pylist()

            t = counts_by_day(s, one, events)
            assert t.to_pylist() == [{"day": day(3), "n": 1}], t.to_pylist()

    print("frame_gap_fill: libkomira {} fills the days a CSV has no row for".format(komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
