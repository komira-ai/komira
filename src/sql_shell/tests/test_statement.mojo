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
#   * test_a_partitioned_copy_is_refused_by_name: COPY with PARTITION_BY is
#     refused at `bind` by name, with the exact message.
#   * test_csv_options_are_refused_by_name: COPY to CSV with HEADER false, with
#     another delimiter, with no quote, with no escape, with a NULL text and
#     with a date or a timestamp format is each refused at `bind` by name,
#     with the exact message.
#   * test_a_from_less_select_is_refused_at_bind: SELECT 1, whose relation is
#     an in-memory row, is refused at `bind` with the codec's own refusal.
#   * test_a_refusal_writes_its_message: a refusal written as text is its
#     message.
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder
from arrow.write_target import WCOMP_SNAPPY, WCOMP_UNCOMPRESSED, WFMT_CSV, WFMT_PARQUET
from parquet_footers.parquet_footers import ParquetFooters
from plan_wire import plan_envelope_from_bytes
from sql.sql_catalog import SqlCatalog
from sql_shell import (
    COPY_CSV_OPTIONS_UNSERVED,
    COPY_PARTITION_BY_UNSERVED,
    STEP_BIND,
    STEP_PARSE,
    ShellPlan,
    ShellRefusal,
    plan_statement,
)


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


def test_a_partitioned_copy_is_refused_by_name() raises:
    var r = _refusal("COPY (SELECT k, s FROM t) TO 'by_k' (FORMAT parquet, PARTITION_BY (k))")
    assert_equal(r.step, String(STEP_BIND))
    assert_equal(
        r.message,
        "bind: " + String(COPY_PARTITION_BY_UNSERVED)
        + ": COPY ... TO 'by_k' (PARTITION_BY ...): the plan's write target"
        " holds a path, a format and a codec, and no partition columns",
    )


def test_csv_options_are_refused_by_name() raises:
    var options = [
        "HEADER false",
        "DELIMITER ';'",
        "QUOTE ''",
        "ESCAPE ''",
        "NULLSTR 'NA'",
        "DATEFORMAT '%d/%m/%Y'",
        "TIMESTAMPFORMAT '%d/%m/%Y %H:%M'",
    ]
    for i in range(len(options)):
        var r = _refusal(String("COPY (SELECT k FROM t) TO 'out.csv' (") + String(options[i]) + ")")
        assert_equal(r.step, String(STEP_BIND))
        assert_equal(
            r.message,
            "bind: " + String(COPY_CSV_OPTIONS_UNSERVED)
            + ": COPY ... TO 'out.csv' (FORMAT csv, ...): the plan's write"
            " target writes CSV with DuckDB's default delimiter, quote,"
            " escape, NULL text, header and formats only",
            msg=String(options[i]),
        )


def test_a_from_less_select_is_refused_at_bind() raises:
    var r = _refusal("SELECT 1")
    assert_equal(r.step, String(STEP_BIND))
    assert_true(
        r.message.startswith("bind: PLAN_WIRE_UNSUPPORTED_SOURCE_IN_MEMORY: "),
        r.message,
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
    suite.test[test_a_partitioned_copy_is_refused_by_name]()
    suite.test[test_csv_options_are_refused_by_name]()
    suite.test[test_a_from_less_select_is_refused_at_bind]()
    suite.test[test_a_refusal_writes_its_message]()
    suite^.run()
