# =============================================================================
# plan_statement: SQL text to plan bytes, and each refusal with its step
# =============================================================================
#
# Covers `sql_shell.plan_statement` with no library loaded: a catalog table
# with a schema and no file behind it binds (a plan's scan carries the path and
# the schema; nothing is read), and the bytes decode with the decoder the plan
# door uses (`plan_wire.plan_envelope_from_bytes`).
#
# What each test proves:
#   * test_a_query_encodes_as_a_plan: a query is one plan, no write target, and
#     its decoded plan answers the query's one column.
#   * test_a_copy_encodes_its_write_target: a COPY to a CSV file with DuckDB's
#     default options is a plan with a write target naming the path, CSV and no
#     compression; COPY to Parquet keeps snappy.
#   * test_a_parse_refusal_names_where_the_text_stopped: a misspelt keyword on
#     line 2 is refused at step `parse`, the message ending with the place,
#     which the refusal also carries.
#   * test_a_bind_refusal_keeps_the_binder_text: an unknown column is refused at
#     step `bind` with the binder's message after `bind: `, and no place.
#   * test_create_table_as_is_refused_word_for_word: CREATE TABLE AS is refused
#     at `bind` with the exact text the engine's SQL door refuses it with.
#   * test_a_partitioned_copy_carries_its_columns: COPY with PARTITION_BY is a
#     plan whose write target names the directory and the partition columns
#     in their order, to Parquet and to CSV, and a bare `PARTITION_BY s`
#     names one column. Catches the columns dropped (one file written where a
#     tree was asked for) and their order changed.
#   * test_csv_options_reach_the_write_target: COPY to CSV with HEADER false,
#     another delimiter (DELIM '\t' read as a tab), no quote, no escape, a
#     NULL text, a date and a timestamp format, each alone and several
#     together, and with PARTITION_BY and gzip, is a plan whose decoded write
#     target holds exactly those options. Catches an option dropped on the way
#     to the plan (the file then written in DuckDB's defaults) and one option
#     read as another.
#   * test_a_from_less_select_encodes_as_a_plan: SELECT 1 AS n, a UNION ALL
#     of two literal rows and a COPY of one each encode: the decoded plan
#     answers the literal columns with their types (INT32 `n`, STRING `s`) and
#     the COPY carries its write target.
#   * test_a_table_from_memory_is_still_refused_at_bind: a scan of a table
#     registered from memory holds live rows, and stays refused at `bind` with
#     the codec's PLAN_WIRE_UNSUPPORTED_SOURCE_IN_MEMORY.
#   * test_a_from_less_star_is_refused_word_for_word: SELECT * with no FROM is
#     refused at `bind` with the binder's exact text (DuckDB refuses it too).
#   * test_a_refusal_writes_its_message: a refusal written as text is its
#     message.
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.record_batch import RecordBatch
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.write_target import WCOMP_SNAPPY, WCOMP_UNCOMPRESSED, WFMT_CSV, WFMT_PARQUET
from parquet_footers.parquet_footers import ParquetFooters
from plan_wire import plan_envelope_from_bytes
from sql.sql_catalog import SqlCatalog
from sql_shell import (
    STEP_BIND,
    STEP_PARSE,
    ShellPlan,
    ShellRefusal,
    plan_statement,
)


def _k_schema() -> Schema:
    """The one INT64 column `k` of a table registered from memory."""
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    return sb.build()


def _catalog() -> SqlCatalog:
    """Table `t`: one Parquet file (never read) of the INT64 column `k` and
    the STRING column `s`."""
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    sb.add_field(Field(String("s"), ArrowType.STRING, True))
    var catalog = SqlCatalog()
    catalog.add_parquet("t", "t.parquet", sb.build())
    return catalog^


def _plan(sql: String) raises -> ShellPlan:
    return plan_statement(sql, _catalog(), ParquetFooters())


def _refusal(sql: String) raises -> ShellRefusal:
    """The refusal of `sql`; raises when it plans."""
    try:
        _ = plan_statement(sql, _catalog(), ParquetFooters())
    except e:
        return e^
    raise Error("planned: " + sql)


def test_a_query_encodes_as_a_plan() raises:
    var plan = _plan("SELECT k FROM t WHERE k > 1")
    assert_false(plan.writes)
    var decoded = plan_envelope_from_bytes(plan.bytes.copy())
    assert_false(Bool(decoded.write_target), "a query carries a write target")
    var logical = decoded.take_plan()
    assert_equal(logical.output_schema.num_columns(), 1)
    assert_equal(logical.output_schema.field_name(0), "k")


def test_a_copy_encodes_its_write_target() raises:
    var csv = _plan("COPY (SELECT k FROM t) TO 'out.csv'")
    assert_true(csv.writes)
    var decoded = plan_envelope_from_bytes(csv.bytes.copy())
    var target = decoded.write_target.value().copy()
    assert_equal(target.path, "out.csv")
    assert_equal(target.fmt, WFMT_CSV)
    assert_equal(target.codec, WCOMP_UNCOMPRESSED)
    var parquet = _plan("COPY t TO 'out.parquet'")
    assert_true(parquet.writes)
    var pq = plan_envelope_from_bytes(parquet.bytes.copy()).write_target.value().copy()
    assert_equal(pq.path, "out.parquet")
    assert_equal(pq.fmt, WFMT_PARQUET)
    assert_equal(pq.codec, WCOMP_SNAPPY)


def test_a_parse_refusal_names_where_the_text_stopped() raises:
    var r = _refusal("SELECT k\nFRM t")
    assert_equal(r.step, String(STEP_PARSE))
    assert_true(Bool(r.position), "a parse refusal without its place")
    var place = r.position.value().copy()
    assert_equal(place.line, 2)
    assert_true(r.message.startswith("parse: SQL "), r.message)
    assert_true(r.message.endswith(" at " + String(place)), r.message)


def test_a_bind_refusal_keeps_the_binder_text() raises:
    var r = _refusal("SELECT nope FROM t")
    assert_equal(r.step, String(STEP_BIND))
    assert_true(r.message.startswith("bind: SQL bind error: "), r.message)
    assert_true("nope" in r.message, r.message)
    assert_false(Bool(r.position), "a bind refusal with a place")


def test_create_table_as_is_refused_word_for_word() raises:
    var r = _refusal("CREATE TABLE u AS SELECT k FROM t")
    assert_equal(r.step, String(STEP_BIND))
    assert_equal(
        r.message,
        "bind: STATEMENT_NOT_A_QUERY: CREATE TABLE AS writes into a catalog"
        " table, and no catalog is bound; write COPY (<query>) TO"
        " '<file>.parquet' to write a file",
    )


def _target(sql: String) raises -> String:
    """The decoded write target of the COPY `sql`, as `WriteTarget.describe`
    spells it."""
    var plan = _plan(sql)
    assert_true(plan.writes, sql)
    var decoded = plan_envelope_from_bytes(plan.bytes.copy())
    return decoded.write_target.value().describe()


def test_a_partitioned_copy_carries_its_columns() raises:
    var plan = _plan("COPY (SELECT k, s FROM t) TO 'by_k' (FORMAT parquet, PARTITION_BY (k))")
    assert_true(plan.writes)
    var target = plan_envelope_from_bytes(plan.bytes.copy()).write_target.value().copy()
    assert_equal(target.path, "by_k")
    assert_equal(target.fmt, WFMT_PARQUET)
    assert_equal(len(target.partition_by), 1)
    assert_equal(target.partition_by[0], "k")
    assert_equal(
        _target("COPY (SELECT k, s, k + 1 AS j FROM t) TO 'by_j_k' (FORMAT csv, PARTITION_BY (j, k))"),
        "'by_j_k' (FORMAT 'csv', COMPRESSION 'uncompressed', PARTITION_BY (j, k))",
    )
    assert_equal(
        _target("COPY (SELECT k, s FROM t) TO 'by_s' (FORMAT parquet, PARTITION_BY s)"),
        "'by_s' (FORMAT 'parquet', COMPRESSION 'snappy', PARTITION_BY (s))",
    )


def test_csv_options_reach_the_write_target() raises:
    var options = [
        "HEADER false",
        "DELIMITER ';'",
        "DELIM '\\t'",
        "QUOTE ''",
        "ESCAPE ''",
        "NULLSTR 'N''A'",
        "DATEFORMAT '%d/%m/%Y'",
        "TIMESTAMPFORMAT '%d/%m/%Y %H:%M'",
        "SEP '|', QUOTE '''', ESCAPE '\\', NULL 'NA', HEADER false",
    ]
    var described = [
        "HEADER false",
        "DELIMITER ';'",
        "DELIMITER '\t'",
        "QUOTE ''",
        "ESCAPE ''",
        "NULL 'N''A'",
        "DATEFORMAT '%d/%m/%Y'",
        "TIMESTAMPFORMAT '%d/%m/%Y %H:%M'",
        "DELIMITER '|', QUOTE '''', ESCAPE '\\', NULL 'NA', HEADER false",
    ]
    for i in range(len(options)):
        assert_equal(
            _target(String("COPY (SELECT k FROM t) TO 'out.csv' (") + String(options[i]) + ")"),
            String("'out.csv' (FORMAT 'csv', COMPRESSION 'uncompressed', ")
            + String(described[i]) + ")",
            msg=String(options[i]),
        )
    assert_equal(
        _target(
            "COPY (SELECT k, s FROM t) TO 'by_k' (FORMAT csv, PARTITION_BY (k),"
            " DELIMITER ';', COMPRESSION gzip)"
        ),
        "'by_k' (FORMAT 'csv', COMPRESSION 'gzip', DELIMITER ';', PARTITION_BY (k))",
    )


def test_a_from_less_select_encodes_as_a_plan() raises:
    var one = _plan("SELECT 1 AS n")
    assert_false(one.writes)
    var decoded = plan_envelope_from_bytes(one.bytes.copy())
    assert_false(Bool(decoded.write_target), "a query carries a write target")
    var logical = decoded.take_plan()
    assert_equal(logical.output_schema.num_columns(), 1)
    assert_equal(logical.output_schema.field_name(0), "n")
    assert_true(logical.output_schema.field_arrow_type(0) == ArrowType.INT32)
    var `union` = _plan("SELECT 1 AS n, 'x' AS s UNION ALL SELECT 2, 'y'")
    var union_envelope = plan_envelope_from_bytes(`union`.bytes.copy())
    var both = union_envelope.take_plan()
    assert_equal(both.output_schema.num_columns(), 2)
    assert_equal(both.output_schema.field_name(0), "n")
    assert_true(both.output_schema.field_arrow_type(0) == ArrowType.INT32)
    assert_equal(both.output_schema.field_name(1), "s")
    assert_true(both.output_schema.field_arrow_type(1) == ArrowType.STRING)
    var copy = _plan("COPY (SELECT 1 AS n) TO 'one.csv'")
    assert_true(copy.writes)
    var target = plan_envelope_from_bytes(copy.bytes.copy()).write_target.value().copy()
    assert_equal(target.path, "one.csv")
    assert_equal(target.fmt, WFMT_CSV)


def test_a_table_from_memory_is_still_refused_at_bind() raises:
    var catalog = _catalog()
    catalog.add_in_memory("m", RecordBatch.empty_from_schema(_k_schema()))
    var message = String("")
    var step = String("")
    try:
        _ = plan_statement("SELECT k FROM m", catalog, ParquetFooters())
    except e:
        step = e.step
        message = e.message
    assert_equal(step, String(STEP_BIND))
    assert_true(
        message.startswith("bind: PLAN_WIRE_UNSUPPORTED_SOURCE_IN_MEMORY: "),
        message,
    )


def test_a_from_less_star_is_refused_word_for_word() raises:
    var r = _refusal("SELECT *")
    assert_equal(r.step, String(STEP_BIND))
    assert_equal(
        r.message,
        "bind: SQL bind error: * expression without FROM clause (a FROM-less"
        " SELECT has no columns to expand)",
    )


def test_a_refusal_writes_its_message() raises:
    var r = _refusal("SELECT nope FROM t")
    assert_equal(String(r), r.message)


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_query_encodes_as_a_plan]()
    suite.test[test_a_copy_encodes_its_write_target]()
    suite.test[test_a_parse_refusal_names_where_the_text_stopped]()
    suite.test[test_a_bind_refusal_keeps_the_binder_text]()
    suite.test[test_create_table_as_is_refused_word_for_word]()
    suite.test[test_a_partitioned_copy_carries_its_columns]()
    suite.test[test_csv_options_reach_the_write_target]()
    suite.test[test_a_from_less_select_encodes_as_a_plan]()
    suite.test[test_a_table_from_memory_is_still_refused_at_bind]()
    suite.test[test_a_from_less_star_is_refused_word_for_word]()
    suite.test[test_a_refusal_writes_its_message]()
    suite^.run()
