# =============================================================================
# SqlDoor: SQL text run by libkomira, and the step a refusal names
# =============================================================================
#
# What each test proves:
#   * test_a_query_over_a_registered_table_answers: a Parquet table registered
#     by its path is read by libkomira, and the answer is DuckDB's row of the
#     scalar_fn corpus (cases/scalar_fn/upper.tsv).
#   * test_each_refusal_names_its_step: text that does not parse, a column that
#     is not there, a write, a plan the codec cannot carry (a scan of a table
#     registered from memory) and a run libkomira refuses each name their step
#     and keep that step's message, and the session answers afterwards.
#   * test_a_refused_answer_has_no_batch: only_batch of a refusal raises with
#     the step and the reason, and never gives rows.
#   * test_an_answer_of_no_batch_or_two_is_refused: only_batch does not pick one
#     batch of several.
#   * test_the_wrong_row_library_answers_every_query: over the stand-in a query
#     answers, with the stand-in's rows and not the table's.
#   * test_a_plan_bound_here_runs_later: `bind` gives the plan `run` answers as
#     `ask` answers its text; `refusal` gives libkomira's refusal of a plan; text
#     that does not bind raises the binder's error.
#   * test_a_check_opens_the_library_it_is_given: `open_sql_door` opens
#     libkomira with the options given, the stand-in that answers every plan
#     with its own rows, and the one that refuses every plan; a check that reads
#     its answer passes on the first and fails on the others.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.record_batch import RecordBatch
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.table import Table
from containers.slab import Slab
from komira_so_door import (
    LIBKOMIRA,
    REFUSED_AT_EXECUTE,
    WRONG_ANSWERS,
    WRONG_REFUSALS,
    require_each_fails,
)
from komira_sql_door import (
    STEP_BIND,
    STEP_ENCODE,
    STEP_PARSE,
    STEP_RUN,
    SqlAnswer,
    SqlDoor,
    only_batch,
    open_sql_door,
    open_wrong_row,
)
from runtime_paths import data_path

comptime QUERY = "SELECT upper(s) AS u FROM t WHERE k = 12"


def _with_table(var door: SqlDoor) raises -> SqlDoor:
    door.register_parquet("t", data_path("t.parquet"))
    return door^


def _mem_schema() -> Schema:
    """One INT64 column `k`: the schema of a table registered from memory."""
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    return sb.build()


def _expect_refusal(mut door: SqlDoor, text: String, step: String, words: String) raises:
    var answer = door.ask(text)
    assert_true(answer.refused(), text + " answered")
    assert_equal(answer.step, step, answer.reason)
    assert_true(words in answer.reason, answer.reason)


def _only_batch_error(var answer: SqlAnswer) -> String:
    try:
        _ = answer^.only_batch()
        return String("a batch")
    except e:
        return String(e)


def test_a_query_over_a_registered_table_answers() raises:
    var door = _with_table(SqlDoor.open(workers=2))
    var answer = door.ask(QUERY)
    assert_false(answer.refused(), answer.reason)
    assert_equal(answer.step, "")
    var batch = answer^.only_batch()
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.schema.field_name(0), "u")
    assert_equal(String(batch.column_as_string(0).get(0)), "ABCDEFGH")


def test_each_refusal_names_its_step() raises:
    var door = _with_table(SqlDoor.open(workers=2))
    _expect_refusal(door, "SELECT k FROM t GROUP k", STEP_PARSE, "SQL syntax error")
    _expect_refusal(door, "SELECT nosuch FROM t", STEP_BIND, "nosuch")
    _expect_refusal(door, "COPY (SELECT k FROM t) TO 'x.csv'", STEP_BIND, "STATEMENT_NOT_A_QUERY")
    door.catalog.add_in_memory("mem", RecordBatch.empty_from_schema(_mem_schema()))
    _expect_refusal(door, "SELECT k FROM mem", STEP_ENCODE, "PLAN_WIRE_UNSUPPORTED_SOURCE_IN_MEMORY")
    assert_false(door.ask(QUERY).refused())
    var starved = _with_table(SqlDoor.open(workers=2, memory_budget_bytes=1))
    _expect_refusal(starved, "SELECT k, s FROM t ORDER BY s", STEP_RUN, "MEMORY_BUDGET_EXCEEDED")


def test_a_refused_answer_has_no_batch() raises:
    var answer = SqlAnswer(String(STEP_BIND), String("no column c"))
    assert_true(answer.refused())
    assert_equal(_only_batch_error(answer^), "SQL_DOOR_NO_ANSWER: refused at bind: no column c")


def test_an_answer_of_no_batch_or_two_is_refused() raises:
    var door = _with_table(SqlDoor.open(workers=2))
    var first = door.ask(QUERY).only_batch()
    var second = door.ask(QUERY).only_batch()
    var schema = first.schema.copy()
    var none = SqlAnswer(Table.from_chunks(Slab[RecordBatch](), schema.copy()))
    assert_equal(_only_batch_error(none^), "SQL_DOOR_NOT_ONE_BATCH: the answer has 0 batches")
    var batches = Slab[RecordBatch]()
    batches.append(first^)
    batches.append(second^)
    var two = SqlAnswer(Table.from_chunks(batches^, schema^))
    assert_equal(_only_batch_error(two^), "SQL_DOOR_NOT_ONE_BATCH: the answer has 2 batches")


def test_the_wrong_row_library_answers_every_query() raises:
    var door = _with_table(open_wrong_row(data_path("standin/wrong_row.lib")))
    var batch = door.ask(QUERY).only_batch()
    assert_equal(batch.num_rows(), 4)
    assert_equal(batch.schema.field_name(1), "city")
    # What this process refuses never reaches the library.
    _expect_refusal(door, "SELECT nosuch FROM t", STEP_BIND, "nosuch")


def test_a_plan_bound_here_runs_later() raises:
    var door = _with_table(SqlDoor.open(workers=2))
    var plan = door.bind(QUERY)
    var batch = only_batch(door.run(plan))
    assert_equal(batch.num_rows(), 1)
    assert_equal(String(batch.column_as_string(0).get(0)), "ABCDEFGH")
    var starved = _with_table(SqlDoor.open(workers=2, memory_budget_bytes=1))
    var refusal = starved.refusal(starved.bind("SELECT k, s FROM t ORDER BY s"))
    assert_equal(refusal.step, REFUSED_AT_EXECUTE)
    assert_equal(refusal.code, "MEMORY_BUDGET_EXCEEDED")
    var text = String("bound")
    try:
        _ = door.bind("SELECT nosuch FROM t")
    except e:
        text = String(e)
    assert_true("nosuch" in text, text)


def _one_row(library: Int) raises:
    var door = _with_table(open_sql_door(library))
    assert_equal(door.ask(QUERY).only_batch().num_rows(), 1)


def test_a_check_opens_the_library_it_is_given() raises:
    _one_row(LIBKOMIRA)
    require_each_fails(["one_row"], [_one_row])
    var starved = _with_table(open_sql_door(LIBKOMIRA, memory_budget_bytes=1))
    var plan = starved.bind("SELECT k, s FROM t ORDER BY s")
    assert_equal(starved.refusal(plan).code, "MEMORY_BUDGET_EXCEEDED")
    var answering = open_sql_door(WRONG_ANSWERS)
    assert_equal(answering.run(plan).num_rows(), 4)
    var refusing = open_sql_door(WRONG_REFUSALS)
    assert_equal(refusing.refusal(plan).code, "WRONG_REFUSAL")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
