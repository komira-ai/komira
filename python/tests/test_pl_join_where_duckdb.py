"""`LazyFrame.join_where` of komira.pl held to committed DuckDB answers, on the
real libkomira (`pl_join_where_duckdb_test`, CPython 3.13).

`join_where(other, *predicates, suffix="_right")` is polars' inner join on
conditions that need not be equalities: every row of the left frame with every
row of the right one for which each predicate is true. A right column whose
name the left frame has is named with `suffix`, and a predicate names it so.

Each case is a komira.pl program run through komira's plan door
(`komira_plan_stream`, no SQL) over the Parquet tables of
range_join/tables.sql, and the answer the pinned DuckDB gives to the SQL that
means the same, range_join/cases/<case>.sql, committed as <case>.rows.json
and <case>.types.json and checked byte for byte by a build action that runs
no komira code (range_join/README.md). The answers must have the same column
names, the same types and the same rows (as a multiset: a join promises no
row order).

The cases: a value `is_between` two columns of the other frame (both ends
counted), where bands overlap, a bound is missing, a band has no name and a
value is missing; two predicates, the upper bound left out; a float value
between integer bounds with neither end counted; a suffix of the caller's,
named in a predicate; an equality and a range together; the join under a
select; and an empty side, each way.

    test_pl_join_where_duckdb.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`; `<dir>/tables/` holds
the tables and `<dir>/answers/` the answers (`--runtime-dir` is not read).
"""

import json
import os
import sys

import komira.pl as kpl
from komira import Session
from komira import _native
from komira.pl import col

# DuckDB's type names of the answers, as the Arrow type names komira's columns
# have.
_TYPES = {"BIGINT": "int64", "DOUBLE": "double", "VARCHAR": "string", "BOOLEAN": "bool"}


def _arrow_type(t):
    import pyarrow as pa

    return "string" if t in (pa.string(), pa.large_string(), pa.string_view()) else str(t)


def answer_of(table):
    """(names, types, rows) of a pyarrow Table, the rows sorted by their repr."""
    return (
        table.schema.names,
        [_arrow_type(f.type) for f in table.schema],
        sorted(repr(tuple(row.values())) for row in table.to_pylist()),
    )


def committed_answer(answers, case):
    """(names, types, rows) of the committed DuckDB answer of `case`."""
    with open(os.path.join(answers, case + ".types.json"), encoding="utf-8") as f:
        columns = json.load(f)
    with open(os.path.join(answers, case + ".rows.json"), encoding="utf-8") as f:
        rows = json.load(f)
    names = [c["name"] for c in columns]
    return (
        names,
        [_TYPES[c["type"]] for c in columns],
        sorted(repr(tuple(row[n] for n in names)) for row in rows),
    )


def differences(got, want):
    """What differs between two answers, or "" when they are the same."""
    if got[0] != want[0]:
        return f"column names {got[0]} != {want[0]}"
    if got[1] != want[1]:
        return f"column types {got[1]} != {want[1]}"
    if got[2] != want[2]:
        return f"rows\nkomira {got[2]}\nduckdb {want[2]}"
    return ""


_IN_BAND = col("reading").is_between(col("lo"), col("hi"))

# Each case: its name (the answer's file stem) and its program over the
# tables, {name: LazyFrame}.
CASES = {
    "join_where_is_between": lambda t: t["readings"].join_where(t["bands"], _IN_BAND),
    "join_where_two_predicates": lambda t: t["readings"].join_where(
        t["bands"], col("reading") >= col("lo"), col("reading") < col("hi")
    ),
    "join_where_closed_none_float": lambda t: t["readings"].join_where(
        t["bands"], col("level").is_between(col("lo"), col("hi"), closed="none")
    ),
    "join_where_suffix": lambda t: t["readings"].join_where(
        t["bands"], _IN_BAND, col("id") != col("id_band"), suffix="_band"
    ),
    "join_where_equality_and_range": lambda t: t["readings"].join_where(
        t["bands"], (col("id") == col("id_right")) & (col("reading") >= col("lo"))
    ),
    "join_where_selected": lambda t: t["readings"].join_where(t["bands"], _IN_BAND).select("id", "band"),
    "join_where_no_bands": lambda t: t["readings"].join_where(t["no_bands"], _IN_BAND),
    "join_where_no_readings": lambda t: t["no_readings"].join_where(t["bands"], _IN_BAND),
}


def test_every_case_has_an_answer_and_a_program(answers):
    staged = sorted(f[: -len(".rows.json")] for f in os.listdir(answers) if f.endswith(".rows.json"))
    assert staged == sorted(CASES), f"answers {staged} != programs {sorted(CASES)}"


def test_join_where_equals_the_committed_duckdb_answer(tables, answers):
    failed = []
    for name, program in CASES.items():
        why = differences(answer_of(program(tables).collect().to_arrow()), committed_answer(answers, name))
        if why:
            failed.append(f"{name}: {why}")
    assert not failed, "{} cases failed:\n".format(len(failed)) + "\n".join(failed)


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    # The library is loaded before pyarrow is imported.
    _native.load(os.path.join(lib_dir, "libkomira"))
    answers = os.path.join(lib_dir, "answers")
    test_every_case_has_an_answer_and_a_program(answers)
    with Session() as session:
        tables = {
            t: kpl.scan_parquet(os.path.join(lib_dir, "tables", t + ".parquet"), session=session)
            for t in ("readings", "bands", "no_readings", "no_bands")
        }
        test_join_where_equals_the_committed_duckdb_answer(tables, answers)
    print("pl join_where duckdb: {} cases".format(len(CASES)))


if __name__ == "__main__":
    main(sys.argv[1:])
