# =============================================================================
# libkomira: COPY (query) TO '<dir>' (..., PARTITION_BY (<columns>))
# =============================================================================
#
# Each COPY is parsed and bound in this process (`parse_sql`, `bind_statement`
# against the catalog of komira_sql_door's `SqlDoor`), its plan is encoded with
# the statement's write target (`plan_to_bytes_with_write_target`) and the bytes
# are run by the published libkomira (`komira_plan_stream`). A query that reads
# a result back goes through `SqlDoor.ask`. A COPY the parser or the SQL binder
# refuses never reaches libkomira; a target the write refuses is libkomira's,
# its message behind the step's name ("bind: ...").
#
# Each test writes its own input CSV (sales.csv: id, amount, year, month,
# region; five rows over three (year, month) pairs and two regions) under the
# test's scratch directory and copies from read_csv over it; the escaped-value
# test writes a Parquet input of its own, which holds a VARCHAR NULL.
#
# What each test proves:
#   * test_year_and_month_make_the_tree_duckdb_writes: PARTITION_BY
#     (year, month) writes `year=<y>/month=<m>/data_0.parquet` for each pair,
#     as the pinned DuckDB names them; `Count` is every row; the tree read
#     back with `hive_partitioning = true` holds the rows and values of the
#     query, and one file read alone holds only the columns that are not
#     partition columns. Catches a level missing or out of order, a file name
#     other than DuckDB's, and a row lost or put in the wrong directory.
#   * test_one_column_to_gzip_csv: a bare `PARTITION_BY region` to a target
#     written with a trailing `/` writes `region=<r>/data_0.csv.gz`.
#   * test_escaped_null_and_empty_values: a value with `/`, one with a space
#     and a multi-byte character are URL-escaped, the empty string is the
#     directory `k=` and NULL is `k=__HIVE_DEFAULT_PARTITION__`; komira reads
#     an escaped directory back as its value; komira's reader refuses the
#     NULL directory and the empty one, each by name with its whole message
#     (it does not read either yet).
#   * test_an_empty_result_makes_an_empty_directory: no row makes the target
#     directory and nothing in it, and answers 0.
#   * test_refusals_touch_nothing: a target directory holding a file, a
#     target that is a file, a missing parent directory and a URL target are
#     refused by libkomira at its bind step; a PARTITION_BY column the result
#     does not have, or that covers every column, by the SQL binder at bind;
#     a FLOAT partition column by libkomira at its execute step; FORMAT json
#     by the parser at parse; each with its whole message (libkomira's behind
#     the step's name), and no file or directory is made or changed.

from std.os import listdir, makedirs
from std.os.path import exists, isdir
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from arrow.string_array import StringArray
from arrow.write_target import WriteTarget
from komira_plan_harness import CanonPolicy, render_batch
from komira_so_door import REFUSED_AT_BIND, REFUSED_AT_EXECUTE
from komira_sql_door import STEP_BIND, STEP_PARSE, SqlDoor, only_batch
from parquet_footers.parquet_footers import ParquetFooters
from parquet_writer.record_batch_writer import write_record_batch_to_parquet_bytes
from plan_wire import plan_to_bytes_with_write_target
from runtime_paths import test_tmpdir
from sql.sql_binder import bind_statement
from sql.sql_parser import parse_sql
from sql.sql_token import tokenize

comptime _COPY_TARGET_EXISTS = "COPY_TARGET_EXISTS"
comptime _COPY_TYPE_UNSUPPORTED = "COPY_TYPE_UNSUPPORTED"
comptime _STEP_EXECUTE = "execute"
comptime _STORAGE_NOT_FOUND = "STORAGE_NOT_FOUND"
comptime _STORAGE_URL_REFUSED = "STORAGE_URL_REFUSED"

comptime _SALES = (
    "id,amount,year,month,region\n"
    "1,120,2027,1,east\n"
    "2,40,2027,2,west\n"
    "3,75,2028,1,east\n"
    "4,200,2027,1,west\n"
    "5,10,2028,1,east\n"
)


def _dir(name: String) raises -> String:
    var d = test_tmpdir() + "/copy_partitioned_" + name
    makedirs(d, exist_ok=True)
    with open(d + "/sales.csv", "w") as f:
        f.write(_SALES)
    return d^


def _sales(d: String) -> String:
    return "read_csv('" + d + "/sales.csv')"


def _tree(root: String, prefix: String, mut out: List[String]) raises:
    var names = listdir(root)
    for i in range(len(names)):
        var path = root + "/" + names[i]
        if isdir(path):
            _tree(path, prefix + names[i] + "/", out)
        else:
            out.append(prefix + names[i])


def _files(root: String) raises -> String:
    """Every file under `root`, relative to it, sorted, one per line."""
    var out = List[String]()
    _tree(root, String(""), out)
    sort(out)
    var s = String("")
    for i in range(len(out)):
        s += out[i] + "\n"
    return s^


def _ok(mut door: SqlDoor, sql: String) raises -> RecordBatch:
    var out = door.ask(sql)
    if out.refused():
        assert_true(
            False,
            "refused at " + out.step + ": " + out.reason + " -- " + sql,
        )
    assert_equal(out.table.value().num_chunks(), 1)
    return only_batch(out.table.take())


def _rows(mut door: SqlDoor, sql: String) raises -> String:
    """The rows of `sql`'s answer in the canonical text, one per line, without
    the schema line: a partition column read back is NOT NULL where the
    query's column is nullable, and only the values are compared here."""
    var text = render_batch(_ok(door, sql), CanonPolicy())
    var out = String("")
    for r in range(text.num_rows()):
        out += text.row_text(r) + "\n"
    return out^


def _count(mut door: SqlDoor, sql: String) raises -> Int:
    """Run the COPY `sql` through libkomira: its plan is bound here and
    encoded with the statement's write target."""
    var statement = parse_sql(tokenize(sql))
    var bound = bind_statement(statement, door.catalog, ParquetFooters())
    var target = WriteTarget(
        bound.dest_path, bound.fmt, bound.codec, bound.partition_by.copy()
    )
    var bytes = plan_to_bytes_with_write_target(bound.take_plan(), target)
    var batch = only_batch(door.door.run(bytes))
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.schema.field_name(0), "Count")
    return Int(batch.column_at(0).as_primitive[DType.int64]().get(0))


def _refusal(mut door: SqlDoor, sql: String, step: String, reason: String) raises:
    """`sql` is refused at `step`. "parse" and "bind" are this process's
    parser and SQL binder, with `reason` as it is; a COPY they accept goes to
    libkomira, whose refusal at its bind or execute step has `reason` behind
    the step's name."""
    var refused = False
    var got_step = String(STEP_PARSE)
    var got_reason = String("")
    var want = reason
    var bytes = List[UInt8]()
    var bound_here = False
    try:
        var statement = parse_sql(tokenize(sql))
        got_step = String(STEP_BIND)
        var bound = bind_statement(statement, door.catalog, ParquetFooters())
        var target = WriteTarget(
            bound.dest_path, bound.fmt, bound.codec, bound.partition_by.copy()
        )
        bytes = plan_to_bytes_with_write_target(bound.take_plan(), target)
        bound_here = True
    except e:
        refused = True
        got_reason = String(e)
    if bound_here:
        var r = door.door.refusal(bytes)
        refused = True
        if r.step == REFUSED_AT_BIND:
            got_step = String(STEP_BIND)
        elif r.step == REFUSED_AT_EXECUTE:
            got_step = String(_STEP_EXECUTE)
        else:
            got_step = String(r.step)
        got_reason = r.message
        want = step + ": " + reason
    assert_true(refused, "not refused: " + sql)
    assert_equal(got_step, step, sql)
    assert_equal(got_reason, want, sql)


def _context() raises -> SqlDoor:
    return SqlDoor.open(workers=2)


def test_year_and_month_make_the_tree_duckdb_writes() raises:
    var door = _context()
    var d = _dir("tree")
    var out = d + "/out"
    assert_equal(
        _count(
            door,
            "COPY (SELECT id, amount, year, month FROM " + _sales(d) + ") TO '"
            + out + "' (FORMAT parquet, PARTITION_BY (year, month))",
        ),
        5,
    )
    assert_equal(
        _files(out),
        "year=2027/month=1/data_0.parquet\n"
        "year=2027/month=2/data_0.parquet\n"
        "year=2028/month=1/data_0.parquet\n",
    )
    assert_equal(
        _rows(
            door,
            "SELECT id, amount, year, month FROM read_parquet('" + out
            + "/**/*.parquet', hive_partitioning = true) ORDER BY id",
        ),
        _rows(door, "SELECT id, amount, year, month FROM " + _sales(d) + " ORDER BY id"),
    )
    var back = _ok(
        door,
        "SELECT * FROM read_parquet('" + out + "/**/*.parquet', hive_partitioning = true)",
    )
    assert_equal(back.num_columns(), 4)
    assert_equal(back.schema.field_name(2), "month")
    assert_equal(back.schema.field_name(3), "year")
    assert_true(back.schema.field_arrow_type(3) == ArrowType.INT64)
    assert_equal(
        _rows(
            door,
            "SELECT * FROM read_parquet('" + out
            + "/year=2027/month=1/data_0.parquet', hive_partitioning = false)"
            " ORDER BY id",
        ),
        _rows(
            door,
            "SELECT id, amount FROM " + _sales(d)
            + " WHERE year = 2027 AND month = 1 ORDER BY id",
        ),
    )


def test_one_column_to_gzip_csv() raises:
    var door = _context()
    var d = _dir("csv")
    assert_equal(
        _count(
            door,
            "COPY (SELECT id, region FROM " + _sales(d) + " ORDER BY id) TO '" + d
            + "/out/' (FORMAT csv, COMPRESSION gzip, PARTITION_BY region)",
        ),
        5,
    )
    assert_equal(
        _files(d + "/out"), "region=east/data_0.csv.gz\nregion=west/data_0.csv.gz\n"
    )


def _put_keys(path: String) raises:
    """`keys.parquet` at `path`: id BIGINT 1..5 and a nullable VARCHAR k of
    'a/b', 'sp ace', NULL, '' and 'é', written directly (no SQL expression
    can make a VARCHAR NULL beside string values today)."""
    var ids = PrimitiveArray[DType.int64].allocate(5)
    for i in range(5):
        ids.set(i, Int64(i + 1))
    var ks = List[String]()
    ks.append("a/b")
    ks.append("sp ace")
    ks.append("")
    ks.append("")
    ks.append("é")
    var valid = List[Bool]()
    for i in range(5):
        valid.append(i != 2)
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    sb.add_field(Field("k", ArrowType.STRING, True))
    var rb = RecordBatchBuilder()
    rb.add_column(Column.from_primitive[DType.int64](ids^))
    rb.add_column(Column.from_string(StringArray.from_strings_with_validity(ks, valid)))
    var bytes = write_record_batch_to_parquet_bytes(rb.build(sb.build()))
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()


def test_escaped_null_and_empty_values() raises:
    var door = _context()
    var d = _dir("escaped")
    var out = d + "/out"
    _put_keys(d + "/keys.parquet")
    assert_equal(
        _count(
            door,
            "COPY (SELECT id, k FROM read_parquet('" + d + "/keys.parquet')) TO '"
            + out + "' (FORMAT parquet, PARTITION_BY (k))",
        ),
        5,
    )
    assert_equal(
        _files(out),
        "k=%C3%A9/data_0.parquet\n"
        "k=/data_0.parquet\n"
        "k=__HIVE_DEFAULT_PARTITION__/data_0.parquet\n"
        "k=a%2Fb/data_0.parquet\n"
        "k=sp%20ace/data_0.parquet\n",
    )
    assert_equal(
        _rows(
            door,
            "SELECT k FROM read_parquet('" + out
            + "/k=a%2Fb/*.parquet', hive_partitioning = true)",
        ),
        _rows(door, "SELECT 'a/b' AS k FROM generate_series(1, 1)"),
    )
    # komira's reader does not read a NULL or an empty partition yet: each is
    # refused by name, with the file it was found in.
    var null_dir = out + "/k=__HIVE_DEFAULT_PARTITION__"
    var null_back = door.ask(
        "SELECT * FROM read_parquet('" + null_dir
        + "/*.parquet', hive_partitioning = true)",
    )
    assert_true(null_back.refused(), "a NULL partition was read")
    assert_equal(
        null_back.reason,
        "HIVE_PARTITION_VALUE_UNSUPPORTED: the value of 'k' in '" + null_dir
        + "/data_0.parquet' is a NULL partition, which is not read yet",
    )
    var empty_dir = out + "/k="
    var empty_back = door.ask(
        "SELECT * FROM read_parquet('" + empty_dir
        + "/*.parquet', hive_partitioning = true)",
    )
    assert_true(empty_back.refused(), "an empty partition was read")
    assert_equal(
        empty_back.reason,
        "HIVE_PARTITION_VALUE_UNSUPPORTED: the value of 'k' in '" + empty_dir
        + "/data_0.parquet' is empty",
    )


def test_an_empty_result_makes_an_empty_directory() raises:
    var door = _context()
    var d = _dir("empty")
    assert_equal(
        _count(
            door,
            "COPY (SELECT id, year FROM " + _sales(d) + " WHERE id < 0) TO '" + d
            + "/out' (FORMAT parquet, PARTITION_BY (year))",
        ),
        0,
    )
    assert_true(isdir(d + "/out"))
    assert_equal(len(listdir(d + "/out")), 0)


def test_refusals_touch_nothing() raises:
    var door = _context()
    var d = _dir("refused")
    var src = "COPY (SELECT id, amount, year FROM " + _sales(d) + ") TO '"
    makedirs(d + "/full", exist_ok=True)
    with open(d + "/full/old.txt", "w") as f:
        f.write("old")
    _refusal(
        door,
        src + d + "/full' (FORMAT parquet, PARTITION_BY (year))",
        String(STEP_BIND),
        String(_COPY_TARGET_EXISTS) + ": COPY ... TO '" + d + "/full' (PARTITION_BY"
        " (year)): the directory is not empty; OVERWRITE, OVERWRITE_OR_IGNORE and"
        " APPEND are not supported",
    )
    assert_equal(_files(d + "/full"), "old.txt\n")
    _refusal(
        door,
        src + d + "/sales.csv' (FORMAT parquet, PARTITION_BY (year))",
        String(STEP_BIND),
        String(_COPY_TARGET_EXISTS) + ": COPY ... TO '" + d + "/sales.csv'"
        " (PARTITION_BY (year)): it is a file, not a directory; OVERWRITE is not"
        " supported",
    )
    _refusal(
        door,
        src + d + "/no/out' (FORMAT parquet, PARTITION_BY (year))",
        String(STEP_BIND),
        String(_STORAGE_NOT_FOUND) + ": COPY ... TO '" + d + "/no/out' (PARTITION_BY"
        " (year)): the directory '" + d + "/no' does not exist",
    )
    _refusal(
        door,
        src + "s3://bucket/out' (FORMAT parquet, PARTITION_BY (year))",
        String(STEP_BIND),
        String(_STORAGE_URL_REFUSED)
        + ": COPY ... TO 's3://bucket/out': only a local file path is written",
    )
    _refusal(
        door,
        src + d + "/out' (FORMAT parquet, PARTITION_BY (day))",
        String(STEP_BIND),
        "SQL bind error: COPY ... PARTITION_BY names column 'day', which is not"
        " a column of the query's result (id, amount, year)",
    )
    _refusal(
        door,
        "COPY (SELECT year FROM " + _sales(d) + ") TO '" + d
        + "/out' (FORMAT parquet, PARTITION_BY (year))",
        String(STEP_BIND),
        "SQL bind error: COPY ... PARTITION_BY names every column of the result"
        " (year): no column is left to write in the files",
    )
    _refusal(
        door,
        "COPY (SELECT id, year, CAST(amount AS DOUBLE) AS f FROM " + _sales(d)
        + ") TO '" + d + "/out' (FORMAT parquet, PARTITION_BY (year, f))",
        String(_STEP_EXECUTE),
        String(_COPY_TYPE_UNSUPPORTED) + ": COPY ... TO '" + d + "/out' (PARTITION_BY"
        " (year, f)): column 'f' has type " + String(ArrowType.FLOAT64)
        + ", which is not written as a partition directory name yet",
    )
    _refusal(
        door,
        src + d + "/out' (FORMAT json, PARTITION_BY (year))",
        String(STEP_PARSE),
        "SQL not supported: COPY option PARTITION_BY applies to FORMAT 'parquet'"
        " or 'csv', not 'json' (DuckDB refuses it for JSON too)",
    )
    assert_false(exists(d + "/out"))
    assert_false(exists(d + "/no"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
