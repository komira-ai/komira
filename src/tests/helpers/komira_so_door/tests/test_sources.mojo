# The source and render calls of libkomira: tables registered from files, the
# CSV, JSON and Parquet descriptions of a file, a plan rendered as text, SQL
# answered as an Arrow table and refused with its step and code, and plans that
# answer and write what the same SQL does.
#
# The file loads the built libkomira and links no engine: a session is opened
# on it (`SoSession`), and a refusal is the session's last error, its status,
# step, code and message. A plan is bound in this process over tables of this
# file's own catalog (`plan_from_sql`, the SQL front end, which links no
# engine) and run on a session of the library that has none of them
# registered. Every file is written under the test's scratch directory.
#
# What each test proves, through libkomira:
#   * test_register_parquet: komira_register_parquet adds a table found by name
#     without regard to case (`two` and `TWO` read it) whose columns are the
#     footer's (`i64`, `s`); a name never registered is refused at bind as an
#     unknown table.
#   * test_register_parquet_refusals: a missing file and a file that is not
#     Parquet are each refused (status -3, step bind) and leave no table: a
#     query of the name is refused at bind as an unknown table.
#   * test_registered_table_runs_on_the_session_engine: a table registered on
#     a session is what a query on the session reads: count(*) of a three-row
#     file is 3, a filter on the upper-case name keeps 2 and 3.
#   * test_glob_registers_every_matching_file: a glob registers every file it
#     matches (count(*) over two such files is 6) and a name of one of them
#     alone reads 3.
#   * test_glob_matching_nothing_is_refused: a glob that matches nothing is
#     refused by name, `PARQUET_GLOB_NO_MATCH: no file matches '<glob>'`, with
#     nothing registered.
#   * test_unregistered_table_is_refused_at_bind: a name never registered, and
#     one whose registration was refused, are refused at bind by a query, the
#     message naming the table.
#   * test_parquet_schema_bytes: komira_parquet_schema carries the footer's
#     column names, and a missing file is refused.
#   * test_csv_binding: komira_csv_binding names the path and the CSV kind,
#     gives the same bytes twice, and changes with each of delimiter, header
#     and all_varchar.
#   * test_csv_binding_of_skip_zero_is_the_binding_without_skip:
#     komira_csv_binding_with_skip at skip 0 is the binding without skip, and
#     at skip 1 the binding names "skip" once more and differs.
#   * test_csv_binding_missing_file: a missing file is refused (status -3, step
#     bind).
#   * test_json_binding: komira_json_binding names the path and the JSON kind,
#     and a missing file is refused.
#   * test_json_array_file_binding_says_format_array: the binding of a file of
#     one array of records names the format "array"; a JSON Lines file's does
#     not name a format.
#   * test_select_over_an_array_file_equals_select_over_its_lines_file: a table
#     registered from an array file answers the same rows as one registered
#     from the same records as JSON Lines (3 rows, a = 1, 2, 3), and
#     count(*) of the array table is 3.
#   * test_a_malformed_array_file_is_refused_naming_the_problem: an array file
#     that stops short is refused at registration with a message naming
#     `json array:`.
#   * test_plan_render: komira_plan_render prints a plan as the text of its
#     scan: its path, its kind `komira.orc(orders` and its file.
#   * test_plan_render_refuses_garbage: bytes that are not a plan are refused
#     (status -3, no step).
#   * test_sql_result_answers_a_query_with_its_rows: komira_sql_stream over a
#     registered table answers the rows and the schema of a filtered, ordered
#     select.
#   * test_sql_result_of_no_rows_keeps_the_schema: an answer of no rows is one
#     batch of no rows with the select's schema.
#   * test_sql_result_outlives_its_session: the answer is whole after its
#     session is freed.
#   * test_sql_result_refusal_names_its_step: a refusal reads `<step>: <reason>`
#     (parse, bind; a parse refusal also names the line and column where the
#     text stopped, word for word) and the session answers the next query.
#   * test_sql_result_refusal_records_step_and_code: a refusal is also the
#     session's last error with its step and code: a syntax error is parse and
#     SQL_SYNTAX_ERROR, an unknown table bind and SQL_BIND_ERROR, INTERSECT ALL
#     parse and SQL_NOT_SUPPORTED.
#   * test_sql_result_success_records_no_error: a statement answered after a
#     refusal leaves no last error: no text, step 0, no code.
#   * test_a_plan_answers_what_its_sql_answers: a plan bound from SQL and run
#     by komira_plan_stream on a session with no table answers the columns and
#     rows its SQL answers on a session that has the table (a filter and a
#     sort, an aggregate), the values themselves, and leaves the session no
#     table of the plan's name.
#   * test_a_plan_write_writes_the_bytes_copy_writes: a plan with a write
#     target writes the bytes COPY writes (CSV, CSV gzip, JSON lines), each
#     answering the NOT NULL INT64 `Count` of 2.
#   * test_no_plan_parses_a_sql_statement: the bytes of SQL text and garbage
#     bytes are refused at decode; a plan that writes Parquet answers its
#     Count; a plan whose file was removed after it was built is refused at
#     lower. (That a plan parses no SQL statement is held in src/so's
#     test_session.)
from std.os import makedirs, remove
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from arrow.table import Table
from arrow.write_target import (
    WCOMP_GZIP,
    WCOMP_SNAPPY,
    WCOMP_UNCOMPRESSED,
    WFMT_CSV,
    WFMT_JSONL,
    WFMT_PARQUET,
    WriteTarget,
)
from komira_so_door import SoRefusal
from komira_so_session import COMMA, SoSession
from parquet_footers.parquet_files import PARQUET_GLOB_NO_MATCH
from parquet_footers.parquet_footers import ParquetFooters
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from plan_wire import plan_to_bytes, plan_to_bytes_with_write_target
from runtime_paths import test_tmpdir
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import plan_from_sql
from sql_parquet_catalog.catalog_tables import register_parquet_table

comptime PARQUET = "two_columns.parquet"
# The statuses and steps of komira.h (src/so/abi/komira.tsv): KOMIRA_ERR_ENGINE,
# KOMIRA_STEP_NONE, KOMIRA_STEP_PARSE, KOMIRA_STEP_BIND and KOMIRA_STEP_LOWER.
comptime KOMIRA_ERR_ENGINE = -3
comptime KOMIRA_STEP_NONE = 0
comptime KOMIRA_STEP_PARSE = 1
comptime KOMIRA_STEP_BIND = 2
comptime KOMIRA_STEP_LOWER = 4
# The step of a plan the library cannot decode, as the message of its refusal
# starts: `decode: <reason>`.
comptime STEP_DECODE = "decode"
# A serialized plan: one scan of "/data/orders.orc" (the plan wire's frozen
# scan example).
comptime SCAN_PLAN_HEX = "080412a903124c0a200a0161100518052000280030003a00400450005a04756e6974620563656e74730a130a0162100518052001280030003a00400450000a130a0173100d18002001280030003a004004500022d8020af90112f60108c0c2d2f703120a6b6f6d6972612e6f72631a066f7264657273221b0a0a6861735f666f6f74657210051a00200129000000000000000022250a047061746810011a102f646174612f6f72646572732e6f72632000290000000000000000221d0a0c7374726970655f636f756e7410021a0020072900000000000000002a4c0a200a0161100518052000280030003a00400450005a04756e6974620563656e74730a130a0162100518052001280030003a00400450000a130a0173100d18002001280030003a004004500030effdb6f50d38cef5b7f70f420a0803103f180120012801500258d285d8cc04600180010068007008780010011a4c0a200a0161100518052000280030003a00400450005a04756e6974620563656e74730a130a0162100518052001280030003a00400450000a130a0173100d18002001280030003a0040045000200030004000480050015800"


struct _Author(Movable):
    """What a client binds SQL text with: its own catalog and footer reader."""

    var catalog: SqlCatalog
    var footers: ParquetFooters

    def __init__(out self):
        self.catalog = SqlCatalog()
        self.footers = ParquetFooters()

    def register(mut self, name: String, path: String) raises:
        register_parquet_table(self.catalog, name, path, self.footers)


def _count(haystack: List[UInt8], needle: String) -> Int:
    """How many times `needle`'s bytes occur in `haystack`."""
    var nb = needle.as_bytes()
    var found = 0
    for i in range(len(haystack) - len(nb) + 1):
        var ok = True
        for j in range(len(nb)):
            if haystack[i + j] != nb[j]:
                ok = False
                break
        if ok:
            found += 1
    return found


def _contains(haystack: List[UInt8], needle: String) -> Bool:
    var nb = needle.as_bytes()
    var n = len(nb)
    if n == 0:
        return True
    if len(haystack) < n:
        return False
    for i in range(len(haystack) - n + 1):
        var ok = True
        for j in range(n):
            if haystack[i + j] != nb[j]:
                ok = False
                break
        if ok:
            return True
    return False


def _hex_value(c: UInt8) -> Int:
    if c >= UInt8(ord("0")) and c <= UInt8(ord("9")):
        return Int(c) - ord("0")
    return Int(c) - ord("a") + 10


def _from_hex(hex: String) -> List[UInt8]:
    var b = hex.as_bytes()
    var out = List[UInt8]()
    var i = 0
    while i + 1 < len(b):
        out.append(UInt8(_hex_value(b[i]) * 16 + _hex_value(b[i + 1])))
        i += 2
    return out^


def _write(name: String, text: String) raises -> String:
    var path = test_tmpdir() + "/" + name
    with open(path, "w") as f:
        f.write(text)
    return path^


def _assert_refused_at_bind(refusal: SoRefusal) raises:
    """`refusal` is komira_register_*'s, komira_*_binding's or
    komira_parquet_schema's: an engine refusal at step bind."""
    assert_equal(refusal.status, KOMIRA_ERR_ENGINE)
    assert_equal(refusal.step, KOMIRA_STEP_BIND)


def _assert_not_registered(mut s: SoSession, name: String) raises:
    """No table `name` is held: a query of it is refused at bind as an unknown
    table, as the binder words it."""
    var refusal = s.sql_refusal("select * from " + name)
    assert_equal(refusal.status, KOMIRA_ERR_ENGINE)
    assert_equal(refusal.step, KOMIRA_STEP_BIND)
    assert_equal(refusal.code, String("SQL_BIND_ERROR"))
    assert_equal(refusal.message, "bind: SQL bind error: unknown table '" + name + "'")


def _assert_two_columns(table: Table) raises:
    assert_equal(table.schema().num_columns(), 2)
    assert_equal(table.schema().field_name(0), String("i64"))
    assert_equal(table.schema().field_name(1), String("s"))


def test_register_parquet() raises:
    var s = SoSession.open()
    _assert_not_registered(s, String("t"))
    s.register_parquet(String("Two"), String(PARQUET))
    _assert_two_columns(s.sql(String("select * from two")))
    _assert_two_columns(s.sql(String("select * from TWO")))
    _assert_not_registered(s, String("other"))


def test_register_parquet_refusals() raises:
    var s = SoSession.open()
    _assert_refused_at_bind(
        s.register_parquet_refusal(String("gone"), String("/no/such/file.parquet"))
    )
    _assert_not_registered(s, String("gone"))
    var notpq = _write(String("not_parquet.parquet"), String("this is text"))
    _assert_refused_at_bind(s.register_parquet_refusal(String("text"), notpq))
    _assert_not_registered(s, String("text"))


def _three_row_parquet(path: String) raises -> String:
    """A Parquet file at `path` of one INT64 column `k` holding 1, 2 and 3."""
    var arr = PrimitiveArray[DType.int64].allocate(3)
    for i in range(3):
        arr.set(i, Scalar[DType.int64](i + 1))
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    var rbb = RecordBatchBuilder()
    rbb.add_column(Column.from_primitive[DType.int64](arr^))
    var bytes = write_record_batch_to_parquet_bytes(rbb.build(sb.build()))
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    return path


def test_registered_table_runs_on_the_session_engine() raises:
    var s = SoSession.open()
    s.register_parquet(
        String("Three"), _three_row_parquet(test_tmpdir() + "/three_rows.parquet")
    )
    var counted = s.sql(String("select count(*) as c from three"))
    assert_equal(counted.num_chunks(), 1)
    assert_equal(counted.chunk(0).num_rows(), 1)
    assert_equal(counted.schema().field_name(0), String("c"))
    assert_equal(
        counted.chunk(0).column_at(0).as_primitive[DType.int64]().get(0),
        Int64(3),
    )
    var rows = s.sql(String("select k from THREE where k > 1"))
    assert_equal(rows.num_chunks(), 1)
    assert_equal(rows.chunk(0).num_rows(), 2)
    var k = rows.chunk(0).column_at(0).as_primitive[DType.int64]()
    assert_equal(k.get(0) + k.get(1), Int64(5))


def _count_of(mut s: SoSession, table: String) raises -> Int64:
    var out = s.sql(String("select count(*) as c from ") + table)
    assert_equal(out.num_chunks(), 1)
    return out.chunk(0).column_at(0).as_primitive[DType.int64]().get(0)


def test_glob_registers_every_matching_file() raises:
    var dir = test_tmpdir() + "/glob_two"
    makedirs(dir, exist_ok=True)
    _ = _three_row_parquet(dir + "/a.parquet")
    _ = _three_row_parquet(dir + "/b.parquet")
    var s = SoSession.open()
    s.register_parquet(String("both"), dir + "/*.parquet")
    assert_equal(_count_of(s, String("both")), Int64(6))
    s.register_parquet(String("one"), dir + "/a.parquet")
    assert_equal(_count_of(s, String("one")), Int64(3))


def test_glob_matching_nothing_is_refused() raises:
    var dir = test_tmpdir() + "/glob_none"
    makedirs(dir, exist_ok=True)
    var s = SoSession.open()
    var glob = dir + "/*.parquet"
    var refusal = s.register_parquet_refusal(String("none"), glob)
    assert_equal(
        refusal.message,
        String(PARQUET_GLOB_NO_MATCH) + ": no file matches '" + glob + "'",
    )
    _assert_refused_at_bind(refusal)
    _assert_not_registered(s, String("none"))


def test_unregistered_table_is_refused_at_bind() raises:
    var s = SoSession.open()
    _assert_refused_at_bind(
        s.register_parquet_refusal(String("gone"), test_tmpdir() + "/absent.parquet")
    )
    for name in [String("gone"), String("other")]:
        var out = s.sql_refusal(String("select count(*) from ") + name)
        assert_equal(out.step, KOMIRA_STEP_BIND)
        assert_true(
            name in out.message,
            "the bind refusal does not name " + name,
        )


def test_parquet_schema_bytes() raises:
    var s = SoSession.open()
    var bytes = s.door.parquet_schema(String(PARQUET))
    assert_true(len(bytes) > 0)
    assert_true(_contains(bytes, String("i64")))
    _assert_refused_at_bind(s.parquet_schema_refusal(String("/no/such/file.parquet")))


def test_csv_binding() raises:
    var s = SoSession.open()
    var path = _write(String("t.csv"), String("a,b\n1,x\n2,y\n"))
    var base = s.csv_binding(path, COMMA, True, False)
    assert_true(len(base) > 0)
    assert_true(_contains(base, path))
    assert_true(_contains(base, String("komira.csv")))
    var again = s.csv_binding(path, COMMA, True, False)
    assert_true(again == base)
    # Each option changes what the cells mean, so each changes the bytes.
    assert_false(s.csv_binding(path, UInt8(ord(";")), True, False) == base)
    assert_false(s.csv_binding(path, COMMA, False, False) == base)
    assert_false(s.csv_binding(path, COMMA, True, True) == base)


def test_csv_binding_of_skip_zero_is_the_binding_without_skip() raises:
    # The same file at skip 0 and 1: the skip-1 binding names "skip" once more (the param),
    # whatever the scratch path holds.
    var s = SoSession.open()
    var path = _write(String("plain_dialect.csv"), String("a,b\n1,x\n2,y\n"))
    var base = s.csv_binding(path, COMMA, True, False)
    assert_true(s.csv_binding_with_skip(path, 0, COMMA, True, False) == base)
    # A non-zero skip is part of the scan's identity.
    # At skip 1 the file's first record is the header, so it reads either way.
    var skipped = s.csv_binding_with_skip(path, 1, COMMA, True, False)
    assert_equal(_count(skipped, String("skip")), _count(base, String("skip")) + 1)
    assert_false(s.csv_binding_with_skip(path, 1, COMMA, True, False) == base)


def test_csv_binding_missing_file() raises:
    var s = SoSession.open()
    _assert_refused_at_bind(s.csv_binding_refusal(String("/no/such/file.csv"), COMMA, True, False))


def test_json_binding() raises:
    var s = SoSession.open()
    var path = _write(
        String("t.jsonl"), String('{"a":1,"b":"x"}\n{"a":2,"b":"y"}\n')
    )
    var bytes = s.json_binding(path)
    assert_true(len(bytes) > 0)
    assert_true(_contains(bytes, path))
    assert_true(_contains(bytes, String("komira.json")))
    _assert_refused_at_bind(s.json_binding_refusal(String("/no/such/file.jsonl")))


def test_json_array_file_binding_says_format_array() raises:
    var s = SoSession.open()
    var arr = _write(
        String("t_arr.json"), String('[{"a":1,"b":"x"},{"a":2,"b":"y"}]')
    )
    var bytes = s.json_binding(arr)
    assert_true(_contains(bytes, String("komira.json")))
    assert_true(_contains(bytes, String("format")))
    assert_true(_contains(bytes, String("array")))
    var lines = _write(
        String("t_lines.jsonl"), String('{"a":1,"b":"x"}\n{"a":2,"b":"y"}\n')
    )
    assert_false(_contains(s.json_binding(lines), String("format")))


def test_select_over_an_array_file_equals_select_over_its_lines_file() raises:
    var s = SoSession.open()
    var arr = _write(
        String("e2e_arr.json"),
        String('[\n {"a":1,"b":"x"},\n {"a":2,"b":"y"},\n {"a":3}\n]\n'),
    )
    var lines = _write(
        String("e2e_lines.jsonl"),
        String('{"a":1,"b":"x"}\n{"a":2,"b":"y"}\n{"a":3}\n'),
    )
    s.register_json(String("arr"), arr)
    s.register_json(String("lns"), lines)
    var q = String(" where a >= 1 order by a")
    var ra = s.sql(String("select a, b from arr") + q)
    var rl = s.sql(String("select a, b from lns") + q)
    assert_equal(ra.num_chunks(), 1)
    assert_equal(ra.chunk(0).num_rows(), 3)
    assert_equal(rl.chunk(0).num_rows(), 3)
    var aa = ra.chunk(0).column_at(0).as_primitive[DType.int64]()
    var al = rl.chunk(0).column_at(0).as_primitive[DType.int64]()
    for i in range(3):
        assert_equal(aa.get(i), al.get(i))
        assert_equal(aa.get(i), Int64(i + 1))
    var ca = s.sql(String("select count(*) as c from arr"))
    assert_equal(
        ca.chunk(0).column_at(0).as_primitive[DType.int64]().get(0),
        Int64(3),
    )


def test_a_malformed_array_file_is_refused_naming_the_problem() raises:
    var s = SoSession.open()
    var bad = _write(String("t_bad.json"), String('[{"a":1},'))
    var refusal = s.register_json_refusal(String("bad"), bad)
    assert_true(refusal.message.find("json array:").or_else(-1) >= 0, refusal.message)


def test_plan_render() raises:
    var s = SoSession.open()
    var text = s.plan_render(_from_hex(String(SCAN_PLAN_HEX)))
    assert_true(text.startswith('Scan(path="orders"'))
    assert_true("komira.orc(orders" in text)
    assert_true("path=/data/orders.orc" in text)


def test_plan_render_refuses_garbage() raises:
    var s = SoSession.open()
    var garbage = List[UInt8]()
    garbage.append(UInt8(0xFF))
    garbage.append(UInt8(0xFF))
    garbage.append(UInt8(0xFF))
    var refusal = s.plan_render_refusal(garbage)
    assert_equal(refusal.status, KOMIRA_ERR_ENGINE)
    assert_equal(refusal.step, KOMIRA_STEP_NONE)


def _message_of(mut s: SoSession, sql: String) raises -> String:
    """The message libkomira refuses the statement `sql` with; raises when it
    answers."""
    return s.sql_refusal(sql).message.copy()


def test_sql_result_answers_a_query_with_its_rows() raises:
    var s = SoSession.open()
    s.register_parquet(
        String("three"), _three_row_parquet(test_tmpdir() + "/sql_rows.parquet")
    )
    var result = s.sql(String("select k from three where k > 1 order by k"))
    assert_equal(result.schema().num_columns(), 1)
    assert_equal(result.schema().field_name(0), String("k"))
    assert_equal(result.num_chunks(), 1)
    assert_equal(result.chunk(0).num_rows(), 2)
    var k = result.chunk(0).column_at(0).as_primitive[DType.int64]()
    assert_equal(k.get(0), Int64(2))
    assert_equal(k.get(1), Int64(3))


def test_sql_result_of_no_rows_keeps_the_schema() raises:
    var s = SoSession.open()
    s.register_parquet(
        String("three"), _three_row_parquet(test_tmpdir() + "/sql_none.parquet")
    )
    var result = s.sql(String("select k from three where k > 9"))
    assert_equal(result.schema().num_columns(), 1)
    assert_equal(result.schema().field_name(0), String("k"))
    assert_equal(result.num_chunks(), 1)
    assert_equal(result.chunk(0).num_rows(), 0)


def test_sql_result_outlives_its_session() raises:
    var s = SoSession.open()
    s.register_parquet(
        String("three"), _three_row_parquet(test_tmpdir() + "/sql_after.parquet")
    )
    var result = s.sql(String("select k from three order by k"))
    _ = s^
    assert_equal(result.chunk(0).num_rows(), 3)
    var k = result.chunk(0).column_at(0).as_primitive[DType.int64]()
    assert_equal(k.get(0) + k.get(1) + k.get(2), Int64(6))


def test_sql_result_refusal_names_its_step() raises:
    var s = SoSession.open()
    assert_equal(
        _message_of(s, String("selec 1")),
        "parse: SQL syntax error: expected keyword 'select' at line 1, column 1",
    )
    assert_equal(
        _message_of(s, String("select 1\nfrom (select 2) x group x")),
        "parse: SQL syntax error: expected keyword 'by' at line 2, column 25",
    )
    var bind = _message_of(s, String("select * from nosuch"))
    assert_true(bind.startswith("bind: "), "a bind refusal reads: " + bind)
    assert_true("nosuch" in bind, "the bind refusal does not name the table: " + bind)
    assert_false(" at line " in bind, "a bind refusal has no position: " + bind)
    # The session answers the next query.
    var result = s.sql(String("select 1 as n"))
    assert_equal(result.chunk(0).num_rows(), 1)
    assert_equal(
        result.chunk(0).column_at(0).as_primitive[DType.int32]().get(0), Int32(1)
    )


def test_sql_result_refusal_records_step_and_code() raises:
    var s = SoSession.open()
    var syntax = _message_of(s, String("selec 1"))
    assert_true(
        syntax.startswith("parse: SQL syntax error: "),
        "a parse refusal reads: " + syntax,
    )
    var last = s.last_error()
    assert_equal(last.message, syntax)
    assert_equal(last.step, KOMIRA_STEP_PARSE)
    assert_equal(last.code, String("SQL_SYNTAX_ERROR"))

    var bind = _message_of(s, String("select * from nosuch"))
    assert_equal(bind, String("bind: SQL bind error: unknown table 'nosuch'"))
    last = s.last_error()
    assert_equal(last.message, bind)
    assert_equal(last.step, KOMIRA_STEP_BIND)
    assert_equal(last.code, String("SQL_BIND_ERROR"))

    var unsupported = _message_of(
        s, String("select 1 intersect all select 1")
    )
    assert_true(
        unsupported.startswith("parse: SQL not supported: INTERSECT ALL. "),
        "an unsupported construct reads: " + unsupported,
    )
    last = s.last_error()
    assert_equal(last.step, KOMIRA_STEP_PARSE)
    assert_equal(last.code, String("SQL_NOT_SUPPORTED"))


def test_sql_result_success_records_no_error() raises:
    var s = SoSession.open()
    _ = _message_of(s, String("selec 1"))
    assert_true(s.last_error().message.byte_length() > 0)
    # The call clears the previous error before it runs the statement, and the
    # answer itself records none.
    var result = s.sql(String("select 1 as n"))
    assert_equal(result.chunk(0).num_rows(), 1)
    var last = s.last_error()
    assert_equal(last.message, String(""))
    assert_equal(last.step, KOMIRA_STEP_NONE)
    assert_equal(last.code, String(""))


def _plan_bytes(s: _Author, sql: String) raises -> List[UInt8]:
    """The `WirePlanEnvelope` of `sql` bound against `s`'s catalog."""
    var plan = plan_from_sql(sql, s.catalog, s.footers)
    return plan_to_bytes(plan)


def _int64_rows(result: Table) raises -> List[List[Int64]]:
    """Every row of `result` as its INT64 values, in answer order."""
    var rows = List[List[Int64]]()
    for b in range(result.num_chunks()):
        ref batch = result.chunk(b)
        for r in range(batch.num_rows()):
            var row = List[Int64]()
            for c in range(batch.num_columns()):
                row.append(batch.column_at(c).as_primitive[DType.int64]().get(r))
            rows.append(row^)
    return rows^


def _assert_same_answer(plan: Table, sql: Table) raises:
    assert_equal(plan.schema().num_columns(), sql.schema().num_columns())
    for c in range(sql.schema().num_columns()):
        assert_equal(plan.schema().field_name(c), sql.schema().field_name(c))
    var got = _int64_rows(plan)
    var want = _int64_rows(sql)
    assert_equal(len(got), len(want))
    for r in range(len(want)):
        assert_equal(len(got[r]), len(want[r]))
        for c in range(len(want[r])):
            assert_equal(got[r][c], want[r][c])


def _write_bytes(
    s: _Author, sql: String, path: String, fmt: UInt8, codec: UInt8
) raises -> List[UInt8]:
    """The `WirePlanEnvelope` of `sql` bound against `s`'s catalog, with the
    destination `path` in format `fmt` and compression `codec`."""
    var plan = plan_from_sql(sql, s.catalog, s.footers)
    return plan_to_bytes_with_write_target(
        plan, WriteTarget(path, fmt, codec)
    )


def _assert_count(result: Table, rows: Int) raises:
    """`result` is one batch of one row: the NOT NULL INT64 `Count`."""
    assert_equal(result.num_chunks(), 1)
    assert_equal(result.schema().num_columns(), 1)
    assert_equal(result.schema().field_name(0), String("Count"))
    assert_true(not result.schema().field_nullable(0), "Count is NOT NULL")
    var got = _int64_rows(result)
    assert_equal(len(got), 1)
    assert_equal(got[0][0], Int64(rows))


def _read(path: String) raises -> List[UInt8]:
    var fh = open(path, "r")
    var bytes = fh.read_bytes()
    fh^.close()
    return bytes^


def test_a_plan_answers_what_its_sql_answers() raises:
    var path = _three_row_parquet(test_tmpdir() + "/plan_three.parquet")
    var author = _Author()
    author.register(String("three"), path)
    var authoring = SoSession.open()
    authoring.register_parquet(String("three"), path)
    var fresh = SoSession.open()
    var queries = List[String]()
    queries.append(String("select k from three where k >= 2 order by k desc"))
    queries.append(
        String("select count(*) as n, min(k) as lo, max(k) as hi from three")
    )
    for i in range(len(queries)):
        var by_plan = fresh.door.run(_plan_bytes(author, queries[i]))
        var by_sql = authoring.sql(queries[i])
        _assert_same_answer(by_plan, by_sql)
    # The answers themselves, so two equal wrong answers do not pass.
    var sorted = _int64_rows(fresh.door.run(_plan_bytes(author, queries[0])))
    assert_equal(len(sorted), 2)
    assert_equal(sorted[0][0], Int64(3))
    assert_equal(sorted[1][0], Int64(2))
    var agg = _int64_rows(fresh.door.run(_plan_bytes(author, queries[1])))
    assert_equal(len(agg), 1)
    assert_equal(agg[0][0], Int64(3))
    assert_equal(agg[0][1], Int64(1))
    assert_equal(agg[0][2], Int64(3))
    # The plans scan their own source: the session they ran on holds no table.
    _assert_not_registered(fresh, String("three"))


def test_a_plan_write_writes_the_bytes_copy_writes() raises:
    var author = _Author()
    var src = _three_row_parquet(test_tmpdir() + "/plan_write_bytes_src.parquet")
    author.register(String("three"), src)
    var authoring = SoSession.open()
    authoring.register_parquet(String("three"), src)
    var query = String("select k from three where k >= 2 order by k")
    var fmts = List[UInt8]()
    var codecs = List[UInt8]()
    var names = List[String]()
    var options = List[String]()
    fmts.append(WFMT_CSV)
    codecs.append(WCOMP_UNCOMPRESSED)
    names.append(String("csv"))
    options.append(String("(FORMAT csv)"))
    fmts.append(WFMT_CSV)
    codecs.append(WCOMP_GZIP)
    names.append(String("csv_gz"))
    options.append(String("(FORMAT csv, COMPRESSION gzip)"))
    fmts.append(WFMT_JSONL)
    codecs.append(WCOMP_UNCOMPRESSED)
    names.append(String("jsonl"))
    options.append(String("(FORMAT json)"))
    for i in range(len(names)):
        var by_plan = test_tmpdir() + "/plan_write_by_plan_" + names[i]
        var by_sql = test_tmpdir() + "/plan_write_by_sql_" + names[i]
        var fresh = SoSession.open()
        var bytes = _write_bytes(author, query, by_plan, fmts[i], codecs[i])
        _assert_count(fresh.door.run(bytes), 2)
        _assert_count(
            authoring.sql(
                "COPY (" + query + ") TO '" + by_sql + "' " + options[i],
            ),
            2,
        )
        var got = _read(by_plan)
        assert_true(len(got) > 0, "the plan door wrote nothing: " + names[i])
        assert_true(got == _read(by_sql), "bytes differ: " + names[i])


def test_no_plan_parses_a_sql_statement() raises:
    var author = _Author()
    var path = _three_row_parquet(test_tmpdir() + "/plan_no_sql.parquet")
    author.register(String("three"), path)
    var s = SoSession.open()
    var text = List[UInt8]()
    for b in String("SELECT 1 AS n").as_bytes():
        text.append(b)
    var decode = s.door.refusal(text)
    assert_true(decode.message.startswith(String(STEP_DECODE) + ": "), decode.message)
    assert_equal(decode.step, KOMIRA_STEP_NONE)
    var garbage: List[UInt8] = [0xFF, 0x00]
    decode = s.door.refusal(garbage)
    assert_true(decode.message.startswith(String(STEP_DECODE) + ": "), decode.message)
    assert_equal(decode.step, KOMIRA_STEP_NONE)
    var out = test_tmpdir() + "/plan_no_sql_out.parquet"
    _assert_count(
        s.door.run(
            _write_bytes(author, String("select k from three"), out, WFMT_PARQUET, WCOMP_SNAPPY),
        ),
        3,
    )
    var doomed = _plan_bytes(author, String("select k from three"))
    remove(path)
    var lower = s.door.refusal(doomed)
    assert_true(lower.message.startswith("lower: "), lower.message)
    assert_equal(lower.step, KOMIRA_STEP_LOWER)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
