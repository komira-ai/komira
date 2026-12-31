# =============================================================================
# SqlShell: COPY (query) TO '<dir>' (..., PARTITION_BY (<columns>))
# =============================================================================
#
# Each COPY runs through `SqlShell`: parsed and bound in this process, its plan
# encoded with the statement's write target, and the bytes run by libkomira's
# plan door. The trees are the ones `run_sql` writes (the pinned DuckDB's
# names and layout, test_run_sql_copy_partitioned.mojo): the same inputs, the
# same file names, the same read-back checks and the same refusals. A COPY the
# parser or the SQL binder refuses never reaches libkomira (steps `parse` and
# `bind`, the binder's text); a target the write refuses is libkomira's, with
# its step and message.
#
# Each test writes its own input CSV (sales.csv: id, amount, year, month,
# region; five rows over three (year, month) pairs and two regions) under the
# test's scratch directory and copies from read_csv over it; the escaped-value
# test writes a Parquet input of its own, which holds a VARCHAR NULL. A tree is
# read back through the shell itself.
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
#     written with a trailing `/` writes `region=<r>/data_0.csv.gz`. Catches
#     a CSV partitioned write that drops the codec's extension or the
#     directory level.
#   * test_escaped_null_and_empty_values: a value with `/`, one with a space
#     and a multi-byte character are URL-escaped, the empty string is the
#     directory `k=` and NULL is `k=__HIVE_DEFAULT_PARTITION__`; komira reads
#     an escaped directory back as its value; komira's reader refuses the
#     NULL directory and the empty one, each by name with its whole message
#     (it does not read either yet). Catches a value written unescaped into a
#     directory name, a NULL written as an empty name, and a refusal that
#     loses the name of the file it was found in.
#   * test_an_empty_result_makes_an_empty_directory: no row makes the target
#     directory and nothing in it, and answers 0. Catches an empty result that
#     makes no directory or a file with no rows.
#   * test_refusals_touch_nothing: a target directory holding a file, a
#     target that is a file, a missing parent directory and a URL target are
#     refused by libkomira at its bind step; a PARTITION_BY column the result
#     does not have, or that covers every column, by the SQL binder at bind;
#     a FLOAT partition column by libkomira at its execute step; FORMAT json
#     by the parser at parse, ending with the place the text stopped; each
#     with its whole message (libkomira's behind the step's name), and no
#     file or directory is made or changed. Catches a refusal that is raised
#     after a directory is made or a file is changed, and a message that
#     differs from run_sql's.
#   * test_task_examples_write_and_read_a_partitioned_tree: documentation task
#     examples 97 (write a dataset partitioned by a column) and 98 (read a
#     partitioned dataset, skipping the partitions it does not need), their
#     SQL unchanged but for each file or directory name, which is a path under
#     the test's scratch directory: each statement answers exactly what the
#     example documents, and the tree has the files DuckDB writes after each
#     partitioned COPY (example 98's COPY has literal rows and no FROM).
#     Catches a partitioned COPY of literal rows that writes no tree, a hive
#     read that returns a partition column wrong, and a partition filter that
#     returns rows of other partitions.

from std.os import listdir, makedirs
from std.os.path import exists, isdir
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from arrow.string_array import StringArray
from arrow.table import Table
from parquet_writer.record_batch_writer import write_record_batch_to_parquet_bytes
from runtime_paths import test_tmpdir
from sql_shell import STEP_BIND, STEP_EXECUTE, STEP_PARSE, SqlShell

comptime _COPY_TARGET_EXISTS = "COPY_TARGET_EXISTS"
comptime _COPY_TYPE_UNSUPPORTED = "COPY_TYPE_UNSUPPORTED"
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
    var d = test_tmpdir() + "/shell_copy_partitioned_" + name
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


def _cell(batch: RecordBatch, r: Int, c: Int) raises -> String:
    if batch.schema.field_arrow_type(c) == ArrowType.INT32:
        return String(batch.column_at(c).as_primitive[DType.int32]().get(r))
    if batch.schema.field_arrow_type(c) == ArrowType.INT64:
        return String(batch.column_at(c).as_primitive[DType.int64]().get(r))
    if batch.schema.field_arrow_type(c) == ArrowType.STRING:
        return String(batch.column_as_string(c).get(r))
    raise Error("a cell of a type the test does not print: " + batch.schema.field_name(c))


def _ok(mut shell: SqlShell, sql: String) raises -> RecordBatch:
    var table: Table
    try:
        table = shell.run(sql)
    except e:
        raise Error("refused: " + e.message + " -- " + sql)
    return table^.to_record_batch()


def _rows(mut shell: SqlShell, sql: String) raises -> String:
    """The rows of `sql`'s answer, one per line, cells joined by a space, with
    no schema: a partition column read back is NOT NULL where the query's
    column is nullable, and only the values are compared here."""
    var batch = _ok(shell, sql)
    var out = String("")
    for r in range(batch.num_rows()):
        for c in range(batch.num_columns()):
            if c > 0:
                out += " "
            out += _cell(batch, r, c)
        out += "\n"
    return out^


def _count(mut shell: SqlShell, sql: String) raises -> Int:
    """The `Count` the COPY `sql` answers."""
    var batch = _ok(shell, sql)
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.num_columns(), 1)
    assert_equal(batch.schema.field_name(0), "Count")
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT64)
    return Int(batch.column_at(0).as_primitive[DType.int64]().get(0))


def _refused(mut shell: SqlShell, sql: String, step: String, message: String) raises:
    """`sql` is refused at `step` with the whole `message`."""
    var got_step = String("")
    var got_message = String("")
    var refused = False
    try:
        _ = shell.run(sql)
    except e:
        refused = True
        got_step = e.step
        got_message = e.message
    assert_true(refused, "not refused: " + sql)
    assert_equal(got_step, step, sql)
    assert_equal(got_message, message, sql)


def test_year_and_month_make_the_tree_duckdb_writes() raises:
    var shell = SqlShell(workers=2)
    var d = _dir("tree")
    var out = d + "/out"
    assert_equal(
        _count(
            shell,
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
            shell,
            "SELECT id, amount, year, month FROM read_parquet('" + out
            + "/**/*.parquet', hive_partitioning = true) ORDER BY id",
        ),
        _rows(shell, "SELECT id, amount, year, month FROM " + _sales(d) + " ORDER BY id"),
    )
    var back = _ok(
        shell,
        "SELECT * FROM read_parquet('" + out + "/**/*.parquet', hive_partitioning = true)",
    )
    assert_equal(back.num_columns(), 4)
    assert_equal(back.schema.field_name(2), "month")
    assert_equal(back.schema.field_name(3), "year")
    assert_true(back.schema.field_arrow_type(3) == ArrowType.INT64)
    assert_equal(
        _rows(
            shell,
            "SELECT * FROM read_parquet('" + out
            + "/year=2027/month=1/data_0.parquet', hive_partitioning = false)"
            " ORDER BY id",
        ),
        _rows(
            shell,
            "SELECT id, amount FROM " + _sales(d)
            + " WHERE year = 2027 AND month = 1 ORDER BY id",
        ),
    )


def test_one_column_to_gzip_csv() raises:
    var shell = SqlShell(workers=2)
    var d = _dir("csv")
    assert_equal(
        _count(
            shell,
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
    var shell = SqlShell(workers=2)
    var d = _dir("escaped")
    var out = d + "/out"
    _put_keys(d + "/keys.parquet")
    assert_equal(
        _count(
            shell,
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
            shell,
            "SELECT k FROM read_parquet('" + out
            + "/k=a%2Fb/*.parquet', hive_partitioning = true)",
        ),
        "a/b\n",
    )
    # komira's reader does not read a NULL or an empty partition yet: each is
    # refused by name, with the file it was found in.
    var null_dir = out + "/k=__HIVE_DEFAULT_PARTITION__"
    _refused(
        shell,
        "SELECT * FROM read_parquet('" + null_dir
        + "/*.parquet', hive_partitioning = true)",
        String(STEP_BIND),
        "bind: HIVE_PARTITION_VALUE_UNSUPPORTED: the value of 'k' in '" + null_dir
        + "/data_0.parquet' is a NULL partition, which is not read yet",
    )
    var empty_dir = out + "/k="
    _refused(
        shell,
        "SELECT * FROM read_parquet('" + empty_dir
        + "/*.parquet', hive_partitioning = true)",
        String(STEP_BIND),
        "bind: HIVE_PARTITION_VALUE_UNSUPPORTED: the value of 'k' in '" + empty_dir
        + "/data_0.parquet' is empty",
    )


def test_an_empty_result_makes_an_empty_directory() raises:
    var shell = SqlShell(workers=2)
    var d = _dir("empty")
    assert_equal(
        _count(
            shell,
            "COPY (SELECT id, year FROM " + _sales(d) + " WHERE id < 0) TO '" + d
            + "/out' (FORMAT parquet, PARTITION_BY (year))",
        ),
        0,
    )
    assert_true(isdir(d + "/out"))
    assert_equal(len(listdir(d + "/out")), 0)


def test_refusals_touch_nothing() raises:
    var shell = SqlShell(workers=2)
    var d = _dir("refused")
    var src = "COPY (SELECT id, amount, year FROM " + _sales(d) + ") TO '"
    makedirs(d + "/full", exist_ok=True)
    with open(d + "/full/old.txt", "w") as f:
        f.write("old")
    _refused(
        shell,
        src + d + "/full' (FORMAT parquet, PARTITION_BY (year))",
        String(STEP_BIND),
        "bind: " + String(_COPY_TARGET_EXISTS) + ": COPY ... TO '" + d
        + "/full' (PARTITION_BY (year)): the directory is not empty; OVERWRITE,"
        " OVERWRITE_OR_IGNORE and APPEND are not supported",
    )
    assert_equal(_files(d + "/full"), "old.txt\n")
    _refused(
        shell,
        src + d + "/sales.csv' (FORMAT parquet, PARTITION_BY (year))",
        String(STEP_BIND),
        "bind: " + String(_COPY_TARGET_EXISTS) + ": COPY ... TO '" + d
        + "/sales.csv' (PARTITION_BY (year)): it is a file, not a directory;"
        " OVERWRITE is not supported",
    )
    _refused(
        shell,
        src + d + "/no/out' (FORMAT parquet, PARTITION_BY (year))",
        String(STEP_BIND),
        "bind: " + String(_STORAGE_NOT_FOUND) + ": COPY ... TO '" + d
        + "/no/out' (PARTITION_BY (year)): the directory '" + d
        + "/no' does not exist",
    )
    _refused(
        shell,
        src + "s3://bucket/out' (FORMAT parquet, PARTITION_BY (year))",
        String(STEP_BIND),
        "bind: " + String(_STORAGE_URL_REFUSED)
        + ": COPY ... TO 's3://bucket/out': only a local file path is written",
    )
    _refused(
        shell,
        src + d + "/out' (FORMAT parquet, PARTITION_BY (day))",
        String(STEP_BIND),
        "bind: SQL bind error: COPY ... PARTITION_BY names column 'day', which"
        " is not a column of the query's result (id, amount, year)",
    )
    _refused(
        shell,
        "COPY (SELECT year FROM " + _sales(d) + ") TO '" + d
        + "/out' (FORMAT parquet, PARTITION_BY (year))",
        String(STEP_BIND),
        "bind: SQL bind error: COPY ... PARTITION_BY names every column of the"
        " result (year): no column is left to write in the files",
    )
    _refused(
        shell,
        "COPY (SELECT id, year, CAST(amount AS DOUBLE) AS f FROM " + _sales(d)
        + ") TO '" + d + "/out' (FORMAT parquet, PARTITION_BY (year, f))",
        String(STEP_EXECUTE),
        "execute: " + String(_COPY_TYPE_UNSUPPORTED) + ": COPY ... TO '" + d
        + "/out' (PARTITION_BY (year, f)): column 'f' has type "
        + String(ArrowType.FLOAT64)
        + ", which is not written as a partition directory name yet",
    )
    var json = src + d + "/out' (FORMAT json, PARTITION_BY (year))"
    _refused(
        shell,
        json,
        String(STEP_PARSE),
        "parse: SQL not supported: COPY option PARTITION_BY applies to FORMAT"
        " 'parquet' or 'csv', not 'json' (DuckDB refuses it for JSON too) at"
        " line 1, column " + String(json.byte_length() + 1),
    )
    assert_false(exists(d + "/out"))
    assert_false(exists(d + "/no"))


def test_task_examples_write_and_read_a_partitioned_tree() raises:
    var shell = SqlShell(workers=2)
    var d = test_tmpdir() + "/shell_copy_partitioned_examples"
    makedirs(d, exist_ok=True)

    # Example 97: write a dataset partitioned by a column.
    var csv = d + "/sales.csv"
    var by_month = d + "/sales_by_month"
    assert_equal(
        _rows(
            shell,
            "COPY (SELECT 1 AS order_id, 120 AS amount, 2027 AS year, 1 AS month"
            " UNION ALL SELECT 2, 40, 2027, 2 UNION ALL SELECT 3, 75, 2028, 1"
            " UNION ALL SELECT 4, 200, 2027, 1) TO '" + csv
            + "' (FORMAT csv, HEADER true);",
        ),
        "4\n",
    )
    assert_equal(
        _rows(
            shell,
            "COPY (SELECT order_id, amount, year, month FROM read_csv('" + csv
            + "') ORDER BY order_id) TO '" + by_month
            + "' (FORMAT parquet, PARTITION_BY (year, month));",
        ),
        "4\n",
    )
    assert_equal(
        _files(by_month),
        "year=2027/month=1/data_0.parquet\n"
        "year=2027/month=2/data_0.parquet\n"
        "year=2028/month=1/data_0.parquet\n",
    )
    var p1 = by_month + "/year=2027/month=1/data_0.parquet"
    var p2 = by_month + "/year=2027/month=2/data_0.parquet"
    var p3 = by_month + "/year=2028/month=1/data_0.parquet"
    assert_equal(
        _rows(
            shell,
            "SELECT file, n FROM (SELECT 'year=2027/month=1/data_0.parquet' AS"
            " file, count(*) AS n FROM read_parquet('" + p1
            + "') UNION ALL SELECT 'year=2027/month=2/data_0.parquet',"
            " count(*) FROM read_parquet('" + p2
            + "') UNION ALL SELECT 'year=2028/month=1/data_0.parquet',"
            " count(*) FROM read_parquet('" + p3
            + "')) AS files ORDER BY file;",
        ),
        "year=2027/month=1/data_0.parquet 2\n"
        "year=2027/month=2/data_0.parquet 1\n"
        "year=2028/month=1/data_0.parquet 1\n",
    )
    assert_equal(
        _rows(
            shell,
            "SELECT order_id, amount, year, month FROM read_parquet('" + by_month
            + "/**/*.parquet', hive_partitioning = true) ORDER BY order_id;",
        ),
        "1 120 2027 1\n2 40 2027 2\n3 75 2028 1\n4 200 2027 1\n",
    )
    assert_equal(
        _rows(
            shell,
            "SELECT order_id FROM read_parquet('" + by_month
            + "/**/*.parquet', hive_partitioning = true) WHERE year = 2027 AND"
            " month = 1 ORDER BY order_id;",
        ),
        "1\n4\n",
    )

    # Example 98: read a partitioned dataset, skipping the partitions it does
    # not need.
    var sales = d + "/sales"
    assert_equal(
        _rows(
            shell,
            "COPY (SELECT 1 AS order_id, 120 AS amount, 2028 AS yr, 'east' AS"
            " region UNION ALL SELECT 2, 80, 2028, 'east' UNION ALL SELECT 3,"
            " 45, 2028, 'west' UNION ALL SELECT 4, 200, 2029, 'east' UNION ALL"
            " SELECT 5, 150, 2029, 'east' UNION ALL SELECT 6, 60, 2029, 'west')"
            " TO '" + sales + "' (FORMAT parquet, PARTITION_BY (yr, region));",
        ),
        "6\n",
    )
    assert_equal(
        _files(sales),
        "yr=2028/region=east/data_0.parquet\n"
        "yr=2028/region=west/data_0.parquet\n"
        "yr=2029/region=east/data_0.parquet\n"
        "yr=2029/region=west/data_0.parquet\n",
    )
    assert_equal(
        _rows(
            shell,
            "SELECT order_id, yr, region FROM read_parquet('" + sales
            + "/**/*.parquet', hive_partitioning = true) WHERE yr = 2029 ORDER"
            " BY order_id;",
        ),
        "4 2029 east\n5 2029 east\n6 2029 west\n",
    )
    assert_equal(
        _rows(
            shell,
            "SELECT region, count(*) AS n FROM read_parquet('" + sales
            + "/**/*.parquet', hive_partitioning = true) WHERE yr = 2029 GROUP"
            " BY region ORDER BY region;",
        ),
        "east 2\nwest 1\n",
    )
    assert_equal(
        _rows(
            shell,
            "SELECT order_id, region FROM read_parquet('" + sales
            + "/**/*.parquet', hive_partitioning = true) ORDER BY order_id;",
        ),
        "1 east\n2 east\n3 west\n4 east\n5 east\n6 west\n",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
