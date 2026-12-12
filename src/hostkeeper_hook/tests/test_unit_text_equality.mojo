# =============================================================================
# hostkeeper_hook tests: the edges of the readers in `unit_text.mojo` (a last
# line with no newline, numbers that are not numbers) and the equality of its
# result types.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from hostkeeper_hook.unit_text import (
    JobState,
    JobStateKind,
    PrintedJob,
    ShownActive,
    ShownRestarts,
    ShownUnit,
    UnitTextError,
    UnitTextErrorKind,
    read_systemctl_show,
)

comptime _RESTARTS_BASE = (
    "LoadState=loaded\nActiveState=active\nSubState=running\nMainPID=7\n"
)


def _some(value: Int) -> Optional[Int]:
    return Optional[Int](value)


def _none() -> Optional[Int]:
    return Optional[Int]()


def _restarts(
    count: Int, result: String, exit_status: Optional[Int]
) -> Optional[ShownRestarts]:
    return Optional[ShownRestarts](
        ShownRestarts(count, String(result), exit_status)
    )


def _no_restarts() -> Optional[ShownRestarts]:
    return Optional[ShownRestarts]()


def _unit(
    active: ShownActive,
    sub: String,
    main_pid: Optional[Int],
    var restarts: Optional[ShownRestarts],
) -> ShownUnit:
    return ShownUnit(active, String(sub), main_pid, restarts^)


def _show_error(text: String) -> String:
    """The message `read_systemctl_show` raises; a marker when it raises
    none."""
    try:
        _ = read_systemctl_show(text)
    except e:
        return e.message
    return String("<read_systemctl_show did not raise>")


def _expect_shown(text: String, want: ShownUnit, label: String) raises:
    var got: ShownUnit
    try:
        got = read_systemctl_show(text)
    except e:
        raise Error("read_systemctl_show raised: " + e.message)
    assert_true(got == want, label + ": " + String(got) + " != " + String(want))


# Holds the reading of the last line of `systemctl show` output that has no
# newline after it (Rust's `str::lines` keeps it).
def test_the_last_line_without_a_newline_is_read() raises:
    _expect_shown(
        "LoadState=loaded\nActiveState=active\nSubState=running\nMainPID=7",
        _unit(ShownActive.ACTIVE, "running", _some(7), _no_restarts()),
        "no final newline",
    )


# A sign with no digit after it, a value past the 32-bit range written with
# more digits than the bound, and one below the lowest status are all not
# numbers (Rust's `parse` of the type refuses each).
def test_numbers_with_no_digits_or_out_of_range_are_not_numbers() raises:
    assert_equal(
        _show_error(
            String(_RESTARTS_BASE) + "NRestarts=1\nExecMainCode=1\n"
            "ExecMainStatus=+\n"
        ),
        'ExecMainStatus "+" is not a number',
    )
    assert_equal(
        _show_error(String(_RESTARTS_BASE) + "NRestarts=4294967297\n"),
        'NRestarts "4294967297" is not a number',
    )
    assert_equal(
        _show_error(
            String(_RESTARTS_BASE) + "NRestarts=1\nExecMainCode=1\n"
            "ExecMainStatus=-2147483649\n"
        ),
        'ExecMainStatus "-2147483649" is not a number',
    )


# Two errors are equal only when kind, message, key and value all agree.
def test_errors_are_equal_only_when_every_part_agrees() raises:
    var base = UnitTextError.bad_value("pid", "x")
    assert_true(base == UnitTextError.bad_value("pid", "x"))
    assert_false(base == UnitTextError.duplicate("pid"))
    assert_false(
        base
        == UnitTextError(
            UnitTextErrorKind.BAD_VALUE, "other", String("pid"), String("x")
        )
    )
    assert_false(base == UnitTextError.bad_value("tid", "x"))
    assert_false(base == UnitTextError.bad_value("pid", "y"))


# Two restarts are equal only when count, result and exit status agree.
def test_restarts_are_equal_only_when_every_part_agrees() raises:
    var base = ShownRestarts(2, String("exit-code"), _some(1))
    assert_true(base == ShownRestarts(2, String("exit-code"), _some(1)))
    assert_false(base == ShownRestarts(3, String("exit-code"), _some(1)))
    assert_false(base == ShownRestarts(2, String("signal"), _some(1)))
    assert_false(base == ShownRestarts(2, String("exit-code"), _some(2)))
    assert_false(base == ShownRestarts(2, String("exit-code"), _none()))
    assert_false(ShownRestarts(2, String("exit-code"), _none()) == base)


# Two shown units are equal only when every part agrees, restarts included.
def test_shown_units_are_equal_only_when_every_part_agrees() raises:
    var base = _unit(
        ShownActive.ACTIVE, "running", _some(7), _restarts(1, "success", _none())
    )
    assert_true(
        base
        == _unit(
            ShownActive.ACTIVE,
            "running",
            _some(7),
            _restarts(1, "success", _none()),
        )
    )
    assert_false(
        base
        == _unit(
            ShownActive.FAILED,
            "running",
            _some(7),
            _restarts(1, "success", _none()),
        )
    )
    assert_false(
        base
        == _unit(
            ShownActive.ACTIVE,
            "dead",
            _some(7),
            _restarts(1, "success", _none()),
        )
    )
    assert_false(
        base
        == _unit(
            ShownActive.ACTIVE,
            "running",
            _some(8),
            _restarts(1, "success", _none()),
        )
    )
    assert_false(
        base
        == _unit(
            ShownActive.ACTIVE,
            "running",
            _none(),
            _restarts(1, "success", _none()),
        )
    )
    assert_false(
        base
        == _unit(
            ShownActive.ACTIVE,
            "running",
            _some(7),
            _restarts(2, "success", _none()),
        )
    )
    assert_false(
        base == _unit(ShownActive.ACTIVE, "running", _some(7), _no_restarts())
    )
    assert_false(
        _unit(ShownActive.ACTIVE, "running", _some(7), _no_restarts()) == base
    )


# Two states are equal only when kind and the word kept for `OTHER` agree.
def test_job_states_are_equal_only_when_kind_and_word_agree() raises:
    var base = JobState(JobStateKind.OTHER, String("a"))
    assert_true(base == JobState(JobStateKind.OTHER, String("a")))
    assert_false(base == JobState(JobStateKind.OTHER, String("b")))
    assert_false(base == JobState(JobStateKind.RUNNING))


# Two printed jobs are equal only when state, pid, exit status, signal and
# runs all agree.
def test_printed_jobs_are_equal_only_when_every_part_agrees() raises:
    var base = PrintedJob(
        JobState(JobStateKind.WAITING), _some(1), _some(2), _some(3), _some(4)
    )
    assert_true(
        base
        == PrintedJob(
            JobState(JobStateKind.WAITING),
            _some(1),
            _some(2),
            _some(3),
            _some(4),
        )
    )
    assert_false(
        base
        == PrintedJob(
            JobState(JobStateKind.RUNNING),
            _some(1),
            _some(2),
            _some(3),
            _some(4),
        )
    )
    assert_false(
        base
        == PrintedJob(
            JobState(JobStateKind.WAITING),
            _some(9),
            _some(2),
            _some(3),
            _some(4),
        )
    )
    assert_false(
        base
        == PrintedJob(
            JobState(JobStateKind.WAITING),
            _some(1),
            _none(),
            _some(3),
            _some(4),
        )
    )
    assert_false(
        base
        == PrintedJob(
            JobState(JobStateKind.WAITING),
            _some(1),
            _some(2),
            _some(9),
            _some(4),
        )
    )
    assert_false(
        base
        == PrintedJob(
            JobState(JobStateKind.WAITING),
            _some(1),
            _some(2),
            _some(3),
            _some(9),
        )
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
