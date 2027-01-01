# Session: the state behind a context handle.
#
# Rows: a fresh session holds no error; set_error stores a text that
# last_error returns as a copy (changing the copy leaves the session alone);
# a second set_error replaces the first; clear_error empties it; a session
# moved to a new owner keeps its text. try_new_session, what komira_ctx_new
# hands out (None becomes the NULL handle): options the engine refuses give
# None and raise nothing, for each refused option; good options give a
# session over an engine with that worker count and no error. Session itself
# raises the engine's refusal word for word. session_options, the options of
# komira_ctx_new_with_options: 0 is absent for each argument and any other
# value is passed on as given (1, a large value, -1 and INT64_MIN); a session
# over its options has exactly that worker count and memory budget, a 0 keeps
# the host's own value, and a negative worker count or budget gives no session.
# The last error's step and code: a fresh session has step NONE and code "";
# set_error stores the step given (NONE by default) and the code of its whole
# text; set_refusal stores "<step>: <reason>", the step's number and the code
# of the reason; clear_error resets all three. error_code: the three SQL
# front-end prefixes, an upper-case word of two or more parts followed by ": ",
# and the texts that have none (no prefix, one part, lower case, no colon-space,
# a trailing underscore, an empty text). step_number: each of the five step
# names and an unknown one. refuse_at_bind answers -3 and stores the error's
# text at step bind with its code; refuse_too_large answers -5 and stores
# "<refusal> is above 67108864 bytes" with no step and no code.
# The engine behind a session, what no C call shows: a plan run on a session
# parses no SQL statement and registers no table, refused at decode (SQL text,
# garbage), written, or refused at lower; a Parquet table replaced by an
# in-memory one (register_arrow) leaves only the other Parquet table in the
# engine's list; an empty name, refused by register_arrow, register_csv,
# register_json and check_table_name (which takes a name that is not empty),
# registers nothing; a LIST, sparse-union or dense-union column of a table of
# no chunk is refused as TABLE_TYPE_UNSUPPORTED word for word, registers
# nothing, and leaves the table the name already had.
from std.os import remove
from std.testing import assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, SchemaBuilder
from arrow.table import Table
from arrow.write_target import WCOMP_SNAPPY, WFMT_PARQUET, WriteTarget
from parquet_writer.record_batch_writer import write_record_batch_to_parquet_bytes
from plan_wire import plan_to_bytes, plan_to_bytes_with_write_target
from runtime_paths import test_tmpdir
from sdk_exec.engine_options import EngineOptions
from sql.sql_frontend import plan_from_sql

from so import (
    KOMIRA_ERR_ENGINE,
    KOMIRA_ERR_TOO_LARGE,
    KOMIRA_STEP_BIND,
    KOMIRA_STEP_EXECUTE,
    KOMIRA_STEP_LOWER,
    KOMIRA_STEP_NONE,
    KOMIRA_STEP_OPTIMIZE,
    KOMIRA_STEP_PARSE,
    STEP_DECODE,
    Session,
    TABLE_TYPE_UNSUPPORTED,
    check_table_name,
    error_code,
    plan_result,
    register_arrow,
    register_csv,
    register_json,
    register_parquet,
    session_options,
    sql_result,
    step_number,
    try_new_session,
)


def test_fresh_session_is_empty() raises:
    var s = Session()
    assert_false(s.has_error())
    assert_equal(s.last_error(), String(""))


def test_set_and_replace() raises:
    var s = Session()
    s.set_error(String("first"))
    assert_true(s.has_error())
    assert_equal(s.last_error(), String("first"))
    var copy = s.last_error()
    copy += " edited"
    assert_equal(s.last_error(), String("first"))
    s.set_error(String("second"))
    assert_equal(s.last_error(), String("second"))


def test_clear() raises:
    var s = Session()
    s.set_error(String("boom"))
    s.clear_error()
    assert_false(s.has_error())
    assert_equal(s.last_error(), String(""))


def test_move_keeps_the_text() raises:
    var a = Session()
    a.set_error(String("kept"))
    var b = a^
    assert_equal(b.last_error(), String("kept"))


def test_fresh_session_has_no_step_or_code() raises:
    var s = Session()
    assert_equal(s.last_error_step(), KOMIRA_STEP_NONE)
    assert_equal(s.last_error_code(), String(""))


def test_set_error_records_step_and_code() raises:
    var s = Session()
    s.set_error(String("LOWERING_WINDOW_UNSERVED: no window"), KOMIRA_STEP_LOWER)
    assert_equal(s.last_error(), String("LOWERING_WINDOW_UNSERVED: no window"))
    assert_equal(s.last_error_step(), KOMIRA_STEP_LOWER)
    assert_equal(s.last_error_code(), String("LOWERING_WINDOW_UNSERVED"))
    # The step defaults to NONE, and a second error replaces all three.
    s.set_error(String("komira_last_error: out_len is NULL"))
    assert_equal(s.last_error_step(), KOMIRA_STEP_NONE)
    assert_equal(s.last_error_code(), String(""))


def test_set_refusal_records_step_and_code() raises:
    var s = Session()
    s.set_refusal(String("parse"), String("SQL syntax error: near x"))
    assert_equal(s.last_error(), String("parse: SQL syntax error: near x"))
    assert_equal(s.last_error_step(), KOMIRA_STEP_PARSE)
    assert_equal(s.last_error_code(), String("SQL_SYNTAX_ERROR"))
    s.set_refusal(String("execute"), String("[Processor] boom"))
    assert_equal(s.last_error(), String("execute: [Processor] boom"))
    assert_equal(s.last_error_step(), KOMIRA_STEP_EXECUTE)
    assert_equal(s.last_error_code(), String(""))


def test_refuse_at_bind_stores_the_error_at_step_bind() raises:
    var s = Session()
    var status = s.refuse_at_bind(Error("SQL bind error: read_orc('x.orc') cannot read the file's footer: gone"))
    assert_equal(status, KOMIRA_ERR_ENGINE)
    assert_equal(s.last_error(), String("SQL bind error: read_orc('x.orc') cannot read the file's footer: gone"))
    assert_equal(s.last_error_step(), KOMIRA_STEP_BIND)
    assert_equal(s.last_error_code(), String("SQL_BIND_ERROR"))


def test_refuse_too_large_names_the_input_and_the_bound() raises:
    var s = Session()
    s.set_refusal(String("bind"), String("SQL bind error: x"))
    var status = s.refuse_too_large(String("komira_plan_render: plan_len"))
    assert_equal(status, KOMIRA_ERR_TOO_LARGE)
    assert_equal(s.last_error(), String("komira_plan_render: plan_len is above 67108864 bytes"))
    assert_equal(s.last_error_step(), KOMIRA_STEP_NONE)
    assert_equal(s.last_error_code(), String(""))


def test_clear_error_resets_step_and_code() raises:
    var s = Session()
    s.set_refusal(String("bind"), String("SQL bind error: unknown table 't'"))
    s.clear_error()
    assert_false(s.has_error())
    assert_equal(s.last_error_step(), KOMIRA_STEP_NONE)
    assert_equal(s.last_error_code(), String(""))


def test_move_keeps_step_and_code() raises:
    var a = Session()
    a.set_refusal(String("bind"), String("SQL bind error: x"))
    var b = a^
    assert_equal(b.last_error_step(), KOMIRA_STEP_BIND)
    assert_equal(b.last_error_code(), String("SQL_BIND_ERROR"))


def test_error_code_sql_prefixes() raises:
    assert_equal(error_code(String("SQL syntax error: x")), String("SQL_SYNTAX_ERROR"))
    assert_equal(error_code(String("SQL bind error: x")), String("SQL_BIND_ERROR"))
    assert_equal(error_code(String("SQL not supported: x")), String("SQL_NOT_SUPPORTED"))


def test_error_code_upper_word_prefix() raises:
    assert_equal(
        error_code(String("LOWERING_WINDOW_UNSERVED: a window")),
        String("LOWERING_WINDOW_UNSERVED"),
    )
    assert_equal(
        error_code(String("STATEMENT_NOT_A_QUERY: DDL")),
        String("STATEMENT_NOT_A_QUERY"),
    )
    assert_equal(
        error_code(String("OPTIMIZE_UNRESOLVED_SCALAR: s")),
        String("OPTIMIZE_UNRESOLVED_SCALAR"),
    )
    assert_equal(
        error_code(String("CREDENTIALS_INVALID: add credential: x")),
        String("CREDENTIALS_INVALID"),
    )
    assert_equal(
        error_code(String("STORAGE_URL_REFUSED: s3://x")),
        String("STORAGE_URL_REFUSED"),
    )
    assert_equal(error_code(String("A1_B2: x")), String("A1_B2"))


def test_error_code_of_a_memory_refusal_wrapped_by_the_worker_runtime() raises:
    assert_equal(
        error_code(String("[Processor] MEMORY_BUDGET_EXCEEDED: pipeline_exec: x")),
        String("MEMORY_BUDGET_EXCEEDED"),
    )
    assert_equal(
        error_code(String("MEMORY_BUDGET_EXCEEDED: pipeline_exec: x")),
        String("MEMORY_BUDGET_EXCEEDED"),
    )
    # Only that code is read through the wrapper.
    assert_equal(error_code(String("[Processor] LOWERING_WINDOW_UNSERVED: x")), String(""))
    assert_equal(error_code(String("[Processor] MEMORY_BUDGET_EXCEEDED:x")), String(""))


def test_error_code_texts_without_a_code() raises:
    assert_equal(error_code(String("[Processor] pipeline failed")), String(""))
    assert_equal(error_code(String("parquet footer 'x': bad magic")), String(""))
    assert_equal(error_code(String("ArrowCStreamExport: column x")), String(""))
    assert_equal(error_code(String("komira_sql_stream: sql or out is NULL")), String(""))
    assert_equal(error_code(String("ERR: x")), String(""))
    assert_equal(error_code(String("SQL: x")), String(""))
    assert_equal(error_code(String("")), String(""))
    # Near misses of the word rule.
    assert_equal(error_code(String("LOWERING_WINDOW_UNSERVED")), String(""))
    assert_equal(error_code(String("LOWERING_WINDOW_UNSERVED:x")), String(""))
    assert_equal(error_code(String("LOWERING_WINDOW_UNSERVED :x")), String(""))
    assert_equal(error_code(String("lowering_window: x")), String(""))
    assert_equal(error_code(String("Lowering_Window: x")), String(""))
    assert_equal(error_code(String("_LOWERING: x")), String(""))
    assert_equal(error_code(String("1ABC_DEF: x")), String(""))
    assert_equal(error_code(String("LOWERING_: x")), String(""))
    assert_equal(error_code(String("LOWERING__WINDOW: x")), String(""))
    assert_equal(error_code(String("SQL syntax error:x")), String(""))
    assert_equal(error_code(String("an SQL syntax error: x")), String(""))


def test_step_number() raises:
    assert_equal(step_number(String("parse")), KOMIRA_STEP_PARSE)
    assert_equal(step_number(String("bind")), KOMIRA_STEP_BIND)
    assert_equal(step_number(String("optimize")), KOMIRA_STEP_OPTIMIZE)
    assert_equal(step_number(String("lower")), KOMIRA_STEP_LOWER)
    assert_equal(step_number(String("execute")), KOMIRA_STEP_EXECUTE)
    assert_equal(step_number(String("plan")), KOMIRA_STEP_NONE)
    assert_equal(step_number(String("")), KOMIRA_STEP_NONE)
    assert_equal(step_number(String("Parse")), KOMIRA_STEP_NONE)


def test_engine_that_cannot_start_gives_no_session() raises:
    assert_false(Bool(try_new_session(EngineOptions(worker_count=0))))
    assert_false(Bool(try_new_session(EngineOptions(worker_count=-3))))
    assert_false(Bool(try_new_session(EngineOptions(memory_budget_bytes=0))))
    assert_false(Bool(try_new_session(EngineOptions(spill_directory=String("")))))


def test_engine_that_starts_gives_a_session() raises:
    var made = try_new_session(EngineOptions(worker_count=1))
    assert_true(Bool(made))
    var s = made.take()
    assert_equal(s.engine.host_profile.thread_count, 1)
    assert_false(s.has_error())
    assert_false(s.engine.catalog.has("t"))


def test_session_raises_the_engine_refusal() raises:
    var message = String()
    try:
        _ = Session(EngineOptions(worker_count=0))
    except e:
        message = String(e)
    assert_equal(
        message,
        String("ENGINE_OPTIONS_INVALID: worker_count must be at least 1, got 0"),
    )


def test_session_options_zero_is_absent() raises:
    var o = session_options(0, 0)
    assert_false(Bool(o.worker_count))
    assert_false(Bool(o.memory_budget_bytes))
    assert_false(Bool(o.spill_directory))


def test_session_options_pass_values_on_as_given() raises:
    var o = session_options(1, 1)
    assert_equal(o.worker_count.value(), 1)
    assert_equal(o.memory_budget_bytes.value(), 1)
    o = session_options(3, Int64(1) << 40)
    assert_equal(o.worker_count.value(), 3)
    assert_equal(o.memory_budget_bytes.value(), 1 << 40)
    o = session_options(-1, Int64.MIN)
    assert_equal(o.worker_count.value(), -1)
    assert_equal(o.memory_budget_bytes.value(), Int(Int64.MIN))
    # Each argument is its own option: one absent, the other given.
    o = session_options(0, 7)
    assert_false(Bool(o.worker_count))
    assert_equal(o.memory_budget_bytes.value(), 7)
    o = session_options(7, 0)
    assert_equal(o.worker_count.value(), 7)
    assert_false(Bool(o.memory_budget_bytes))


def test_a_session_over_session_options_has_them() raises:
    var made = try_new_session(session_options(2, 1 << 20))
    assert_true(Bool(made))
    var s = made.take()
    assert_equal(s.engine.host_profile.thread_count, 2)
    assert_equal(s.engine.host_profile.memory_budget_bytes, 1 << 20)
    # A 0 keeps the host's own value: for the budget, the default of the
    # hardware that session's own probe measured (available RAM moves
    # between two probes, so it is not compared with another session's).
    var host = Session()
    var kept = try_new_session(session_options(1, 0))
    assert_true(Bool(kept))
    var k = kept.take()
    assert_equal(k.engine.host_profile.thread_count, 1)
    assert_equal(
        k.engine.host_profile.memory_budget_bytes,
        max(1, k.engine.host_profile.hardware.default_memory_budget()),
    )
    var budget_only = try_new_session(session_options(0, 4096))
    assert_true(Bool(budget_only))
    var b = budget_only.take()
    assert_equal(b.engine.host_profile.memory_budget_bytes, 4096)
    assert_equal(
        b.engine.host_profile.thread_count,
        host.engine.host_profile.thread_count,
    )


def test_negative_session_options_give_no_session() raises:
    assert_false(Bool(try_new_session(session_options(-1, 0))))
    assert_false(Bool(try_new_session(session_options(0, -1))))
    assert_false(Bool(try_new_session(session_options(Int64.MIN, 0))))
    assert_false(Bool(try_new_session(session_options(0, Int64.MIN))))


comptime PARQUET = "src/so/tests/fixtures/two_columns.parquet"


def _ids_table() raises -> Table:
    """One chunk of one row: pid 1."""
    var sb = SchemaBuilder()
    sb.add_field(Field(String("pid"), ArrowType.INT64, False))
    var b = RecordBatchBuilder.with_capacity(1)
    b.add_column(Column.from_primitive(PrimitiveArray[DType.int64].from_list([Int64(1)])))
    return Table.from_batch(b.build(sb.build()))


def _message_of_arrow(mut s: Session, name: String, var table: Table) -> String:
    """The message `register_arrow` raises, or empty when it registers."""
    try:
        register_arrow(s, name, table^)
    except e:
        return String(e)
    return String()


def test_a_replaced_parquet_table_leaves_the_other_engine_table_listed() raises:
    var s = Session()
    register_parquet(s, String("two"), String(PARQUET))
    register_parquet(s, String("other"), String(PARQUET))
    register_arrow(s, String("Two"), _ids_table())
    assert_equal(len(s.engine.tables), 1)
    assert_equal(s.engine.tables[0].name, String("other"))


def test_a_refused_empty_name_registers_nothing() raises:
    var s = Session()
    assert_equal(
        _message_of_arrow(s, String(""), _ids_table()),
        String("TABLE_NAME_EMPTY: a table name must not be empty"),
    )
    var checked = String()
    try:
        check_table_name(String(""))
    except e:
        checked = String(e)
    assert_equal(checked, String("TABLE_NAME_EMPTY: a table name must not be empty"))
    check_table_name(String("t"))
    assert_false(s.engine.catalog.has(""))


def test_a_nested_or_union_table_of_no_chunk_is_refused_by_its_type() raises:
    var s = Session()
    register_arrow(s, String("orders"), _ids_table())
    var sb = SchemaBuilder()
    sb.add_field(Field(String("pid"), ArrowType.INT64, False))
    sb.add_field(Field.list_of("l", ArrowType.INT64, nullable=True))
    var nested = Table.from_chunks(List[RecordBatch](), sb.build())
    assert_equal(
        _message_of_arrow(s, String("orders"), nested^),
        String(TABLE_TYPE_UNSUPPORTED)
        + ": column 'l' has type "
        + String(ArrowType.LIST)
        + "; only flat columns are registered",
    )
    # A union, sparse or dense, is refused the same way.
    for mode in [ArrowType.UNION_SPARSE, ArrowType.UNION_DENSE]:
        var ub = SchemaBuilder()
        ub.add_field(Field(String("u"), mode, False))
        var unioned = Table.from_chunks(List[RecordBatch](), ub.build())
        assert_equal(
            _message_of_arrow(s, String("u"), unioned^),
            String(TABLE_TYPE_UNSUPPORTED)
            + ": column 'u' has type "
            + String(mode)
            + "; only flat columns are registered",
        )
    assert_false(s.engine.catalog.has("u"))
    # The refused table of a taken name leaves the table it had.
    assert_true(s.engine.catalog.has("orders"))


def test_an_empty_name_registers_no_csv_or_json_table() raises:
    var s = Session()
    var csv = test_tmpdir() + "/empty_name.csv"
    with open(csv, "w") as f:
        f.write("id,name,score\n1,ann,10\n")
    var jsonl = test_tmpdir() + "/empty_name.jsonl"
    with open(jsonl, "w") as f:
        f.write('{"id":1,"v":"x"}\n')
    var refused_csv = False
    try:
        register_csv(s, String(""), csv, UInt8(ord(",")), True, False)
    except:
        refused_csv = True
    var refused_json = False
    try:
        register_json(s, String(""), jsonl)
    except:
        refused_json = True
    assert_true(refused_csv)
    assert_true(refused_json)
    assert_false(s.engine.catalog.has(""))


def _three_row_parquet_file(path: String) raises -> String:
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


def _plan_bytes_of(mut s: Session, sql: String) raises -> List[UInt8]:
    """The `WirePlanEnvelope` of `sql` bound against `s`'s catalog."""
    var plan = plan_from_sql(sql, s.engine.catalog, s.engine.footers)
    return plan_to_bytes(plan)


def _write_plan_bytes_of(
    mut s: Session, sql: String, path: String, fmt: UInt8, codec: UInt8
) raises -> List[UInt8]:
    """The `WirePlanEnvelope` of `sql` bound against `s`'s catalog, with the
    destination `path` in format `fmt` and compression `codec`."""
    var plan = plan_from_sql(sql, s.engine.catalog, s.engine.footers)
    return plan_to_bytes_with_write_target(plan, WriteTarget(path, fmt, codec))


def _plan_message_of(mut s: Session, var bytes: List[UInt8]) -> String:
    """The message `plan_result` raises for `bytes`, or empty when it answers."""
    try:
        _ = plan_result(s, bytes^)
    except e:
        return String(e)
    return String()


def test_a_plan_parses_no_sql_and_registers_no_table() raises:
    var authoring = Session()
    register_parquet(
        authoring,
        String("three"),
        _three_row_parquet_file(test_tmpdir() + "/plan_three.parquet"),
    )
    var fresh = Session()
    var queries = List[String]()
    queries.append(String("select k from three where k >= 2 order by k desc"))
    queries.append(
        String("select count(*) as n, min(k) as lo, max(k) as hi from three")
    )
    for i in range(len(queries)):
        _ = plan_result(fresh, _plan_bytes_of(authoring, queries[i]))
        _ = sql_result(authoring, queries[i])
        assert_equal(fresh.engine.statements_parsed, 0)
        assert_equal(authoring.engine.statements_parsed, i + 1)
    for i in range(len(queries)):
        _ = plan_result(fresh, _plan_bytes_of(authoring, queries[i]))
    assert_equal(fresh.engine.statements_parsed, 0)
    assert_equal(len(fresh.engine.tables), 0)


def test_no_plan_refused_written_or_answered_parses_a_sql_statement() raises:
    var authoring = Session()
    var path = _three_row_parquet_file(test_tmpdir() + "/plan_no_sql.parquet")
    register_parquet(authoring, String("three"), path)
    var s = Session()
    var text = List[UInt8]()
    for b in String("SELECT 1 AS n").as_bytes():
        text.append(b)
    var decode = _plan_message_of(s, text^)
    assert_true(decode.startswith(String(STEP_DECODE) + ": "), decode)
    assert_equal(s.engine.statements_parsed, 0)
    var garbage: List[UInt8] = [0xFF, 0x00]
    decode = _plan_message_of(s, garbage^)
    assert_true(decode.startswith(String(STEP_DECODE) + ": "), decode)
    assert_equal(s.engine.statements_parsed, 0)
    var out = test_tmpdir() + "/plan_no_sql_out.parquet"
    var written = plan_result(
        s,
        _write_plan_bytes_of(
            authoring, String("select k from three"), out, WFMT_PARQUET, WCOMP_SNAPPY
        ),
    )
    assert_equal(len(written.batches), 1)
    assert_equal(s.engine.statements_parsed, 0)
    var doomed = _plan_bytes_of(authoring, String("select k from three"))
    remove(path)
    var lower = _plan_message_of(s, doomed^)
    assert_true(lower.startswith("lower: "), lower)
    assert_equal(s.engine.statements_parsed, 0)


def main() raises:
    test_fresh_session_is_empty()
    test_set_and_replace()
    test_clear()
    test_move_keeps_the_text()
    test_fresh_session_has_no_step_or_code()
    test_set_error_records_step_and_code()
    test_set_refusal_records_step_and_code()
    test_refuse_at_bind_stores_the_error_at_step_bind()
    test_refuse_too_large_names_the_input_and_the_bound()
    test_clear_error_resets_step_and_code()
    test_move_keeps_step_and_code()
    test_error_code_sql_prefixes()
    test_error_code_upper_word_prefix()
    test_error_code_of_a_memory_refusal_wrapped_by_the_worker_runtime()
    test_error_code_texts_without_a_code()
    test_step_number()
    test_engine_that_cannot_start_gives_no_session()
    test_engine_that_starts_gives_a_session()
    test_session_raises_the_engine_refusal()
    test_session_options_zero_is_absent()
    test_session_options_pass_values_on_as_given()
    test_a_session_over_session_options_has_them()
    test_negative_session_options_give_no_session()
    test_a_plan_parses_no_sql_and_registers_no_table()
    test_no_plan_refused_written_or_answered_parses_a_sql_statement()
    test_a_replaced_parquet_table_leaves_the_other_engine_table_listed()
    test_a_refused_empty_name_registers_nothing()
    test_a_nested_or_union_table_of_no_chunk_is_refused_by_its_type()
    test_an_empty_name_registers_no_csv_or_json_table()
    print("OK")
