"""komira.pl's forward_fill, backward_fill, fill_null strategies, interpolate
and LazyFrame.pivot held to committed answers of the pinned DuckDB
(`polars_frame_verbs_duckdb_test`, CPython 3.13, the real libkomira).

Each `pl_<case>` of src/tests/conformance/komira_frame_verbs_conformance has a komira.pl program written
here, which reads `<lib-dir>/frame_verbs/tables/<table>.parquet` and whose
result must equal `<lib-dir>/frame_verbs/answers/<case>.tsv`:

- the header is the result's column names, in order, and the rows are in the
  answer's order (a program with no sort of its own is compared after both
  sides are put in the order of their first column);
- a cell is read by the Arrow type of the result's column: integers, floats
  (`inf`, `-inf`, `nan`, `-nan`), `true` and `false`, strings, and ISO dates;
  an empty field is NULL;
- floats are equal to a relative 1e-12, NaN equals NaN, and -0.0 equals 0.0;
- each result column also has the Arrow type the program is meant to give;
- every case of a test runs even when an earlier one fails, and the test then
  fails naming each failing case and why;
- the refusals of these verbs are checked by exact exception type and full
  message;
- the comparator is itself checked on plain lists.

    test_polars_frame_verbs_duckdb.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` and `<dir>/frame_verbs/`
is that package's `:data` (`--runtime-dir`, which the rule passes, is not read).
"""

import collections
import datetime
import math
import os
import sys

import komira
import komira.pl as kpl
from komira import _native
from komira.pl import col

# ---- the comparator ----------------------------------------------------------
# An answer is (column names, rows as tuples).


def normalize_type(arrow_type):
    name = str(arrow_type)
    return "string" if name == "large_string" else name


def parse_cell(text, arrow_type):
    """One TSV field as the value of a column of `arrow_type`: an empty field is
    None."""
    if text == "":
        return None
    kind = normalize_type(arrow_type)
    if kind.startswith("int") or kind.startswith("uint"):
        return int(text)
    if kind in ("double", "float"):
        return {"inf": math.inf, "-inf": -math.inf, "nan": math.nan, "-nan": math.nan}.get(text) or float(text)
    if kind == "bool":
        assert text in ("true", "false"), "not a boolean: {!r}".format(text)
        return text == "true"
    if kind == "string":
        return text
    if kind.startswith("date32"):
        return datetime.date.fromisoformat(text)
    raise AssertionError("no reader for the type {}".format(kind))


def parse_tsv(text, types):
    """(column names, rows) of a TSV answer whose columns have `types`."""
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    names = lines[0].split("\t")
    assert len(names) == len(types), "{} columns in the answer, {} in the result".format(len(names), len(types))
    rows = []
    for line in lines[1:]:
        fields = line.split("\t")
        assert len(fields) == len(types), "a row of {} fields: {!r}".format(len(fields), line)
        rows.append(tuple(parse_cell(f, t) for f, t in zip(fields, types)))
    return names, rows


def answer_of(table):
    columns = [c.to_pylist() for c in table.columns]
    return list(table.column_names), list(zip(*columns)) if columns and len(table) else []


def cell_equal(a, b):
    if a is None or b is None:
        return a is None and b is None
    if isinstance(a, float) or isinstance(b, float):
        if not (isinstance(a, float) and isinstance(b, float)):
            return False
        if math.isnan(a) or math.isnan(b):
            return math.isnan(a) and math.isnan(b)
        if math.isinf(a) or math.isinf(b):
            return a == b
        return math.isclose(a, b, rel_tol=1e-12, abs_tol=0.0)
    return type(a) is type(b) and a == b


def row_equal(a, b):
    return len(a) == len(b) and all(cell_equal(x, y) for x, y in zip(a, b))


def first_cell_key(row):
    return (row[0] is not None, row[0])


def differences(got, want, ordered=True):
    """None when the two answers are equal, else the first difference as text.
    With `ordered` False the rows are first put in the order of their first
    column."""
    (got_names, got_rows), (want_names, want_rows) = got, want
    if got_names != want_names:
        return "column names differ: {} != {}".format(got_names, want_names)
    if len(got_rows) != len(want_rows):
        return "{} rows, expected {}".format(len(got_rows), len(want_rows))
    if not ordered:
        got_rows = sorted(got_rows, key=first_cell_key)
        want_rows = sorted(want_rows, key=first_cell_key)
    for i, (g, w) in enumerate(zip(got_rows, want_rows)):
        if not row_equal(g, w):
            return "row {} is {}, expected {}".format(i, g, w)
    return None


# ---- the two sides -----------------------------------------------------------


class Data:
    """The corpus directory `frame_verbs/` and the session reading it."""

    def __init__(self, root, session):
        self.root = root
        self.session = session

    def scan(self, table):
        path = os.path.join(self.root, "tables", table + ".parquet")
        return kpl.scan_parquet(path, session=self.session)

    def answer(self, case):
        with open(os.path.join(self.root, "answers", case + ".tsv"), encoding="utf-8") as f:
            return f.read()


Case = collections.namedtuple("Case", "name table program types ordered", defaults=(True,))

# The cases that failed, each with why: every case runs, and main() fails
# with the whole list at the end, so one run names every failing case.
FAILED = []


def run_case(data, case):
    """Runs `case`'s program over its table and checks the column types and
    the answer; the reason it fails as text, or None."""
    result = case.program(data.scan(case.table)).collect().to_arrow()
    got_types = {n: normalize_type(t) for n, t in zip(result.column_names, result.schema.types)}
    if got_types != case.types:
        return "column types are {}, expected {}".format(got_types, case.types)
    want = parse_tsv(data.answer(case.name), list(result.schema.types))
    found = differences(answer_of(result), want, case.ordered)
    return None if found is None else "komira's answer is not DuckDB's ({})".format(found)


def run_cases(data, cases):
    for case in cases:
        try:
            found = run_case(data, case)
        except (AssertionError, komira.KomiraError) as e:
            found = "{}: {}".format(type(e).__name__, e)
        if found is not None:
            FAILED.append("{}: {}".format(case.name, found))


def expect_refusal(exc_type, message, build):
    """`build()` raises exactly `exc_type` with exactly `message`; the failure
    as text, or None."""
    try:
        build()
    except Exception as e:  # noqa: BLE001 - the kind and text are what is checked
        if type(e) is not exc_type:
            return "raised {}: {}, expected {}".format(type(e).__name__, e, exc_type.__name__)
        if str(e) != message:
            return "{} says {!r}, expected {!r}".format(type(e).__name__, str(e), message)
        return None
    return "raised nothing, expected {}".format(exc_type.__name__)


# ---- the cases ---------------------------------------------------------------

SEQ = {"id": "int64", "v": "double", "n": "int64", "s": "string"}


def filled(strategy):
    """The select of forward_fill or backward_fill of v, n and s, and of
    fill_null with the same strategy of v."""
    verb = strategy + "_fill"
    return lambda lf: lf.sort("id").select(
        "id",
        getattr(col("v"), verb)(),
        getattr(col("n"), verb)(),
        getattr(col("s"), verb)(),
        col("v").fill_null(strategy=strategy).alias("fs" if strategy == "forward" else "bs"),
    )


def fill_over(lf):
    return lf.sort("id").select(
        "id",
        col("n").forward_fill().over("k", order_by="id").alias("f"),
        col("n").backward_fill().over("k", order_by="id").alias("b"),
    )


def fill_over_unsorted(lf):
    return lf.select(
        "id",
        col("n").forward_fill().over("k", order_by="id").alias("f"),
        col("n").backward_fill().over("k", order_by="id").alias("b"),
    )


def fill_empty(lf):
    return lf.filter(col("id") < 0).sort("id").select(
        "id",
        col("v").forward_fill().alias("f"),
        col("v").backward_fill().alias("b"),
        col("v").interpolate().alias("i"),
    )


FORWARD = [
    Case(
        "pl_forward_fill",
        "seq",
        filled("forward"),
        {"id": "int64", "v": "double", "n": "int64", "s": "string", "fs": "double"},
    ),
]
BACKWARD = [
    Case(
        "pl_backward_fill",
        "seq",
        filled("backward"),
        {"id": "int64", "v": "double", "n": "int64", "s": "string", "bs": "double"},
    ),
]
OVER_TYPES = {"id": "int64", "f": "int64", "b": "int64"}
OVER = [
    Case("pl_fill_over", "seq", fill_over, OVER_TYPES),
    Case("pl_fill_over", "seq", fill_over_unsorted, OVER_TYPES, False),
]
INTERPOLATE = [
    Case(
        "pl_interpolate",
        "seq",
        lambda lf: lf.sort("id").select("id", col("v").interpolate()),
        {"id": "int64", "v": "double"},
    ),
    Case(
        "pl_interpolate_int",
        "seq",
        lambda lf: lf.sort("id").select("id", col("n").interpolate()),
        {"id": "int64", "n": "double"},
    ),
]
EMPTY = [
    Case("pl_fill_empty", "seq", fill_empty, {"id": "int64", "f": "double", "b": "double", "i": "double"}),
]

ON_COLUMNS = ["ink", "pen", "cap", "zzz"]


def pivoted(aggregate_function, values="amount", prefilter=None):
    def program(lf):
        if prefilter is not None:
            lf = lf.filter(prefilter)
        return lf.pivot(
            "product",
            on_columns=ON_COLUMNS,
            index="region",
            values=values,
            aggregate_function=aggregate_function,
        ).sort("region", nulls_last=True)

    return program


def pivot_types(cell, columns=ON_COLUMNS):
    types = {"region": "string"}
    types.update({c: cell for c in columns})
    return types


TWO_VALUES = {"region": "string"}
TWO_VALUES.update({"amount_" + p: "int64" for p in ON_COLUMNS})
TWO_VALUES.update({"price_" + p: "double" for p in ON_COLUMNS})

PIVOT = [
    Case("pl_pivot_sum", "sales", pivoted("sum"), pivot_types("int64")),
    Case("pl_pivot_mean", "sales", pivoted("mean"), pivot_types("double")),
    Case("pl_pivot_min", "sales", pivoted("min"), pivot_types("int64")),
    Case("pl_pivot_max", "sales", pivoted("max"), pivot_types("int64")),
    Case("pl_pivot_len", "sales", pivoted("len"), pivot_types("int64")),
]
PIVOT_VALUES = [
    Case("pl_pivot_two_values", "sales", pivoted("sum", ["amount", "price"]), TWO_VALUES),
]
PIVOT_EMPTY = [
    Case(
        "pl_pivot_empty",
        "sales",
        pivoted("sum", prefilter=col("region") == "none"),
        pivot_types("int64"),
    ),
]


# ---- the tests ---------------------------------------------------------------


def test_forward_fill_carries_the_last_value_down_in_sort_order(data):
    run_cases(data, FORWARD)


def test_backward_fill_carries_the_next_value_up_in_sort_order(data):
    run_cases(data, BACKWARD)


def test_fill_null_with_a_strategy_is_the_fill_in_that_direction(data):
    # The `fs` column of the forward case and the `bs` column of the backward
    # case are fill_null(strategy=...) of v: each equals its fill's own `v`.
    for strategy in ("forward", "backward"):
        verb = strategy + "_fill"
        frame = data.scan("seq").sort("id")
        got = frame.select(
            getattr(col("v"), verb)().alias("a"), col("v").fill_null(strategy=strategy).alias("b")
        ).collect().to_arrow()
        a, b = got.column("a").to_pylist(), got.column("b").to_pylist()
        if not all(cell_equal(x, y) for x, y in zip(a, b)) or len(a) != len(b):
            FAILED.append("fill_null(strategy={!r}) is {}, {} is {}".format(strategy, b, verb, a))


def test_fills_inside_over_fill_each_partition_on_its_own(data):
    run_cases(data, OVER)


def test_interpolate_draws_a_line_between_values_and_leaves_the_ends_null(data):
    run_cases(data, INTERPOLATE)


def test_fills_and_interpolate_of_no_rows_give_no_rows(data):
    run_cases(data, EMPTY)


def test_pivot_with_listed_values_gives_a_column_per_value_in_order(data):
    run_cases(data, PIVOT)


def test_pivot_of_two_value_columns_names_each_value_then_on_value(data):
    run_cases(data, PIVOT_VALUES)


def test_pivot_of_no_rows_gives_no_rows_and_every_listed_column(data):
    run_cases(data, PIVOT_EMPTY)


NOT_SORTED = (
    "{verb}: {what} reads the rows in order, and a plan promises no row order unless it is "
    "sorted; sort(...) the frame first, or give the order with .over(..., order_by=...)"
)
LIMIT = "{}: limit= is not supported; every null is filled"
PIVOT_NAMES = "name one of 'len', 'max', 'mean', 'min', 'sum'"
Unsupported = komira.UnsupportedOperation


def refusals(data):
    """(name, exception type, message, program) of each refused call."""
    seq = data.scan("seq")
    sales = data.scan("sales")
    sorted_seq = seq.sort("id")

    def pivot(**kwargs):
        args = dict(on_columns=ON_COLUMNS, index="region", values="amount", aggregate_function="sum")
        args.update(kwargs)
        return lambda: sales.pivot("product", **args)

    return [
        (
            "forward_fill(limit=1)",
            Unsupported,
            LIMIT.format("forward_fill"),
            lambda: sorted_seq.select(col("v").forward_fill(limit=1)),
        ),
        (
            "backward_fill(limit=1)",
            Unsupported,
            LIMIT.format("backward_fill"),
            lambda: sorted_seq.select(col("v").backward_fill(limit=1)),
        ),
        (
            "fill_null(strategy='mean')",
            Unsupported,
            "fill_null: strategy='mean' is not supported; 'forward' and 'backward' are, "
            "or fill with a value: fill_null(value)",
            lambda: sorted_seq.select(col("v").fill_null(strategy="mean")),
        ),
        (
            "fill_null(strategy='forward', limit=1)",
            Unsupported,
            LIMIT.format("fill_null"),
            lambda: sorted_seq.select(col("v").fill_null(strategy="forward", limit=1)),
        ),
        (
            "fill_null(1, strategy='forward')",
            ValueError,
            "cannot specify both 'value' and 'strategy'.",
            lambda: sorted_seq.select(col("v").fill_null(1, strategy="forward")),
        ),
        (
            "fill_null(strategy='sideways')",
            ValueError,
            "fill_null: strategy must be one of 'forward', 'backward', 'min', 'max', 'mean', "
            "'zero' or 'one', not 'sideways'",
            lambda: sorted_seq.select(col("v").fill_null(strategy="sideways")),
        ),
        (
            "forward_fill of an unsorted frame in select",
            Unsupported,
            NOT_SORTED.format(verb="select", what="forward_fill()"),
            lambda: seq.select(col("v").forward_fill()),
        ),
        (
            "backward_fill of an unsorted frame in with_columns",
            Unsupported,
            NOT_SORTED.format(verb="with_columns", what="backward_fill()"),
            lambda: seq.with_columns(col("v").backward_fill()),
        ),
        (
            "interpolate(method='nearest')",
            Unsupported,
            "interpolate: method='nearest' is not supported; only method='linear' is",
            lambda: sorted_seq.select(col("v").interpolate(method="nearest")),
        ),
        (
            "interpolate(method='cubic')",
            ValueError,
            "interpolate: method must be 'linear' or 'nearest', not 'cubic'",
            lambda: sorted_seq.select(col("v").interpolate(method="cubic")),
        ),
        (
            "pivot(aggregate_function=None)",
            Unsupported,
            "pivot: aggregate_function=None takes a cell's one value and fails at collect when a cell "
            "has two, which a plan cannot check: " + PIVOT_NAMES,
            pivot(aggregate_function=None),
        ),
        (
            "pivot(maintain_order=True)",
            Unsupported,
            "pivot: maintain_order=True keeps the order the index values first appear in, which a plan "
            "does not have: sort(...) the result",
            pivot(maintain_order=True),
        ),
        (
            "pivot(aggregate_function='first')",
            Unsupported,
            "pivot: aggregate_function='first' is not supported; " + PIVOT_NAMES,
            pivot(aggregate_function="first"),
        ),
        (
            "pivot(column_naming='combine')",
            Unsupported,
            "pivot: column_naming='combine' is not supported; 'auto' is",
            pivot(column_naming="combine"),
        ),
    ]


def test_refused_calls_raise_their_exact_error(data):
    for name, exc_type, message, build in refusals(data):
        found = expect_refusal(exc_type, message, lambda: build().collect())
        if found is not None:
            FAILED.append("{}: {}".format(name, found))


# ---- the tests of the comparator, on plain lists -----------------------------

BASE = (["a", "b"], [(1, 2.5), (2, None)])


def test_compare_accepts_equal_answers():
    assert differences(BASE, BASE) is None
    assert differences((BASE[0], list(reversed(BASE[1]))), BASE, ordered=False) is None


def test_compare_refuses_a_different_cell_name_row_count_or_order():
    assert differences((BASE[0], [(1, 2.5), (2, 3.0)]), BASE) == "row 1 is (2, 3.0), expected (2, None)"
    assert differences((["a", "c"], BASE[1]), BASE) == "column names differ: ['a', 'c'] != ['a', 'b']"
    assert differences((BASE[0], BASE[1][:1]), BASE) == "1 rows, expected 2"
    assert differences((BASE[0], list(reversed(BASE[1]))), BASE) == "row 0 is (2, None), expected (1, 2.5)"
    assert differences((BASE[0], [(1, 2), (2, None)]), BASE) == "row 0 is (1, 2), expected (1, 2.5)"


def test_compare_reads_floats_to_a_relative_tolerance_and_nan_and_zero_as_equal():
    assert cell_equal(1.0 + 1e-13, 1.0)
    assert not cell_equal(1.0 + 1e-9, 1.0)
    assert cell_equal(math.nan, math.nan)
    assert not cell_equal(math.nan, 1.0)
    assert cell_equal(-0.0, 0.0)
    assert cell_equal(math.inf, math.inf)
    assert not cell_equal(math.inf, -math.inf)
    assert not cell_equal(None, 0.0)


def test_the_answer_reader_reads_each_type_and_an_empty_field_as_null():
    names, rows = parse_tsv(
        "i\tf\tb\ts\td\n1\t2.5\ttrue\tx\t2026-10-01\n\t\t\t\t\n2\t-inf\tfalse\ty\t2026-10-02\n",
        ["int64", "double", "bool", "string", "date32[day]"],
    )
    assert names == ["i", "f", "b", "s", "d"]
    assert rows[0] == (1, 2.5, True, "x", datetime.date(2026, 10, 1))
    assert rows[1] == (None, None, None, None, None)
    assert rows[2] == (2, -math.inf, False, "y", datetime.date(2026, 10, 2))
    assert math.isnan(parse_cell("-nan", "double")) and math.isnan(parse_cell("nan", "double"))
    assert parse_cell("0", "double") == 0.0
    assert parse_tsv("a\tb\n", ["int64", "string"]) == (["a", "b"], [])


def test_expected_refusals_are_matched_by_exact_type_and_message():
    def boom():
        raise ValueError("bad")

    assert expect_refusal(ValueError, "bad", boom) is None
    assert expect_refusal(ValueError, "worse", boom) == "ValueError says 'bad', expected 'worse'"
    assert expect_refusal(Unsupported, "bad", boom) == "raised ValueError: bad, expected UnsupportedOperation"
    assert expect_refusal(ValueError, "bad", lambda: None) == "raised nothing, expected ValueError"


# ---- main --------------------------------------------------------------------

WITH_DATA = [
    test_forward_fill_carries_the_last_value_down_in_sort_order,
    test_backward_fill_carries_the_next_value_up_in_sort_order,
    test_fill_null_with_a_strategy_is_the_fill_in_that_direction,
    test_fills_inside_over_fill_each_partition_on_its_own,
    test_interpolate_draws_a_line_between_values_and_leaves_the_ends_null,
    test_fills_and_interpolate_of_no_rows_give_no_rows,
    test_pivot_with_listed_values_gives_a_column_per_value_in_order,
    test_pivot_of_two_value_columns_names_each_value_then_on_value,
    test_pivot_of_no_rows_gives_no_rows_and_every_listed_column,
    test_refused_calls_raise_their_exact_error,
]
PURE = [
    test_compare_accepts_equal_answers,
    test_compare_refuses_a_different_cell_name_row_count_or_order,
    test_compare_reads_floats_to_a_relative_tolerance_and_nan_and_zero_as_equal,
    test_the_answer_reader_reads_each_type_and_an_empty_field_as_null,
    test_expected_refusals_are_matched_by_exact_type_and_message,
]


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    for test in PURE:
        test()
        print("pass {}".format(test.__name__))
    # The library is loaded before pyarrow is imported.
    _native.load(os.path.join(lib_dir, "libkomira"))
    with komira.Session() as session:
        data = Data(os.path.join(lib_dir, "frame_verbs"), session)
        for test in WITH_DATA:
            before = len(FAILED)
            test(data)
            if len(FAILED) == before:
                print("pass {}".format(test.__name__))
    assert not FAILED, "{} cases failed:\n".format(len(FAILED)) + "\n".join(FAILED)


if __name__ == "__main__":
    main(sys.argv[1:])
