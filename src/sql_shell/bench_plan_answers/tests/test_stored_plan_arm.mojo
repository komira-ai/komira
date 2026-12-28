# The stored-plan arm (`StoredPlanArm`) over a directory of plans this test
# builds from the three small plans `bench_plan_writer` made at build time
# (`arm_plans`, //src/sql_shell:bench_plan_files): the SQL library planned
# three counts over a tiny h2o group-by file (the generator of bench_data) at
# the placeholder path of its table, and the arm runs them on the real engine
# over the real path of a file this test generates with the same generator.
# The test copies the plans it needs, adds the index lines of its own (a
# recorded refusal, a plan file that is not a plan) and never plans anything.
#
# What each test proves:
# - test_a_stored_plan_answers_with_the_expected_rows: three counts over the
#   file's 1000 rows (all of them, none above the largest v1 of 5, and the
#   ones with v1 of at least 1) answer one BIGINT row of 1000, 0 and 1000; the
#   same run without rows answers one row; a second run of a plan reads its
#   kept bytes and answers the same.
# - test_a_key_with_no_stored_plan_is_refused_by_a_token: a query the index does
#   not hold is refused as `no_stored_plan`, with the message naming its key.
# - test_a_query_whose_text_changed_is_refused_by_a_token: the same key with
#   other text is refused as `stored_plan_text_changed`.
# - test_a_recorded_refusal_is_answered_as_the_engines_refusal_is: the refusals
#   the SQL library made are a named refusal at parse, a bind failure for a bind
#   error, a named refusal with its code at lower, and an execution failure.
# - test_a_plan_that_cannot_be_bound_is_an_execution_failure_naming_the_query:
#   a plan file with no placeholder of its table answers an execution failure
#   whose message names the query and the table.
# - test_a_path_too_long_for_its_placeholder_ends_prepare_naming_the_table:
#   `prepare` raises naming the table and the path.
# - test_prepare_needs_the_index_and_run_needs_prepare: a directory with no
#   index ends `prepare`, and a run before `prepare` raises.
# - test_cold_reps_prepare_a_new_context: closing and preparing again counts a
#   second context and the plan still answers.

from std.os import makedirs
from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from bench_data import generate_h2o_groupby_files, h2o_groupby_manifest
from bench_duckdb import KIND_INT
from runtime_paths import data_path, test_tmpdir

from bench_plan_index import (
    PLAN_INDEX_FILE,
    PlanIndexEntry,
    TableBinding,
    format_plan_index,
    parse_plan_index,
    plan_file_of,
    tables_of,
)
from bench_runner import (
    ARM_BIND_FAIL,
    ARM_EXEC_FAIL,
    ARM_REFUSED,
    ARM_ROWS,
    QuerySpec,
    REFUSAL_NO_STORED_PLAN,
    REFUSAL_STORED_PLAN_STALE,
    StoredPlanArm,
)

comptime _ROWS = 1000
comptime _COUNT_ALL = "select count(*) as n from x"
comptime _COUNT_NONE = "select count(*) as n from x where v1 > 5"
comptime _COUNT_SOME = "select count(*) as n from x where v1 >= 1"
comptime _MEMORY = 2 * 1024 * 1024 * 1024


def _spec(id: String, text: String) -> QuerySpec:
    return QuerySpec(String("h2o"), id.copy(), String("h2o_groupby"), text.copy())


def _tables(name: String) raises -> List[TableBinding]:
    var dir = test_tmpdir() + "/" + name
    makedirs(dir, exist_ok=True)
    _ = generate_h2o_groupby_files(dir + "/data", _ROWS, 10, UInt64(1))
    return tables_of(h2o_groupby_manifest(_ROWS, 10, UInt64(1)), dir + "/data")


def _write_plans(name: String, queries: List[QuerySpec], extra: List[PlanIndexEntry]) raises -> String:
    """The directory of plans of `queries`, copied from the plans made at build
    time (each query's digest must be the one its plan was made from), and the
    `extra` index lines."""
    var made = data_path(String("arm_plans"))
    var built = parse_plan_index(Path(made + "/" + PLAN_INDEX_FILE).read_text())
    var plans = test_tmpdir() + "/" + name + "/plans"
    var entries = List[PlanIndexEntry]()
    for i in range(len(queries)):
        var found = False
        for k in range(len(built)):
            if built[k].key == queries[i].key():
                assert_equal(built[k].sha256, queries[i].sha256())
                makedirs(plans + "/h2o", exist_ok=True)
                var bytes = Path(plan_file_of(made, built[k].key)).read_bytes()
                Path(plan_file_of(plans, queries[i].key())).write_bytes(Span(bytes))
                entries.append(built[k].copy())
                found = True
        assert_true(found)
    for i in range(len(extra)):
        entries.append(extra[i].copy())
    # the index is in byte order of the keys
    for i in range(1, len(entries)):
        var j = i
        while j > 0 and entries[j].key < entries[j - 1].key:
            var held = entries[j].copy()
            entries[j] = entries[j - 1].copy()
            entries[j - 1] = held^
            j -= 1
    makedirs(plans, exist_ok=True)
    Path(plans + "/" + PLAN_INDEX_FILE).write_text(format_plan_index(entries))
    return plans^


def _three() -> List[QuerySpec]:
    var out = List[QuerySpec]()
    out.append(_spec(String("all"), String(_COUNT_ALL)))
    out.append(_spec(String("none"), String(_COUNT_NONE)))
    out.append(_spec(String("some"), String(_COUNT_SOME)))
    return out^


def test_a_stored_plan_answers_with_the_expected_rows() raises:
    var tables = _tables(String("arm_answers"))
    var plans = _write_plans(String("arm_answers"), _three(), List[PlanIndexEntry]())
    var arm = StoredPlanArm(plans)
    assert_equal(arm.label(), String("stored_plan"))
    assert_false(arm.is_prepared())
    arm.prepare(tables, 2, _MEMORY)
    assert_true(arm.is_prepared())
    var expected = List[Int64]()
    expected.append(Int64(_ROWS))
    expected.append(Int64(0))
    expected.append(Int64(_ROWS))
    var specs = _three()
    for round in range(2):
        for i in range(len(specs)):
            var answer = arm.run(specs[i], True)
            assert_equal(answer.kind, ARM_ROWS)
            assert_equal(answer.row_count, Int64(1))
            assert_equal(answer.rows.rows[0][0].kind, KIND_INT)
            assert_equal(answer.rows.rows[0][0].i, expected[i])
            var counted = arm.run(specs[i], False)
            assert_equal(counted.kind, ARM_ROWS)
            assert_equal(counted.row_count, Int64(1))
    arm.close()
    assert_false(arm.is_prepared())
    assert_equal(arm.prepares, 1)
    assert_equal(arm.closes, 1)


def test_a_key_with_no_stored_plan_is_refused_by_a_token() raises:
    var tables = _tables(String("arm_missing"))
    var plans = _write_plans(String("arm_missing"), _three(), List[PlanIndexEntry]())
    var arm = StoredPlanArm(plans)
    arm.prepare(tables, 1, _MEMORY)
    var answer = arm.run(_spec(String("other"), String("select 1")), True)
    assert_equal(answer.kind, ARM_REFUSED)
    assert_equal(answer.detail, String(REFUSAL_NO_STORED_PLAN))
    assert_equal(arm.last_refusal, String("no stored plan for h2o/other"))
    arm.close()


def test_a_query_whose_text_changed_is_refused_by_a_token() raises:
    var tables = _tables(String("arm_stale"))
    var plans = _write_plans(String("arm_stale"), _three(), List[PlanIndexEntry]())
    var arm = StoredPlanArm(plans)
    arm.prepare(tables, 1, _MEMORY)
    var answer = arm.run(_spec(String("all"), String(_COUNT_ALL) + String(" ")), True)
    assert_equal(answer.kind, ARM_REFUSED)
    assert_equal(answer.detail, String(REFUSAL_STORED_PLAN_STALE))
    assert_equal(arm.last_refusal, String("the text of h2o/all is not the text its stored plan was made from"))
    arm.close()


def _refusal(id: String, text: String) -> PlanIndexEntry:
    return PlanIndexEntry(String("h2o/") + id, _spec(id, String("select ") + id).sha256(), text.copy())


def test_a_recorded_refusal_is_answered_as_the_engines_refusal_is() raises:
    var tables = _tables(String("arm_refusals"))
    var extra = List[PlanIndexEntry]()
    extra.append(_refusal(String("a_parse"), String("parse: SQL syntax error: nope at line 1, column 2")))
    extra.append(_refusal(String("b_bind"), String("bind: SQL bind error: unknown column q")))
    extra.append(_refusal(String("c_lower"), String("lower: LOWERING_JOIN_UNSERVED: a residual")))
    extra.append(_refusal(String("d_execute"), String("execute: out of memory")))
    var plans = _write_plans(String("arm_refusals"), List[QuerySpec](), extra)
    var arm = StoredPlanArm(plans)
    arm.prepare(tables, 1, _MEMORY)
    var parse = arm.run(_spec(String("a_parse"), String("select a_parse")), True)
    assert_equal(parse.kind, ARM_REFUSED)
    assert_equal(parse.detail, String("parse"))
    assert_equal(arm.last_refusal, String("parse: SQL syntax error: nope at line 1, column 2"))
    var bind = arm.run(_spec(String("b_bind"), String("select b_bind")), True)
    assert_equal(bind.kind, ARM_BIND_FAIL)
    assert_equal(bind.detail, String("bind: SQL bind error: unknown column q"))
    var lower = arm.run(_spec(String("c_lower"), String("select c_lower")), True)
    assert_equal(lower.kind, ARM_REFUSED)
    assert_equal(lower.detail, String("lower.LOWERING_JOIN_UNSERVED"))
    var execute = arm.run(_spec(String("d_execute"), String("select d_execute")), True)
    assert_equal(execute.kind, ARM_EXEC_FAIL)
    assert_equal(execute.detail, String("execute: out of memory"))
    arm.close()


def test_a_plan_that_cannot_be_bound_is_an_execution_failure_naming_the_query() raises:
    var tables = _tables(String("arm_unbound"))
    var spec = _spec(String("junk"), String("select 1"))
    var read = List[String]()
    read.append(String("x"))
    var extra = List[PlanIndexEntry]()
    extra.append(PlanIndexEntry(spec.key(), spec.sha256(), read^))
    var plans = _write_plans(String("arm_unbound"), List[QuerySpec](), extra)
    makedirs(plans + "/h2o", exist_ok=True)
    Path(plan_file_of(plans, spec.key())).write_text("junk")
    var arm = StoredPlanArm(plans)
    arm.prepare(tables, 1, _MEMORY)
    var answer = arm.run(spec, True)
    assert_equal(answer.kind, ARM_EXEC_FAIL)
    assert_equal(answer.detail, String("stored plan of h2o/junk: the stored plan holds no placeholder path for table x"))
    arm.close()


def test_a_path_too_long_for_its_placeholder_ends_prepare_naming_the_table() raises:
    var tables = _tables(String("arm_long"))
    var plans = _write_plans(String("arm_long"), _three(), List[PlanIndexEntry]())
    var long = String("/")
    for _ in range(300):
        long += String("abcdefg/")
    long += String("x.parquet")
    var far = List[TableBinding]()
    far.append(TableBinding(String("x"), long.copy(), _ROWS))
    var arm = StoredPlanArm(plans)
    with assert_raises(contains="table x is at " + long + ", "):
        arm.prepare(far, 1, _MEMORY)
    assert_false(arm.is_prepared())


def test_prepare_needs_the_index_and_run_needs_prepare() raises:
    var tables = _tables(String("arm_unprepared"))
    var empty = test_tmpdir() + "/arm_unprepared/none"
    makedirs(empty, exist_ok=True)
    var arm = StoredPlanArm(empty)
    with assert_raises(contains="the stored plans cannot be read from " + empty + "/plans.tsv: "):
        arm.prepare(tables, 1, _MEMORY)
    with assert_raises(contains="the stored-plan arm is not prepared"):
        _ = arm.run(_spec(String("all"), String(_COUNT_ALL)), True)


def test_cold_reps_prepare_a_new_context() raises:
    var tables = _tables(String("arm_cold"))
    var plans = _write_plans(String("arm_cold"), _three(), List[PlanIndexEntry]())
    var arm = StoredPlanArm(plans)
    arm.prepare(tables, 1, _MEMORY)
    var first = arm.run(_spec(String("all"), String(_COUNT_ALL)), True)
    assert_equal(first.rows.rows[0][0].i, Int64(_ROWS))
    arm.prepare(tables, 1, _MEMORY)
    assert_equal(arm.prepares, 2)
    assert_equal(arm.closes, 1)
    var second = arm.run(_spec(String("all"), String(_COUNT_ALL)), True)
    assert_equal(second.rows.rows[0][0].i, Int64(_ROWS))
    arm.close()
    assert_equal(arm.closes, 2)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
