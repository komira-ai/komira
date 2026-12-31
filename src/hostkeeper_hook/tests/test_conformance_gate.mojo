# =============================================================================
# hostkeeper_hook tests: kill points and the directory comparisons the
# harness is built on.
# =============================================================================
#
# Ported from `tests/gate.rs` of the Rust crate `hostkeeper-hook` (each test
# names its Rust test). The gate is the one the example hook implements
# (`_Gate`): the two variables are parsed the way the example does, a point is
# counted by one byte in the count file, and only the target stops. Not
# ported: the count by eight threads at once (`points_counted_at_once_get_
# distinct_numbers` counts through eight gates in turn instead: the example
# runs in one process), and the parking thread of `a_parked_step_announces_
# itself_and_does_not_return` (a run stopped at its kill point is held through
# the harness: it comes back `parked`, with no exit code and no output).
# =============================================================================

from runtime_paths import test_tmpdir
from std.os import makedirs, remove, stat
from std.os.path import isdir
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from hostkeeper_hook._ffi import _symlink
from hostkeeper_hook.conformance import (
    COUNT_FILE,
    GATE_DIR_VAR,
    KILL_AT_VAR,
    PARKED,
    Conformance,
    Entry,
    Sandbox,
    Tree,
    changes,
    snapshot,
)
from hostkeeper_hook.conformance._example import (
    _ExampleFake,
    _ExampleRunner,
    _example,
)
from hostkeeper_hook.conformance._example_io import _Gate
from hostkeeper_hook.conformance.sandbox import _is_under, _path_cmp
from hostkeeper_hook.conformance.support import Run
from hostkeeper_hook.step import Step

comptime _Harness = Conformance[_ExampleFake, _ExampleRunner]


# --- helpers -----------------------------------------------------------------


def _scratch(name: String) raises -> String:
    var path = test_tmpdir() + "/" + name
    makedirs(path, exist_ok=True)
    return path^


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _gate(dir: String, target: Optional[String]) raises -> _Gate:
    var gate = _Gate.parse(Optional[String](dir), target)
    if not gate:
        raise Error("a gate with a directory")
    return gate.value().copy()


def _reaches(gate: _Gate, times: Int) -> Int:
    """How many of `times` points are the target."""
    var stops = 0
    for _ in range(times):
        if gate.reach():
            stops += 1
    return stops


def _count_size(dir: String) raises -> Int:
    return Int(stat(dir + "/" + String(COUNT_FILE)).st_size)


def _joined(items: List[String]) -> String:
    var out = String()
    for i in range(len(items)):
        if i > 0:
            out += "|"
        out += items[i]
    return out^


def _sorted(items: List[String]) -> List[String]:
    var out = items.copy()
    for i in range(1, len(out)):
        var j = i
        while j > 0 and out[j] < out[j - 1]:
            var held = out[j]
            out[j] = out[j - 1]
            out[j - 1] = held
            j -= 1
    return out^


# --- the gate ------------------------------------------------------------------


# Rust `the_gate_is_read_from_a_directory_and_a_target_number`: a gate that
# stops a hook the harness did not ask to stop, or reads the target wrong, would
# park a hook for ever. A missing or unreadable target is zero: count the
# points, stop at none.
def test_the_gate_is_read_from_a_directory_and_a_target_number() raises:
    assert_false(Bool(_Gate.parse(None, Optional[String]("3"))))
    assert_false(Bool(_Gate.parse(None, None)))
    assert_true(Bool(_Gate.parse(Optional[String]("/d"), None)))
    var targets: List[String] = ["none", "-1", ""]
    for i in range(len(targets)):
        var scratch = _scratch("gate-no-target-" + String(i))
        var gate = _gate(scratch, Optional[String](targets[i]))
        assert_equal(_reaches(gate, 3), 0)
    var scratch = _scratch("gate-no-target-absent")
    assert_equal(_reaches(_gate(scratch, None), 3), 0)


# The target is a number of digits, after an optional `+`, as Rust parses a
# `u64`; anything else, or more than eighteen digits, is zero.
def test_the_target_is_read_as_a_number() raises:
    var texts: List[String] = ["7", "+7", "07", "x", "", "-1", "7x", "1234567890123456789"]
    var wanted: List[Int] = [7, 7, 7, 0, 0, 0, 0, 0]
    for i in range(len(texts)):
        var gate = _gate("/d", Optional[String](texts[i]))
        assert_equal(gate.kill_at, wanted[i])
    assert_equal(_gate("/d", None).kill_at, 0)


# Rust `each_point_is_counted_and_only_the_target_stops`: the harness learns how
# many kill points a step has from the count, and a count of zero is "no kill
# points".
def test_each_point_is_counted_and_only_the_target_stops() raises:
    var scratch = _scratch("gate-count")
    var gate = _gate(scratch, Optional[String]("2"))
    assert_equal(gate.count(), 1)
    assert_equal(gate.count(), 2)
    assert_equal(gate.count(), 3)

    var fresh = _scratch("gate-target")
    var again = _gate(fresh, Optional[String]("2"))
    var stopped_at = List[Int]()
    for n in range(1, 5):
        if again.reach():
            stopped_at.append(n)
    assert_equal(len(stopped_at), 1)
    assert_equal(stopped_at[0], 2)
    # One byte per point, so the harness reads the count from the size.
    assert_equal(_count_size(fresh), 4)


# Rust `a_gate_that_cannot_count_reports_zero`: a gate that cannot keep its
# count must not report a point number that could match the target.
def test_a_gate_that_cannot_count_reports_zero() raises:
    var scratch = _scratch("gate-missing-dir")
    var gate = _gate(scratch + "/absent", Optional[String]("1"))
    assert_equal(gate.count(), 0)


# Rust `a_gate_that_cannot_count_never_stops`: a count that could not be kept
# (`0`) is not taken for the target: with no target, or a target of `0`, a gate
# whose count file cannot be written never stops (a point would otherwise park
# for ever where the harness asked for no stop). With a target, it does not
# stop either.
def test_a_gate_that_cannot_count_never_stops() raises:
    var scratch = _scratch("gate-cannot-count")
    var absent = scratch + "/absent"
    assert_equal(_reaches(_gate(absent, None), 3), 0)
    assert_equal(_reaches(_gate(absent, Optional[String]("0")), 3), 0)
    assert_equal(_reaches(_gate(absent, Optional[String]("1")), 3), 0)


# Rust `points_counted_at_once_get_distinct_numbers`: two callers counting in
# turn must not get the same point number (so a kill target is reached twice,
# or skipped): eight gates, each of its own, on one directory, count 1 to 40
# once each between them (five rounds: the numbers come from the
# count file, so a few rounds hold what many would).
def test_points_counted_at_once_get_distinct_numbers() raises:
    var scratch = _scratch("gate-concurrent")
    var gates = List[_Gate]()
    for _ in range(8):
        gates.append(_gate(scratch, None))
    var seen = List[Int](length=41, fill=0)
    for _ in range(5):
        for g in range(8):
            var n = gates[g].count()
            assert_true(n >= 1 and n <= 40)
            seen[n] += 1
    for n in range(1, 41):
        assert_equal(seen[n], 1)
    assert_equal(_count_size(scratch), 40)


# Rust `outside_the_harness_a_point_does_nothing`: a kill point that does
# anything outside the harness would change a hook that runs for real. Without
# the directory variable there is no gate at all, whatever the target.
def test_outside_the_harness_a_point_does_nothing() raises:
    assert_false(Bool(_Gate.parse(None, None)))
    assert_false(Bool(_Gate.parse(None, Optional[String]("1"))))


# Rust `a_parked_step_announces_itself_and_does_not_return`: a run stopped at
# its kill point does not go on: the harness gets it back parked, with no exit
# code and no output, and the point that stopped it was the target. The
# variables are named as the Rust constants are.
def test_a_parked_step_announces_itself_and_does_not_return() raises:
    assert_true(String(PARKED).find("parked").or_else(-1) >= 0)
    assert_equal(String(GATE_DIR_VAR), "UPDATE_HOOK_GATE_DIR")
    assert_equal(String(KILL_AT_VAR), "UPDATE_HOOK_KILL_AT")
    var base = _scratch("gate-parked")
    var harness = _Harness(
        _example(["update-hook"]), _ExampleFake(), _ExampleRunner(), base
    )
    var run: Run
    try:
        var sandbox = harness.fresh()
        run = harness.exec_at(sandbox, Step.PREPARE, 2)
    except e:
        raise Error(String(e))
    assert_true(run.parked)
    assert_false(Bool(run.code))
    assert_equal(run.stdout, "")
    # It stopped at its second kill point: the count is the target.
    assert_equal(run.gates, 2)


# --- snapshots and sandboxes ----------------------------------------------------


# Rust `snapshots_see_files_directories_and_links_and_what_changed`: a snapshot
# that does not tell a file, a directory and a link apart, or misses a change
# the harness must see, would make every comparison blind.
def test_snapshots_see_files_directories_and_links_and_what_changed() raises:
    var root = _scratch("snapshot")
    makedirs(root + "/d", exist_ok=True)
    _write(root + "/d/f", "one")
    _write(root + "/g", "same")
    var made = _symlink("v1", root + "/l")
    assert_equal(Int(made), 0)
    var before = snapshot(root)
    assert_equal(String(before.get("d").value()), "Dir")
    assert_true(before.get("d/f").value() == Entry.file_text("one"))
    assert_true(before.get("l").value() == Entry.link("v1"))
    assert_equal(len(changes(before, snapshot(root))), 0)

    _write(root + "/d/f", "two")
    remove(root + "/l")
    _write(root + "/new", "")
    var moved = _sorted(changes(before, snapshot(root)))
    assert_equal(_joined(moved), "added new|changed d/f|removed l")

    var failed = False
    try:
        _ = snapshot(root + "/absent")
    except:
        failed = True
    assert_true(failed)


# Paths are kept in the order Rust's `Path` gives them: part by part, so `a/b`
# sorts before `a.b`; a path is under a directory by whole parts.
def test_trees_keep_paths_in_path_order_and_under_means_whole_parts() raises:
    assert_true(_path_cmp("a/b", "a.b") < 0)
    assert_true(_path_cmp("a", "a/b") < 0)
    assert_equal(_path_cmp("a/b", "a/b"), 0)
    var tree = Tree()
    tree.insert("a.b", Entry.file_text("1"))
    tree.insert("a/b", Entry.file_text("2"))
    tree.insert("a", Entry.dir())
    assert_equal(_joined(tree.paths), "a|a/b|a.b")
    assert_true(_is_under("record/log", "record"))
    assert_true(_is_under("record", "record"))
    assert_false(_is_under("records", "record"))
    assert_false(_is_under("rec", "record"))


# Rust `a_sandbox_has_its_five_directories`: a sandbox whose directories are
# not where the harness and the fake look for them (the Mojo sandbox has a sixth,
# `previous/`, which the Rust one has too).
def test_a_sandbox_has_its_directories() raises:
    var scratch = _scratch("sandbox")
    var sandbox = Sandbox.create(scratch + "/run")
    var dirs = List[String]()
    dirs.append(sandbox.artifact())
    dirs.append(sandbox.previous())
    dirs.append(sandbox.record())
    dirs.append(sandbox.world())
    dirs.append(sandbox.outside())
    dirs.append(sandbox.control())
    for i in range(len(dirs)):
        assert_true(isdir(dirs[i]))
        assert_true(_is_under(dirs[i], sandbox.root()))
        assert_false(dirs[i] == sandbox.root())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
