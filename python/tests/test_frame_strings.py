"""The string verbs of both frames held to DuckDB's committed answers: each
program runs through komira's plan door (`komira_plan_stream`, no SQL) over
strings.parquet, and its answer must equal the file the pinned DuckDB wrote
for the case at build time (`//python/tests:strings_oracle`, from
strings/data.sql and strings/cases.sql, which use no komira code).

The table (strings/data.sql says what each row holds) has NULLs in every
string column, the empty string, Python's and Unicode's whitespace beyond the
space, separators at either end, doubled and overlapping, and two-byte
letters. The cases:

- pandas `+` of two string Series, of a Series and a literal on either side:
  NULL where either operand is;
- `str.cat` with a list of Series and `sep`, with one Series and no `sep`,
  and with `na_rep`: NULL where an operand is, unless `na_rep` stands in;
- `str.strip`, `str.lstrip` and `str.rstrip` of Python's whitespace, and of
  the characters given;
- `str.split(pat, n=, expand=True)` assigned into the frame with
  `df[[...]] = ...` (a one- and a two-character separator; a piece past the
  last separator is NULL, the last column keeps the rest), the bare frame of
  pieces with its columns "0", "1", ..., and `str.split(pat)` as a list per
  row;
- `str.partition(sep)` assigned into the frame: head, separator and tail, or
  the string and two empty strings;
- `str.extract` of a pattern with a named and an unnamed group, as a frame
  whose columns are the name and "1";
- `+`, `str.strip` and `str.split(expand=True)` over a frame with no rows, and the pieces of a sorted
  frame in its order;
- komira.pl `+` of two strings, `concat_str` with a separator (NULL where an
  operand is) and with `ignore_nulls=True` (operands skipped),
  `str.strip_chars`, `str.strip_chars_start` and `str.strip_chars_end` of
  Unicode's White_Space and of the characters given, and `str.split(by)` as a
  list per row; `+` and `str.strip_chars` over a frame with no rows.

Columns are equal by name and order and by Arrow type (`large_string` read
as `string`, a list's item field name ignored); cells exactly, NULL equal to
NULL. A frame with `id` is compared row by row by `id`; the sorted case in
order; a frame of pieces alone as a multiset. Every case runs even when an
earlier one fails, and the test then fails naming each failing case.

    test_frame_strings.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` and `<dir>/strings/`
holds strings.parquet and one `<case>.parquet` per case (`--runtime-dir`,
which the rule passes, is not read).
"""

import os
import sys

import pyarrow.parquet as pq

import komira
import komira.pl as kpl
from komira import _native


# ---- the pandas programs -------------------------------------------------------


def _split_n1(df):
    df[["first", "rest"]] = df["s"].str.split(",", n=1, expand=True)
    return df[["id", "first", "rest"]]


def _partition(df):
    df[["head", "sep", "tail"]] = df["s"].str.partition(",")
    return df[["id", "head", "sep", "tail"]]


def _empty(df):
    df = df[df["id"] > 100]
    df = df.assign(plus=df["a"] + df["b"], strip=df["s"].str.strip())
    df[["first", "rest"]] = df["s"].str.split(",", n=1, expand=True)
    return df[["id", "plus", "strip", "first", "rest"]]


PANDAS = {
    "plus": lambda df: df.assign(r=df["a"] + df["b"])[["id", "r"]],
    "plus_literal": lambda df: df.assign(r=df["a"] + "-" + df["b"])[["id", "r"]],
    "literal_plus": lambda df: df.assign(r=">" + df["a"])[["id", "r"]],
    "cat_sep": lambda df: df.assign(r=df["a"].str.cat([df["b"], df["c"]], sep="-"))[["id", "r"]],
    "cat_one": lambda df: df.assign(r=df["a"].str.cat(df["c"]))[["id", "r"]],
    "cat_na_rep": lambda df: df.assign(r=df["a"].str.cat([df["b"], df["c"]], sep=" ", na_rep="?"))[["id", "r"]],
    "strip": lambda df: df.assign(r=df["s"].str.strip())[["id", "r"]],
    "lstrip": lambda df: df.assign(r=df["s"].str.lstrip())[["id", "r"]],
    "rstrip": lambda df: df.assign(r=df["s"].str.rstrip())[["id", "r"]],
    "strip_chars": lambda df: df.assign(
        r=df["s"].str.strip("xy,"), l=df["s"].str.lstrip("x"), rr=df["s"].str.rstrip(",")
    )[["id", "r", "l", "rr"]],
    "split_n1": _split_n1,
    "split_n2": lambda df: df["s"].str.split("--", n=2, expand=True),
    "split_list": lambda df: df.assign(r=df["s"].str.split(","))[["id", "r"]],
    "partition": _partition,
    "extract_groups": lambda df: df["s"].str.extract(r"(?P<key>\w+)=(\w+)"),
    "empty": _empty,
    "split_sorted": lambda df: df.sort_values("id", ascending=False)["s"].str.split(",", n=1, expand=True),
}

# ---- the polars programs -------------------------------------------------------

A, B, C, S = kpl.col("a"), kpl.col("b"), kpl.col("c"), kpl.col("s")

POLARS = {
    "pl_plus": lambda lf: lf.select("id", (A + B).alias("r")),
    "pl_concat_str": lambda lf: lf.select("id", kpl.concat_str([A, B, C], separator="-").alias("r")),
    "pl_concat_str_ignore_nulls": lambda lf: lf.select(
        "id", kpl.concat_str([A, B, C], separator="-", ignore_nulls=True).alias("r")
    ),
    "pl_strip_chars": lambda lf: lf.select(
        "id",
        S.str.strip_chars().alias("r"),
        S.str.strip_chars_start().alias("l"),
        S.str.strip_chars_end().alias("rr"),
    ),
    "pl_strip_chars_given": lambda lf: lf.select(
        "id",
        S.str.strip_chars("xy,").alias("r"),
        S.str.strip_chars_start("x").alias("l"),
        S.str.strip_chars_end(",").alias("rr"),
    ),
    "pl_split": lambda lf: lf.select("id", S.str.split(",").alias("r"), S.str.split("--").alias("r2")),
    "pl_empty": lambda lf: lf.filter(kpl.col("id") > 100).select(
        "id", (A + B).alias("plus"), S.str.strip_chars().alias("strip")
    ),
}

# Cases compared in the order of the answer (the rest: by id, or as a multiset).
ORDERED = {"split_sorted"}


# ---- the comparison ------------------------------------------------------------


def _type_name(arrow_type):
    name = str(arrow_type).replace("large_string", "string")
    return name.replace("<element:", "<item:")


def answer_of(table):
    """(names, type names, rows) of an Arrow table."""
    names = list(table.column_names)
    types = [_type_name(t) for t in table.schema.types]
    rows = list(zip(*[c.to_pylist() for c in table.columns])) if names else []
    return names, types, rows


def _key(row):
    return tuple((v is None, repr(v)) for v in row)


def compare(case, got, want):
    """The reasons `got` differs from `want`, each an answer, as a list."""
    (gn, gt, gr), (wn, wt, wr) = got, want
    out = []
    if gn != wn:
        out.append(f"{case}: columns {gn}, DuckDB's are {wn}")
    if gt != wt:
        out.append(f"{case}: types {gt}, DuckDB's are {wt}")
    if out:
        return out
    if case not in ORDERED:
        if "id" in gn:
            at = gn.index("id")
            gr, wr = sorted(gr, key=lambda r: r[at]), sorted(wr, key=lambda r: r[at])
        else:
            gr, wr = sorted(gr, key=_key), sorted(wr, key=_key)
    if len(gr) != len(wr):
        return [f"{case}: {len(gr)} rows, DuckDB has {len(wr)}"]
    for g, w in zip(gr, wr):
        if g != w:
            out.append(f"{case}: row {g!r}, DuckDB's is {w!r}")
    return out


def test_comparator_refuses_a_difference():
    """The comparator itself: a cell, a name, a type, a count and the order of
    an ordered case each make a difference; rows that only move do not."""
    want = (["id", "r"], ["int64", "string"], [(1, "a"), (2, None)])
    assert compare("c", (["id", "r"], ["int64", "string"], [(2, None), (1, "a")]), want) == []
    assert compare("c", (["id", "r"], ["int64", "string"], [(1, "a"), (2, "")]), want) == [
        "c: row (2, ''), DuckDB's is (2, None)"
    ]
    assert compare("c", (["id", "x"], ["int64", "string"], want[2]), want) == [
        "c: columns ['id', 'x'], DuckDB's are ['id', 'r']"
    ]
    assert compare("c", (["id", "r"], ["int64", "int64"], want[2]), want) == [
        "c: types ['int64', 'int64'], DuckDB's are ['int64', 'string']"
    ]
    assert compare("c", (["id", "r"], ["int64", "string"], want[2][:1]), want) == ["c: 1 rows, DuckDB has 2"]
    pieces = (["0"], ["string"], [("b",), ("a",)])
    assert compare("split_sorted", (["0"], ["string"], [("a",), ("b",)]), pieces) == [
        "split_sorted: row ('a',), DuckDB's is ('b',)",
        "split_sorted: row ('b',), DuckDB's is ('a',)",
    ]
    assert compare("bare", (["0"], ["string"], [("a",), ("b",)]), pieces) == []


def run_cases(directory):
    """Every case against its answer; the list of failures."""
    data = os.path.join(directory, "strings.parquet")
    failures = []
    with komira.Session() as session:
        programs = [(name, program, lambda: komira.read_parquet(data, session=session)) for name, program in PANDAS.items()]
        programs += [(name, program, lambda: kpl.scan_parquet(data, session=session)) for name, program in POLARS.items()]
        for name, program, frame in programs:
            want = answer_of(pq.read_table(os.path.join(directory, name + ".parquet")))
            try:
                built = program(frame())
                result = built.materialize() if hasattr(built, "materialize") else built.collect()
                got = answer_of(result.to_arrow())
            except Exception as e:  # each failure is reported with its case
                failures.append(f"{name}: raised {type(e).__name__}: {e}")
                continue
            failures.extend(compare(name, got, want))
            print("ran", name)
    return failures


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    _native.load(os.path.join(lib_dir, "libkomira"))
    test_comparator_refuses_a_difference()
    failures = run_cases(os.path.join(lib_dir, "strings"))
    if failures:
        raise AssertionError("\n".join(failures))
    print(f"strings: {len(PANDAS) + len(POLARS)} cases equal DuckDB's answers")


if __name__ == "__main__":
    main(sys.argv[1:])
