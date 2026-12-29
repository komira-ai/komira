# The examples of README.md, run as tests: each test is the body of one of its
# ```mojo blocks, and its imports are the block's.
#
# What each test proves:
# - test_the_flags_a_query_and_the_refusal_arm_of_the_readme: the flags fill
#   their defaults and an unknown one is refused, a query hashes its text, and
#   the refusal arm refuses by name (the first example).
# - test_the_layout_of_stored_plans_of_the_readme: an index line, the plan file
#   of a key, a padded path, binding a real path over a placeholder, and the
#   stored-plan arm before `prepare` (the second example).

from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from bench_plan_index import (
    PlanIndexEntry,
    TableBinding,
    bind_plan_paths,
    format_plan_index,
    holds_placeholder,
    padded_path,
    parse_plan_index,
    placeholder_path,
    plan_file_of,
)
from bench_runner import ARM_REFUSED, QuerySpec, RefusalArm, StoredPlanArm, parse_flags


def test_the_flags_a_query_and_the_refusal_arm_of_the_readme() raises:
    var words = List[String]()
    var text = String(
        "--duckdb d --cache-dir c --out-dir o --dataset tpch --scale sf1 --suite tpch --query q6"
        " --sql-file q.sql --hostclass test-class --cpu-model cpu --os linux --komira-version v"
        " --cores 8 --mem-bytes 1000000 --order-key 0 --order-key 2:desc:nulls_first"
    )
    for p in text.split(" "):
        words.append(String(p))
    var flags = parse_flags(words)
    assert_equal(flags.threads, 8)
    assert_equal(flags.memory_limit_bytes, 800_000 // 1024 * 1024)
    assert_equal(len(flags.order_keys), 2)
    assert_true(flags.order_keys[1].descending)
    assert_true(flags.order_keys[1].nulls_first)

    words.append(String("--bogus"))
    words.append(String("1"))
    with assert_raises(contains="unknown flag"):
        _ = parse_flags(words)

    var query = QuerySpec(String("tpch"), String("q6"), String("tpch"), String("abc"))
    assert_equal(query.key(), String("tpch/q6"))
    assert_equal(query.sha256(), String("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))

    var arm = RefusalArm()
    arm.prepare(List[TableBinding](), 4, 4096)
    var answer = arm.run(query, True)
    assert_equal(answer.kind, ARM_REFUSED)
    assert_equal(answer.detail, String("no_engine_arm"))
    assert_false(answer.completed())


def test_the_layout_of_stored_plans_of_the_readme() raises:
    # An index line: the key, the digest of the text, the tables the plan reads.
    var read = List[String]()
    read.append(String("x"))
    var entries = List[PlanIndexEntry]()
    entries.append(PlanIndexEntry(String("h2o/q1"), String("abc"), read^))
    var text = format_plan_index(entries)
    assert_equal(text, String("h2o/q1\tabc\tx\n"))
    assert_equal(parse_plan_index(text)[0].key, String("h2o/q1"))
    assert_equal(plan_file_of(String("plans"), String("h2o/q1")), String("plans/h2o/q1.plan"))

    # A real path padded with slashes to a given length names the same file.
    assert_equal(padded_path(String("/data/x.parquet"), 20, String("x")), String("/data//////x.parquet"))

    # A plan holds its table at the placeholder; binding writes the real path over
    # it and the length stays the same.
    var holder = placeholder_path(String("x"))
    assert_true(holder.byte_length() > 1024)
    var plan = List[UInt8]()
    for b in holder.as_bytes():
        plan.append(b)
    assert_true(holds_placeholder(plan, String("x")))
    var tables = List[TableBinding]()
    tables.append(TableBinding(String("x"), String("/data/x.parquet"), -1))
    var names = List[String]()
    names.append(String("x"))
    var bound = bind_plan_paths(plan, names, tables)
    assert_equal(len(bound), len(plan))
    assert_false(holds_placeholder(bound, String("x")))

    # The arm of the program runs a directory of plans; nothing is read until prepare.
    var arm = StoredPlanArm(String("plans"))
    assert_equal(arm.label(), String("stored_plan"))
    assert_false(arm.is_prepared())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
