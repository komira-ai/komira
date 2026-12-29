"""komira.pl's `forward_fill`, `backward_fill`, `interpolate` and
`fill_null(strategy=...)` as plans, with no library.

Frames are scans of a stand-in session as in test_pl_shift.py. Checked:

- `forward_fill` is a COUNT window over the rows up to the current one (layer
  one) and a FIRST_VALUE window of the column over the partition of that
  count (layer two): two PROJECTs, the second naming the first's column as
  its partition key; `backward_fill` counts the rows from the current one and
  reads LAST_VALUE; `fill_null(strategy="forward")` and `"backward"` build the
  same plans; `over("g")` partitions both layers by g first; an int32 or
  float32 column is read through int64 or float64 and cast back;
- `interpolate` is ROW_NUMBER and two COUNT windows (layer one), then the
  nearest value and row number on each side (layer two), over the column as
  Float64, and a CASE of the line between them; Float32 is cast back;
- each refusal raises its class with its full message.

The test loads no library and is of the `pl/` family (python/tests/BUCK).

    test_pl_fill.py
"""

import os
import sys
import tempfile

import pyarrow as pa

import komira.pl as kpl
from komira import Session, UnsupportedOperation
from komira._ops import (
    Arith,
    Cast,
    ColRef,
    Compare,
    Field,
    Frame,
    Lit,
    Project,
    Scan,
    Sort,
    SortKey,
    Unary,
    When,
    WindowExpr,
)
from komira._plan._wire import arrow_id, field, pb

# Never opened: the stand-in answers its schema.
PATH = os.path.join(tempfile.gettempdir(), "fill_left.parquet")
TYPES = [
    ("id", "int64"),
    ("x", "int64"),
    ("y", "float64"),
    ("g", "string"),
    ("flag", "bool"),
    ("i32", "int32"),
    ("f32", "float32"),
    ("u16", "uint16"),
]
T = Scan(PATH, "parquet", tuple(Field(n, t) for n, t in TYPES))
ALL = tuple((n, ColRef(n)) for n, _ in TYPES)
ID_ORDER = (SortKey("id", False, True),)
NOT_SORTED = (
    "with_columns: {what} reads the rows in order, and a plan promises no row order unless it is "
    "sorted; sort(...) the frame first, or give the order with .over(..., order_by=...)"
)


class StandIn(Session):
    """A session with no library: the schema from TYPES, plans recorded."""

    def __init__(self):
        self.ran = []

    def _parquet_schema(self, path):
        fields = [field(n, arrow_id(t), True) for n, t in TYPES]
        return pb.WireSchema(fields=fields).SerializeToString()

    def _plan_stream(self, plan, progress=None):
        self.ran.append(plan)
        return "result"

    def close(self):
        pass


SESSION = StandIn()


def frame():
    return kpl.scan_parquet(PATH, session=SESSION)


def raised(call):
    try:
        call()
    except BaseException as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refused(call, cls, message):
    e = raised(call)
    assert type(e) is cls, (type(e), e)
    assert str(e) == message, str(e)


def c(name):
    return ColRef(name)


def extend(plan, items):
    """A PROJECT of every column of `plan`, then the `items` (name, node)."""
    return Project(plan, tuple((n, c(n)) for n in plan.columns) + tuple(items))


def win(i):
    return f"__komira_win_{i}"


def arg(i):
    return f"__komira_arg_{i}"


def sorted_with(wins, out, pre=()):
    """The frame sorted by id with the column `r` = `out` over the windows
    `wins` (and the argument columns `pre` under them)."""
    base = extend(T, pre) if pre else T
    return Sort(Project(extend(base, wins), ALL + (("r", out),)), ID_ORDER)

RUNNING = Frame("rows", "unbounded_preceding", "current_row")
TO_END = Frame("rows", "current_row", "unbounded_following")
WHOLE = Frame("rows", "unbounded_preceding", "unbounded_following")


def run(expr, over=None):
    lf = frame().sort("id").with_columns((expr if over is None else expr.over(over)).alias("r"))
    return lf._plan


def filled(column, func, count_frame, out, partition=(), pre=()):
    """The expected plan of a fill: the argument columns `pre`, the COUNT
    window (layer one), then the window `func` over the partition of its count
    (layer two), sorted by id with `out` as r."""
    base = extend(T, pre) if pre else T
    counted = extend(base, [(win(len(pre)), WindowExpr("count", column, 0, partition, ID_ORDER, count_frame))])
    value = WindowExpr(func, column, 0, partition + (win(len(pre)),), ID_ORDER, WHOLE)
    name = win(len(pre) + 1)
    return Sort(Project(extend(counted, [(name, value)]), ALL + (("r", out(name)),)), ID_ORDER)


def test_forward_fill_counts_then_reads_the_first_value_of_each_count():
    want = filled("x", "first_value", RUNNING, c)
    assert run(kpl.col("x").forward_fill()) == want
    assert run(kpl.col("x").fill_null(strategy="forward")) == want


def test_backward_fill_counts_from_the_row_then_reads_the_last_value():
    want = filled("g", "last_value", TO_END, c)
    assert run(kpl.col("g").backward_fill()) == want
    assert run(kpl.col("g").fill_null(strategy="backward")) == want


def test_fill_over_a_key_partitions_both_layers_by_it():
    want = filled("y", "first_value", RUNNING, c, partition=("g",))
    assert run(kpl.col("y").forward_fill(), over="g") == want


def test_fill_of_a_narrow_column_reads_a_wide_one_and_casts_back():
    pre = ((arg(0), Cast(c("i32"), "int64")),)
    want = filled(arg(0), "first_value", RUNNING, lambda n: Cast(c(n), "int32"), pre=pre)
    assert run(kpl.col("i32").forward_fill()) == want
    lf = frame().sort("id").with_columns(kpl.col("f32").forward_fill().alias("r"))
    assert lf.schema["r"] == pa.float32()


def test_interpolate_builds_the_line_between_the_nearest_values():
    rn, gf, gb = win(0), win(1), win(2)
    layer1 = extend(
        T,
        [
            (rn, WindowExpr("row_number", None, 0, (), ID_ORDER)),
            (gf, WindowExpr("count", "y", 0, (), ID_ORDER, RUNNING)),
            (gb, WindowExpr("count", "y", 0, (), ID_ORDER, TO_END)),
        ],
    )
    names = [win(3), win(4), win(5), win(6)]
    layer2 = extend(
        layer1,
        [
            (names[0], WindowExpr("max", "y", 0, (gf,))),
            (names[1], WindowExpr("min", rn, 0, (gf,))),
            (names[2], WindowExpr("max", "y", 0, (gb,))),
            (names[3], WindowExpr("max", rn, 0, (gb,))),
        ],
    )
    last, last_row, nxt, nxt_row = (c(n) for n in names)

    def span(top, bottom):
        return Cast(Arith("sub", top, bottom), "float64")

    line = Arith(
        "add",
        last,
        Arith("div", Arith("mul", Arith("sub", nxt, last), span(c(rn), last_row)), span(nxt_row, last_row)),
    )
    out = When(
        (
            (Unary("is_not_null", c("y")), c("y")),
            (Compare("eq", c(gf), Lit(0)), Lit(None)),
            (Compare("eq", c(gb), Lit(0)), Lit(None)),
        ),
        line,
    )
    assert run(kpl.col("y").interpolate()) == Sort(Project(layer2, ALL + (("r", out),)), ID_ORDER)
    assert run(kpl.col("y").interpolate(method="linear")) == run(kpl.col("y").interpolate())


def test_interpolate_types():
    for column, dtype in (("x", pa.float64()), ("i32", pa.float64()), ("y", pa.float64()), ("f32", pa.float32())):
        lf = frame().sort("id").with_columns(kpl.col(column).interpolate().alias("r"))
        assert lf.schema["r"] == dtype, column


def test_fill_refusals():
    refused(
        lambda: kpl.col("x").forward_fill(limit=1),
        UnsupportedOperation,
        "forward_fill: limit= is not supported; every null is filled",
    )
    refused(
        lambda: kpl.col("x").backward_fill(limit=1),
        UnsupportedOperation,
        "backward_fill: limit= is not supported; every null is filled",
    )
    refused(
        lambda: kpl.col("x").fill_null(strategy="forward", limit=2),
        UnsupportedOperation,
        "fill_null: limit= is not supported; every null is filled",
    )
    for how in ("min", "max", "mean", "zero", "one"):
        refused(
            lambda how=how: kpl.col("x").fill_null(strategy=how),
            UnsupportedOperation,
            f"fill_null: strategy={how!r} is not supported; 'forward' and 'backward' are, "
            "or fill with a value: fill_null(value)",
        )
    refused(
        lambda: kpl.col("x").fill_null(strategy="sideways"),
        ValueError,
        "fill_null: strategy must be one of 'forward', 'backward', 'min', 'max', 'mean', "
        "'zero' or 'one', not 'sideways'",
    )
    refused(
        lambda: kpl.col("x").fill_null(0, strategy="forward"),
        ValueError,
        "cannot specify both 'value' and 'strategy'.",
    )
    refused(lambda: kpl.col("x").fill_null(), TypeError, "fill_null needs a value")
    refused(
        lambda: kpl.col("x").interpolate(method="nearest"),
        UnsupportedOperation,
        "interpolate: method='nearest' is not supported; only method='linear' is",
    )
    refused(
        lambda: kpl.col("x").interpolate(method="cubic"),
        ValueError,
        "interpolate: method must be 'linear' or 'nearest', not 'cubic'",
    )


def test_fill_of_an_unsorted_frame_and_of_other_types_is_refused():
    for name in ("forward_fill", "backward_fill", "interpolate"):
        refused(
            lambda name=name: frame().with_columns(getattr(kpl.col("x"), name)()),
            UnsupportedOperation,
            NOT_SORTED.format(what=f"{name}()"),
        )
    refused(
        lambda: frame().sort("id").with_columns(kpl.col("u16").forward_fill()),
        UnsupportedOperation,
        "with_columns: forward_fill of a column of type uint16 is not supported yet; "
        "cast it to int64, float64 or string",
    )
    refused(
        lambda: frame().sort("id").with_columns(kpl.col("g").interpolate()),
        UnsupportedOperation,
        "with_columns: interpolate of a column of type string is not supported yet; cast it to int64 or float64",
    )


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("pl fill: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)
