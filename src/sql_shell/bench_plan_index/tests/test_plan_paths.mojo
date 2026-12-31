# The layout of a directory of stored plans (plan_paths.mojo): the placeholder
# path a plan holds for each table, the index text, a real path padded to a
# placeholder's length, and the placeholders of a plan's bytes replaced by real
# paths.
#
# What each test proves:
# - test_a_placeholder_is_a_fixed_long_path_for_each_table: the placeholder root
#   is 1025 bytes of short components, a table's placeholder is the root and
#   `<table>.parquet`, two tables' placeholders differ and neither holds the
#   other, and a plan's bytes are found to hold a table's placeholder or not.
# - test_the_index_round_trips_and_a_refusal_is_one_line: a plan line and a
#   refusal line (a tab or a line end in its text written as a space) have the
#   exact text, and read back as the entries they were made from.
# - test_a_malformed_index_is_refused_naming_its_line: a line with too few
#   columns, keys out of byte order or repeated, a plan reading no table and a
#   refusal naming tables each fail with their message.
# - test_a_padded_path_has_the_length_and_names_the_same_file: a path padded to
#   100 bytes has 100 bytes, opens the same file, equals the path itself when
#   no padding is needed, and a bare file name is padded after `.`.
# - test_a_path_too_long_for_its_placeholder_is_refused_by_name: the message
#   names the table, the path, its length and the placeholder's.
# - test_real_paths_replace_every_placeholder_and_nothing_else: in a byte string
#   holding one table's placeholder twice and another's once, every placeholder
#   becomes its table's padded real path, the length is the same, and every byte
#   outside the placeholders is unchanged.
# - test_binding_refuses_a_missing_placeholder_a_table_not_registered_and_a_long_path:
#   a plan with no placeholder of a table it is said to read, a table the run
#   does not register, and a real path longer than the placeholder are each
#   refused naming the table.

from std.os import makedirs
from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from runtime_paths import test_tmpdir

from bench_plan_index import (
    PlanIndexEntry,
    TableBinding,
    bind_plan_paths,
    format_plan_index,
    holds_placeholder,
    padded_path,
    parse_plan_index,
    placeholder_path,
    placeholder_root,
    plan_file_of,
)


def _bytes(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    for b in text.as_bytes():
        out.append(b)
    return out^


def _binding(name: String, path: String) -> TableBinding:
    return TableBinding(name.copy(), path.copy(), -1)


def test_a_placeholder_is_a_fixed_long_path_for_each_table() raises:
    assert_equal(placeholder_root().byte_length(), 1025)
    assert_true(placeholder_root().startswith("/stored-plan-root/d/d/d"))
    assert_equal(placeholder_path(String("x")), placeholder_root() + "/x.parquet")
    assert_equal(plan_file_of(String("plans"), String("h2o/q1")), String("plans/h2o/q1.plan"))
    var x = placeholder_path(String("x"))
    var small = placeholder_path(String("small"))
    assert_false(x == small)
    assert_equal(x.find(small).or_else(-1), -1)
    assert_equal(small.find(x).or_else(-1), -1)
    var plan = _bytes(String("ab") + x + String("cd"))
    assert_true(holds_placeholder(plan, String("x")))
    assert_false(holds_placeholder(plan, String("small")))


def test_the_index_round_trips_and_a_refusal_is_one_line() raises:
    var entries = List[PlanIndexEntry]()
    var tables = List[String]()
    tables.append(String("big"))
    tables.append(String("x"))
    entries.append(PlanIndexEntry(String("h2o/a"), String("s1"), tables^))
    entries.append(PlanIndexEntry(String("h2o/b"), String("s2"), String("bind: a\tb\nc")))
    var text = format_plan_index(entries)
    assert_equal(text, String("h2o/a\ts1\tbig,x\nh2o/b\ts2\t\tbind: a b c\n"))
    var back = parse_plan_index(text)
    assert_equal(len(back), 2)
    assert_equal(back[0].key, String("h2o/a"))
    assert_equal(back[0].sha256, String("s1"))
    assert_equal(len(back[0].tables), 2)
    assert_equal(back[0].tables[0], String("big"))
    assert_equal(back[0].tables[1], String("x"))
    assert_false(Bool(back[0].refusal))
    assert_equal(back[1].key, String("h2o/b"))
    assert_equal(len(back[1].tables), 0)
    assert_equal(back[1].refusal.value(), String("bind: a b c"))
    assert_equal(len(parse_plan_index(String(""))), 0)


def test_a_malformed_index_is_refused_naming_its_line() raises:
    with assert_raises(contains="plan index line 1 has 2 columns, not 3 or 4"):
        _ = parse_plan_index(String("a\tb\n"))
    with assert_raises(contains="plan index line 2: a does not sort after b"):
        _ = parse_plan_index(String("b\ts\tx\na\ts\tx\n"))
    with assert_raises(contains="plan index line 2: a does not sort after a"):
        _ = parse_plan_index(String("a\ts\tx\na\ts\tx\n"))
    with assert_raises(contains="plan index line 1: a reads no table"):
        _ = parse_plan_index(String("a\ts\t\n"))
    with assert_raises(contains="plan index line 1: a refusal line has tables"):
        _ = parse_plan_index(String("a\ts\tx\ttext\n"))


def test_a_padded_path_has_the_length_and_names_the_same_file() raises:
    var dir = test_tmpdir() + "/padded"
    makedirs(dir, exist_ok=True)
    var real = dir + "/f.parquet"
    Path(real).write_text("hello")
    var padded = padded_path(real, 100 + real.byte_length(), String("x"))
    assert_equal(padded.byte_length(), 100 + real.byte_length())
    assert_true(padded.startswith(dir + "//"))
    assert_true(padded.endswith("/f.parquet"))
    assert_equal(Path(padded).read_text(), String("hello"))
    assert_equal(padded_path(real, real.byte_length(), String("x")), real)
    assert_equal(padded_path(String("f.parquet"), 20, String("x")), String(".//////////f.parquet"))


def test_a_path_too_long_for_its_placeholder_is_refused_by_name() raises:
    with assert_raises(
        contains="table x is at /a/b/c.parquet, 14 bytes as a path, and the plan holds 5 bytes for it: the path is too long for the stored plan"
    ):
        _ = padded_path(String("/a/b/c.parquet"), 5, String("x"))


def test_real_paths_replace_every_placeholder_and_nothing_else() raises:
    var x = placeholder_path(String("x"))
    var small = placeholder_path(String("small"))
    var plan = _bytes(String("AB") + x + String("MID") + small + String("!") + x + String("END"))
    var bindings = List[TableBinding]()
    bindings.append(_binding(String("x"), String("/data/x.parquet")))
    bindings.append(_binding(String("small"), String("/data/small.parquet")))
    var tables = List[String]()
    tables.append(String("x"))
    tables.append(String("small"))
    var bound = bind_plan_paths(plan, tables, bindings)
    assert_equal(len(bound), len(plan))
    var want = _bytes(
        String("AB") + padded_path(String("/data/x.parquet"), x.byte_length(), String("x")) + String("MID")
        + padded_path(String("/data/small.parquet"), small.byte_length(), String("small")) + String("!")
        + padded_path(String("/data/x.parquet"), x.byte_length(), String("x")) + String("END")
    )
    assert_equal(len(want), len(bound))
    for i in range(len(want)):
        assert_equal(bound[i], want[i])
    assert_false(holds_placeholder(bound, String("x")))
    assert_false(holds_placeholder(bound, String("small")))


def test_binding_refuses_a_missing_placeholder_a_table_not_registered_and_a_long_path() raises:
    var x = placeholder_path(String("x"))
    var plan = _bytes(String("ab") + x + String("cd"))
    var bindings = List[TableBinding]()
    bindings.append(_binding(String("x"), String("/data/x.parquet")))
    bindings.append(_binding(String("small"), String("/data/small.parquet")))
    var small = List[String]()
    small.append(String("small"))
    with assert_raises(contains="the stored plan holds no placeholder path for table small"):
        _ = bind_plan_paths(plan, small, bindings)
    var other = List[String]()
    other.append(String("y"))
    with assert_raises(contains="the stored plan reads table y, which the run does not register"):
        _ = bind_plan_paths(plan, other, bindings)
    var long = String("/")
    for _ in range(300):
        long += String("abcdefg/")
    var too_long = List[TableBinding]()
    too_long.append(_binding(String("x"), long + String("x.parquet")))
    var only_x = List[String]()
    only_x.append(String("x"))
    with assert_raises(contains="is too long for the stored plan"):
        _ = bind_plan_paths(plan, only_x, too_long)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
