# =============================================================================
# SqlShell against libkomira, held to the pinned DuckDB and to literal texts
# =============================================================================
#
# Covers `SqlShell` over libkomira itself (found by name on the loader's
# search path, which the build gives the test): each statement runs through
# the shell (bind and encode here, then the plan door). An answer is held to
# the pinned DuckDB's answer to the same SQL over the same rows (the
# `:shell_oracle` target runs tests/shell/cases.sql, whose header says what it
# writes), compared as canonical text (komira_plan_harness: DuckDB's TSV read
# under the shell's schema, so the column names and every cell are compared,
# and the column types are the shell's own);
# a CSV or JSON file COPY writes is held to the bytes DuckDB's COPY writes for
# the same query; a refusal is held to its step and its whole text, a literal.
#
# The table `sales` (and `gone`, `kept`, `copied`, `refused`) is the shell's
# own COPY of tests/shell/sales.csv (a STRING column `g` and a DOUBLE column
# `v`: a 1.5, b 2.25, a 3.0, c 0.5) to a Parquet file, registered from it;
# DuckDB reads the same CSV file.
#
# What each test proves:
#   * test_queries_answer_what_duckdb_answers: a filter with a sort, a
#     grouped aggregate, a self-join and a read_csv relation give DuckDB's
#     answer; the plan bytes of a query carry no write target.
#   * test_a_copy_writes_what_duckdb_writes: COPY to a CSV, a JSON and a
#     Parquet file answers one row, the BIGINT column `Count` holding 4; the
#     CSV and JSON files hold the bytes DuckDB's COPY writes, and the Parquet
#     file, read back through the shell, holds DuckDB's rows.
#   * test_refusals_are_libkomiras_text: a parse error on line 2, a bind
#     error, CREATE TABLE AS, a COPY to a URL, a CSV COPY with lz4 and a query
#     the engine refuses at `execute` are each refused at their step with
#     their text, word for word.
#   * test_a_removed_file_is_refused_and_the_shell_runs_on: a table whose file
#     is removed after it was registered is refused at `lower` (where
#     libkomira reads the scan's footers) with its text, naming the file, and the same shell then answers a query over
#     another table as DuckDB does.
#   * test_a_missing_file_is_not_registered: register_parquet of a path with
#     no file raises the registration text, naming the path, and registers
#     nothing.
#   * test_a_from_less_select_answers_its_row: SELECT 1 AS n, with no FROM,
#     runs through libkomira and is one row, an INT32 column `n` that is not
#     NULL, holding 1.
#   * test_from_less_literal_columns_keep_their_types: one row of an integer
#     (INT32 42), a decimal (DECIMAL(4, 2) 2.50), a string ("x"), a boolean
#     (true) and a NULL (a CASE with no branch taken: INT64, NULL), each with
#     its value and its type.
#   * test_a_union_all_of_literal_rows: three FROM-less SELECTs joined by
#     UNION ALL are three rows (1, a), (2, b), (3, c) of an INT32 and a STRING
#     column.
#   * test_a_copy_of_a_from_less_select_reads_back: COPY of a UNION ALL of
#     literal rows to a CSV file writes DuckDB's bytes, `n,s`, `1,x`, `2,y`;
#     COPY of typed literals (an INTEGER cast, a DECIMAL(4, 2), a string, a
#     boolean) to a Parquet file reads back through the shell with each
#     column's type and value.
#   * test_from_less_refusals_stay_refusals: SELECT * with no FROM (DuckDB's
#     "* expression without FROM clause") and a bare NULL column (a NULL
#     literal with no type) are still refused at `bind`, each naming its
#     reason.
from std.os import remove
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.record_batch import RecordBatch
from arrow.table import Table
from komira_plan_harness import (
    CanonPolicy,
    compare_canon,
    duckdb_tsv_canon,
    parse_duckdb_tsv,
    render_table,
)
from runtime_paths import data_path, read_data, test_tmpdir
from sql_shell import SqlShell

comptime _WORKERS = 2


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _scratch(name: String) raises -> String:
    return test_tmpdir() + "/" + name


def _refusal(mut shell: SqlShell, sql: String) raises -> String:
    """The shell's refusal of `sql`, `<step>: <reason>`; fails when it
    answers."""
    try:
        _ = shell.run(sql)
    except e:
        return e.message
    assert_true(False, "answered, not refused: " + sql)
    return String("")


def _as_duckdb(mut shell: SqlShell, sql: String, tsv: String) raises:
    """The shell's answer to `sql` is DuckDB's answer in the staged file
    `tsv`, row for row in order; fails naming the first difference."""
    var actual = render_table(shell.run(sql), CanonPolicy.total())
    var expected = duckdb_tsv_canon(parse_duckdb_tsv(read_data(tsv)), actual)
    var report = compare_canon(expected, actual)
    assert_true(report.ok(), sql + ": " + String(report))


def _assert_count(var table: Table, n: Int64) raises:
    """`table` is a COPY's answer: one row, the BIGINT column `Count`,
    holding `n`."""
    var batch = table^.to_record_batch()
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.num_columns(), 1)
    assert_equal(batch.schema.field_name(0), "Count")
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT64)
    assert_equal(batch.column_at(0).as_primitive[DType.int64]().get(0), n)


def _sales(mut shell: SqlShell, stem: String) raises -> String:
    """Table `<stem>` registered on `shell`: the shell's COPY of
    tests/shell/sales.csv to a Parquet file. Returns its path."""
    var parquet = _scratch(stem + ".parquet")
    _assert_count(
        shell.run(
            "COPY (SELECT * FROM read_csv('" + data_path("sales.csv") + "')) TO '"
            + parquet + "'"
        ),
        4,
    )
    shell.register_parquet(stem, parquet)
    return parquet^


def test_queries_answer_what_duckdb_answers() raises:
    var shell = SqlShell(workers=_WORKERS)
    _ = _sales(shell, "sales")
    _as_duckdb(shell, "SELECT g, v FROM sales WHERE v > 1 ORDER BY v DESC", "filter.tsv")
    _as_duckdb(
        shell, "SELECT g, sum(v) AS total, count(*) AS n FROM sales GROUP BY g ORDER BY g", "group.tsv"
    )
    _as_duckdb(
        shell,
        "SELECT a.g, b.v FROM sales a JOIN sales b ON a.g = b.g ORDER BY a.g, b.v",
        "self_join.tsv",
    )
    _as_duckdb(
        shell, "SELECT k FROM read_csv('" + data_path("plain.csv") + "') ORDER BY k", "plain.tsv"
    )
    assert_false(shell.plan_bytes("SELECT g FROM sales").writes)


def test_a_copy_writes_what_duckdb_writes() raises:
    var shell = SqlShell(workers=_WORKERS)
    _ = _sales(shell, "copied")
    for ext in ["csv", "json", "parquet"]:
        var path = _scratch("copied_out." + String(ext))
        var copy = "COPY (SELECT g, v FROM copied ORDER BY v) TO '" + path + "'"
        assert_true(shell.plan_bytes(copy).writes)
        _assert_count(shell.run(copy), 4)
        var written = _read(path)
        assert_true(len(written) > 0, String(ext))
        if String(ext) == "parquet":
            _as_duckdb(
                shell, "SELECT g, v FROM read_parquet('" + path + "') ORDER BY v", "copy_rows.tsv"
            )
        else:
            assert_equal(
                String(unsafe_from_utf8=Span(written)),
                read_data("copy." + String(ext)),
                String(ext) + ": the file is not the one DuckDB writes",
            )


def test_refusals_are_libkomiras_text() raises:
    var shell = SqlShell(workers=_WORKERS)
    _ = _sales(shell, "refused")
    var out = _scratch("out.csv")
    var statements: List[String] = [
        "SELECT g\nFRM refused",
        "SELECT nope FROM refused",
        "CREATE TABLE u AS SELECT g FROM refused",
        "COPY refused TO 's3://bucket/out.parquet'",
        "COPY refused TO '" + out + "' (COMPRESSION lz4)",
        "SELECT min(g) FROM refused",
    ]
    var steps = ["parse", "bind", "bind", "bind", "bind", "execute"]
    var texts: List[String] = [
        "parse: SQL syntax error: unexpected trailing tokens after query at line 2, column 5",
        "bind: SQL bind error: unknown column 'nope'",
        "bind: STATEMENT_NOT_A_QUERY: CREATE TABLE AS writes into a catalog"
        " table, and no catalog is bound; write COPY (<query>) TO"
        " '<file>.parquet' to write a file",
        "bind: STORAGE_URL_REFUSED: COPY ... TO 's3://bucket/out.parquet': only"
        " a local file path is written",
        "bind: COPY_COMPRESSION_UNSUPPORTED: COPY ... TO '" + out
        + "' (FORMAT csv, COMPRESSION lz4): CSV and JSON are written"
        " uncompressed, with gzip or with zstd",
        "execute: pipeline_exec: MIN (output column 0) cannot produce the"
        " declared output type string of column 0",
    ]
    var wrong = String("")
    for i in range(len(statements)):
        var sql = String(statements[i])
        var step = String("")
        var text = String("")
        try:
            _ = shell.run(sql)
        except e:
            step = e.step
            text = e.message
        if step != String(steps[i]) or text != texts[i]:
            wrong += (
                "\n  " + sql + "\n    got  " + step + " | " + text + "\n    want "
                + String(steps[i]) + " | " + texts[i]
            )
    assert_equal(wrong, String(""), "refusals not at their step with their text")


def test_a_removed_file_is_refused_and_the_shell_runs_on() raises:
    var shell = SqlShell(workers=_WORKERS)
    var path = _sales(shell, "gone")
    _ = _sales(shell, "kept")
    remove(path)
    var step = String("")
    var text = String("")
    try:
        _ = shell.run("SELECT g FROM gone")
    except e:
        step = e.step
        text = e.message
    assert_equal(step, String("lower"))
    assert_equal(text, "lower: parquet footer '" + path + "': no such file, or it cannot be read")
    _as_duckdb(shell, "SELECT count(*) AS n FROM kept", "count.tsv")


def test_a_missing_file_is_not_registered() raises:
    var shell = SqlShell(workers=_WORKERS)
    var path = _scratch("absent.parquet")
    var text = String("")
    try:
        shell.register_parquet("absent", path)
    except e:
        text = String(e)
    assert_equal(text, "parquet footer '" + path + "': no such file, or it cannot be read")
    assert_false(shell.catalog.has("absent"), "a missing file was registered")


def _answer(mut shell: SqlShell, sql: String) raises -> RecordBatch:
    """The shell's answer to `sql` as one batch."""
    return shell.run(sql).to_record_batch()


def test_a_from_less_select_answers_its_row() raises:
    var shell = SqlShell(workers=_WORKERS)
    var batch = _answer(shell, "SELECT 1 AS n")
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.num_columns(), 1)
    assert_equal(batch.schema.field_name(0), "n")
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT32)
    assert_false(batch.schema.field_nullable(0))
    assert_equal(batch.column_at(0).as_primitive[DType.int32]().get(0), Int32(1))


def test_from_less_literal_columns_keep_their_types() raises:
    var shell = SqlShell(workers=_WORKERS)
    var batch = _answer(
        shell,
        "SELECT 42 AS i, CAST('2.5' AS DECIMAL(4, 2)) AS d, 'x' AS s, true AS b,"
        " CASE WHEN 1 = 0 THEN CAST(7 AS BIGINT) END AS z",
    )
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.num_columns(), 5)
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT32)
    assert_equal(batch.column_at(0).as_primitive[DType.int32]().get(0), Int32(42))
    assert_true(batch.schema.field_arrow_type(1) == ArrowType.DECIMAL128)
    assert_equal(batch.schema.field_decimal_precision(1), 4)
    assert_equal(batch.schema.field_decimal_scale(1), 2)
    assert_equal(batch.column_at(1).as_decimal128().get_as_int(0), 250)
    assert_true(batch.schema.field_arrow_type(2) == ArrowType.STRING)
    assert_equal(String(batch.column_as_string(2).get(0)), "x")
    assert_true(batch.schema.field_arrow_type(3) == ArrowType.BOOL)
    assert_true(batch.column_as_boolean(3).get(0))
    assert_true(batch.schema.field_arrow_type(4) == ArrowType.INT64)
    assert_true(batch.schema.field_nullable(4))
    assert_true(batch.column_at(4).is_null_at(0))


def test_a_union_all_of_literal_rows() raises:
    var shell = SqlShell(workers=_WORKERS)
    var batch = _answer(
        shell,
        "SELECT 1 AS n, 'a' AS s UNION ALL SELECT 2, 'b' UNION ALL SELECT 3, 'c'"
        " ORDER BY n",
    )
    assert_equal(batch.num_rows(), 3)
    assert_equal(batch.schema.field_name(0), "n")
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT32)
    assert_equal(batch.schema.field_name(1), "s")
    assert_true(batch.schema.field_arrow_type(1) == ArrowType.STRING)
    var names = ["a", "b", "c"]
    for r in range(3):
        assert_equal(
            batch.column_at(0).as_primitive[DType.int32]().get(r), Int32(r + 1)
        )
        assert_equal(String(batch.column_as_string(1).get(r)), String(names[r]))


def test_a_copy_of_a_from_less_select_reads_back() raises:
    var shell = SqlShell(workers=_WORKERS)
    var csv = _scratch("literals.csv")
    var copy = "COPY (SELECT 1 AS n, 'x' AS s UNION ALL SELECT 2, 'y' ORDER BY n) TO '" + csv + "'"
    assert_true(shell.plan_bytes(copy).writes)
    _assert_count(shell.run(copy), 2)
    var written = String(unsafe_from_utf8=Span(_read(csv)))
    assert_equal(written, read_data("literals.csv"), "the CSV file is not the one DuckDB writes")
    assert_equal(written, "n,s\n1,x\n2,y\n")
    var parquet = _scratch("literals.parquet")
    _assert_count(
        shell.run(
            "COPY (SELECT CAST(42 AS INTEGER) AS i, CAST('2.5' AS DECIMAL(4, 2))"
            " AS d, 'x' AS s, true AS b) TO '" + parquet + "'"
        ),
        1,
    )
    var back = _answer(
        shell, "SELECT i, d, s, b FROM read_parquet('" + parquet + "')"
    )
    assert_equal(back.num_rows(), 1)
    assert_true(back.schema.field_arrow_type(0) == ArrowType.INT32)
    assert_equal(back.column_at(0).as_primitive[DType.int32]().get(0), Int32(42))
    assert_true(back.schema.field_arrow_type(1) == ArrowType.DECIMAL128)
    assert_equal(back.schema.field_decimal_precision(1), 4)
    assert_equal(back.schema.field_decimal_scale(1), 2)
    assert_equal(back.column_at(1).as_decimal128().get_as_int(0), 250)
    assert_true(back.schema.field_arrow_type(2) == ArrowType.STRING)
    assert_equal(String(back.column_as_string(2).get(0)), "x")
    assert_true(back.schema.field_arrow_type(3) == ArrowType.BOOL)
    assert_true(back.column_as_boolean(3).get(0))


def test_from_less_refusals_stay_refusals() raises:
    var shell = SqlShell(workers=_WORKERS)
    assert_equal(
        _refusal(shell, "SELECT *"),
        "bind: SQL bind error: * expression without FROM clause (a"
        " FROM-less SELECT has no columns to expand)",
    )
    var null = _refusal(shell, "SELECT NULL AS z")
    assert_true(null.startswith("bind: SQL not supported: a NULL literal "), null)


def main() raises:
    var suite = TestSuite()
    suite.test[test_queries_answer_what_duckdb_answers]()
    suite.test[test_a_copy_writes_what_duckdb_writes]()
    suite.test[test_refusals_are_libkomiras_text]()
    suite.test[test_a_removed_file_is_refused_and_the_shell_runs_on]()
    suite.test[test_a_missing_file_is_not_registered]()
    suite.test[test_a_from_less_select_answers_its_row]()
    suite.test[test_from_less_literal_columns_keep_their_types]()
    suite.test[test_a_union_all_of_literal_rows]()
    suite.test[test_a_copy_of_a_from_less_select_reads_back]()
    suite.test[test_from_less_refusals_stay_refusals]()
    suite^.run()
