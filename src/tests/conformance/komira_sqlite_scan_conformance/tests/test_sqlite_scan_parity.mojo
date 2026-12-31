# =============================================================================
# SQLite table reads against the pinned DuckDB's sqlite_scanner extension
# =============================================================================
#
# The table `t` of types.db (runner/main.mojo: a column for every row of the
# declared-type table of docs/design/database_source.md, five rows) is read by
# DuckDB (the :answers action: its sqlite_scanner extension, each line of
# oracle/cases.sql) and, by this test, through db_source_sqlite's table
# resolver (`build_binding` learns the schema, `open_scan` reads the rows).
#
#   * test_every_column_has_the_type_duckdb_gives_it: the Arrow type komira
#     learns for each column, in order, is the one DuckDB's type of the column
#     maps to (BIGINT int64, BOOLEAN bool, VARCHAR string, BLOB binary,
#     DOUBLE float64, DATE date32, TIMESTAMP timestamp[us]). DuckDB's type of
#     c_boolean is that of a CAST to BOOLEAN (oracle/cases.sql says why).
#   * test_every_column_has_the_type_the_design_table_gives_it: the same types
#     written out from the design's table, column by column, `FLOATING POINT`
#     (it contains INT) as int64 and a column with no declared type as binary.
#   * test_every_value_equals_duckdbs_rendering: each value of every column
#     but the BLOB columns', compared by value with DuckDB's text of it: the
#     int64 limits, doubles, dates, timestamps with and without a fraction,
#     text holding a TAB, a line feed and quotes, the empty string, NULLs, and
#     the stored 0 and 1 of c_boolean as false and true.
#   * test_a_boolean_column_reads_its_integers_as_booleans: c_boolean's five
#     rows by their own text: true, false, null, false, true.
#   * test_blob_columns_equal_duckdbs_hex: the two BLOB columns (one with no
#     declared type) as lower-case hex.
#   * test_int64_limits_are_read_whole: the largest and smallest int64.
#   * test_a_row_of_nulls_reads_as_nulls: every column but id of row 3.
#   * test_every_case_is_staged: each COPY line of cases.sql has its TSV, the
#     database is staged, and each TSV holds the five rows.

from std.pathlib import Path
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from db_source_sqlite import sqlite_table_resolver
from komira_plan_harness import (
    CanonPolicy,
    CanonText,
    arrow_type_name,
    compare_canon,
    duckdb_tsv_canon,
    parse_duckdb_tsv,
    render_batch,
)
from morsel.scan_morsel_resolver import ScanRequest
from runtime_paths import data_path, read_data
from scan_source.scan_params import ScanParams


def _params() raises -> ScanParams:
    var p = ScanParams()
    p.put_str(String("path"), data_path("types.db"))
    p.put_str(String("table"), String("t"))
    return p^


def _learned_types() raises -> String:
    """`<name>: <arrow type>` per column the resolver learns, one per line."""
    var r = sqlite_table_resolver(0)
    var binding = r.build_binding(_params())
    var out = String("")
    for i in range(binding.schema.num_columns()):
        var f = binding.schema.field_at(i)
        out += f.name + ": " + arrow_type_name(f.arrow_type) + "\n"
    return out^


def _komira_type_of(duckdb_type: String) -> String:
    """The Arrow type a DuckDB type of the sqlite extension corresponds to; a
    type this test has no mapping for stays spelt as DuckDB's, so it differs
    from every komira type."""
    if duckdb_type == "BIGINT":
        return String("int64")
    if duckdb_type == "BOOLEAN":
        return String("bool")
    if duckdb_type == "VARCHAR":
        return String("string")
    if duckdb_type == "BLOB":
        return String("binary")
    if duckdb_type == "DOUBLE":
        return String("float64")
    if duckdb_type == "DATE":
        return String("date32")
    if duckdb_type == "TIMESTAMP":
        return String("timestamp_us")
    return "duckdb:" + duckdb_type


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for the calling thread: epoll on Linux, kqueue on macOS."""
    comptime backend = BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


def _rendered(columns: List[String]) raises -> CanonText:
    """The canonical text of the table's rows, reading `columns` in order."""
    var r = sqlite_table_resolver(0)
    var binding = r.build_binding(_params())
    var reactor = _reactor()
    var opened = r.open_scan(
        ScanRequest(binding^, Optional[List[String]](columns.copy())), reactor
    )
    assert_equal(opened.num_batches(), 1)
    return render_batch(opened.batches[][0], CanonPolicy.total())


def test_every_column_has_the_type_duckdb_gives_it() raises:
    var want = parse_duckdb_tsv(read_data("types.tsv"))
    assert_equal(want.names[0], "column_name")
    assert_equal(want.names[1], "column_type")
    var expected = String("")
    for i in range(len(want.rows)):
        expected += (
            want.rows[i][0].value()
            + ": "
            + _komira_type_of(want.rows[i][1].value())
            + "\n"
        )
    assert_equal(_learned_types(), expected)


def test_every_column_has_the_type_the_design_table_gives_it() raises:
    assert_equal(
        _learned_types(),
        (
            "id: int64\n"
            "c_integer: int64\n"
            "c_int: int64\n"
            "c_bigint: int64\n"
            "c_tinyint: int64\n"
            "c_varchar: string\n"
            "c_character: string\n"
            "c_nchar: string\n"
            "c_clob: string\n"
            "c_text: string\n"
            "c_blob: binary\n"
            "c_untyped: binary\n"
            "c_real: float64\n"
            "c_float: float64\n"
            "c_double: float64\n"
            "c_double_precision: float64\n"
            "c_decimal: float64\n"
            "c_numeric: float64\n"
            "c_floating_point: int64\n"
            "c_date: date32\n"
            "c_datetime: timestamp_us\n"
            "c_timestamp: timestamp_us\n"
            "c_time: timestamp_us\n"
            "c_boolean: bool\n"
            "c_json: string\n"
        ),
    )


def test_every_value_equals_duckdbs_rendering() raises:
    var want = parse_duckdb_tsv(read_data("values.tsv"))
    assert_equal(len(want.names), 23)
    assert_equal(len(want.rows), 5)
    var actual = _rendered(want.names)
    var expected = duckdb_tsv_canon(want, actual)
    var report = compare_canon(expected, actual)
    assert_true(report.ok(), String(report))


def _rows_text(names: List[String], cells: List[List[String]]) -> String:
    var out = String("")
    for r in range(len(cells)):
        for c in range(len(names)):
            out += names[c] + "=" + cells[r][c] + "\n"
        out += "--\n"
    return out^


def test_blob_columns_equal_duckdbs_hex() raises:
    var want = parse_duckdb_tsv(read_data("blobs.tsv"))
    assert_equal(len(want.names), 3)
    var expected = List[List[String]]()
    for r in range(len(want.rows)):
        var row = List[String]()
        for c in range(len(want.names)):
            if want.rows[r][c]:
                row.append(want.rows[r][c].value())
            else:
                row.append(String("\\N"))
        expected.append(row^)
    var actual = _rendered(want.names)
    assert_equal(
        _rows_text(want.names, actual.rows), _rows_text(want.names, expected)
    )
    assert_equal(actual.rows[0][1], "00112233445566778899aabbccddeeff")
    assert_equal(actual.rows[0][2], "cafe")
    assert_equal(actual.rows[2][1], "\\N")
    assert_equal(actual.rows[3][1], "0102030405060708090a0b0c0d0e0f10")


def test_int64_limits_are_read_whole() raises:
    var cols = List[String]()
    cols.append("id")
    cols.append("c_bigint")
    cols.append("c_floating_point")
    var actual = _rendered(cols)
    assert_equal(actual.rows[1][1], "9223372036854775807")
    assert_equal(actual.rows[1][2], "9223372036854775807")
    assert_equal(actual.rows[3][1], "-9223372036854775808")


def test_a_boolean_column_reads_its_integers_as_booleans() raises:
    var cols = List[String]()
    cols.append("id")
    cols.append("c_boolean")
    var actual = _rendered(cols)
    var got = String("")
    for r in range(len(actual.rows)):
        got += actual.rows[r][0] + "=" + actual.rows[r][1] + "\n"
    assert_equal(got, "1=true\n2=false\n3=\\N\n4=false\n5=true\n")


def test_a_row_of_nulls_reads_as_nulls() raises:
    var want = parse_duckdb_tsv(read_data("values.tsv"))
    var actual = _rendered(want.names)
    assert_equal(actual.rows[2][0], "3")
    for c in range(1, len(want.names)):
        assert_equal(actual.rows[2][c], "\\N", want.names[c])


def test_every_case_is_staged() raises:
    assert_true(Path(data_path("types.db")).exists(), "types.db is staged")
    var cases = 0
    for line in read_data("cases.sql").split("\n"):
        var l = String(line)
        if not l.startswith("COPY ("):
            continue
        assert_true(
            l.find("sqlite_scan('types.db', 't')").or_else(-1) >= 0,
            "a case does not read types.db: " + l,
        )
        var to = l.rfind(") TO '").or_else(-1)
        var tsv = l.rfind(".tsv'").or_else(-1)
        assert_true(to > 0 and tsv > to, "a COPY line of cases.sql: " + l)
        var name = String(l[byte = to + 6 : tsv])
        assert_true(
            Path(data_path(name + ".tsv")).exists(), name + ".tsv is staged"
        )
        cases += 1
    assert_equal(cases, 3)
    assert_equal(len(parse_duckdb_tsv(read_data("types.tsv")).rows), 25)
    assert_equal(len(parse_duckdb_tsv(read_data("values.tsv")).rows), 5)
    assert_equal(len(parse_duckdb_tsv(read_data("blobs.tsv")).rows), 5)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
