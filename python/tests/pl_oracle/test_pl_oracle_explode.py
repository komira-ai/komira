"""komira.pl's `LazyFrame.explode` against polars itself, on the real libkomira.

As test_pl_oracle_unpivot.py: each case is one program written once for both
modules, run through komira.pl, whose frame is encoded as a plan (an Unnest
of the list column) and run by `komira_plan_stream`, and through the pinned
polars; the answer must be the same frame, values and dtypes
(`polars.testing.assert_frame_equal`; rows as a multiset unless the program
sorts), and the schema komira.pl derives without running must be the
answer's.

The file has an int64 id and two list columns, `tags` (list<string>) and
`nums` (list<int64>), whose rows hold a list of two elements, an EMPTY list,
a NULL list, a list of one element and a list with a NULL element. The
programs cover each of polars' four `empty_as_null` x `keep_nulls` choices
on both columns, the defaults (`empty_as_null` omitted, which polars 1.44.2
reads as True), explode of a sorted frame, a sort of an explode, and explode
then filter. Omitting `empty_as_null` raises the same DeprecationWarning,
class and message, in komira.pl as in polars.

    test_pl_oracle_explode.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import argparse
import os
import sys
import tempfile
import warnings

import polars as pl
import pyarrow as pa
import pyarrow.parquet as pq
from polars.testing import assert_frame_equal

import komira.pl as kpl
from komira import Session
from komira import _native

assert pl.__version__ == "1.44.2", pl.__version__


# ---- the file ------------------------------------------------------------------

ROWS = {
    "id": (pa.int64(), [1, 2, 3, 4, 5]),
    "tags": (pa.list_(pa.string()), [["a", "b"], [], None, ["c"], ["d", None]]),
    "nums": (pa.list_(pa.int64()), [[10, 20], [], None, [30], [None, 40]]),
}


def table():
    return pa.table({n: pa.array(v, type=t) for n, (t, v) in ROWS.items()})


# ---- the comparison ------------------------------------------------------------

# The engine may answer a string column as any of Arrow's three string
# layouts; each is the same polars String.
_STRING_LAYOUTS = (pa.string(), pa.large_string(), pa.string_view())


def _same_type(derived, answered):
    if derived in _STRING_LAYOUTS:
        return answered in _STRING_LAYOUTS
    return derived == answered


def check(name, lf_k, lf_p, ordered):
    """The komira.pl frame's answer equals polars', and its schema the answer's."""
    want = lf_p.collect()
    arrow = lf_k.collect().to_arrow()
    derived = lf_k.schema
    assert list(derived) == arrow.schema.names, (name, list(derived), arrow.schema.names)
    for field in arrow.schema:
        assert _same_type(derived[field.name], field.type), (name, field.name, derived[field.name], field.type)
    got = pl.from_arrow(arrow)
    try:
        assert_frame_equal(got, want, check_row_order=ordered)
    except AssertionError as e:
        raise AssertionError(f"{name}: komira.pl\n{got}\npolars\n{want}\n{e}") from None


def _flags(column, empty_as_null, keep_nulls):
    return lambda P, lf: lf.explode(column, empty_as_null=empty_as_null, keep_nulls=keep_nulls)


# Each case: (name, program, ordered). `program(P, lf)` builds a frame with
# the module P (komira.pl or polars) over the frame lf of the file.
CASES = [
    ("explode_empty_as_null_and_keep_nulls", _flags("tags", True, True), False),
    ("explode_empty_dropped_null_kept", _flags("tags", False, True), False),
    ("explode_empty_kept_null_dropped", _flags("tags", True, False), False),
    ("explode_empty_and_null_dropped", _flags("tags", False, False), False),
    ("explode_int_empty_as_null_and_keep_nulls", _flags("nums", True, True), False),
    ("explode_int_empty_dropped_null_kept", _flags("nums", False, True), False),
    ("explode_int_empty_kept_null_dropped", _flags("nums", True, False), False),
    ("explode_int_empty_and_null_dropped", _flags("nums", False, False), False),
    ("explode_keep_nulls_false_alone", lambda P, lf: lf.explode("tags", empty_as_null=True, keep_nulls=False), False),
    # Ids 2 to 4 give one row each at most, so the order is total.
    (
        "explode_of_a_sorted_frame",
        lambda P, lf: lf.filter(P.col("id").is_between(2, 4))
        .sort("id", descending=True)
        .explode("nums", empty_as_null=False),
        True,
    ),
    (
        "sort_of_an_explode",
        lambda P, lf: lf.explode("tags", empty_as_null=True).sort("id", "tags", nulls_last=True),
        True,
    ),
    (
        "explode_then_filter",
        lambda P, lf: lf.explode("nums", empty_as_null=False, keep_nulls=False).filter(P.col("nums") > 15),
        False,
    ),
]


def run_cases(session, path):
    for name, program, ordered in CASES:
        lf_k = program(kpl, kpl.scan_parquet(path, session=session))
        lf_p = program(pl, pl.scan_parquet(path))
        assert (lf_k._order is not None) == ordered, (name, lf_k._order)
        check(name, lf_k, lf_p, ordered)
    print("pl_oracle_explode: {} programs equal polars' answers".format(len(CASES)))


def _caught(build):
    with warnings.catch_warnings(record=True) as seen:
        warnings.simplefilter("always")
        frame = build()
    return frame, [(w.category, str(w.message)) for w in seen]


def check_the_default(session, path):
    """`empty_as_null` omitted: the same warning in both, and the same answer
    (polars 1.44.2 reads the omission as True)."""
    lf_k, warned_k = _caught(lambda: kpl.scan_parquet(path, session=session).explode("tags"))
    lf_p, warned_p = _caught(lambda: pl.scan_parquet(path).explode("tags"))
    assert warned_p and warned_p[0][0] is DeprecationWarning, warned_p
    assert warned_k == warned_p[:1], (warned_k, warned_p)
    check("explode_with_the_defaults", lf_k, lf_p, False)
    _, quiet = _caught(lambda: kpl.scan_parquet(path, session=session).explode("tags", empty_as_null=False))
    assert quiet == [], quiet
    print("pl_oracle_explode: the default warns as polars does and answers as polars does")


def main(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--lib-dir", required=True)
    parser.add_argument("--runtime-dir", required=True)
    args = parser.parse_args(argv)
    _native.load(os.path.join(args.lib_dir, "libkomira"))
    with tempfile.TemporaryDirectory() as work:
        path = os.path.join(work, "lists.parquet")
        pq.write_table(table(), path)
        with Session() as session:
            run_cases(session, path)
            check_the_default(session, path)


if __name__ == "__main__":
    main(sys.argv[1:])
