"""A DATE column plus or minus a `datetime.timedelta` through the pandas-shaped
frame on the real libkomira, as DuckDB answers `d + INTERVAL '7' DAY` (the
expected values are worked out by hand and checked against DuckDB). A CSV of
five rows has a `d` column with a leap day, the last day of January in a leap
and a common year, and a NULL:

- test_timedelta_forms_answer_a_timestamp_at_midnight: `d + timedelta(days=7)`,
  `timedelta(days=7) + d`, `d - timedelta(days=7)` and `d + timedelta(days=2)`
  answer timestamp[us] values, datetime.datetime at midnight; a NULL date
  stays None;
- test_a_filter_compares_a_column_with_a_shifted_column: `s > d +
  timedelta(days=7)` keeps the rows whose later date is more than a week on,
  and a NULL date drops the row.

The test is of the `run/` family (python/tests/BUCK): `frame_date_shift_test`
runs on the real libkomira on each supported minor, with pyarrow.

    test_frame_date_shift.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` (`--runtime-dir`, which
the rule passes, is not read).
"""

import datetime
import os
import sys
import tempfile

import pyarrow as pa

import komira
from komira import _native

T = datetime.datetime
WEEK = datetime.timedelta(days=7)

CSV = (
    "id,d,s,n\n"
    "1,2024-01-31,2024-02-10,1\n"
    "2,2023-01-31,2023-02-01,2\n"
    "3,2024-02-29,2024-03-10,3\n"
    "4,2024-03-01,2024-03-01,4\n"
    "5,,2024-03-01,5\n"
)


def column(frame, make):
    """The Arrow table of `make(frame)` as a column `v`, in `id` order."""
    shifted = frame.assign(v=lambda t: make(t["d"]))
    return shifted[["id", "v"]].sort_values("id")[["v"]].materialize().to_arrow()


def values(frame, make):
    return column(frame, make).column("v").to_pylist()


def with_frame(body):
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "t.csv")
        with open(path, "w") as f:
            f.write(CSV)
        with komira.Session() as s:
            body(komira.read_csv(path, session=s))


def test_timedelta_forms_answer_a_timestamp_at_midnight(lib_dir):
    def body(frame):
        week = column(frame, lambda d: d + WEEK)
        assert week.schema.field("v").type == pa.timestamp("us"), week.schema
        assert week.column("v").to_pylist() == [
            T(2024, 2, 7), T(2023, 2, 7), T(2024, 3, 7), T(2024, 3, 8), None,
        ]
        assert values(frame, lambda d: WEEK + d) == [
            T(2024, 2, 7), T(2023, 2, 7), T(2024, 3, 7), T(2024, 3, 8), None,
        ]
        assert values(frame, lambda d: d - WEEK) == [
            T(2024, 1, 24), T(2023, 1, 24), T(2024, 2, 22), T(2024, 2, 23), None,
        ]
        added = column(frame, lambda d: d + datetime.timedelta(days=2))
        assert added.schema.field("v").type == pa.timestamp("us"), added.schema
        assert added.column("v").to_pylist() == [
            T(2024, 2, 2), T(2023, 2, 2), T(2024, 3, 2), T(2024, 3, 3), None,
        ]

    with_frame(body)


def test_a_filter_compares_a_column_with_a_shifted_column(lib_dir):
    def body(frame):
        kept = frame[frame["s"] > frame["d"] + WEEK].sort_values("id")[["id"]]
        rows = kept.materialize().to_arrow().to_pylist()
        assert rows == [{"id": 1}, {"id": 3}], rows

    with_frame(body)


TESTS = [
    test_timedelta_forms_answer_a_timestamp_at_midnight,
    test_a_filter_compares_a_column_with_a_shifted_column,
]


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    _native.load(os.path.join(lib_dir, "libkomira"))
    for test in TESTS:
        test(lib_dir)
        print("ok", test.__name__)
    print("frame date shift: {} cases over libkomira {}".format(len(TESTS), komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
