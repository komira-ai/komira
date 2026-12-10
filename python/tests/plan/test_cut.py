"""`komira.cut` (komira/_cut.py) with no libkomira: a frame over a Parquet scan
whose schema is made here. Checked:

- the plan of the Series it returns, by equality with a hand-built CASE: the
  condition of each bin for `right` and `include_lowest`, string labels and
  `labels=False`, and the type the comparison is made in;
- the type of the answer;
- every refusal by its class and its full message.

    test_cut.py
"""

import os
import sys
import tempfile

import komira
from komira import _ops
from komira._errors import UnsupportedOperation
from komira._frame import DataFrame
from komira._ops import BoolOp, Cast, ColRef, Compare, Field, Lit, When
from komira._plan import parquet_source
from komira._plan._wire import arrow_id, field, pb

# Never opened: the scan only names the file, and the schema is given here.
PATH = os.path.join(tempfile.gettempdir(), "cut_test_input.parquet")
FIELDS = (("a", "int64"), ("n", "int32"), ("x", "float64"), ("s", "string"), ("u", "uint64"))
NULL_STRING = Cast(Lit(None), None, arrow="string")


class Stub:
    def _plan_stream(self, plan, progress=None):
        raise AssertionError("cut runs nothing")


def frame():
    schema = pb.WireSchema(fields=[field(n, arrow_id(t), True) for n, t in FIELDS])
    sources = {PATH: parquet_source(PATH, schema.SerializeToString())}
    scan = _ops.scan(PATH, "parquet", tuple(Field(n, t) for n, t in FIELDS))
    return DataFrame._new(Stub(), scan, sources)


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message):
    e = raised(call)
    assert type(e) is cls and e.args[0] == message, repr(e)


def bin_of(value, lo, hi, lower, upper):
    return BoolOp("and", Compare(lower, value, lo), Compare(upper, value, hi))


def test_cut_of_an_int_column_with_labels_is_a_case_over_the_edges_compared_in_int64():
    df = frame()
    got = komira.cut(df["a"], [0, 10, 20], labels=["low", "high"])
    a = ColRef("a")
    expected = When(
        (
            (bin_of(a, Lit(0), Lit(10), "gt", "le"), Lit("low")),
            (bin_of(a, Lit(10), Lit(20), "gt", "le"), Lit("high")),
        ),
        NULL_STRING,
    )
    assert got._node == expected
    assert got.dtype == "string"
    assert got._frame is df


def test_right_false_closes_the_lower_edge_and_include_lowest_closes_the_first_bins_lower_edge():
    df = frame()
    a = ColRef("a")
    left = komira.cut(df["a"], [0, 10, 20], right=False, labels=False)
    assert left._node == When(
        (
            (bin_of(a, Lit(0), Lit(10), "ge", "lt"), Lit(0)),
            (bin_of(a, Lit(10), Lit(20), "ge", "lt"), Lit(1)),
        ),
        Lit(None),
    )
    assert left.dtype == "int64"
    lowest = komira.cut(df["a"], [0, 10, 20], include_lowest=True, labels=False)
    assert lowest._node == When(
        (
            (bin_of(a, Lit(0), Lit(10), "ge", "le"), Lit(0)),
            (bin_of(a, Lit(10), Lit(20), "gt", "le"), Lit(1)),
        ),
        Lit(None),
    )
    # include_lowest changes nothing when the bins are closed on the left already.
    same = komira.cut(df["a"], [0, 10, 20], right=False, include_lowest=True, labels=False)
    assert same._node == left._node


def test_a_float_column_or_a_float_edge_compares_in_float64_and_infinity_is_an_edge():
    df = frame()
    inf = float("inf")
    got = komira.cut(df["x"], [0, 1.5, inf], labels=["a", "b"])
    x = ColRef("x")
    assert got._node.cases[0][0] == bin_of(x, Lit(0.0), Lit(1.5), "gt", "le")
    assert got._node.cases[1][0] == bin_of(x, Lit(1.5), Lit(inf), "gt", "le")
    by_int = komira.cut(df["a"], [0, 1.5, 3], labels=False)
    assert by_int._node.cases[0][0] == bin_of(Cast(ColRef("a"), "float64"), Lit(0.0), Lit(1.5), "gt", "le")
    narrow = komira.cut(df["n"], [0, 10], labels=False)
    assert narrow._node.cases[0][0] == bin_of(Cast(ColRef("n"), "int64"), Lit(0), Lit(10), "gt", "le")
    assert narrow.dtype == "int64"


def test_precision_and_ordered_change_nothing():
    df = frame()
    plain = komira.cut(df["a"], [0, 1], labels=False)
    assert komira.cut(df["a"], [0, 1], labels=False, precision=1, ordered=False)._node == plain._node


def test_cut_refuses_by_name():
    df = frame()
    a = df["a"]
    refuses(
        lambda: komira.cut(a, 4, labels=False),
        UnsupportedOperation,
        "cut(bins=4) finds the edges from the column's least and greatest values, which needs a query: "
        "pass the edges as a list",
    )
    refuses(
        lambda: komira.cut(a, [0, 1]),
        UnsupportedOperation,
        "cut(labels=None) labels each bin with a pandas Interval, which komira has no type for: "
        "pass labels=[...] or labels=False",
    )
    refuses(
        lambda: komira.cut(a, [0, 1], labels=False, retbins=True),
        UnsupportedOperation,
        "cut(retbins=True) returns the edges beside the Series: leave retbins=False",
    )
    refuses(
        lambda: komira.cut(a, [0, 1], labels=False, duplicates="drop"),
        UnsupportedOperation,
        "cut(duplicates='drop') is not supported: pass edges that differ",
    )
    refuses(lambda: komira.cut(a, [0, 5, 5], labels=False), ValueError, "bins must increase monotonically.")
    refuses(lambda: komira.cut(a, [3, 1], labels=False), ValueError, "bins must increase monotonically.")
    refuses(
        lambda: komira.cut(a, [0, 1, 2], labels=["x"]),
        ValueError,
        "Bin labels must be one fewer than the number of bin edges",
    )
    refuses(
        lambda: komira.cut(a, [0, 1, 2], labels=["x", 1]),
        TypeError,
        "cut() takes labels as a list of str, or False",
    )
    refuses(
        lambda: komira.cut(df["s"], [0, 1], labels=False),
        UnsupportedOperation,
        "cut() needs a numeric column, and the column 's' is string",
    )
    refuses(
        lambda: komira.cut(df["u"], [0, 1], labels=False),
        UnsupportedOperation,
        "cut() of the uint64 column 'u' is not supported: it compares in int64, which holds no value "
        "above 2**63 - 1; cast the column to float64 or a smaller integer type",
    )
    refuses(
        lambda: komira.cut(a, list(range(257)), labels=False),
        UnsupportedOperation,
        "cut() of 256 bins is not supported: the plan's CASE takes at most 255",
    )
    assert len(komira.cut(a, list(range(256)), labels=False)._node.cases) == 255


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("cut: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)
