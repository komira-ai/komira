"""A polars DataFrame written to Parquet and read with `komira.pl.scan_parquet`,
held to polars itself (`register_polars_test`, CPython 3.13, the real
libkomira).

The frame is written by polars (`DataFrame.write_parquet`) to the test's own
scratch directory, and the same program runs twice: on polars' frame, and on
the komira.pl frame that reads the file. Each program must answer the rows
polars answers:

- every row: the values and NULLs of each column (an int, a float, a string
  and a bool, each with a missing value), with the strings read as
  `large_string`, the type of the Arrow schema polars stores in the file
  (polars' own Arrow export of them is `string_view`);
- a filter, and a NULL test over three columns;
- a group-by aggregate on the bool column (count, count of a column, sum, max
  and mean), with a NULL group, which `nulls_last` puts last.

The test is of the `pl_oracle/` family (python/tests/BUCK): CPython 3.13
alone, the minor with a pinned polars, on the real libkomira, with the
generated plan modules, protobuf, polars and pyarrow.

    test_register_polars.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` (`--runtime-dir`, which the
rule passes, is not read).
"""

import argparse
import math
import os
import sys
import tempfile

from komira import Session, _native

COLUMNS = {
    "id": [1, 2, 3, 4, 5, 6],
    "region": ["east", "west", None, "east", "north", "west"],
    "amount": [120, None, 45, 200, 80, 150],
    "price": [1.5, 2.25, None, 0.5, -1.0, 3.0],
    "ok": [True, None, False, True, True, False],
}


def frame():
    import polars as pl

    return pl.DataFrame(
        COLUMNS,
        schema={"id": pl.Int64, "region": pl.String, "amount": pl.Int64, "price": pl.Float64, "ok": pl.Boolean},
    )


def cases():
    """(name, one program over a frame, an expression module and a frame:
    polars' own and komira.pl's take the same calls), each answer in a
    complete order."""
    return [
        ("every row", lambda m, d: d.sort("id")),
        (
            "a filter",
            lambda m, d: d.filter(m.col("amount") > 100).select("id", "amount").sort("id"),
        ),
        (
            "a NULL test",
            lambda m, d: d.filter(m.col("region").is_null() | m.col("price").is_null() | m.col("ok").is_null())
            .select("id")
            .sort("id"),
        ),
        (
            "a group-by aggregate",
            lambda m, d: d.group_by("ok")
            .agg(
                m.len().alias("n"),
                m.col("amount").count().alias("counted"),
                m.col("amount").sum().alias("total"),
                m.col("price").max().alias("hi"),
                m.col("price").mean().alias("mean"),
            )
            .sort("ok", nulls_last=True),
        ),
    ]


def cell_equal(a, b):
    """Cells by value: komira's integer sum is a decimal of scale 0 (as
    DuckDB's HUGEINT is) where polars' is an int; floats to a relative 1e-12."""
    if a is None or b is None:
        return a is None and b is None
    if isinstance(a, float) or isinstance(b, float):
        return math.isclose(float(a), float(b), rel_tol=1e-12, abs_tol=0.0)
    if isinstance(a, bool) or isinstance(b, bool):
        return type(a) is type(b) and a == b
    return a == b


def rows_of(table):
    names = list(table.column_names)
    return names, [tuple(r[n] for n in names) for r in table.to_pylist()]


def written(work):
    """The frame polars writes to Parquet in `work`, and the file's path."""
    path = os.path.join(work, "f.parquet")
    df = frame()
    df.write_parquet(path)
    return df, path


def test_a_polars_frame_answers_as_polars_does(session, work):
    import polars as pl
    import komira.pl as kpl

    df, path = written(work)
    for name, program in cases():
        got_names, got = rows_of(program(kpl, kpl.scan_parquet(path, session=session)).collect().to_arrow())
        want_names, want = rows_of(program(pl, df).to_arrow())
        assert got_names == want_names, "{}: columns {} != {}".format(name, got_names, want_names)
        assert len(got) == len(want), "{}: {} rows, expected {}".format(name, len(got), len(want))
        for i, (g, w) in enumerate(zip(got, want)):
            assert all(cell_equal(x, y) for x, y in zip(g, w)), "{}: row {} is {}, expected {}".format(name, i, g, w)


def test_strings_of_a_polars_frame_read_as_large_string(session, work):
    import pyarrow as pa
    import komira.pl as kpl

    df, path = written(work)
    # The Arrow stream polars exports holds its strings as string_view.
    exported = pa.RecordBatchReader.from_stream(df).schema
    assert str(exported.field("region").type) == "string_view", exported
    got = kpl.scan_parquet(path, session=session).select("id", "region").collect().to_arrow().sort_by("id")
    # The file holds polars' Arrow schema, whose strings are large_string.
    assert str(got.schema.field("region").type) == "large_string", got.schema
    assert got["region"].to_pylist() == COLUMNS["region"], got.to_pylist()


TESTS = [
    test_a_polars_frame_answers_as_polars_does,
    test_strings_of_a_polars_frame_read_as_large_string,
]


def main(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--lib-dir", required=True)
    parser.add_argument("--runtime-dir", required=True)
    args = parser.parse_args(argv)
    # The library is loaded before pyarrow and polars are imported.
    _native.load(os.path.join(args.lib_dir, "libkomira"))
    for test in TESTS:
        with Session() as session, tempfile.TemporaryDirectory() as work:
            test(session, work)
        print("ok", test.__name__)
    print("register polars: {} tests".format(len(TESTS)))


if __name__ == "__main__":
    main(sys.argv[1:])
