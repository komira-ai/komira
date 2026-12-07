"""`Series.between` of the pandas-shaped frame, and the range join it makes with
`merge(how="cross")`, held to committed DuckDB answers, on the real libkomira
(`frame_between_duckdb_test`, CPython 3.13).

pandas has no merge on a condition other than equal keys: the range join is
`merge(how="cross")`, then the rows whose value lies between the two bound
columns, `m[m["reading"].between(m["lo"], m["hi"])]`.

Each case is a frame program run through komira's plan door
(`komira_plan_stream`, no SQL) over the Parquet tables of
range_join/tables.sql, and the answer the pinned DuckDB gives to the SQL
that means the same, range_join/cases/<case>.sql, committed as
<case>.rows.json and <case>.types.json and checked byte for byte by a build
action that runs no komira code (range_join/README.md). The answers must have
the same column names, the same types and the same rows (as a multiset: a
komira frame has no row order).

The cases: `inclusive` "both" (the default), "neither", "left" and "right",
each end on a value of the table; the predicate as a column, NULL where the
value is missing; a float column between integer bounds and an integer column
between float bounds; bounds given high first (no row); bounds that are
columns of the frame, one of them float and one missing; a frame of no rows;
the cross merge with each bound a column of the other frame, with both bounds
counted and with the upper one left out, where bands overlap, a bound is
missing and a band has no name; and the cross merge with an empty side. And the
refusals: an `inclusive` that is not one of the four, and a bound taken from
another frame.

    test_frame_between_duckdb.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`; `<dir>/tables/` holds
the tables and `<dir>/answers/` the answers (`--runtime-dir` is not read).
"""

import json
import os
import sys

import komira
from komira import Session, UnsupportedOperation
from komira import _native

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


def _cross(t, bands="bands", readings="readings", inclusive="both"):
    m = t[readings].merge(t[bands], how="cross")
    return m[m["reading"].between(m["lo"], m["hi"], inclusive=inclusive)][["id_x", "reading", "id_y", "band"]]


# Each case: its name (the answer's file stem) and its program over the
# tables, {name: DataFrame}.
CASES = {
    "between_both": lambda t: t["readings"][t["readings"]["reading"].between(10, 25)][["id", "reading"]],
    "between_neither": lambda t: t["readings"][t["readings"]["reading"].between(10, 25, inclusive="neither")][
        ["id", "reading"]
    ],
    "between_left": lambda t: t["readings"][t["readings"]["reading"].between(10, 25, inclusive="left")][
        ["id", "reading"]
    ],
    "between_right": lambda t: t["readings"][t["readings"]["reading"].between(10, 25, inclusive="right")][
        ["id", "reading"]
    ],
    "between_as_a_column": lambda t: t["readings"].assign(inside=t["readings"]["reading"].between(10, 25))[
        ["id", "inside"]
    ],
    "between_float_column_integer_bounds": lambda t: t["readings"][t["readings"]["level"].between(1, 3)][
        ["id", "level"]
    ],
    "between_integer_column_float_bounds": lambda t: t["readings"][t["readings"]["reading"].between(9.5, 19.5)][
        ["id", "reading"]
    ],
    "between_bounds_reversed": lambda t: t["readings"][t["readings"]["reading"].between(25, 10)][["id", "reading"]],
    "between_column_bounds": lambda t: t["readings"][
        t["readings"]["reading"].between(t["readings"]["id"], t["readings"]["level"])
    ][["id", "reading"]],
    "between_of_no_rows": lambda t: t["no_readings"][t["no_readings"]["reading"].between(10, 25)][["id", "reading"]],
    "between_cross_merge": lambda t: _cross(t),
    "between_cross_merge_left": lambda t: _cross(t, inclusive="left"),
    "between_cross_merge_no_bands": lambda t: _cross(t, bands="no_bands"),
    "between_cross_merge_no_readings": lambda t: _cross(t, readings="no_readings"),
}


def test_every_case_has_an_answer_and_a_program(answers):
    staged = sorted(f[: -len(".rows.json")] for f in os.listdir(answers) if f.endswith(".rows.json"))
    assert staged == sorted(CASES), f"answers {staged} != programs {sorted(CASES)}"


def test_between_equals_the_committed_duckdb_answer(tables, answers):
    failed = []
    for name, program in CASES.items():
        why = differences(answer_of(program(tables).materialize().to_arrow()), committed_answer(answers, name))
        if why:
            failed.append(f"{name}: {why}")
    assert not failed, "{} cases failed:\n".format(len(failed)) + "\n".join(failed)


def _raises(kind, message, call):
    try:
        call()
    except kind as e:
        assert str(e) == message, f"{kind.__name__}: {str(e)!r} != {message!r}"
        return
    raise AssertionError(f"no {kind.__name__}: {message}")


def test_between_refuses_an_inclusive_it_does_not_know(tables):
    reading = tables["readings"]["reading"]
    for inclusive in ("all", "none", True, None):
        _raises(
            ValueError,
            f"between: inclusive must be one of 'both', 'neither', 'left', 'right', not {inclusive!r}",
            lambda inclusive=inclusive: reading.between(10, 25, inclusive=inclusive),
        )


def test_between_refuses_a_bound_of_another_frame(tables):
    _raises(
        UnsupportedOperation,
        "this Series belongs to another frame, and a komira frame has no index to align two frames by: "
        'take the column from the frame you use it with, or pass a function, as in assign(name=lambda d: d["column"])',
        lambda: tables["readings"]["reading"].between(tables["bands"]["lo"], 25),
    )


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    # The library is loaded before pyarrow is imported.
    _native.load(os.path.join(lib_dir, "libkomira"))
    answers = os.path.join(lib_dir, "answers")
    test_every_case_has_an_answer_and_a_program(answers)
    with Session() as session:
        tables = {
            t: komira.read_parquet(os.path.join(lib_dir, "tables", t + ".parquet"), session=session)
            for t in ("readings", "bands", "no_readings", "no_bands")
        }
        test_between_equals_the_committed_duckdb_answer(tables, answers)
        test_between_refuses_an_inclusive_it_does_not_know(tables)
        test_between_refuses_a_bound_of_another_frame(tables)
    print("frame between duckdb: {} cases".format(len(CASES)))


if __name__ == "__main__":
    main(sys.argv[1:])
