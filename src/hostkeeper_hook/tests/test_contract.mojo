# =============================================================================
# hostkeeper_hook tests: the contract pieces no service changes.
# =============================================================================
#
# What these tests hold, ported from `crates/js-update-hook/tests/contract.rs`
# of komira-ai/jobscheduler (each test names its Rust test):
#   * the exit codes of the four outcomes (0, 1, 75, 76), their words, and the
#     last line a step prints for each outcome, byte for byte;
#   * the report line: its keys in byte order, the fields that are left out
#     when unset, the escapes of a detail text, the newline of `write_line`;
#   * the reason-token rule, the classes' words;
#   * the step words, their order, parsing, and the text of an unknown step
#     (the word quoted as Rust's `{:?}` quotes it);
#   * the path spelling rule, the runner's refusal to read standard error,
#     `Streams()`, `OsError`, and the timing bounds.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from hostkeeper_hook._ffi import _enoent, _os_error
from hostkeeper_hook.os_error import OsError
from hostkeeper_hook.outcome import Outcome
from hostkeeper_hook.plain import is_plain
from hostkeeper_hook.report import (
    MAX_REASON_LEN,
    Class,
    ReasonToken,
    Report,
    is_reason_token,
)
from hostkeeper_hook.runner import (
    CommandRunner,
    RunFailed,
    Streams,
    reads_no_standard_error,
)
from hostkeeper_hook.step import MaintenanceStep, Step, UnknownStep
from hostkeeper_hook.timing import (
    CUTOVER_MARGIN_SECS,
    POLL_SECS,
    PREPARE_MARGIN_SECS,
    ROLLBACK_MARGIN_SECS,
    START_WAIT_SECS,
    VERIFY_MARGIN_SECS,
)


# The report lines below are the goldens of the Rust crate's contract tests
# (`crates/js-update-hook/tests/contract.rs` in komira-ai/jobscheduler).

# `the_default_report_is_a_reversible_release_with_nothing_set`
comptime _GOLDEN_DEFAULT = '{"class":"release","promotion_pending":false,"reversible":true}'
# `a_failure_report_carries_reason_and_detail_and_the_defaults`
comptime _GOLDEN_FAILURE = '{"class":"release","detail":"unit did not start","promotion_pending":false,"reason":"unit_broken","reversible":true}'
# `a_report_with_every_field_set_prints_every_field`
comptime _GOLDEN_EVERY_FIELD = '{"class":"environment","detail":"two leases","promotion_pending":true,"reason":"host_busy","retry_after_secs":300,"reversible":false}'
# `each_optional_field_is_left_out_when_unset`
comptime _GOLDEN_NO_REASON = '{"class":"release","detail":"d","promotion_pending":false,"retry_after_secs":5,"reversible":true}'
comptime _GOLDEN_NO_RETRY = '{"class":"release","detail":"d","promotion_pending":false,"reason":"host_busy","reversible":true}'
comptime _GOLDEN_NO_DETAIL = '{"class":"release","promotion_pending":false,"reason":"host_busy","retry_after_secs":5,"reversible":true}'
# The text of `a_detail_with_quotes_and_newlines_stays_on_one_line`, whole.
comptime _GOLDEN_ESCAPED = '{"class":"release","detail":"say \\"hi\\"\\nnow","promotion_pending":false,"reason":"host_busy","reversible":true}'


@fieldwise_init
struct Why(ImplicitlyCopyable, ReasonToken):
    """A closed set of reasons for the tests."""

    var _value: Int

    comptime BUSY = Why(0)
    comptime BROKEN = Why(1)

    def as_str(self) -> StaticString:
        if self._value == 0:
            return "host_busy"
        return "unit_broken"


struct Minimal(CommandRunner, Movable):
    """A runner that answers `run` and `run_in` with nothing and reads no
    standard error."""

    def __init__(out self):
        pass

    def run(mut self, program: String, args: List[String]) raises RunFailed -> String:
        return String()

    def run_in(
        mut self, program: String, args: List[String], env: List[String]
    ) raises RunFailed -> String:
        return String()

    def run_streams(
        mut self,
        program: String,
        args: List[String],
        env: List[String],
        keep: Int,
        limit_ms: Int,
    ) raises RunFailed -> Streams:
        raise reads_no_standard_error(program)


def _every_field() -> Report[Why]:
    var report = Report[Why]()
    report.class_ = Class.ENVIRONMENT
    report.reason = Why.BUSY
    report.retry_after_secs = UInt64(300)
    report.reversible = False
    report.promotion_pending = True
    report.detail = String("two leases")
    return report^


def _full() -> Report[Why]:
    var report = Report[Why]()
    report.reason = Why.BUSY
    report.retry_after_secs = UInt64(5)
    report.detail = String("d")
    return report^


def _last_line(output: String) -> String:
    """The last line of what a step printed."""
    var lines = output.splitlines()
    return String(lines[len(lines) - 1])


def _printed(report: Report[Why]) -> String:
    """What a step prints: a line of log, then the report."""
    var out = String()
    out.write("a line of the step's log\n")
    report.write_line(out)
    return out^


def _detail_line(text: String) -> String:
    return Report[Why].failure(Why.BUSY, String(text)).to_line()


def _step_word(word: String) raises -> Step:
    var step: Step
    try:
        step = Step.parse(word)
    except e:
        raise Error(String(e))
    return step


def _maintenance_word(word: String) raises -> MaintenanceStep:
    var step: MaintenanceStep
    try:
        step = MaintenanceStep.parse(word)
    except e:
        raise Error(String(e))
    return step


def _refused_as_step(word: String) -> UnknownStep:
    """The refusal `Step.parse` gives `word`; a marker when it is taken."""
    try:
        _ = Step.parse(word)
    except e:
        return UnknownStep(e.word)
    return UnknownStep("<accepted>")


def _refused_as_maintenance(word: String) -> UnknownStep:
    try:
        _ = MaintenanceStep.parse(word)
    except e:
        return UnknownStep(e.word)
    return UnknownStep("<accepted>")


# --- outcomes ----------------------------------------------------------------


def test_outcomes_exit_with_zero_one_seventy_five_and_seventy_six() raises:
    assert_equal(Outcome.SUCCESS.code(), 0)
    assert_equal(Outcome.FAILURE.code(), 1)
    assert_equal(Outcome.DEFERRED.code(), 75)
    assert_equal(Outcome.HALT.code(), 76)


def test_each_outcome_writes_its_word_and_equals_only_itself() raises:
    assert_equal(String(Outcome.SUCCESS), "success")
    assert_equal(String(Outcome.FAILURE), "failure")
    assert_equal(String(Outcome.DEFERRED), "deferred")
    assert_equal(String(Outcome.HALT), "halt")
    assert_true(Outcome.DEFERRED == Outcome.DEFERRED)
    assert_false(Outcome.DEFERRED == Outcome.HALT)
    assert_false(Outcome.SUCCESS == Outcome.FAILURE)


def test_a_successful_step_ends_with_the_default_report_line() raises:
    var report = Report[Why]()
    assert_equal(Outcome.SUCCESS.code(), 0)
    assert_equal(_last_line(_printed(report)), _GOLDEN_DEFAULT)


def test_a_failed_step_ends_with_the_failure_report_line() raises:
    var report = Report[Why].failure(Why.BROKEN, "unit did not start")
    assert_equal(Outcome.FAILURE.code(), 1)
    assert_equal(_last_line(_printed(report)), _GOLDEN_FAILURE)


def test_a_deferred_step_ends_with_the_environment_report_line_and_a_retry() raises:
    assert_equal(Outcome.DEFERRED.code(), 75)
    assert_equal(_last_line(_printed(_every_field())), _GOLDEN_EVERY_FIELD)


def test_a_halted_step_ends_with_a_failure_shaped_report_line() raises:
    # The Rust crate has no golden for a halt: a halting step prints the
    # failure golden's shape.
    var report = Report[Why].failure(Why.BROKEN, "unit did not start")
    assert_equal(Outcome.HALT.code(), 76)
    assert_equal(_last_line(_printed(report)), _GOLDEN_FAILURE)


# --- the report --------------------------------------------------------------


def test_the_default_report_is_a_reversible_release_with_nothing_set() raises:
    var report = Report[Why]()
    assert_true(report.class_ == Class.RELEASE)
    assert_true(report.reversible)
    assert_false(report.promotion_pending)
    assert_false(Bool(report.reason))
    assert_false(Bool(report.retry_after_secs))
    assert_false(Bool(report.detail))
    assert_equal(report.to_line(), _GOLDEN_DEFAULT)


def test_a_failure_report_carries_reason_and_detail_and_the_defaults() raises:
    var report = Report[Why].failure(Why.BROKEN, "unit did not start")
    assert_true(Bool(report.reason))
    assert_equal(String(report.reason.value().as_str()), "unit_broken")
    assert_true(Bool(report.detail))
    assert_equal(report.detail.value(), "unit did not start")
    assert_true(report.class_ == Class.RELEASE)
    assert_true(report.reversible)
    assert_false(report.promotion_pending)
    assert_false(Bool(report.retry_after_secs))
    assert_equal(report.to_line(), _GOLDEN_FAILURE)


def test_a_report_with_every_field_set_prints_every_field() raises:
    assert_equal(_every_field().to_line(), _GOLDEN_EVERY_FIELD)


def test_each_optional_field_is_left_out_when_unset() raises:
    var no_reason = _full()
    no_reason.reason = None
    assert_equal(no_reason.to_line(), _GOLDEN_NO_REASON)
    var no_retry = _full()
    no_retry.retry_after_secs = None
    assert_equal(no_retry.to_line(), _GOLDEN_NO_RETRY)
    var no_detail = _full()
    no_detail.detail = None
    assert_equal(no_detail.to_line(), _GOLDEN_NO_DETAIL)


def test_a_detail_with_quotes_and_newlines_stays_on_one_line() raises:
    var line = _detail_line("say \"hi\"\nnow")
    assert_false("\n" in line)
    assert_true('"detail":"say \\"hi\\"\\nnow"' in line)
    assert_equal(line, _GOLDEN_ESCAPED)


def test_a_detail_escapes_a_backslash() raises:
    assert_true('"detail":"a\\\\b"' in _detail_line("a\\b"))


def test_a_detail_escapes_control_characters_as_serde_json_does() raises:
    var codes = List[Int]()
    var escapes = List[String]()
    codes.append(0x08)
    escapes.append("\\b")
    codes.append(0x09)
    escapes.append("\\t")
    codes.append(0x0A)
    escapes.append("\\n")
    codes.append(0x0C)
    escapes.append("\\f")
    codes.append(0x0D)
    escapes.append("\\r")
    codes.append(0x00)
    escapes.append("\\u0000")
    codes.append(0x01)
    escapes.append("\\u0001")
    codes.append(0x1B)
    escapes.append("\\u001b")
    codes.append(0x1F)
    escapes.append("\\u001f")
    for i in range(len(codes)):
        var line = _detail_line(String(chr(codes[i])))
        assert_true(('"detail":"' + escapes[i] + '"') in line)
        assert_false(chr(codes[i]) in line)


def test_a_detail_keeps_slash_delete_and_non_ascii_raw() raises:
    assert_true('"detail":"a/b"' in _detail_line("a/b"))
    assert_true(('"detail":"' + String(chr(0x7F)) + '"') in _detail_line(String(chr(0x7F))))
    assert_true('"detail":"café"' in _detail_line("café"))
    var separator = String(chr(0x2028))
    assert_true(('"detail":"' + separator + '"') in _detail_line(separator))


def test_write_line_writes_the_line_and_a_newline() raises:
    var report = Report[Why].failure(Why.BUSY, "x")
    var out = String()
    report.write_line(out)
    assert_equal(out, report.to_line() + "\n")


def test_the_test_reasons_are_valid_tokens() raises:
    assert_true(is_reason_token(String(Why.BUSY.as_str())))
    assert_true(is_reason_token(String(Why.BROKEN.as_str())))


def test_reason_tokens_are_one_to_sixty_four_lowercase_digit_or_underscore_bytes() raises:
    assert_equal(MAX_REASON_LEN, 64)
    assert_false(is_reason_token(""))
    assert_true(is_reason_token("a"))
    assert_true(is_reason_token(String("a") * 64))
    assert_false(is_reason_token(String("a") * 65))
    assert_true(is_reason_token("a_1"))
    assert_true(is_reason_token("0123456789"))
    assert_true(is_reason_token("_"))
    assert_false(is_reason_token("Abc"))
    assert_false(is_reason_token("abC"))
    assert_false(is_reason_token("a-b"))
    assert_false(is_reason_token("a b"))
    assert_false(is_reason_token("é"))


def test_classes_are_spelt_release_and_environment_and_release_is_the_default() raises:
    assert_equal(String(Class.RELEASE.as_str()), "release")
    assert_equal(String(Class.ENVIRONMENT.as_str()), "environment")
    assert_equal(String(Class.RELEASE), "release")
    assert_equal(String(Class.ENVIRONMENT), "environment")
    assert_true(Report[Why]().class_ == Class.RELEASE)
    assert_false(Class.RELEASE == Class.ENVIRONMENT)


# --- steps -------------------------------------------------------------------


def test_all_steps_are_listed_in_contract_order() raises:
    var all = Step.all()
    assert_equal(len(all), 5)
    assert_true(all[0] == Step.PREPARE)
    assert_true(all[1] == Step.CUTOVER)
    assert_true(all[2] == Step.VERIFY)
    assert_true(all[3] == Step.ROLLBACK)
    assert_true(all[4] == Step.CLEANUP)


def test_each_step_has_its_word_and_writes_it() raises:
    var words = ["prepare", "cutover", "verify", "rollback", "cleanup"]
    var all = Step.all()
    for i in range(len(words)):
        assert_equal(String(all[i].name()), String(words[i]))
        assert_equal(String(all[i]), String(words[i]))


def test_every_step_word_parses_back_to_its_step() raises:
    for step in Step.all():
        assert_true(_step_word(String(step.name())) == step)


def test_the_maintenance_steps_are_drain_and_resume_and_no_update_step_takes_their_words() raises:
    var all = MaintenanceStep.all()
    assert_equal(len(all), 2)
    assert_true(all[0] == MaintenanceStep.DRAIN)
    assert_true(all[1] == MaintenanceStep.RESUME)
    var words = ["drain", "resume"]
    for i in range(len(words)):
        var word = String(words[i])
        assert_equal(String(all[i].name()), word)
        assert_equal(String(all[i]), word)
        assert_true(_maintenance_word(word) == all[i])
        assert_equal(_refused_as_step(word).word, word)
    assert_false(MaintenanceStep.DRAIN == MaintenanceStep.RESUME)


def test_an_unknown_maintenance_word_is_refused_with_its_text_quoted() raises:
    var words = ["prepare", "drained", "Resume", ""]
    for i in range(len(words)):
        assert_equal(_refused_as_maintenance(String(words[i])).word, String(words[i]))
    assert_equal(
        String(_refused_as_maintenance("undrain")), 'unknown step "undrain"'
    )


def test_an_unknown_step_word_is_refused_with_its_text_quoted() raises:
    var err = _refused_as_step("Prepare")
    assert_equal(err.word, "Prepare")
    assert_equal(String(err), 'unknown step "Prepare"')
    assert_equal(String(_refused_as_step("")), 'unknown step ""')
    assert_equal(_refused_as_step("prepare").word, "<accepted>")


def test_an_unknown_step_text_escapes_the_word_as_rust_debug_does() raises:
    var words = List[String]()
    var texts = List[String]()
    words.append('a"b')
    texts.append('unknown step "a\\"b"')
    words.append("a\\b")
    texts.append('unknown step "a\\\\b"')
    words.append("a\nb")
    texts.append('unknown step "a\\nb"')
    words.append("a\tb")
    texts.append('unknown step "a\\tb"')
    words.append("a\rb")
    texts.append('unknown step "a\\rb"')
    words.append("a" + String(chr(0)) + "b")
    texts.append('unknown step "a\\0b"')
    words.append(String(chr(0x1B)))
    texts.append('unknown step "\\u{1b}"')
    words.append(String(chr(0x01)))
    texts.append('unknown step "\\u{1}"')
    words.append(String(chr(0x10)))
    texts.append('unknown step "\\u{10}"')
    words.append(String(chr(0x1F)))
    texts.append('unknown step "\\u{1f}"')
    words.append(String(chr(0x7F)))
    texts.append('unknown step "\\u{7f}"')
    words.append("café/x")
    texts.append('unknown step "café/x"')
    for i in range(len(words)):
        assert_equal(String(UnknownStep(words[i])), texts[i])


def test_an_unknown_step_text_escapes_invisible_unicode_as_rust_debug_does() raises:
    var words = List[String]()
    var texts = List[String]()
    # A C1 control (two bytes of UTF-8).
    words.append("a" + chr(0x85) + "b")
    texts.append('unknown step "a\\u{85}b"')
    # A soft hyphen and a zero-width space: format characters.
    words.append(chr(0xAD) + chr(0x200B))
    texts.append('unknown step "\\u{ad}\\u{200b}"')
    # A bidi override (three bytes) that would make the word read backwards.
    words.append(chr(0x202E) + "gnp")
    texts.append('unknown step "\\u{202e}gnp"')
    # The line separator, the byte order mark and a private-use character.
    words.append(chr(0x2028) + chr(0xFEFF) + chr(0xE000))
    texts.append('unknown step "\\u{2028}\\u{feff}\\u{e000}"')
    # A tag character and a supplementary private-use one (four bytes).
    words.append(chr(0xE0041) + chr(0x100000))
    texts.append('unknown step "\\u{e0041}\\u{100000}"')
    # Printable characters of every width stay as they are.
    words.append(chr(0xA0) + chr(0x4E2D) + chr(0x1F600))
    texts.append(
        "unknown step " + '"' + chr(0xA0) + chr(0x4E2D) + chr(0x1F600) + '"'
    )
    for i in range(len(words)):
        assert_equal(String(UnknownStep(words[i])), texts[i])


# --- paths -------------------------------------------------------------------


def test_absolute_paths_without_oddities_are_plain() raises:
    assert_true(is_plain("/"))
    assert_true(is_plain("/a"))
    assert_true(is_plain("/var/lib/js/state"))


def test_relative_paths_are_not_plain() raises:
    assert_false(is_plain(""))
    assert_false(is_plain("a/b"))
    assert_false(is_plain("./a"))
    assert_false(is_plain("."))
    assert_false(is_plain(".."))


def test_dots_doubled_and_trailing_slashes_are_not_plain() raises:
    assert_false(is_plain("/a/../b"))
    assert_false(is_plain("/.."))
    assert_false(is_plain("/a/./b"))
    assert_false(is_plain("/."))
    assert_false(is_plain("//"))
    assert_false(is_plain("//a"))
    assert_false(is_plain("/a//b"))
    assert_false(is_plain("/a/"))


# --- the runner --------------------------------------------------------------


def test_a_runner_that_reads_no_standard_error_refuses_naming_the_program() raises:
    var runner = Minimal()
    var message = String()
    try:
        _ = runner.run_streams(
            "systemctl", ["show"], ["K=V"], 10, 1000
        )
        message = "<ran>"
    except e:
        message = e.message
    assert_equal(message, "systemctl: this runner reads no standard error")
    assert_equal(
        String(reads_no_standard_error("x")), "x: this runner reads no standard error"
    )


def test_a_runner_answers_run_and_run_in_with_its_output() raises:
    var runner = Minimal()
    var plain = String("<failed>")
    var with_env = String("<failed>")
    try:
        plain = runner.run("x", List[String]())
        with_env = runner.run_in("x", List[String](), List[String]())
    except e:
        plain = e.message
    assert_equal(plain, "")
    assert_equal(with_env, "")


def test_default_streams_are_empty_and_nothing_was_dropped() raises:
    var streams = Streams()
    assert_equal(len(streams.stdout), 0)
    assert_equal(len(streams.stderr), 0)
    assert_false(streams.dropped)


def test_a_failed_run_writes_its_text_alone() raises:
    assert_equal(String(RunFailed("x: exit status: 1")), "x: exit status: 1")


# --- errors of the system ----------------------------------------------------


def test_an_os_error_of_the_system_writes_its_text_and_number() raises:
    var err = _os_error(-_enoent())
    assert_equal(err.errno, _enoent())
    assert_equal(String(err), "No such file or directory (os error " + String(_enoent()) + ")")
    assert_equal(err.message, String(err))


def test_a_refusal_of_the_packages_own_has_no_errno_and_its_text_alone() raises:
    var err = OsError.own("not a regular file")
    assert_equal(err.errno, 0)
    assert_equal(String(err), "not a regular file")
    var system = OsError(13, "Permission denied (os error 13)")
    assert_equal(system.errno, 13)
    assert_equal(String(system), "Permission denied (os error 13)")


# --- timing ------------------------------------------------------------------


def test_every_timing_bound_is_positive() raises:
    assert_true(POLL_SECS > 0)
    assert_true(PREPARE_MARGIN_SECS > 0)
    assert_true(START_WAIT_SECS > 0)
    assert_true(CUTOVER_MARGIN_SECS > 0)
    assert_true(VERIFY_MARGIN_SECS > 0)
    assert_true(ROLLBACK_MARGIN_SECS > 0)


def test_the_timing_bounds_are_the_rust_crates() raises:
    assert_equal(POLL_SECS, UInt64(10))
    assert_equal(PREPARE_MARGIN_SECS, UInt64(60))
    assert_equal(START_WAIT_SECS, UInt64(120))
    assert_equal(CUTOVER_MARGIN_SECS, UInt64(60))
    assert_equal(VERIFY_MARGIN_SECS, UInt64(15))
    assert_equal(ROLLBACK_MARGIN_SECS, UInt64(60))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
