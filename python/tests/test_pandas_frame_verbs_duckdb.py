"""The pandas-shaped frame verbs held to committed answers of the pinned
DuckDB (`pandas_frame_verbs_duckdb_test`, CPython 3.13, the real
libkomira). Each program below is the pandas-shaped komira program that its
case's SQL means (the second line of
src/tests/conformance/komira_frame_verbs_conformance/cases/<case>.sql says it
too); it runs
on `<lib-dir>/frame_verbs/tables/<table>.parquet` read with
`komira.read_parquet`, and its result must equal
`<lib-dir>/frame_verbs/answers/<case>.tsv`.

- `Series.where`, `Series.mask` and `Series.case_when` over int64, int32,
  float64 and string columns, with a literal, a column or an expression as the
  replacement; a NULL condition is not true; the first condition that holds
  wins; the answer keeps the column's type;
- `Series.between` with each `inclusive`, over ints, floats, dates, and with a
  column as a bound;
- `//` and `%` over ints (floor toward minus infinity, NULL for a zero
  divisor, int32 kept), over floats (inf and NaN for a zero divisor) and with
  the literal on the left;
- `komira.cut` with labels and with `labels=False`, `right=False` and
  `include_lowest=True`;
- `Series.ffill`, `Series.bfill` and `Series.interpolate` over a sorted frame,
  an all-NULL column, a descending sort and no rows;
- `DataFrame.pivot_table` with each aggregate, `fill_value`, two index keys and
  no rows; `DataFrame.pivot`; `komira.crosstab`;
- the Arrow type of each answer column where it is fixed (int32 stays int32,
  interpolate gives float64, labels are strings, codes and counts are int64);
- every refusal of these verbs, by exact exception type and full message;
- the comparator is itself checked on plain lists: it refuses answers that
  differ in one cell, in a column name, in a type and in a row count;
- every case of a test runs even when an earlier one fails, and the test then
  fails naming each failing case and its first difference.

    test_pandas_frame_verbs_duckdb.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` (`--runtime-dir`, which the
rule passes, is not read), and `<dir>/frame_verbs/` is that package's `:data`.
"""

import csv
import datetime
import math
import os
import sys

import komira
import komira._pivot
from komira import _native

DATA = {"dir": ""}

INF = float("inf")


# ---- the comparator ----------------------------------------------------------


def parse_cell(text, arrow_type):
    """The value of one answer field of the Arrow type `arrow_type`; an empty
    field is NULL."""
    import pyarrow as pa

    if text == "":
        return None
    if pa.types.is_integer(arrow_type):
        return int(text)
    if pa.types.is_floating(arrow_type):
        return float(text)
    if pa.types.is_boolean(arrow_type):
        if text not in ("true", "false"):
            raise ValueError("not a boolean: {!r}".format(text))
        return text == "true"
    if pa.types.is_string(arrow_type) or pa.types.is_large_string(arrow_type):
        return text
    if pa.types.is_date32(arrow_type):
        return datetime.date.fromisoformat(text)
    raise ValueError("an answer column of type {} is not parsed".format(arrow_type))


def same_value(left, right):
    """Equal values: floats to a relative 1e-12, NaN with NaN, -0.0 with 0.0."""
    if left is None or right is None:
        return left is None and right is None
    if isinstance(left, float) or isinstance(right, float):
        if not (isinstance(left, float) and isinstance(right, float)):
            return False
        if math.isnan(left) or math.isnan(right):
            return math.isnan(left) and math.isnan(right)
        return left == right or math.isclose(left, right, rel_tol=1e-12, abs_tol=0.0)
    return type(left) is type(right) and left == right


def read_answer(path):
    """The header and the rows (lists of text fields) of an answer file."""
    with open(path, newline="", encoding="utf-8") as f:
        rows = list(csv.reader(f, delimiter="\t", quotechar='"'))
    return rows[0], rows[1:]


def first_difference(table, header, rows):
    """None when `table` (a pyarrow Table) equals the answer given by its
    `header` and its `rows` of text fields, else the first difference."""
    names = list(table.column_names)
    if names != list(header):
        return "columns {} where the answer has {}".format(names, list(header))
    if table.num_rows != len(rows):
        return "{} rows where the answer has {}".format(table.num_rows, len(rows))
    columns = [table.column(i).to_pylist() for i in range(len(names))]
    for r, row in enumerate(rows):
        if len(row) != len(names):
            return "answer row {} has {} fields for {} columns".format(r, len(row), len(names))
        for c, name in enumerate(names):
            want = parse_cell(row[c], table.schema.field(c).type)
            if not same_value(columns[c][r], want):
                return "row {} column {!r}: got {!r}, the answer has {!r}".format(r, name, columns[c][r], want)
    return None


def check_types(table, types):
    """None when each column of `types` (name -> Arrow type name) has that
    type in `table`, else the first difference."""
    for name, want in types.items():
        got = str(table.schema.field(name).type)
        got = "string" if got == "large_string" else got
        if got != want:
            return "column {!r} has type {}, expected {}".format(name, got, want)
    return None


# ---- the programs ------------------------------------------------------------


def table(name):
    return komira.read_parquet(os.path.join(DATA["dir"], "tables", name + ".parquet"))


def where_int():
    df = table("num")
    return df.assign(a=df["a"].where(df["a"] > 0))[["id", "a"]].sort_values("id")


def where_float():
    df = table("num")
    return df.assign(x=df["x"].where(df["x"] >= 1.5, -1.0))[["id", "x"]].sort_values("id")


def where_string():
    df = table("num")
    return df.assign(s=df["s"].where(df["s"] != "p", "z"))[["id", "s"]].sort_values("id")


def where_int32():
    df = table("num")
    return df.assign(c=df["c"].where(df["c"] != 7, 0))[["id", "c"]].sort_values("id")


def where_other_series():
    df = table("num")
    return df.assign(a=df["a"].where(df["b"] > 0, df["b"]))[["id", "a"]].sort_values("id")


def where_empty():
    df = table("num")
    df = df[df["id"] < 0]
    return df.assign(a=df["a"].where(df["a"] > 0))[["id", "a"]].sort_values("id")


def mask_int():
    df = table("num")
    return df.assign(a=df["a"].mask(df["a"] < 0))[["id", "a"]].sort_values("id")


def mask_string():
    df = table("num")
    return df.assign(s=df["s"].mask(df["s"] == "q", "other"))[["id", "s"]].sort_values("id")


def mask_float_series():
    df = table("num")
    return df.assign(x=df["x"].mask(df["x"] > 5.0, df["x"] - 5.0))[["id", "x"]].sort_values("id")


def mask_empty():
    df = table("num")
    df = df[df["id"] < 0]
    return df.assign(a=df["a"].mask(df["a"] < 0))[["id", "a"]].sort_values("id")


def case_when_int():
    df = table("num")
    a = df["a"]
    return df.assign(a=a.case_when([(a < 0, -1), (a == 0, 100)]))[["id", "a"]].sort_values("id")


def case_when_first_match():
    df = table("num")
    a = df["a"]
    return df.assign(a=a.case_when([(a > 0, 1), (a > 5, 2)]))[["id", "a"]].sort_values("id")


def case_when_series():
    df = table("num")
    x = df["x"]
    return df.assign(x=x.case_when([(x.isna(), 0.0), (x < 0, x * -1.0)]))[["id", "x"]].sort_values("id")


def case_when_string():
    df = table("num")
    s = df["s"]
    return df.assign(s=s.case_when([(df["a"] > 5, "big"), (s.isna(), "none")]))[["id", "s"]].sort_values("id")


def case_when_empty():
    df = table("num")
    df = df[df["id"] < 0]
    a = df["a"]
    return df.assign(a=a.case_when([(a < 0, -1), (a == 0, 100)]))[["id", "a"]].sort_values("id")


def between_both():
    df = table("num")
    return df.assign(a=df["a"].between(-7, 5))[["id", "a"]].sort_values("id")


def between_neither():
    df = table("num")
    return df.assign(a=df["a"].between(-7, 5, inclusive="neither"))[["id", "a"]].sort_values("id")


def between_left():
    df = table("num")
    return df.assign(a=df["a"].between(-7, 5, inclusive="left"))[["id", "a"]].sort_values("id")


def between_right():
    df = table("num")
    return df.assign(a=df["a"].between(-7, 5, inclusive="right"))[["id", "a"]].sort_values("id")


def between_float():
    df = table("num")
    return df.assign(x=df["x"].between(0.0, 5.0))[["id", "x"]].sort_values("id")


def between_series_bounds():
    df = table("num")
    return df.assign(a=df["a"].between(df["b"], 6))[["id", "a"]].sort_values("id")


def between_dates():
    df = table("days")
    return df[df["d"].between(datetime.date(2026, 9, 3), datetime.date(2026, 9, 7))][["id", "d"]].sort_values("id")


def between_empty():
    df = table("num")
    df = df[df["id"] < 0]
    return df.assign(a=df["a"].between(-7, 5))[["id", "a"]].sort_values("id")


def floordiv_int():
    df = table("num")
    return df.assign(q=df["a"] // df["b"])[["id", "q"]].sort_values("id")


def mod_int():
    df = table("num")
    return df.assign(r=df["a"] % df["b"])[["id", "r"]].sort_values("id")


def floordiv_mod_literal():
    df = table("num")
    a, c = df["a"], df["c"]
    return df.assign(q2=a // 2, qm2=a // -2, r2=a % 2, rm2=a % -2, cq=c // 2, cr=c % -3)[
        ["id", "q2", "qm2", "r2", "rm2", "cq", "cr"]
    ].sort_values("id")


def floordiv_mod_reflected():
    df = table("num")
    return df.assign(q=100 // df["a"], r=100 % df["a"])[["id", "q", "r"]].sort_values("id")


def floordiv_mod_float():
    df = table("num")
    x = df["x"]
    return df.assign(q2=x // 2.0, qm2=x // -2.0, r2=x % 2.0, rm2=x % -2.0, q0=x // 0.0, r0=x % 0.0)[
        ["id", "q2", "qm2", "r2", "rm2", "q0", "r0"]
    ].sort_values("id")


def floordiv_mod_empty():
    df = table("num")
    df = df[df["id"] < 0]
    return df.assign(q=df["a"] // df["b"], r=df["a"] % df["b"])[["id", "q", "r"]].sort_values("id")


def cut_labels():
    df = table("num")
    return df.assign(x=komira.cut(df["x"], [-INF, 0, 5, INF], labels=["neg", "low", "high"]))[["id", "x"]].sort_values(
        "id"
    )


def cut_int():
    df = table("num")
    return df.assign(a=komira.cut(df["a"], [-10, 0, 10], labels=["neg", "pos"]))[["id", "a"]].sort_values("id")


def cut_right_false():
    df = table("num")
    return df.assign(x=komira.cut(df["x"], [0, 5, 10], right=False, labels=["a", "b"]))[["id", "x"]].sort_values("id")


def cut_codes():
    df = table("num")
    return df.assign(x=komira.cut(df["x"], [0, 5, 10], labels=False))[["id", "x"]].sort_values("id")


def cut_include_lowest():
    df = table("num")
    return df.assign(x=komira.cut(df["x"], [0, 5, 10], labels=False, include_lowest=True))[["id", "x"]].sort_values(
        "id"
    )


def cut_empty():
    df = table("num")
    df = df[df["id"] < 0]
    return df.assign(x=komira.cut(df["x"], [0, 5, 10], labels=False))[["id", "x"]].sort_values("id")


def ffill():
    s = table("seq").sort_values("id")
    return s.assign(v=s["v"].ffill(), n=s["n"].ffill(), s=s["s"].ffill())[["id", "v", "n", "s"]]


def bfill():
    s = table("seq").sort_values("id")
    return s.assign(v=s["v"].bfill(), n=s["n"].bfill(), s=s["s"].bfill())[["id", "v", "n", "s"]]


def ffill_descending():
    s = table("seq").sort_values("id", ascending=False)
    return s.assign(f=s["v"].ffill(), b=s["v"].bfill())[["id", "f", "b"]].sort_values("id")


def fill_all_null():
    df = table("seq")
    s = df[df["id"].isin([3, 4, 6])].sort_values("id")
    return s.assign(f=s["v"].ffill(), b=s["v"].bfill(), i=s["v"].interpolate())[["id", "f", "b", "i"]]


def fill_empty():
    df = table("seq")
    s = df[df["id"] < 0].sort_values("id")
    return s.assign(f=s["v"].ffill(), b=s["v"].bfill(), i=s["v"].interpolate())[["id", "f", "b", "i"]]


def interpolate_float():
    s = table("seq").sort_values("id")
    return s.assign(v=s["v"].interpolate())[["id", "v"]]


def interpolate_int():
    s = table("seq").sort_values("id")
    return s.assign(n=s["n"].interpolate())[["id", "n"]]


def pivot_table_sum():
    return table("sales").pivot_table(index="region", columns="product", values="amount", aggfunc="sum")


def pivot_table_float():
    return table("sales").pivot_table(index="region", columns="product", values="price", aggfunc="sum")


def pivot_table_count():
    return table("sales").pivot_table(index="region", columns="product", values="amount", aggfunc="count")


def pivot_table_len():
    return table("sales").pivot_table(index="region", columns="product", values="amount", aggfunc=len)


def pivot_table_mean():
    return table("sales").pivot_table(index="region", columns="product", values="amount", aggfunc="mean")


def pivot_table_min():
    return table("sales").pivot_table(index="region", columns="product", values="amount", aggfunc="min")


def pivot_table_max():
    return table("sales").pivot_table(index="region", columns="product", values="amount", aggfunc="max")


def pivot_table_fill_value():
    return table("sales").pivot_table(
        index="region", columns="product", values="amount", aggfunc="mean", fill_value=0
    )


def pivot_table_two_keys():
    return table("sales").pivot_table(index=["region", "ch"], columns="product", values="amount", aggfunc="sum")


def pivot_table_empty():
    sales = table("sales")
    return sales[sales["region"] == "none"].pivot_table(
        index="region", columns="product", values="amount", aggfunc="sum"
    )


def pivot():
    return table("wide").pivot(index="name", columns="quarter", values="score")


def crosstab():
    sales = table("sales")
    return komira.crosstab(sales["region"], sales["product"])


def crosstab_values():
    sales = table("sales")
    return komira.crosstab(sales["region"], sales["product"], values=sales["amount"], aggfunc="sum")


# A case: its program and the Arrow types of the answer columns that are fixed.
CASES = {
    "between_both": (between_both, {"a": "bool"}),
    "between_dates": (between_dates, {"d": "date32[day]"}),
    "between_empty": (between_empty, {"a": "bool"}),
    "between_float": (between_float, {"x": "bool"}),
    "between_left": (between_left, {"a": "bool"}),
    "between_neither": (between_neither, {"a": "bool"}),
    "between_right": (between_right, {"a": "bool"}),
    "between_series_bounds": (between_series_bounds, {"a": "bool"}),
    "bfill": (bfill, {"v": "double", "n": "int64", "s": "string"}),
    "case_when_empty": (case_when_empty, {"a": "int64"}),
    "case_when_first_match": (case_when_first_match, {"a": "int64"}),
    "case_when_int": (case_when_int, {"a": "int64"}),
    "case_when_series": (case_when_series, {"x": "double"}),
    "case_when_string": (case_when_string, {"s": "string"}),
    "crosstab": (crosstab, {"cap": "int64", "ink": "int64", "pen": "int64"}),
    "crosstab_values": (crosstab_values, {"cap": "int64", "ink": "int64", "pen": "int64"}),
    "cut_codes": (cut_codes, {"x": "int64"}),
    "cut_empty": (cut_empty, {"x": "int64"}),
    "cut_include_lowest": (cut_include_lowest, {"x": "int64"}),
    "cut_int": (cut_int, {"a": "string"}),
    "cut_labels": (cut_labels, {"x": "string"}),
    "cut_right_false": (cut_right_false, {"x": "string"}),
    "ffill": (ffill, {"v": "double", "n": "int64", "s": "string"}),
    "ffill_descending": (ffill_descending, {"f": "double", "b": "double"}),
    "fill_all_null": (fill_all_null, {"f": "double", "b": "double", "i": "double"}),
    "fill_empty": (fill_empty, {"f": "double", "b": "double", "i": "double"}),
    "floordiv_int": (floordiv_int, {"q": "int64"}),
    "floordiv_mod_empty": (floordiv_mod_empty, {"q": "int64", "r": "int64"}),
    "floordiv_mod_float": (
        floordiv_mod_float,
        {"q2": "double", "qm2": "double", "r2": "double", "rm2": "double", "q0": "double", "r0": "double"},
    ),
    "floordiv_mod_literal": (
        floordiv_mod_literal,
        {"q2": "int64", "qm2": "int64", "r2": "int64", "rm2": "int64", "cq": "int32", "cr": "int32"},
    ),
    "floordiv_mod_reflected": (floordiv_mod_reflected, {"q": "int64", "r": "int64"}),
    "interpolate_float": (interpolate_float, {"v": "double"}),
    "interpolate_int": (interpolate_int, {"n": "double"}),
    "mask_empty": (mask_empty, {"a": "int64"}),
    "mask_float_series": (mask_float_series, {"x": "double"}),
    "mask_int": (mask_int, {"a": "int64"}),
    "mask_string": (mask_string, {"s": "string"}),
    "mod_int": (mod_int, {"r": "int64"}),
    "pivot": (pivot, {"q1": "int64", "q2": "int64", "q3": "int64"}),
    "pivot_table_count": (pivot_table_count, {"cap": "int64", "ink": "int64", "pen": "int64"}),
    "pivot_table_empty": (pivot_table_empty, {}),
    "pivot_table_fill_value": (pivot_table_fill_value, {"cap": "double", "ink": "double", "pen": "double"}),
    "pivot_table_float": (pivot_table_float, {"cap": "double", "ink": "double", "pen": "double"}),
    "pivot_table_len": (pivot_table_len, {"cap": "int64", "ink": "int64", "pen": "int64"}),
    "pivot_table_max": (pivot_table_max, {"cap": "int64", "ink": "int64", "pen": "int64"}),
    "pivot_table_mean": (pivot_table_mean, {"cap": "double", "ink": "double", "pen": "double"}),
    "pivot_table_min": (pivot_table_min, {"cap": "int64", "ink": "int64", "pen": "int64"}),
    "pivot_table_sum": (pivot_table_sum, {"cap": "int64", "ink": "int64", "pen": "int64"}),
    "pivot_table_two_keys": (pivot_table_two_keys, {"cap": "int64", "ink": "int64", "pen": "int64"}),
    "where_empty": (where_empty, {"a": "int64"}),
    "where_float": (where_float, {"x": "double"}),
    "where_int": (where_int, {"a": "int64"}),
    "where_int32": (where_int32, {"c": "int32"}),
    "where_other_series": (where_other_series, {"a": "int64"}),
    "where_string": (where_string, {"s": "string"}),
}


def run_case(name):
    """None when the case's program equals its answer and has the fixed types,
    else the first difference (or the error the program raised)."""
    program, types = CASES[name]
    try:
        result = program().materialize().to_arrow()
        header, rows = read_answer(os.path.join(DATA["dir"], "answers", name + ".tsv"))
        return first_difference(result, header, rows) or check_types(result, types)
    except Exception as err:  # reported with the case's name
        return "{}: {}".format(type(err).__name__, err)


def run_cases(names):
    """Run every case of `names`, then fail naming each failing case."""
    failed = []
    for name in names:
        problem = run_case(name)
        if problem is not None:
            failed.append("{}: {}".format(name, problem))
    assert not failed, "{} of {} cases failed:\n{}".format(len(failed), len(names), "\n".join(failed))


def run_refusals(refusals):
    """Each refusal is (label, exception type, full message, thunk): the thunk
    must raise exactly that type with exactly that message."""
    failed = []
    for label, kind, message, thunk in refusals:
        try:
            thunk()
        except Exception as err:  # compared below
            if type(err) is not kind or str(err) != message:
                failed.append("{}: raised {}({!r}), expected {}({!r})".format(label, type(err).__name__, str(err), kind.__name__, message))
        else:
            failed.append("{}: raised nothing, expected {}({!r})".format(label, kind.__name__, message))
    assert not failed, "{} refusals failed:\n{}".format(len(failed), "\n".join(failed))


# ---- the tests ---------------------------------------------------------------


def test_series_where_keeps_values_where_the_condition_holds():
    run_cases(["where_empty", "where_float", "where_int", "where_int32", "where_other_series", "where_string"])


def test_series_mask_replaces_values_where_the_condition_holds():
    run_cases(["mask_empty", "mask_float_series", "mask_int", "mask_string"])


def test_series_case_when_takes_the_first_condition_that_holds():
    run_cases(
        ["case_when_empty", "case_when_first_match", "case_when_int", "case_when_series", "case_when_string"]
    )


def test_series_between_bounds_by_inclusive():
    run_cases(
        [
            "between_both",
            "between_dates",
            "between_empty",
            "between_float",
            "between_left",
            "between_neither",
            "between_right",
            "between_series_bounds",
        ]
    )


def test_floor_division_and_modulo_floor_toward_minus_infinity():
    run_cases(
        [
            "floordiv_int",
            "floordiv_mod_empty",
            "floordiv_mod_float",
            "floordiv_mod_literal",
            "floordiv_mod_reflected",
            "mod_int",
        ]
    )


def test_cut_puts_values_in_labelled_or_numbered_bins():
    run_cases(["cut_codes", "cut_empty", "cut_include_lowest", "cut_int", "cut_labels", "cut_right_false"])


def test_series_ffill_and_bfill_fill_in_the_sort_order():
    run_cases(["bfill", "ffill", "ffill_descending", "fill_all_null", "fill_empty"])


def test_series_interpolate_is_linear_by_row_position():
    run_cases(["fill_all_null", "fill_empty", "interpolate_float", "interpolate_int"])


def test_pivot_table_aggregates_each_cell():
    run_cases(
        [
            "pivot_table_count",
            "pivot_table_empty",
            "pivot_table_fill_value",
            "pivot_table_float",
            "pivot_table_len",
            "pivot_table_max",
            "pivot_table_mean",
            "pivot_table_min",
            "pivot_table_sum",
            "pivot_table_two_keys",
        ]
    )


def test_pivot_takes_each_cells_one_value():
    run_cases(["pivot"])


def test_crosstab_counts_pairs_or_aggregates_values():
    run_cases(["crosstab", "crosstab_values"])


def test_where_mask_and_case_when_refusals():
    num = table("num")
    days = table("days")
    a = num["a"]
    when = datetime.date(2026, 9, 3)
    unsupported = komira.UnsupportedOperation
    run_refusals(
        [
            (
                "where(inplace=True)",
                unsupported,
                "where(inplace=True) changes the Series in place, and a komira Series is part of a plan: "
                "assign the result, as df.assign(x=s.where(cond))",
                lambda: a.where(a > 0, inplace=True),
            ),
            (
                "mask(inplace=True)",
                unsupported,
                "mask(inplace=True) changes the Series in place, and a komira Series is part of a plan: "
                "assign the result, as df.assign(x=s.mask(cond))",
                lambda: a.mask(a > 0, inplace=True),
            ),
            (
                "where(axis=1)",
                unsupported,
                "where(axis=...) is not supported: a Series has one axis and no index levels",
                lambda: a.where(a > 0, axis=1),
            ),
            (
                "where of a date32 column",
                unsupported,
                "where() of a column of type {} is not supported yet: "
                "the plan's CASE gives int64, float64 and string values".format(days.dtypes["d"]),
                lambda: days["d"].where(days["d"] > when),
            ),
            (
                "where a string into an int64 column",
                TypeError,
                "where() cannot put a str into the int64 column",
                lambda: a.where(a > 0, "z"),
            ),
            (
                "case_when([])",
                ValueError,
                "provide at least one boolean condition, with a corresponding replacement.",
                lambda: a.case_when([]),
            ),
            (
                "case_when of a tuple",
                TypeError,
                "The caselist argument should be a list; instead got {}".format(tuple),
                lambda: a.case_when(((a > 0, 1),)),
            ),
        ]
    )


def test_between_refuses_an_unknown_inclusive():
    a = table("num")["a"]
    run_refusals(
        [
            (
                "between(inclusive='all')",
                ValueError,
                "Inclusive has to be either string of 'both','left', 'right', or 'neither'.",
                lambda: a.between(-7, 5, inclusive="all"),
            ),
        ]
    )


def test_fill_refusals():
    seq = table("seq")
    sorted_seq = seq.sort_values("id")
    v = sorted_seq["v"]
    unsupported = komira.UnsupportedOperation
    run_refusals(
        [
            (
                "ffill of an unsorted frame",
                unsupported,
                "ffill() runs in row order, and this frame is not sorted, so its rows have no order: "
                'sort it first, as df.sort_values("column")',
                lambda: seq["v"].ffill(),
            ),
            (
                "ffill(limit=1)",
                unsupported,
                "ffill(limit=1) is not supported: fill every missing value, leave limit=None",
                lambda: v.ffill(limit=1),
            ),
            (
                "bfill(limit_area='inside')",
                unsupported,
                "bfill(limit_area='inside') is not supported: leave limit_area=None",
                lambda: v.bfill(limit_area="inside"),
            ),
            (
                "interpolate(method='time')",
                unsupported,
                "interpolate(method='time') is not supported: only method='linear' is built",
                lambda: v.interpolate(method="time"),
            ),
            (
                "DataFrame.ffill",
                AttributeError,
                'DataFrame.ffill() of every column is not supported yet: take one column, as df["column"].ffill()',
                lambda: sorted_seq.ffill,
            ),
        ]
    )


def test_cut_refusals():
    x = table("num")["x"]
    unsupported = komira.UnsupportedOperation
    run_refusals(
        [
            (
                "cut(labels=None)",
                unsupported,
                "cut(labels=None) labels each bin with a pandas Interval, which komira has no type for: "
                "pass labels=[...] or labels=False",
                lambda: komira.cut(x, [0, 5, 10]),
            ),
            (
                "cut(bins=3)",
                unsupported,
                "cut(bins=3) finds the edges from the column's least and greatest values, which needs a query: "
                "pass the edges as a list",
                lambda: komira.cut(x, 3, labels=False),
            ),
            (
                "cut with edges that do not increase",
                ValueError,
                "bins must increase monotonically.",
                lambda: komira.cut(x, [0, 5, 5], labels=False),
            ),
            (
                "cut with the wrong number of labels",
                ValueError,
                "Bin labels must be one fewer than the number of bin edges",
                lambda: komira.cut(x, [0, 5, 10], labels=["a"]),
            ),
        ]
    )


def test_pivot_refusals():
    sales = table("sales")
    unsupported = komira.UnsupportedOperation
    old_limit = komira._pivot.PIVOT_LIMIT

    def over_the_limit():
        komira._pivot.PIVOT_LIMIT = 2
        try:
            return sales.pivot_table(index="region", columns="product", values="amount", aggfunc="sum")
        finally:
            komira._pivot.PIVOT_LIMIT = old_limit

    try:
        run_refusals(
            [
                (
                    "pivot_table(margins=True)",
                    unsupported,
                    "pivot_table(margins=True) is not supported: the margins row and column are not built",
                    lambda: sales.pivot_table(
                        index="region", columns="product", values="amount", aggfunc="sum", margins=True
                    ),
                ),
                (
                    "pivot_table(values=[...])",
                    unsupported,
                    "pivot_table(values=['amount', 'price']) gives a column per pair of value and label, "
                    "which a komira frame cannot name: pass one column as a str",
                    lambda: sales.pivot_table(index="region", columns="product", values=["amount", "price"]),
                ),
                (
                    "pivot_table over more distinct values than PIVOT_LIMIT",
                    unsupported,
                    "pivot_table(columns='product'): 'product' has more than 2 distinct values; "
                    "filter the frame first",
                    over_the_limit,
                ),
                (
                    "pivot of a duplicate cell",
                    ValueError,
                    "Index contains duplicate entries, cannot reshape",
                    lambda: sales[sales["product"].notna()].pivot(index="region", columns="product", values="amount"),
                ),
                (
                    "crosstab(normalize=True)",
                    unsupported,
                    "crosstab(normalize=True) is not supported: the shares are not built",
                    lambda: komira.crosstab(sales["region"], sales["product"], normalize=True),
                ),
            ]
        )
    finally:
        komira._pivot.PIVOT_LIMIT = old_limit
    assert komira._pivot.PIVOT_LIMIT == old_limit


def test_comparator_refuses_answers_that_differ():
    import pyarrow as pa

    def result(columns, types):
        return pa.table({name: pa.array(values, types[name]) for name, values in columns.items()})

    types = {"id": pa.int64(), "v": pa.float64(), "s": pa.string(), "d": pa.date32(), "b": pa.bool_()}
    columns = {
        "id": [1, 2],
        "v": [1.5, None],
        "s": ["a", None],
        "d": [datetime.date(2026, 9, 1), None],
        "b": [True, False],
    }
    header = ["id", "v", "s", "d", "b"]
    rows = [["1", "1.5", "a", "2026-09-01", "true"], ["2", "", "", "", "false"]]
    base = result(columns, types)
    assert first_difference(base, header, rows) is None
    assert check_types(base, {"id": "int64", "v": "double"}) is None
    # one cell
    assert first_difference(base, header, [rows[0], ["2", "", "", "", "true"]]) is not None
    assert first_difference(base, header, [rows[0], ["2", "0.0", "", "", "false"]]) is not None
    assert first_difference(base, header, [rows[0], ["3", "", "", "", "false"]]) is not None
    # a column name
    assert first_difference(base, ["id", "w", "s", "d", "b"], rows) is not None
    # a row count
    assert first_difference(base, header, rows[:1]) is not None
    assert first_difference(base, header, rows + rows) is not None
    # a type
    assert check_types(base, {"id": "int32"}) is not None
    assert check_types(base, {"v": "int64"}) is not None
    # floats: NaN, infinities, signed zero and a relative 1e-12
    floats = result({"v": [float("nan"), INF, -INF, -0.0, 1.0]}, {"v": pa.float64()})
    assert first_difference(floats, ["v"], [["nan"], ["inf"], ["-inf"], ["0.0"], ["1.0"]]) is None
    assert first_difference(floats, ["v"], [["-nan"], ["inf"], ["-inf"], ["-0.0"], ["1.0000000000001"]]) is None
    assert first_difference(floats, ["v"], [["nan"], ["inf"], ["-inf"], ["0.0"], ["1.000000001"]]) is not None
    assert first_difference(floats, ["v"], [["nan"], ["-inf"], ["-inf"], ["0.0"], ["1.0"]]) is not None
    assert first_difference(floats, ["v"], [["1.0"], ["inf"], ["-inf"], ["0.0"], ["1.0"]]) is not None
    assert first_difference(floats, ["v"], [["nan"], ["inf"], ["-inf"], [""], ["1.0"]]) is not None


def test_comparator_reads_an_answer_file():
    path = os.path.join(DATA["dir"], "answers", "where_string.tsv")
    header, rows = read_answer(path)
    assert header == ["id", "s"]
    assert len(rows) == 8


TESTS = [
    test_series_where_keeps_values_where_the_condition_holds,
    test_series_mask_replaces_values_where_the_condition_holds,
    test_series_case_when_takes_the_first_condition_that_holds,
    test_series_between_bounds_by_inclusive,
    test_floor_division_and_modulo_floor_toward_minus_infinity,
    test_cut_puts_values_in_labelled_or_numbered_bins,
    test_series_ffill_and_bfill_fill_in_the_sort_order,
    test_series_interpolate_is_linear_by_row_position,
    test_pivot_table_aggregates_each_cell,
    test_pivot_takes_each_cells_one_value,
    test_crosstab_counts_pairs_or_aggregates_values,
    test_where_mask_and_case_when_refusals,
    test_between_refuses_an_unknown_inclusive,
    test_fill_refusals,
    test_cut_refusals,
    test_pivot_refusals,
    test_comparator_refuses_answers_that_differ,
    test_comparator_reads_an_answer_file,
]


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    # The library is loaded before pyarrow is imported.
    _native.load(os.path.join(lib_dir, "libkomira"))
    DATA["dir"] = os.path.join(lib_dir, "frame_verbs")
    failed = []
    for test in TESTS:
        try:
            test()
        except Exception as err:  # collected, so every test runs
            failed.append("{}: {}".format(test.__name__, err))
        else:
            print("ok {}".format(test.__name__))
    assert not failed, "{} of {} tests failed:\n{}".format(len(failed), len(TESTS), "\n".join(failed))


if __name__ == "__main__":
    main(sys.argv[1:])
