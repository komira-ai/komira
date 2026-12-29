"""`DataFrame.explode` and SQL `unnest` on the real libkomira, over a Parquet
file written here with a string column whose lists the query makes:
`id` int64 and `s` string, holding "a;b;c", "" (which splits to the one
element ""), NULL (which splits to a NULL list), "d" and "e;f". The engine
reads flat Parquet only, so the lists come from `s.str.split(";")` in the frame
and from `string_split(s, ';')` in SQL. (Empty lists, NULL elements and int
elements are held by pipeline_exec's test_op_unnest.) Checked:

- `df.assign(tags=df["s"].str.split(";")).explode("tags")` gives the pandas
  rows: an element per row with the other columns repeated, a NULL list one
  row holding NULL, elements in list order;
- two explodes one after the other multiply the rows of a row;
- a frame sorted by `id` keeps its order through `explode`;
- `SELECT id, unnest(string_split(s, ';')) AS tag FROM t` has the DuckDB rows:
  a NULL list gives no row.

The test is of the `run/` family (python/tests/BUCK).

    test_frame_explode_run.py --lib-dir <dir> --runtime-dir <dir>
"""

import os
import sys
import tempfile

import pyarrow as pa
import pyarrow.parquet as pq

import komira
from komira import _native

IDS = [1, 2, 3, 4, 5]
STRINGS = ["a;b;c", "", None, "d", "e;f"]
PAIRS = [(1, "a"), (1, "b"), (1, "c"), (2, ""), (3, None), (4, "d"), (5, "e"), (5, "f")]


def write_file(work):
    table = pa.table({"id": pa.array(IDS, pa.int64()), "s": pa.array(STRINGS, pa.string())})
    path = os.path.join(work, "strings.parquet")
    pq.write_table(table, path)
    return path


def with_tags(df):
    return df.assign(tags=df["s"].str.split(";"))


def key(row):
    return tuple(str(v) for v in row.values())


def sorted_rows(rows):
    return sorted(rows, key=key)


def test_explode_a_split_string_column(lib_dir):
    with tempfile.TemporaryDirectory() as work, komira.Session() as s:
        df = with_tags(komira.read_parquet(write_file(work), session=s))
        out = df.explode("tags")
        assert out.dtypes["tags"] == "string", out.dtypes
        rows = out.materialize().to_arrow().to_pylist()
    strings = dict(zip(IDS, STRINGS))
    expected = [{"id": i, "s": strings[i], "tags": tag} for i, tag in PAIRS]
    assert sorted_rows(rows) == sorted_rows(expected), rows


def test_two_explodes_multiply_the_rows_of_a_row(lib_dir):
    with tempfile.TemporaryDirectory() as work, komira.Session() as s:
        df = komira.read_parquet(write_file(work), session=s)
        df = df.assign(tags=df["s"].str.split(";"), again=df["s"].str.split(";"))
        rows = df.explode("tags").explode("again").materialize().to_arrow().to_pylist()
    assert len([r for r in rows if r["id"] == 1]) == 9, rows
    assert len([r for r in rows if r["id"] == 5]) == 4, rows
    assert len(rows) == 9 + 1 + 1 + 1 + 4, rows


def test_a_sorted_frame_keeps_its_order_through_explode(lib_dir):
    with tempfile.TemporaryDirectory() as work, komira.Session() as s:
        df = with_tags(komira.read_parquet(write_file(work), session=s))
        rows = df.sort_values("id", ascending=False).explode("tags").materialize().to_arrow().to_pylist()
    got = [r["id"] for r in rows]
    assert got == [5, 5, 4, 3, 2, 1, 1, 1], got
    assert [r["tags"] for r in rows if r["id"] == 1] == ["a", "b", "c"], rows


def test_sql_unnest_drops_a_null_list(lib_dir):
    with tempfile.TemporaryDirectory() as work, komira.Session() as s:
        s.register_parquet("t", write_file(work))
        sql = "SELECT id, unnest(string_split(s, ';')) AS tag FROM t ORDER BY id, tag"
        rows = s.sql(sql).to_arrow().to_pylist()
    expected = [{"id": i, "tag": tag} for i, tag in PAIRS if tag is not None]
    assert rows == expected, rows


TESTS = [
    test_explode_a_split_string_column,
    test_two_explodes_multiply_the_rows_of_a_row,
    test_a_sorted_frame_keeps_its_order_through_explode,
    test_sql_unnest_drops_a_null_list,
]


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    _native.load(os.path.join(lib_dir, "libkomira"))
    for test in TESTS:
        test(lib_dir)
        print("ok", test.__name__)


if __name__ == "__main__":
    main(sys.argv[1:])
