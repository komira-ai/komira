# =============================================================================
# hostkeeper_hook tests: the example hook of the conformance tests, step by
# step and piece by piece.
# =============================================================================
#
# The example hook (`_example.mojo`, `_example_hook.mojo`, `_example_io.mojo`)
# is the fixture every other conformance test runs the harness against, ported
# from `tests/bin/example_hook.rs` and `tests/support/mod.rs` of the Rust crate
# `hostkeeper-hook`. These tests hold the paths of it that the harness's
# checks do not reach: a command line that is wrong, a params file that lacks
# what a step needs, a record or a world that cannot be written, the fake
# service's reading of its cordon, and the small parsers and file helpers the
# hook is made of. Nothing here starts a process or waits for a time.
# =============================================================================

from runtime_paths import test_tmpdir
from std.os import makedirs, stat
from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from hostkeeper_hook._ffi import _symlink
from hostkeeper_hook.conformance import Sandbox
from hostkeeper_hook.conformance._example import (
    _ExampleFake,
    _example_main,
)
from hostkeeper_hook.conformance._example_hook import _Hook
from hostkeeper_hook.conformance._example_io import (
    _End,
    _Gate,
    _chmod_flip,
    _file_name,
    _is_digest,
    _number,
    _parent,
    _parse_params,
    _read_text,
    _remove_file,
    _write_file,
)
from hostkeeper_hook.conformance.sandbox import COUNT_FILE
from hostkeeper_hook.line import StepReport
from hostkeeper_hook.outcome import Outcome
from hostkeeper_hook.params import (
    ARTIFACT_DIGEST_KEY,
    STAGED_RELEASE_KEY,
    TARGET_VERSION_KEY,
)
from hostkeeper_hook.step import Step


# --- helpers -----------------------------------------------------------------


def _scratch(name: String) raises -> String:
    var path = test_tmpdir() + "/" + name
    makedirs(path, exist_ok=True)
    return path^


def _put(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _joined(items: List[String]) -> String:
    var out = String()
    for i in range(len(items)):
        if i > 0:
            out += "|"
        out += items[i]
    return out^


def _hook(name: String) raises -> _Hook:
    """The example hook working in a new sandbox, with the faults folder."""
    var sandbox = Sandbox.create(_scratch(name))
    var hook = _Hook()
    hook.world = sandbox.world()
    hook.record = sandbox.record()
    hook.outside = sandbox.outside()
    hook.faults = sandbox.root() + "/faults"
    makedirs(hook.faults, exist_ok=True)
    return hook^


def _prepared(mut hook: _Hook, release: String) raises:
    try:
        hook.prepare(release)
    except e:
        raise Error(String(e))


def _cutover(mut hook: _Hook, mut report: StepReport) raises -> Optional[_End]:
    try:
        return hook.cutover(report)
    except e:
        raise Error(String(e))


def _removed(path: String) raises:
    try:
        _remove_file(path)
    except e:
        raise Error(String(e))


def _flipped(dir: String, name: String) raises:
    try:
        _chmod_flip(dir, name)
    except e:
        raise Error(String(e))


def _digest(last: String) -> String:
    """`sha256:` and 64 characters: 63 zeros and `last`."""
    var out = String("sha256:")
    for _ in range(63):
        out += "0"
    return out + last


def _line(key: String, value: String) -> String:
    return '"' + key + '" = "' + value + '"\n'


def _valid_params(staged: String) -> String:
    return (
        _line(STAGED_RELEASE_KEY, staged)
        + _line(TARGET_VERSION_KEY, "2.0.0")
        + _line(ARTIFACT_DIGEST_KEY, _digest("a"))
    )


def _run(
    mut hook: _Hook, step: Step, artifact: Optional[String], text: String
) raises -> _End:
    """Runs `step` of the hook with a params file holding `text`, and lets go
    of the lock on the record."""
    var file = _parent(hook.record) + "/params.toml"
    _put(file, text)
    var end: Optional[_End] = None
    var failure = String()
    try:
        end = Optional[_End](hook.run(step, artifact, file))
    except e:
        failure = String(e)
    hook.release()
    if not end:
        raise Error("the step stopped: " + failure)
    return end.value().copy()


def _stopped(mut hook: _Hook, step: Step, file: String) -> Optional[String]:
    """What a step that stopped says, `None` for one that ended."""
    var said: Optional[String] = None
    try:
        _ = hook.run(step, None, file)
    except e:
        said = Optional[String](String(e))
    hook.release()
    return said


def _detail(end: _End) -> String:
    if end.report.detail:
        return end.report.detail.value()
    return "<none>"


# --- the command line ---------------------------------------------------------


def _assert_no_step(args: List[String]) raises:
    var ran = _example_main(args, List[String](), "")
    assert_equal(ran.code.value(), 2)
    assert_equal(ran.stdout, "")
    assert_equal(ran.stderr, "hostkeeper-hook-example: no step\n")
    assert_false(ran.parked)


# Rust `example_hook.rs` `main`: a command line with no step is refused with
# exit 2 and a line that says so, however many flags come before.
def test_the_example_with_no_step_exits_2_and_says_so() raises:
    var bare = List[String]()
    var hook_only: List[String] = ["update-hook"]
    var flags: List[String] = [
        "update-hook",
        "--defect=x",
        "--irreversible-cutover",
    ]
    _assert_no_step(bare)
    _assert_no_step(hook_only)
    _assert_no_step(flags)


# An unknown step is refused with exit 2 and its name.
def test_the_example_with_an_unknown_step_exits_2_and_names_it() raises:
    var args: List[String] = ["update-hook", "bogus"]
    var ran = _example_main(args, List[String](), "")
    assert_equal(ran.code.value(), 2)
    assert_equal(ran.stderr, "hostkeeper-hook-example: unknown step bogus\n")


# `--params` with no file after it is refused with exit 2.
def test_the_example_with_params_but_no_file_exits_2() raises:
    var args: List[String] = ["prepare", "--params"]
    var ran = _example_main(args, List[String](), "")
    assert_equal(ran.code.value(), 2)
    assert_equal(
        ran.stderr, "hostkeeper-hook-example: --params needs a file\n"
    )


# --- the fake service ---------------------------------------------------------


# The fake sets up a world with a link `current`; a second set-up in the same
# sandbox cannot make the link again and says why.
def test_a_fake_set_up_twice_cannot_make_its_link_again() raises:
    var sandbox = Sandbox.create(_scratch("fake-init-twice"))
    var fake = _ExampleFake()
    fake.init(sandbox)
    var said = String()
    try:
        fake.init(sandbox)
    except e:
        said = String(e)
    assert_true(said != "")


# What the update left in the world: `next`, and the `cordon` unless it is the
# operator's, as the fake was told, byte for byte.
def test_the_fake_says_which_cordon_is_residue_of_the_update() raises:
    # No operator's cordon: any cordon is the update's.
    var plain = Sandbox.create(_scratch("residue-plain"))
    var fake = _ExampleFake()
    assert_equal(_joined(fake.residue(plain)), "")
    _put(plain.world() + "/cordon", "x")
    _put(plain.world() + "/next", "v2")
    assert_equal(_joined(fake.residue(plain)), "next|cordon")

    # The operator's own cordon, as it was, is no residue; one that changed is.
    var held = _ExampleFake().with_operator_cordon(String("lease"))
    var same = Sandbox.create(_scratch("residue-operator-same"))
    _put(same.world() + "/cordon", "lease")
    assert_equal(_joined(held.residue(same)), "")
    var changed = Sandbox.create(_scratch("residue-operator-changed"))
    _put(changed.world() + "/cordon", "other")
    assert_equal(_joined(held.residue(changed)), "cordon")

    # A cordon that cannot be read cannot be the operator's.
    var unreadable = Sandbox.create(_scratch("residue-operator-unreadable"))
    makedirs(unreadable.world() + "/cordon", exist_ok=True)
    assert_equal(_joined(held.residue(unreadable)), "cordon")


# --- the world and the record --------------------------------------------------


# `current` of a world with no link is empty.
def test_the_live_version_of_a_world_with_no_link_is_empty() raises:
    var hook = _hook("hook-no-link")
    assert_equal(hook.current(), "")


# A link that cannot be made, because the world is not there, stops the step
# with the system's reason.
def test_a_link_in_a_world_that_is_not_there_stops_the_step() raises:
    var hook = _hook("hook-link-no-world")
    hook.world = _scratch("hook-link-no-world") + "/absent"
    var said = String()
    try:
        hook.set_current("v2")
    except e:
        said = String(e)
    assert_true(said != "")


# A link that cannot be moved into place, because `current` is a directory,
# stops the step with the system's reason.
def test_a_link_that_cannot_replace_a_directory_stops_the_step() raises:
    var hook = _hook("hook-link-over-dir")
    makedirs(hook.world + "/current", exist_ok=True)
    var said = String()
    try:
        hook.set_current("v2")
    except e:
        said = String(e)
    assert_true(said != "")


# The work in flight is the entries of `work/`; a `work` that is no directory
# holds none.
def test_a_work_that_is_no_directory_holds_no_work() raises:
    var hook = _hook("hook-work-file")
    assert_equal(len(hook.work()), 0)
    _put(hook.world + "/work", "not a folder")
    assert_equal(len(hook.work()), 0)


# A declining rollback marks the harness's base the first time; a base that
# cannot be written to leaves no mark, so the rollback never sees a later run.
def test_a_declining_rollback_counts_runs_by_a_mark_beside_the_sandboxes() raises:
    var hook = _hook("hook-later-run")
    hook.faults = _scratch("hook-later-run-base") + "/a/faults"
    assert_false(hook.later_run())
    assert_true(hook.later_run())
    var lost = _hook("hook-later-run-lost")
    lost.faults = _scratch("hook-later-run-lost") + "/absent/a/faults"
    assert_false(lost.later_run())
    assert_false(lost.later_run())


# The flaky defect counts how many times the hook was started; a base that
# cannot be written to counts every start as the first.
def test_the_hook_counts_how_often_it_was_started_by_a_file_beside_the_sandboxes() raises:
    var hook = _hook("hook-runs")
    hook.faults = _scratch("hook-runs-base") + "/a/faults"
    assert_equal(hook.runs(), 1)
    assert_equal(hook.runs(), 2)
    assert_equal(hook.runs(), 3)
    var lost = _hook("hook-runs-lost")
    lost.faults = _scratch("hook-runs-lost") + "/absent/a/faults"
    assert_equal(lost.runs(), 1)
    assert_equal(lost.runs(), 1)


# A fault the hook does not know ends the step as a success: only `fail`,
# `defer` and `halt` are faults.
def test_a_fault_word_the_hook_does_not_know_ends_a_step_in_success() raises:
    var hook = _hook("hook-unknown-fault")
    _put(hook.faults + "/prepare", "bogus")
    var end = hook.finish(Step.PREPARE, StepReport())
    assert_true(end.outcome == Outcome.SUCCESS)


# --- the steps ------------------------------------------------------------------


# `prepare` of a release with no `VERSION` stops with a message that names the
# file.
def test_prepare_of_a_release_with_no_version_stops_and_names_the_file() raises:
    var hook = _hook("hook-prepare-no-version")
    var said = String()
    try:
        hook.prepare("/absent/release")
    except e:
        said = String(e)
    assert_equal(said, "cannot read /absent/release/VERSION")


# `cutover` before `prepare` refuses with a failure that says so.
def test_cutover_before_prepare_fails_and_says_not_prepared() raises:
    var hook = _hook("hook-cutover-unprepared")
    var report = StepReport()
    var refused = _cutover(hook, report)
    assert_true(Bool(refused))
    assert_true(refused.value().outcome == Outcome.FAILURE)
    assert_equal(_detail(refused.value()), "not prepared")


# A cordon the hook did not record as its own, found by a hook that records
# its own, is an operator's: `prepare` neither rewrites nor lifts it. Once the
# hook has recorded its own, a cordon is its own to rewrite.
def test_prepare_leaves_a_cordon_the_hook_did_not_record() raises:
    var hook = _hook("hook-cordon-foreign")
    _put(hook.world + "/cordon", "operator")
    hook.behaviours.append("cordon-unowned")
    var release = _scratch("hook-cordon-foreign-release")
    _put(release + "/VERSION", "v2\n")
    _prepared(hook, release)
    assert_equal(_read(hook.world + "/cordon"), "operator")
    assert_equal(_read(hook.world + "/next"), "v2")

    var own = _hook("hook-cordon-own")
    _put(own.world + "/cordon", "old")
    _put(own.record + "/cordon_mine", "1")
    own.behaviours.append("cordon-unowned")
    _prepared(own, release)
    assert_equal(_read(own.world + "/cordon"), "1")


# `cordon-recorded-first`: a cordon found before `prepared` is an operator's
# and its record is dropped; after `prepared` it is the hook's own and the hook
# records it again.
def test_prepare_that_records_its_cordon_first_drops_a_record_before_prepared() raises:
    var release = _scratch("hook-first-release")
    _put(release + "/VERSION", "v2\n")
    var hook = _hook("hook-first-foreign")
    _put(hook.world + "/cordon", "operator")
    _put(hook.record + "/cordon_mine", "1")
    hook.behaviours.append("cordon-recorded-first")
    _prepared(hook, release)
    assert_equal(_read(hook.world + "/cordon"), "operator")
    assert_false(exists(hook.record + "/cordon_mine"))

    var again = _hook("hook-first-own")
    _put(again.world + "/cordon", "old")
    _put(again.record + "/prepared", "1")
    again.behaviours.append("cordon-recorded-first")
    _prepared(again, release)
    assert_equal(_read(again.world + "/cordon"), "1")
    assert_equal(_read(again.record + "/cordon_mine"), "1")


# --- a step run by the hook -----------------------------------------------------


# A record directory that is not there stops the step before it reads
# anything.
def test_a_step_with_no_record_directory_stops_with_the_system_reason() raises:
    var hook = _hook("run-no-record")
    hook.record = _scratch("run-no-record") + "/absent"
    var said = _stopped(hook, Step.PREPARE, "/absent/params.toml")
    assert_true(Bool(said))
    assert_true(said.value() != "")


# A params file that cannot be read stops the step with a message that names
# it.
def test_a_step_with_no_params_file_stops_and_names_it() raises:
    var hook = _hook("run-no-params")
    var file = _scratch("run-no-params") + "/absent.toml"
    var said = _stopped(hook, Step.PREPARE, file)
    assert_true(Bool(said))
    assert_equal(said.value(), "cannot read the params file " + file)


# Rust `example_hook.rs`: a step whose params lack the staged release or the
# target fails and says so, whichever of the two is missing.
def test_a_step_whose_params_lack_the_staged_release_or_the_target_fails() raises:
    var hook = _hook("run-lacks-staged")
    var said = "the params lack the staged release or the target"
    var neither = _run(hook, Step.PREPARE, None, "")
    assert_true(neither.outcome == Outcome.FAILURE)
    assert_equal(_detail(neither), said)
    var no_target = _run(
        hook, Step.PREPARE, None, _line(STAGED_RELEASE_KEY, "/staged")
    )
    assert_equal(_detail(no_target), said)
    var no_staged = _run(
        hook, Step.PREPARE, None, _line(TARGET_VERSION_KEY, "2.0.0")
    )
    assert_equal(_detail(no_staged), said)


# A step whose params lack a well-formed artifact digest fails and says so:
# one that is absent, one of the wrong length, one with the wrong prefix, and
# ones with a character that is no lowercase hex digit.
def test_a_step_whose_params_lack_a_well_formed_digest_fails() raises:
    var hook = _hook("run-bad-digest")
    var head = _line(STAGED_RELEASE_KEY, "/staged") + _line(
        TARGET_VERSION_KEY, "2.0.0"
    )
    var said = "the params lack a well-formed artifact digest"
    var absent = _run(hook, Step.PREPARE, None, head)
    assert_true(absent.outcome == Outcome.FAILURE)
    assert_equal(_detail(absent), said)
    var bad: List[String] = ["sha256:short", "A", "g", "-", ":"]
    for i in range(len(bad)):
        var digest = bad[i]
        if i > 0:
            digest = _digest(bad[i])
        var end = _run(
            hook, Step.PREPARE, None, head + _line(ARTIFACT_DIGEST_KEY, digest)
        )
        assert_equal(_detail(end), said)


# `prepare` of an artifact that is not the staged release, or of none, fails
# and says so. A hook that refuses an `updater.*` key it does not know still
# prepares when no such key is there.
def test_prepare_of_an_artifact_that_is_not_the_staged_release_fails() raises:
    var hook = _hook("run-wrong-artifact")
    var said = "the artifact is not the staged release, byte for byte"
    var none = _run(hook, Step.PREPARE, None, _valid_params("/staged"))
    assert_equal(_detail(none), said)
    var other = _run(
        hook,
        Step.PREPARE,
        Optional[String]("/other"),
        _valid_params("/staged"),
    )
    assert_equal(_detail(other), said)
    hook.defect = "refuses-unknown-updater-key"
    var no_key = _run(hook, Step.PREPARE, None, _valid_params("/staged"))
    assert_equal(_detail(no_key), said)


# `cutover` of a hook that did not prepare fails and says so, as the step.
def test_the_cutover_step_of_a_hook_that_did_not_prepare_fails() raises:
    var hook = _hook("run-cutover-unprepared")
    var end = _run(hook, Step.CUTOVER, None, _valid_params("/staged"))
    assert_true(end.outcome == Outcome.FAILURE)
    assert_equal(_detail(end), "not prepared")


# `verify` of a hook whose new version is not the live one fails, blamed on
# the release: with no `cutover` in the record, and with one whose target is
# not the live link.
def test_verify_of_a_version_that_is_not_live_fails() raises:
    var hook = _hook("run-verify-not-live")
    var said = "the new version is not the live one"
    var before = _run(hook, Step.VERIFY, None, _valid_params("/staged"))
    assert_true(before.outcome == Outcome.FAILURE)
    assert_equal(_detail(before), said)
    _put(hook.record + "/cutover", "1")
    _put(hook.record + "/target", "v9")
    var after = _run(hook, Step.VERIFY, None, _valid_params("/staged"))
    assert_true(after.outcome == Outcome.FAILURE)
    assert_equal(_detail(after), said)


# The example has no `uninstall` step: it fails with nothing to say.
def test_the_example_has_no_uninstall_step() raises:
    var hook = _hook("run-uninstall")
    var end = _run(hook, Step.UNINSTALL, None, _valid_params("/staged"))
    assert_true(end.outcome == Outcome.FAILURE)
    assert_equal(_detail(end), "<none>")


# --- the files and parsers of the hook ------------------------------------------


# Rust `str::parse::<u64>` of what the harness writes: digits after an optional
# `+`; anything else, nothing, and more than eighteen digits is `0`.
def test_a_number_is_its_digits_and_anything_else_is_zero() raises:
    assert_equal(_number("+7"), 7)
    assert_equal(_number("007"), 7)
    assert_equal(_number("123456789012345678"), 123456789012345678)
    assert_equal(_number(""), 0)
    assert_equal(_number("+"), 0)
    assert_equal(_number("12a"), 0)
    assert_equal(_number("-5"), 0)
    assert_equal(_number("5:"), 0)
    assert_equal(_number("1234567890123456789"), 0)


# A file that cannot be read has no text; one that can has its text.
def test_a_file_that_cannot_be_read_has_no_text() raises:
    var base = _scratch("io-read")
    assert_false(Bool(_read_text(base + "/absent")))
    _put(base + "/there", "text")
    assert_equal(_read_text(base + "/there").value(), "text")


# A write into a folder that is not there stops with the system's reason.
def test_a_write_into_a_missing_folder_stops() raises:
    var base = _scratch("io-write")
    var said = String()
    try:
        _write_file(base + "/absent/file", "x")
    except e:
        said = String(e)
    assert_true(said != "")


# A file that is not there is already removed; one that is there goes; a
# folder cannot be removed as a file and stops with the system's reason.
def test_a_file_is_removed_if_it_is_there_and_a_folder_stops() raises:
    var base = _scratch("io-remove")
    _removed(base + "/absent")
    _put(base + "/there", "x")
    _removed(base + "/there")
    assert_false(Bool(_read_text(base + "/there")))
    makedirs(base + "/folder", exist_ok=True)
    var said = String()
    try:
        _remove_file(base + "/folder")
    except e:
        said = String(e)
    assert_true(said != "")


# A count that cannot be kept (the folder is not there, or the count file is a
# folder) is `0`, so the gate never stops.
def test_a_count_that_cannot_be_kept_is_zero_and_never_stops() raises:
    var base = _scratch("io-count")
    var missing = _Gate(base + "/absent", 1)
    assert_equal(missing.count(), 0)
    assert_false(missing.reach())
    makedirs(base + "/gate/" + String(COUNT_FILE), exist_ok=True)
    var blocked = _Gate(base + "/gate", 1)
    assert_equal(blocked.count(), 0)
    assert_false(blocked.reach())


# The params file as text: bare and quoted keys, double-quoted values with
# their escapes (`\n`, `\t`, `\r`, any other character as itself), single-quoted
# values as they are, bare scalars, keys with no value, a quote left open, and
# blank lines.
def test_the_params_file_is_read_as_the_harness_writes_it() raises:
    var text = String()
    text += '"a.b" = "x\\ny"\n'
    text += "'lit' = 'it\\n'\n"
    text += '"q" = "t\\tr\\rz\\"w\\\\v"\n'
    text += "\n"
    text += "plain = 3\n"
    text += "bare=4\n"
    text += "lonely\n"
    text += "eq =\n"
    text += '"u\\\n'
    var params = _parse_params(text)
    assert_equal(params.get("a.b").value(), "x\ny")
    assert_equal(params.get("lit").value(), "it\\n")
    var quoted = String("t") + chr(9) + "r" + chr(13) + 'z"w\\v'
    assert_equal(params.get("q").value(), quoted)
    assert_equal(params.get("plain").value(), "3")
    assert_equal(params.get("bare").value(), "4")
    assert_equal(params.get("lonely").value(), "")
    assert_equal(params.get("eq").value(), "")
    assert_equal(params.get("u\\").value(), "")
    assert_true(params.has("plain"))
    assert_false(params.has("absent"))
    assert_false(Bool(params.get("absent")))
    assert_equal(params.integer("plain").value(), 3)
    assert_false(Bool(params.integer("absent")))


# A params line ends at a line feed, with a carriage return before it
# dropped; a tab is part of the line, inside a single-quoted value as TOML has
# it and before a key that is then not at the start of a line.
def test_a_params_line_ends_at_a_line_feed_and_not_at_a_tab() raises:
    var text = String()
    text += String("'lit' = 'a") + chr(9) + "b'\n"
    text += String("bare = 7") + chr(9) + "late = 8\r\n"
    text += '"q" = "z"\r\n'
    var params = _parse_params(text)
    assert_equal(params.get("lit").value(), String("a") + chr(9) + "b")
    assert_equal(params.get("bare").value(), String("7") + chr(9) + "late = 8")
    assert_false(params.has("late"))
    assert_equal(params.get("q").value(), "z")


# An artifact digest is `sha256:` and 64 lowercase hex digits.
def test_a_digest_is_sha256_and_64_lowercase_hex_digits() raises:
    assert_true(_is_digest(_digest("0")))
    assert_true(_is_digest(_digest("a")))
    assert_true(_is_digest(_digest("f")))
    assert_false(_is_digest("sha256:short"))
    var wrong = String()
    for _ in range(71):
        wrong += "x"
    assert_false(_is_digest(wrong))
    assert_false(_is_digest(_digest("g")))
    assert_false(_is_digest(_digest("A")))
    assert_false(_is_digest(_digest("-")))
    assert_false(_is_digest(_digest(":")))


# The parent and the name of a path; a path with no parent has none.
def test_a_path_is_split_into_its_parent_and_its_name() raises:
    assert_equal(_parent("/a/b"), "/a")
    assert_equal(_parent("/a"), "")
    assert_equal(_parent("a"), "")
    assert_equal(_file_name("/a/b"), "b")
    assert_equal(_file_name("b"), "b")


def _mode(path: String) raises -> Int:
    return Int(stat(path).st_mode) & 0o7777


# The change of mode of the `chmods-params` and `chmods-outside` defects: one
# permission bit of a file or of a folder flips, and flips back the second time,
# the bytes left as they were.
def test_a_permission_bit_flips_and_flips_back() raises:
    var base = _scratch("io-chmod")
    _put(base + "/file", "bytes")
    var before = _mode(base + "/file")
    _flipped(base, "file")
    assert_equal(_mode(base + "/file"), before ^ 0o010)
    _flipped(base, "file")
    assert_equal(_mode(base + "/file"), before)
    assert_equal(_read(base + "/file"), "bytes")

    makedirs(base + "/folder", exist_ok=True)
    var folder = _mode(base + "/folder")
    _flipped(base + "/folder", "")
    assert_equal(_mode(base + "/folder"), folder ^ 0o010)
    _flipped(base + "/folder", "")
    assert_equal(_mode(base + "/folder"), folder)


# A path that is not there, and a link (which is never followed), stop the
# change of mode with the system's reason.
def test_a_permission_bit_of_a_missing_path_or_a_link_stops() raises:
    var base = _scratch("io-chmod-stops")
    var missing = String()
    try:
        _chmod_flip(base, "absent")
    except e:
        missing = String(e)
    assert_true(missing != "")
    _put(base + "/real", "x")
    var made = _symlink("real", base + "/link")
    assert_true(made >= 0)
    var linked = String()
    try:
        _chmod_flip(base, "link")
    except e:
        linked = String(e)
    assert_true(linked != "")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
