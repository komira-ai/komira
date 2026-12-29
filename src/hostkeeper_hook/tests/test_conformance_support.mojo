# =============================================================================
# hostkeeper_hook tests: the pieces the conformance harness is made of, where
# a read or a write of the sandbox fails, and what a violation prints.
# =============================================================================
#
# Each test holds one behaviour of the harness that the checks against the
# example hook do not reach: the harness turns a failure of the sandbox, of
# the fake service or of a record lock into an I/O violation (as the Rust
# `Violation::Io` is made of `std::io::Error`), compares what two moments of a
# directory hold, and writes the text of each kind of violation. The fakes of
# the failures are wrappers of the example fake; nothing here starts a process
# or waits for a time.
# =============================================================================

from runtime_paths import test_tmpdir
from std.os import makedirs, rmdir
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from hostkeeper_hook._ffi import _close, _flock, _open_dir_path
from hostkeeper_hook.conformance import (
    Conformance,
    Entry,
    EntryKind,
    FakeService,
    Fault,
    HookRunner,
    Injection,
    Sandbox,
    StepRun,
    Summary,
    Tree,
    Violation,
    ViolationKind,
)
from hostkeeper_hook.conformance._example import (
    _ExampleFake,
    _ExampleRunner,
    _example,
    _example_with,
)
from hostkeeper_hook.conformance.drain import _cut_work
from hostkeeper_hook.conformance.harness import _same_reason
from hostkeeper_hook.conformance.sandbox import (
    _bytes_cmp,
    _is_under,
)
from hostkeeper_hook.conformance.support import (
    _guarded,
    _one,
    _scenario_name,
    _size,
    _snap,
    _write,
)
from hostkeeper_hook.conformance.violation import (
    _debug_list,
    _outcome_debug,
)
from hostkeeper_hook.line import StepReport
from hostkeeper_hook.outcome import Outcome
from hostkeeper_hook.params import Params
from hostkeeper_hook.step import Step


# --- helpers -----------------------------------------------------------------


def _scratch(name: String) raises -> String:
    var path = test_tmpdir() + "/" + name
    makedirs(path, exist_ok=True)
    return path^


def _put(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _joined(items: List[String]) -> String:
    var out = String()
    for i in range(len(items)):
        if i > 0:
            out += "|"
        out += items[i]
    return out^


struct _FlawedFake(FakeService, Movable):
    """The example fake with one flaw, by `mode`: `init` raises (`init`), the
    record directory is gone after `init` (`no-record`), another open file
    holds the record's lock (`lock-record`), `residue` raises (`residue`),
    `inject` raises (`inject`), `start_work` raises (`start-work`), or the fake
    has no work to put in flight (`idle`)."""

    var inner: _ExampleFake
    var mode: String
    var held: Int32

    def __init__(out self, mode: String):
        self.inner = _ExampleFake()
        self.mode = mode
        self.held = -1

    def init(mut self, sandbox: Sandbox) raises:
        if self.mode == "init":
            raise Error("the fake cannot be set up")
        self.inner.init(sandbox)
        if self.mode == "no-record":
            rmdir(sandbox.record())
        if self.mode == "lock-record":
            self.held = _open_dir_path(sandbox.record())
            _ = _flock(self.held, True)

    def env(self, sandbox: Sandbox) -> List[String]:
        return self.inner.env(sandbox)

    def params(self) -> Params:
        return self.inner.params()

    def inject(
        mut self, sandbox: Sandbox, step: Step, fault: Fault
    ) raises -> Bool:
        if self.mode == "inject":
            raise Error("the fake cannot inject")
        return self.inner.inject(sandbox, step, fault)

    def residue(self, sandbox: Sandbox) raises -> List[String]:
        if self.mode == "residue":
            raise Error("the fake cannot read its residue")
        return self.inner.residue(sandbox)

    def start_work(mut self, sandbox: Sandbox) raises -> Bool:
        if self.mode == "start-work":
            raise Error("the fake cannot start work")
        if self.mode == "idle":
            return False
        return self.inner.start_work(sandbox)


struct _QuietVerify(HookRunner, Movable):
    """The example runner, except that `verify` is a step that says success
    and does nothing: no change and no kill point."""

    var inner: _ExampleRunner

    def __init__(out self):
        self.inner = _ExampleRunner()

    def run(
        mut self,
        program: String,
        args: List[String],
        env: List[String],
        cwd: String,
    ) raises -> StepRun:
        for i in range(len(args)):
            if args[i] == "verify":
                return StepRun(
                    0, StepReport().to_line() + "\n", String(), False
                )
        return self.inner.run(program, args, env, cwd)


comptime _Flawed = Conformance[_FlawedFake, _ExampleRunner]


def _flawed(name: String, mode: String) raises -> _Flawed:
    var base = _scratch(name)
    return _Flawed(
        _example(["update-hook"]), _FlawedFake(mode), _ExampleRunner(), base
    )


def _is_io(found: Optional[Violation]) -> Bool:
    return Bool(found) and found.value().kind == ViolationKind.IO


# --- a failure of the sandbox is an I/O violation ------------------------------


# Rust `Violation::Io` from `std::io::Error`: a write into a folder that is not
# there is an I/O violation, not a panic.
def test_a_write_into_a_missing_folder_is_an_io_violation() raises:
    var base = _scratch("support-write")
    var found: Optional[Violation] = None
    try:
        _write(base + "/absent/file", "x")
    except e:
        found = Optional[Violation](e.copy())
    assert_true(_is_io(found))
    assert_true(found.value().io != "")


# The size of the kill-point count file: 0 for a file that is not there, the
# bytes of a file that is.
def test_the_size_of_a_missing_file_is_zero() raises:
    var base = _scratch("support-size")
    assert_equal(_size(base + "/absent"), 0)
    _put(base + "/three", "abc")
    assert_equal(_size(base + "/three"), 3)


# A snapshot of a directory that is not there, and the guarded files of a
# sandbox that is not there, are I/O violations.
def test_a_snapshot_of_a_missing_folder_is_an_io_violation() raises:
    var base = _scratch("support-snap")
    var snap: Optional[Violation] = None
    try:
        _ = _snap(base + "/absent")
    except e:
        snap = Optional[Violation](e.copy())
    assert_true(_is_io(snap))
    var guarded: Optional[Violation] = None
    try:
        _ = _guarded(Sandbox(base + "/absent"))
    except e:
        guarded = Optional[Violation](e.copy())
    assert_true(_is_io(guarded))


# The scenario of two faults is named by both, in order.
def test_a_scenario_is_named_by_its_faults_in_order() raises:
    var faults = _one(Step.CUTOVER, Fault.FAIL)
    assert_equal(_scenario_name(faults), "cutover=Fail")
    faults.append(Injection(Step.ROLLBACK, Fault.HALT))
    assert_equal(_scenario_name(faults), "cutover=Fail,rollback=Halt")
    assert_equal(_scenario_name(List[Injection]()), "none")


# A sandbox that cannot be made (the base is a file) is an I/O violation.
def test_a_sandbox_that_cannot_be_made_is_an_io_violation() raises:
    var base = _scratch("harness-base-file")
    _put(base + "/file", "x")
    var harness = Conformance[_FlawedFake, _ExampleRunner](
        _example(["update-hook"]),
        _FlawedFake("none"),
        _ExampleRunner(),
        base + "/file",
    )
    var found: Optional[Violation] = None
    try:
        _ = harness.fresh()
    except e:
        found = Optional[Violation](e.copy())
    assert_true(_is_io(found))


# A fake that cannot be set up is an I/O violation that says why.
def test_a_fake_that_cannot_be_set_up_is_an_io_violation() raises:
    var harness = _flawed("harness-init-fails", "init")
    var found: Optional[Violation] = None
    try:
        _ = harness.fresh()
    except e:
        found = Optional[Violation](e.copy())
    assert_true(_is_io(found))
    assert_equal(found.value().io, "the fake cannot be set up")


# A fake that cannot say what the update left behind is an I/O violation, after
# a `cleanup` and after a reversible `rollback`.
def test_a_fake_that_cannot_read_its_residue_is_an_io_violation() raises:
    var harness = _flawed("harness-residue-fails", "residue")
    var sandbox = Sandbox.create(_scratch("harness-residue-sandbox"))
    var after_cleanup: Optional[Violation] = None
    try:
        harness.finished(sandbox)
    except e:
        after_cleanup = Optional[Violation](e.copy())
    assert_true(_is_io(after_cleanup))
    assert_equal(after_cleanup.value().io, "the fake cannot read its residue")
    var after_rollback: Optional[Violation] = None
    try:
        harness.rolled_back(sandbox, Tree(), StepReport())
    except e:
        after_rollback = Optional[Violation](e.copy())
    assert_true(_is_io(after_rollback))
    assert_equal(after_rollback.value().io, "the fake cannot read its residue")


# A fake that cannot make a fault is an I/O violation.
def test_a_fake_that_cannot_inject_is_an_io_violation() raises:
    var harness = _flawed("harness-inject-fails", "inject")
    var found: Optional[Violation] = None
    try:
        _ = harness.scenario(_one(Step.PREPARE, Fault.FAIL))
    except e:
        found = Optional[Violation](e.copy())
    assert_true(_is_io(found))
    assert_equal(found.value().io, "the fake cannot inject")


# A fake that cannot put work in flight is an I/O violation.
def test_a_fake_that_cannot_start_work_is_an_io_violation() raises:
    var harness = _flawed("harness-work-fails", "start-work")
    var found: Optional[Violation] = None
    try:
        _ = harness.drain_past_deadline()
    except e:
        found = Optional[Violation](e.copy())
    assert_true(_is_io(found))
    assert_equal(found.value().io, "the fake cannot start work")


# The lock check needs the record directory: a sandbox without one is an I/O
# violation.
def test_the_lock_check_without_a_record_directory_is_an_io_violation() raises:
    var harness = _flawed("harness-no-record", "no-record")
    var found: Optional[Violation] = None
    try:
        harness.exclusive_record()
    except e:
        found = Optional[Violation](e.copy())
    assert_true(_is_io(found))


# The lock check needs the lock: a record that something else already holds is
# an I/O violation, and the harness lets go of its own descriptor.
def test_the_lock_check_on_a_record_that_is_held_is_an_io_violation() raises:
    var harness = _flawed("harness-held-record", "lock-record")
    var found: Optional[Violation] = None
    try:
        harness.exclusive_record()
    except e:
        found = Optional[Violation](e.copy())
    _ = _flock(harness.fake.held, False)
    _ = _close(harness.fake.held)
    assert_true(_is_io(found))
    assert_true(found.value().io != "")


# A fake with no work to put in flight skips the deadline of check 9 in every
# check too: `check_all` lists it among the scenarios it skipped.
def test_the_checks_list_the_deadline_a_fake_without_work_skipped() raises:
    var harness = _flawed("harness-idle-all", "idle").with_drain()
    var summary: Summary
    try:
        summary = harness.check_all()
    except e:
        raise Error(String(e))
    assert_equal(_joined(summary.skipped), "drain=deadline")
    assert_true(len(summary.scenarios) > 0)


# A step that changes nothing and reaches no kill point is no step without
# kill points: only one that changed the world or its record is refused.
def test_a_step_that_changes_nothing_needs_no_kill_point() raises:
    var base = _scratch("harness-quiet-verify")
    var harness = Conformance[_ExampleFake, _QuietVerify](
        _example_with("cleanup-commits"),
        _ExampleFake(),
        _QuietVerify(),
        base,
    )
    var found: Optional[Violation] = None
    try:
        _ = harness.crash_resume()
    except e:
        found = Optional[Violation](e.copy())
    if found:
        assert_false(found.value().kind == ViolationKind.STEP_WITHOUT_KILL_POINTS)


# --- comparing what two moments hold ------------------------------------------


# Rust `Entry`'s `PartialEq`: two entries are equal when kind, bytes and target
# all agree.
def test_entries_are_equal_only_when_kind_bytes_and_target_agree() raises:
    assert_true(Entry.dir() == Entry.dir())
    assert_true(Entry.file_text("a") == Entry.file_text("a"))
    assert_true(Entry.link("a") == Entry.link("a"))
    assert_false(Entry.dir() == Entry.file_text(""))
    assert_false(Entry.file_text("a") == Entry.file_text("b"))
    assert_false(Entry.link("a") == Entry.link("b"))


# Every kind of entry writes what it holds.
def test_every_kind_of_entry_writes_what_it_holds() raises:
    assert_equal(String(Entry.dir()), "Dir")
    assert_equal(String(Entry.file_text("abc")), "File(3 bytes)")
    assert_equal(String(Entry.link("target")), "Link(target)")
    assert_equal(String(EntryKind.DIR), "Dir")
    assert_equal(String(EntryKind.FILE), "File")
    assert_equal(String(EntryKind.LINK), "Link")


# Texts sort byte by byte, a prefix before the longer text.
def test_texts_sort_byte_by_byte_and_a_prefix_first() raises:
    assert_equal(_bytes_cmp("a", "b"), -1)
    assert_equal(_bytes_cmp("b", "a"), 1)
    assert_equal(_bytes_cmp("a", "a"), 0)
    assert_equal(_bytes_cmp("a", "ab"), -1)
    assert_equal(_bytes_cmp("ab", "a"), 1)


# A path shorter than the directory is not under it.
def test_a_path_shorter_than_the_directory_is_not_under_it() raises:
    assert_false(_is_under("a", "a/b"))
    assert_true(_is_under("a/b", "a"))


# An entry put at a path that is there replaces the entry and its mode.
def test_an_entry_put_at_a_path_that_is_there_replaces_it() raises:
    var tree = Tree()
    tree.insert("a", Entry.file_text("x"), 0o600)
    tree.insert("b", Entry.dir(), 0o700)
    tree.insert("a", Entry.file_text("yy"), 0o644)
    assert_equal(len(tree.paths), 2)
    assert_equal(String(tree.get("a").value()), "File(2 bytes)")
    assert_equal(tree.modes[tree.find("a")], 0o644)


# Rust `drain.rs` work check: the work a `drain` cut is what `start_work` added
# or changed that the `drain` did not leave as it was. A path that was there
# before the work and is unchanged, one the work changed and the `drain` left
# so, and one the work added are not cut; one changed or added and then
# changed or removed is.
def test_the_work_a_drain_cut_is_what_it_did_not_leave_as_it_was() raises:
    var idle = Tree()
    idle.insert("a", Entry.file_text("1"))
    idle.insert("c", Entry.file_text("same"))
    var busy = Tree()
    busy.insert("a", Entry.file_text("2"))
    busy.insert("b", Entry.file_text("x"))
    busy.insert("c", Entry.file_text("same"))
    busy.insert("d", Entry.file_text("z"))
    busy.insert("e", Entry.file_text("w"))
    var after = Tree()
    after.insert("a", Entry.file_text("2"))
    after.insert("b", Entry.file_text("y"))
    after.insert("c", Entry.file_text("same"))
    after.insert("e", Entry.file_text("w"))
    assert_equal(_joined(_cut_work(idle, busy, after)), "b|d")


# --- the texts of a violation ---------------------------------------------------


# Every kind of violation writes the number it has in the list of kinds.
def test_a_kind_of_violation_writes_its_number() raises:
    assert_equal(String(ViolationKind.IO), "0")
    assert_equal(String(ViolationKind.DRAIN_CUT_WORK), "25")


# Rust `{:?}` of an `Outcome` and of a `Vec<String>`.
def test_outcomes_and_lists_are_written_as_rust_debug_writes_them() raises:
    assert_equal(_outcome_debug(Outcome.SUCCESS), "Success")
    assert_equal(_outcome_debug(Outcome.FAILURE), "Failure")
    assert_equal(_outcome_debug(Outcome.DEFERRED), "Deferred")
    assert_equal(_outcome_debug(Outcome.HALT), "Halt")
    var items: List[String] = ["a", "b"]
    assert_equal(_debug_list(items), '["a", "b"]')
    assert_equal(_debug_list(List[String]()), "[]")


# A violation of the last line with no error to name says so, with the
# parentheses empty.
def test_a_line_violation_without_an_error_writes_empty_parentheses() raises:
    var v = Violation(ViolationKind.LINE)
    assert_equal(
        String(v), "prepare left no usable last line (); it said: "
    )


# Rust `Display` of `RerunReversibleChanged`: each of the two says `true` or
# `false` as it was.
def test_a_reversible_that_changed_from_true_to_false_says_so() raises:
    var v = Violation.rerun_reversible_changed(Step.VERIFY, True, False)
    assert_equal(
        String(v),
        "verify said reversible=true the first time and false the second",
    )


# Two reasons are the same when both are absent or both say the same.
def test_two_reasons_are_the_same_when_both_are_absent_or_equal() raises:
    var none: Optional[String] = None
    var a = Optional[String]("a")
    var b = Optional[String]("b")
    assert_true(_same_reason(none, none))
    assert_false(_same_reason(none, a))
    assert_false(_same_reason(a, none))
    assert_true(_same_reason(a, Optional[String]("a")))
    assert_false(_same_reason(a, b))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
