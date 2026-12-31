# =============================================================================
# hostkeeper_hook tests: the updater's reading of the last line.
# =============================================================================
#
# What these tests hold, ported from `crates/hostkeeper-hook/tests/` of
# komira-ai/hostkeeper (each test names its Rust test and file):
#   * a step that dies without the line is `{}`: a reversible `release`
#     failure that stated nothing; the strict read refuses what the lenient
#     read defaults;
#   * the last non-blank line is the one read, with all its fields;
#   * a printed line reads back to the same report, in one line;
#   * the reason-token rule, `leases_live` and the longest token;
#   * the lenient read keeps every valid field and warns of each invalid one,
#     and a `reversible` that is present and not a boolean reads as false;
#   * the strict read takes a JSON object and nothing else;
#   * a line of either writer (`Report[R]` of jobscheduler's hooks and
#     `StepReport.to_line`) reads back with the same `reversible`, and `next`
#     treats the two alike.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from hostkeeper_hook.line import (
    REASON_LEASES_LIVE,
    LenientRead,
    LineError,
    LineErrorKind,
    StepReport,
)
from hostkeeper_hook.next import Context, Next, NextKind, Phase, Verdict, next
from hostkeeper_hook.outcome import Outcome
from hostkeeper_hook.report import (
    MAX_REASON_LEN,
    Class,
    ReasonToken,
    Report,
    is_reason_token,
)
from hostkeeper_hook.step import Step


@fieldwise_init
struct Why(ImplicitlyCopyable, ReasonToken):
    """A closed set of reasons for the tests."""

    var _value: Int

    comptime BUSY = Why(0)

    def as_str(self) -> StaticString:
        return "host_busy"


def _strict(line: String) raises -> StepReport:
    """The strict read of `line`, its refusal as an `Error`."""
    try:
        return StepReport.from_stdout(line)
    except e:
        raise Error(String(e))


def _refusal(stdout: String) -> Optional[LineError]:
    """What the strict read refuses `stdout` with; none when it reads."""
    try:
        _ = StepReport.from_stdout(stdout)
    except e:
        return Optional[LineError](e.copy())
    return None


def _parse_refusal(line: String) -> Optional[LineError]:
    try:
        _ = StepReport.parse_line(line)
    except e:
        return Optional[LineError](e.copy())
    return None


def _refused_as(stdout: String, want: LineError) -> Bool:
    var got = _refusal(stdout)
    return Bool(got) and got.value() == want


def _is_malformed(stdout: String) -> Bool:
    var got = _refusal(stdout)
    return Bool(got) and got.value().kind == LineErrorKind.MALFORMED


def _repeat(text: String, times: Int) -> String:
    var out = String()
    for _ in range(times):
        out += text
    return out^


def _has_reason(report: StepReport, text: String) -> Bool:
    return Bool(report.reason) and report.reason.value() == text


def _has_secs(report: StepReport, secs: Int) -> Bool:
    return Bool(report.retry_after_secs) and report.retry_after_secs.value() == UInt64(
        secs
    )


def _lenient(line: String) -> LenientRead:
    return StepReport.read_with_warnings(line)


def _warning(line: String) -> String:
    """The first warning of the lenient read of `line`."""
    var read = StepReport.read_with_warnings(line)
    if len(read.warnings) == 0:
        return "<no warning>"
    return read.warnings[0].copy()


def _full() -> StepReport:
    var report = StepReport()
    report.class_ = Class.ENVIRONMENT
    report.reason = Optional[String]("r")
    report.retry_after_secs = Optional[UInt64](UInt64(7))
    report.reversible = False
    report.reversible_stated = True
    report.promotion_pending = True
    report.detail = Optional[String]("two\nlines")
    return report^


# --- the last line -----------------------------------------------------------


# contract.rs `a_step_that_dies_without_the_line_is_class_release`
def test_a_step_that_dies_without_the_line_is_class_release() raises:
    var stdouts: List[String] = [
        "",
        "\n\n",
        "no json here",
        '{"class":',
        "[1]",
        '{"class":"sideways"}',
    ]
    for stdout in stdouts:
        var report = StepReport.read(stdout)
        assert_equal(report, StepReport(), stdout)
        assert_true(report.class_ == Class.RELEASE)
        assert_true(report.reversible and not report.promotion_pending)
    assert_true(_refused_as("", LineError.missing()))
    assert_true(_refused_as("\n  \n", LineError.missing()))
    assert_true(_is_malformed('{"class":'))
    assert_true(_is_malformed("[1]"))
    assert_true(_is_malformed('{"class":"sideways"}'))
    var errors = List[LineError]()
    errors.append(LineError.missing())
    errors.append(LineError.malformed("x"))
    errors.append(LineError.bad_reason("X"))
    for error in errors:
        assert_true(String(error).byte_length() > 0)


# contract.rs `the_last_line_is_read_with_all_its_fields`
def test_the_last_line_is_read_with_all_its_fields() raises:
    var stdout = String(
        '{"class":"environment"}\n',
        "progress: 40%\n",
        '{"class":"environment","reason":"lease_unreachable",',
        '"retry_after_secs":300,"reversible":false,',
        '"promotion_pending":true,"detail":"no hello","extra":1}\n',
        "\n",
    )
    var report = StepReport.read(stdout)
    var want = StepReport()
    want.class_ = Class.ENVIRONMENT
    want.reason = Optional[String]("lease_unreachable")
    want.retry_after_secs = Optional[UInt64](UInt64(300))
    want.reversible = False
    want.reversible_stated = True
    want.promotion_pending = True
    want.detail = Optional[String]("no hello")
    assert_equal(report, want)
    # A field left out takes its default.
    var partial = _strict('{"reversible":false}')
    assert_true(partial.class_ == Class.RELEASE)
    assert_false(partial.reversible)
    assert_false(partial.promotion_pending)
    assert_equal(Class.RELEASE.as_str(), "release")
    assert_equal(Class.ENVIRONMENT.as_str(), "environment")


# the last non-blank line decides, a carriage return before the line feed is
# not part of the line, and a line of spaces is blank
def test_the_last_line_ignores_blank_lines_and_a_carriage_return() raises:
    var crlf = StepReport.read('x\r\n{"class":"environment"}\r\n')
    assert_true(crlf.class_ == Class.ENVIRONMENT)
    var spaced = StepReport.read('{"class":"environment"}\n   \n\t\n')
    assert_true(spaced.class_ == Class.ENVIRONMENT)
    var bare = _strict('{"class":"environment"}')
    assert_true(bare.class_ == Class.ENVIRONMENT)
    # a line without the final line feed is still the last
    var unterminated = StepReport.read('{"class":"environment"}\n{"class":"release"}')
    assert_true(unterminated.class_ == Class.RELEASE)


# a name given twice keeps the last value, as serde_json's map does
def test_a_member_given_twice_keeps_the_last() raises:
    var report = _strict('{"reversible":false,"reversible":true}')
    assert_true(report.reversible and report.reversible_stated)
    var class_ = _strict('{"class":"environment","class":"release"}')
    assert_true(class_.class_ == Class.RELEASE)
    var lenient = StepReport.read('{"class":"release","class":"environment"}')
    assert_true(lenient.class_ == Class.ENVIRONMENT)


# --- writing and reading back -------------------------------------------------


# contract.rs `a_report_prints_as_one_line_and_reads_back`
def test_a_report_prints_as_one_line_and_reads_back() raises:
    var reports = List[StepReport]()
    reports.append(StepReport())
    reports.append(_full())
    for report in reports:
        var line = report.to_line()
        assert_true(line.find("\n").or_else(-1) < 0, line)
        var strict: StepReport
        try:
            strict = StepReport.parse_line(line)
        except e:
            raise Error(String(e))
        assert_equal(strict, report)
        var out = String()
        report.write_line(out)
        assert_equal(out, line + "\n")
        assert_equal(StepReport.read("noise\n" + line + "\n"), report)
    # Left-out optional fields are not printed as null.
    var line = StepReport().to_line()
    assert_true(line.find("null").or_else(-1) < 0, line)
    assert_true(line.find("reason").or_else(-1) < 0, line)
    assert_true(line.find("detail").or_else(-1) < 0, line)


# the line, byte for byte: the keys in byte order, `reversible` only when
# stated or false, the strings escaped
def test_the_line_has_its_keys_in_byte_order_and_reversible_only_when_stated() raises:
    assert_equal(
        StepReport().to_line(), '{"class":"release","promotion_pending":false}'
    )
    assert_equal(
        StepReport().with_reversible(True).to_line(),
        '{"class":"release","promotion_pending":false,"reversible":true}',
    )
    assert_equal(
        StepReport().with_reversible(False).to_line(),
        '{"class":"release","promotion_pending":false,"reversible":false}',
    )
    var unstated_false = StepReport()
    unstated_false.reversible = False
    assert_equal(
        unstated_false.to_line(),
        '{"class":"release","promotion_pending":false,"reversible":false}',
    )
    var every = StepReport()
    every.class_ = Class.ENVIRONMENT
    every.detail = Optional[String]("two leases")
    every.promotion_pending = True
    every.reason = Optional[String]("host_busy")
    every.retry_after_secs = Optional[UInt64](UInt64(300))
    every.reversible = False
    assert_equal(
        every.to_line(),
        String(
            '{"class":"environment","detail":"two leases",',
            '"promotion_pending":true,"reason":"host_busy",',
            '"retry_after_secs":300,"reversible":false}',
        ),
    )
    var escaped = StepReport()
    escaped.detail = Optional[String]('say "hi"\nnow')
    assert_equal(
        escaped.to_line(),
        String(
            '{"class":"release","detail":"say \\"hi\\"\\nnow",',
            '"promotion_pending":false}',
        ),
    )


# --- the reason token ---------------------------------------------------------


# contract.rs `a_reason_is_a_short_lowercase_token`
def test_a_reason_is_a_short_lowercase_token() raises:
    var goods: List[String] = ["state_invalid", "drain_bound", "a", "x9_"]
    for good in goods:
        assert_true(is_reason_token(good), good)
        var report = _strict('{"reason":"' + good + '"}')
        assert_true(_has_reason(report, good), good)
    var long = _repeat("a", MAX_REASON_LEN + 1)
    assert_true(is_reason_token(String(long[byte=1:])))
    var bads: List[String] = ["", "Drain", "drain bound", "drain-bound", "déjà"]
    bads.append(long.copy())
    for bad in bads:
        assert_false(is_reason_token(bad), bad)
        var with_bad = StepReport()
        with_bad.reason = Optional[String](bad.copy())
        var line = with_bad.to_line()
        var got = _parse_refusal(line)
        assert_true(Bool(got), bad)
        assert_true(got.value() == LineError.bad_reason(bad.copy()), bad)
        assert_equal(StepReport.read(line), StepReport(), bad)


def _reason_line(reason: String) -> String:
    return (
        '{"class":"environment","reason":"'
        + reason
        + '","retry_after_secs":60}'
    )


# reasons.rs `leases_live_is_an_accepted_reason_token_and_a_malformed_one_is_not`
def test_leases_live_is_an_accepted_reason_token_and_a_malformed_one_is_not() raises:
    var report: StepReport
    try:
        report = StepReport.parse_line(_reason_line(REASON_LEASES_LIVE))
    except e:
        raise Error(String(e))
    assert_true(report.class_ == Class.ENVIRONMENT)
    assert_true(_has_reason(report, "leases_live"))
    assert_true(_has_secs(report, 60))
    assert_true(report.reversible)
    assert_false(report.reversible_stated)
    assert_false(report.promotion_pending)
    assert_false(Bool(report.detail))

    assert_equal(REASON_LEASES_LIVE, "leases_live")
    assert_true(is_reason_token(REASON_LEASES_LIVE))

    var bads: List[String] = ["", "LEASES_LIVE"]
    for bad in bads:
        var got = _parse_refusal(_reason_line(bad))
        assert_true(Bool(got), bad)
        assert_true(got.value() == LineError.bad_reason(bad.copy()), bad)
    var long = _repeat("a", MAX_REASON_LEN + 1)
    var too_long = _parse_refusal(_reason_line(long))
    assert_true(Bool(too_long))
    assert_true(too_long.value() == LineError.bad_reason(long.copy()))

    var longest = _repeat("a", MAX_REASON_LEN)
    var kept: StepReport
    try:
        kept = StepReport.parse_line(_reason_line(longest))
    except e:
        raise Error(String(e))
    assert_true(_has_reason(kept, longest))


# the texts of the three refusals
def test_a_line_error_writes_the_text_of_the_rust_crate() raises:
    assert_equal(String(LineError.missing()), "the step wrote no last line")
    assert_equal(
        String(LineError.malformed("not a JSON object")),
        "the last line is not the report object: not a JSON object",
    )
    assert_equal(
        String(LineError.bad_reason("X")),
        'reason "X" is not a token of [a-z0-9_], 1 to 64 bytes',
    )
    assert_equal(
        String(LineError.bad_reason('a"b')),
        'reason "a\\"b" is not a token of [a-z0-9_], 1 to 64 bytes',
    )
    assert_true(LineError.missing().kind == LineErrorKind.MISSING)
    assert_true(LineError.malformed("x").kind == LineErrorKind.MALFORMED)
    assert_true(LineError.bad_reason("x").kind == LineErrorKind.BAD_REASON)


# --- the lenient read ----------------------------------------------------------


# contract.rs `the_lenient_read_keeps_every_valid_field`
def test_the_lenient_read_keeps_every_valid_field() raises:
    # a bad reason does not drop the commit
    var read = _lenient(
        '{"reversible":false,"reason":"Bad Reason","class":"environment"}'
    )
    assert_false(read.report.reversible)
    assert_false(Bool(read.report.reason))
    assert_true(read.report.class_ == Class.ENVIRONMENT)
    assert_equal(len(read.warnings), 1)
    assert_true(read.warnings[0].find("reason").or_else(-1) >= 0, read.warnings[0])
    # an unknown class takes the default and keeps the rest
    read = _lenient(
        '{"class":"sideways","reversible":false,"retry_after_secs":9}'
    )
    assert_true(read.report.class_ == Class.RELEASE)
    assert_false(read.report.reversible)
    assert_true(_has_secs(read.report, 9))
    assert_equal(len(read.warnings), 1)
    # reversible present and not a boolean: false
    var lines: List[String] = [
        '{"reversible":"no"}',
        '{"reversible":null}',
        '{"reversible":1}',
    ]
    for line in lines:
        read = _lenient(line)
        assert_false(read.report.reversible, line)
        assert_equal(len(read.warnings), 1, line)
    # every other wrongly typed field takes its default
    read = _lenient(
        String(
            '{"retry_after_secs":"soon","promotion_pending":1,"detail":5,',
            '"reason":7,"extra":true}',
        )
    )
    assert_equal(read.report, StepReport())
    assert_equal(len(read.warnings), 4)
    # a valid line: no warnings
    read = _lenient(
        String(
            "noise\n",
            '{"class":"environment","retry_after_secs":300,',
            '"reason":"drain_bound"}\n',
        )
    )
    assert_true(read.report.class_ == Class.ENVIRONMENT)
    assert_true(_has_secs(read.report, 300))
    assert_true(_has_reason(read.report, "drain_bound"))
    assert_equal(len(read.warnings), 0)
    # no line: {} without a warning; not an object: {} with one
    read = _lenient("")
    assert_equal(read.report, StepReport())
    assert_equal(len(read.warnings), 0)
    var not_objects: List[String] = ["[1]", "nope", '{"class":']
    for line in not_objects:
        read = _lenient(line)
        assert_equal(read.report, StepReport(), line)
        assert_equal(len(read.warnings), 1, line)
    # the strict read stays strict
    assert_true(_is_malformed('{"reversible":"no"}'))
    assert_false(StepReport.read('{"reversible":false,"reason":"Bad"}').reversible)


# the warning texts, byte for byte
def test_the_lenient_read_words_its_warnings_as_the_rust_crate_does() raises:
    assert_equal(
        _warning("nope"),
        "the last line is not a JSON object: nope",
    )
    assert_equal(
        _warning('{"class":1}'),
        "class is not release or environment: ignored",
    )
    assert_equal(
        _warning('{"reason":3}'), "reason is not text: ignored"
    )
    assert_equal(
        _warning('{"reason":"No"}'),
        "reason is not a token of [a-z0-9_]: ignored",
    )
    assert_equal(
        _warning('{"retry_after_secs":1.5}'),
        "retry_after_secs is not a whole number: ignored",
    )
    assert_equal(
        _warning('{"retry_after_secs":-1}'),
        "retry_after_secs is not a whole number: ignored",
    )
    assert_equal(
        _warning('{"reversible":"x"}'),
        "reversible is not a boolean: read as false",
    )
    assert_equal(
        _warning('{"promotion_pending":"x"}'),
        "promotion_pending is not a boolean: read as false",
    )
    assert_equal(
        _warning('{"detail":false}'), "detail is not text: ignored"
    )
    # a lenient read of an unsigned number keeps it
    assert_true(_has_secs(StepReport.read('{"retry_after_secs":0}'), 0))


# contract.rs `a_null_reversible_reads_as_stated_false_on_both_paths`
def test_a_null_reversible_reads_as_stated_false_on_both_paths() raises:
    var strict = _strict('{"reversible":null}')
    var lenient = _lenient('{"reversible":null}')
    assert_false(strict.reversible)
    assert_true(strict.reversible_stated)
    assert_equal(strict, lenient.report)
    assert_equal(len(lenient.warnings), 1)
    # a wrongly typed value is still refused by the strict reader
    assert_true(_is_malformed('{"reversible":"no"}'))


# --- the strict read -----------------------------------------------------------


def _not_an_object() -> LineError:
    return LineError.malformed("not a JSON object")


# reasons.rs `an_array_of_every_field_is_not_a_report`
def test_an_array_of_every_field_is_not_a_report() raises:
    var lines: List[String] = [
        "[null,null,null,null,null,null]",
        '["environment","leases_live",300,false,true,"held"]',
    ]
    for line in lines:
        assert_true(_refused_as(line, _not_an_object()), line)
        var got = _parse_refusal(line)
        assert_true(Bool(got), line)
        assert_true(got.value() == _not_an_object(), line)
        # The last line decides: an object before it does not make it one.
        var stdout = String('{"class":"release"}\n', line, "\n")
        assert_true(_refused_as(stdout, _not_an_object()), line)


# reasons.rs `no_json_value_but_an_object_is_a_report`
def test_no_json_value_but_an_object_is_a_report() raises:
    var lines: List[String] = ['"release"', "0", "true", "null", "[]"]
    for line in lines:
        assert_true(_refused_as(line, _not_an_object()), line)


# reasons.rs `an_object_is_still_read_field_by_field`
def test_an_object_is_still_read_field_by_field() raises:
    assert_equal(_strict("{}"), StepReport())
    var full = String(
        '{"class":"environment","reason":"leases_live","retry_after_secs":300,',
        '"reversible":false,"promotion_pending":true,"detail":"held"}',
    )
    var report = _strict(full)
    assert_true(report.class_ == Class.ENVIRONMENT)
    assert_true(_has_reason(report, "leases_live"))
    assert_true(_has_secs(report, 300))
    assert_true(not report.reversible and report.reversible_stated)
    assert_true(report.promotion_pending)
    assert_true(Bool(report.detail) and report.detail.value() == "held")

    var null = _strict('{"reversible":null}')
    assert_true(not null.reversible and null.reversible_stated)
    var absent = _strict('{"class":"release"}')
    assert_true(absent.reversible and not absent.reversible_stated)
    # A field of the wrong type in an object is still refused, with the words
    # of serde for it.
    var wrong = _refusal('{"retry_after_secs":"soon"}')
    assert_true(Bool(wrong))
    assert_true(wrong.value().kind == LineErrorKind.MALFORMED)
    assert_true(wrong.value().text.startswith('invalid type: string "soon"'))
    # Text that is not JSON at all is refused before the object check.
    var broken = _refusal('{"class":')
    assert_true(Bool(broken))
    assert_true(broken.value().kind == LineErrorKind.MALFORMED)
    assert_true(broken.value().text != "not a JSON object")


# what the strict read says it found, and null as an absent field
def test_the_strict_read_says_what_it_found_and_takes_null_as_absent() raises:
    var cases: List[String] = [
        '{"retry_after_secs":"soon"}',
        '{"retry_after_secs":1.5}',
        '{"retry_after_secs":-1}',
        '{"promotion_pending":1}',
        '{"detail":true}',
        '{"detail":[]}',
        '{"detail":{}}',
        '{"class":"sideways"}',
        '{"class":3}',
        '{"reason":false}',
    ]
    var texts: List[String] = [
        'invalid type: string "soon", expected u64',
        "invalid type: floating point `1.5`, expected u64",
        "invalid value: integer `-1`, expected u64",
        "invalid type: integer `1`, expected a boolean",
        "invalid type: boolean `true`, expected a string",
        "invalid type: sequence, expected a string",
        "invalid type: map, expected a string",
        "unknown variant `sideways`, expected `release` or `environment`",
        "invalid type: integer `3`, expected string or map",
        "invalid type: boolean `false`, expected a string",
    ]
    for i in range(len(cases)):
        assert_true(_refused_as(cases[i], LineError.malformed(texts[i].copy())), cases[i])
    assert_equal(
        _strict(
            String(
                '{"class":null,"detail":null,"reason":null,',
                '"retry_after_secs":null,"promotion_pending":null}',
            )
        ),
        StepReport(),
    )
    # a number that is not a u64 is refused, however it is written
    assert_true(_is_malformed('{"retry_after_secs":18446744073709551616}'))
    assert_true(_is_malformed('{"retry_after_secs":1e2}'))
    assert_true(_has_secs(_strict('{"retry_after_secs":300}'), 300))
    assert_true(
        Bool(_strict('{"retry_after_secs":18446744073709551615}').retry_after_secs)
    )


# --- the two writers ----------------------------------------------------------

# The lines of either writer. The generic `Report[R]` of jobscheduler's hooks
# always prints `reversible`; `StepReport` prints it when stated or false.
comptime _LINE_STATED_TRUE = '{"class":"release","promotion_pending":false,"reversible":true}'
comptime _LINE_FALSE = '{"class":"release","promotion_pending":false,"reversible":false}'
comptime _LINE_UNSTATED = '{"class":"release","promotion_pending":false}'


def _cleanup_failure(report: StepReport, retries_left: Bool) -> Next:
    var ctx = Context()
    ctx.retries_left = retries_left
    return next(Step.CLEANUP, Outcome.FAILURE, report, ctx)


def _both_reads(line: String) raises -> List[StepReport]:
    """The strict and the lenient read of `line`, which must agree and not
    warn."""
    var strict = _strict(line)
    var lenient = _lenient(line)
    assert_equal(len(lenient.warnings), 0, line)
    assert_equal(strict, lenient.report, line)
    var out = List[StepReport]()
    out.append(strict^)
    out.append(lenient.report.copy())
    return out^


# the two writers of the last line read back the same `reversible`
def test_a_line_of_either_writer_reads_back_the_same_reversible() raises:
    var js_true = Report[Why]().to_line()
    var hk_true = StepReport().with_reversible(True).to_line()
    assert_equal(js_true, hk_true)
    assert_equal(js_true, _LINE_STATED_TRUE)

    var js_false_report = Report[Why]()
    js_false_report.reversible = False
    var js_false = js_false_report.to_line()
    var hk_false = StepReport().with_reversible(False).to_line()
    assert_equal(js_false, hk_false)
    assert_equal(js_false, _LINE_FALSE)

    var hk_unstated = StepReport().to_line()
    assert_equal(hk_unstated, _LINE_UNSTATED)

    # Either writer's true line reads back reversible and stated, strict and
    # lenient; `next` rolls a failed cleanup back for it, retries or not.
    var stated_lines: List[String] = [js_true, hk_true]
    for line in stated_lines:
        var reads = _both_reads(line)
        for read in reads:
            assert_true(read.reversible, line)
            assert_true(read.reversible_stated, line)
            assert_equal(
                _cleanup_failure(read, True),
                Next.rollback(Verdict.failed(Phase.BEFORE_COMMIT, Class.RELEASE)),
            )
            assert_equal(
                _cleanup_failure(read, False),
                Next.rollback(Verdict.failed(Phase.BEFORE_COMMIT, Class.RELEASE)),
            )

    # Either writer's false line reads back false and stated; the commit is
    # retried and then failed after the commit, never rolled back.
    var false_lines: List[String] = [js_false, hk_false]
    for line in false_lines:
        var reads = _both_reads(line)
        for read in reads:
            assert_false(read.reversible, line)
            assert_true(read.reversible_stated, line)
            assert_equal(
                _cleanup_failure(read, True),
                Next.again(Step.CLEANUP, Optional[UInt64]()),
            )
            assert_equal(
                _cleanup_failure(read, False),
                Next.report(Verdict.failed(Phase.AFTER_COMMIT, Class.RELEASE)),
            )

    # A line that leaves `reversible` out is an old hook's: reversible, not
    # stated, and never rolled back.
    var unstated_reads = _both_reads(hk_unstated)
    for read in unstated_reads:
        assert_true(read.reversible)
        assert_false(read.reversible_stated)
        assert_equal(
            _cleanup_failure(read, True),
            Next.again(Step.CLEANUP, Optional[UInt64]()),
        )
        assert_equal(
            _cleanup_failure(read, False),
            Next.report(Verdict.failed(Phase.AFTER_COMMIT, Class.RELEASE)),
        )

    # `Report[R]` always states: its default line is the stated one, not the
    # old hook's.
    assert_true(js_true != hk_unstated)
    var default_read = _strict(js_true)
    assert_true(default_read != StepReport())


# --- equality and printing ---------------------------------------------------


def test_every_kind_of_line_error_writes_its_name() raises:
    assert_equal(String(LineErrorKind.MISSING), "missing")
    assert_equal(String(LineErrorKind.MALFORMED), "malformed")
    assert_equal(String(LineErrorKind.BAD_REASON), "bad_reason")
    assert_false(LineErrorKind.MISSING == LineErrorKind.MALFORMED)


def test_line_errors_are_equal_only_in_kind_and_text() raises:
    assert_true(LineError.malformed("x") == LineError.malformed("x"))
    assert_false(LineError.malformed("x") == LineError.bad_reason("x"))
    assert_false(LineError.malformed("x") == LineError.malformed("y"))


def test_reports_differing_in_one_field_are_not_equal() raises:
    assert_true(_full() == _full())
    var other = _full()
    other.class_ = Class.RELEASE
    assert_false(_full() == other)
    other = _full()
    other.reason = None
    assert_false(_full() == other)
    assert_false(other == _full())
    other = _full()
    other.reason = Optional[String]("s")
    assert_false(_full() == other)
    other = _full()
    other.retry_after_secs = None
    assert_false(_full() == other)
    assert_false(other == _full())
    other = _full()
    other.retry_after_secs = Optional[UInt64](UInt64(8))
    assert_false(_full() == other)
    other = _full()
    other.reversible = True
    assert_false(_full() == other)
    other = _full()
    other.reversible_stated = False
    assert_false(_full() == other)
    other = _full()
    other.promotion_pending = False
    assert_false(_full() == other)
    other = _full()
    other.detail = Optional[String]("other")
    assert_false(_full() == other)
    other = _full()
    other.detail = None
    assert_false(_full() == other)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
