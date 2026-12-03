"""The harness of the polars cells of the surface capability matrix
(tests/surface_capability_matrix.bzl): each `test_<capability>.py` of this
package is one cell's test, and stages this file beside it (BUCK).

A cell's programs are each written once for both modules, `program(P, lf, rf)`
with P komira.pl or polars and lf and rf that module's frames of the left and
right files. Each runs through komira.pl, whose frame is encoded as a plan and
run by `komira_plan_stream`, and through the pinned polars (1.44.2); the two
answers must be the same frame, values and dtypes
(`polars.testing.assert_frame_equal`; floats to its default relative
tolerance, rows in order when the frame is ordered and as a multiset when it is
not). The schema komira.pl derives without running (`LazyFrame.schema`) must
also be the schema of the answer the engine gives, and whether komira.pl
holds the frame as ordered must be what the case says.

The one departure applied: where polars answers UInt32 (a count, len(),
str.len_chars(), a rank other than "average", the sum of a boolean or of a
UInt32), komira.pl answers Int64, so polars' column is compared as Int64.

The files, which pyarrow writes in a temporary directory of the test:

- the left file: nulls in every column but the key `id`; a string key `g`
  whose null is a group of its own; a key with ties `t`; negative values; a
  NaN-free float `y`; a boolean; strings with mixed case; narrow types
  (int32, float32, uint16, with 65535);
- the right file: a duplicated key, keys the left lacks, a null key, and
  columns named like the left's (`g`, `x`);
- the empty file: the left file's columns and no row, read as the left frame
  by a cell's `empty` programs.

A cell with no program fails: a test that compared nothing proves nothing.
"""

import argparse
import os
import tempfile

import polars as pl
import pyarrow as pa
import pyarrow.parquet as pq
from polars.testing import assert_frame_equal

import komira.pl as kpl
from komira import Session
from komira import _native

assert pl.__version__ == "1.44.2", pl.__version__


# ---- the files -----------------------------------------------------------------

LEFT = {
    "id": (pa.int64(), [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]),
    "g": (pa.string(), ["a", "b", "a", None, "c", "b", "a", "c", None, "b"]),
    "t": (pa.int64(), [3, 1, 3, None, 2, 1, 3, 2, None, 5]),
    "x": (pa.int64(), [5, -3, None, 7, 0, -8, 2, None, 9, 4]),
    "y": (pa.float64(), [1.5, None, -2.25, 4.0, 0.5, None, 3.75, -1.0, 2.0, 0.0]),
    "flag": (pa.bool_(), [True, False, None, True, True, False, None, False, True, True]),
    "s": (pa.string(), ["Apple", "banana", "Cherry", None, "date", "Elder", "fig", "grape", None, "apple pie"]),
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


def table(columns, rows=True):
    return pa.table({name: pa.array(values if rows else [], type=t) for name, (t, values) in columns.items()})


# ---- the comparison ------------------------------------------------------------

# The engine may answer a string column as any of Arrow's three string
# layouts; each is the same polars String.
_STRING_LAYOUTS = (pa.string(), pa.large_string(), pa.string_view())


def _same_type(derived, answered):
    if derived in _STRING_LAYOUTS:
        return answered in _STRING_LAYOUTS
    return derived == answered


def check(name, lf_k, lf_p, ordered):
    """The komira.pl frame's answer equals polars', and its schema the
    answer's; polars' UInt32 columns compared as Int64."""
    want = lf_p.collect()
    arrow = lf_k.collect().to_arrow()
    derived = lf_k.schema
    assert list(derived) == arrow.schema.names, (name, list(derived), arrow.schema.names)
    for field in arrow.schema:
        assert _same_type(derived[field.name], field.type), (name, field.name, derived[field.name], field.type)
    got = pl.from_arrow(arrow)
    want = want.with_columns(
        [
            pl.col(c).cast(pl.Int64)
            for c, t in want.schema.items()
            if t == pl.UInt32 and c in got.columns and got.schema[c] == pl.Int64
        ]
    )
    try:
        assert_frame_equal(got, want, check_row_order=ordered)
    except AssertionError as e:
        raise AssertionError(f"{name}: komira.pl\n{got}\npolars\n{want}\n{e}") from None


def run_cases(session, left, right, cases):
    """Each case `(name, program, ordered)` over the files `left` and `right`."""
    for name, program, ordered in cases:
        lf_k = program(kpl, kpl.scan_parquet(left, session=session), kpl.scan_parquet(right, session=session))
        lf_p = program(pl, pl.scan_parquet(left), pl.scan_parquet(right))
        assert (lf_k._order is not None) == ordered, (name, lf_k._order)
        check(name, lf_k, lf_p, ordered)


def main(argv, capability, cases=(), empty=(), edges=()):
    """Runs one cell: `cases` over the left and right files, `empty` over the
    empty file and the right one, and each of `edges`, a function of the
    session and the test's temporary directory that checks a program of its
    own (a reader of another format)."""
    if not (cases or empty or edges):
        raise AssertionError(f"{capability}: the cell's test has no program")
    parser = argparse.ArgumentParser()
    parser.add_argument("--lib-dir", required=True)
    parser.add_argument("--runtime-dir", required=True)
    args = parser.parse_args(argv)
    _native.load(os.path.join(args.lib_dir, "libkomira"))
    with tempfile.TemporaryDirectory() as work:
        left = os.path.join(work, "left.parquet")
        right = os.path.join(work, "right.parquet")
        empty_left = os.path.join(work, "empty.parquet")
        pq.write_table(table(LEFT), left)
        pq.write_table(table(RIGHT), right)
        pq.write_table(table(LEFT, rows=False), empty_left)
        with Session() as session:
            run_cases(session, left, right, cases)
            run_cases(session, empty_left, right, empty)
            for edge in edges:
                edge(session, work)
    print(
        "polars {}: {} program(s) and {} reader(s) equal polars' answers".format(
            capability, len(cases) + len(empty), len(edges)
        )
    )
