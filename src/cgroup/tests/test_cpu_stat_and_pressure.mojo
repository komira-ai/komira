# =============================================================================
# test_cpu_stat_and_pressure.mojo: the counters of cpu.stat and pressure files
# =============================================================================
#
# Fixtures in the kernel's own text. `cpu.stat` of a cgroup with the `cpu`
# controller (throttling counters and the burst counters this package does
# not read), and of one without it (no throttling lines): a missing counter
# is `None`, not 0, and a counter that is not a number is `None` too. Pressure
# files: `some` and `full` with every average and total, a `cpu.pressure`
# with no `full` line, averages with fewer or more than two decimals, and the
# lines that do not parse.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from cgroup import PressureLine, parse_cpu_stat, parse_pressure

# cpu.stat of a cgroup that enables `cpu`, as a 6.8 kernel writes it.
comptime CPU_STAT_CPU = (
    "usage_usec 9631242\nuser_usec 7036210\nsystem_usec 2595032\n"
    + "core_sched.force_idle_usec 0\nnr_periods 1203\nnr_throttled 17\n"
    + "throttled_usec 401221\nnr_bursts 0\nburst_usec 0\n"
)
# cpu.stat of a cgroup without the `cpu` controller: the core counters only.
comptime CPU_STAT_BARE = "usage_usec 52\nuser_usec 40\nsystem_usec 12\n"
# memory.pressure of a busy cgroup.
comptime MEMORY_PRESSURE = (
    "some avg10=1.23 avg60=0.40 avg300=0.08 total=4120\n"
    + "full avg10=0.50 avg60=0.10 avg300=0.00 total=1501\n"
)


def _shown(v: Optional[UInt64]) -> String:
    if v:
        return String(v.value())
    return "None"


def _line(p: Optional[PressureLine]) -> String:
    """A pressure line as `avg10/avg60/avg300/total`, or `None`."""
    if not p:
        return "None"
    var l = p.value().copy()
    return (
        String(l.avg10_centi)
        + "/"
        + String(l.avg60_centi)
        + "/"
        + String(l.avg300_centi)
        + "/"
        + String(l.total_usec)
    )


def _some(text: String) -> String:
    return _line(parse_pressure(text).some)


def test_cpu_stat_with_the_cpu_controller() raises:
    var s = parse_cpu_stat(CPU_STAT_CPU)
    assert_equal(_shown(s.usage_usec), "9631242")
    assert_equal(_shown(s.user_usec), "7036210")
    assert_equal(_shown(s.system_usec), "2595032")
    assert_equal(_shown(s.nr_periods), "1203")
    assert_equal(_shown(s.nr_throttled), "17")
    assert_equal(_shown(s.throttled_usec), "401221")


def test_cpu_stat_without_it_leaves_throttling_absent() raises:
    var s = parse_cpu_stat(CPU_STAT_BARE)
    assert_equal(_shown(s.usage_usec), "52")
    assert_equal(_shown(s.user_usec), "40")
    assert_equal(_shown(s.system_usec), "12")
    assert_equal(_shown(s.nr_periods), "None", "absent is not zero")
    assert_equal(_shown(s.nr_throttled), "None")
    assert_equal(_shown(s.throttled_usec), "None")


def test_cpu_stat_skips_what_is_not_a_count() raises:
    var s = parse_cpu_stat("usage_usec x\nuser_usec 5 6\nsystem_usec\n\nnr_periods 3")
    assert_equal(_shown(s.usage_usec), "None", "not a number")
    assert_equal(_shown(s.user_usec), "None", "three words")
    assert_equal(_shown(s.system_usec), "None", "no value")
    assert_equal(_shown(s.nr_periods), "3", "no final newline")
    var empty = parse_cpu_stat("")
    assert_equal(_shown(empty.usage_usec), "None")
    assert_equal(_shown(empty.throttled_usec), "None")


def test_pressure_some_and_full() raises:
    var p = parse_pressure(MEMORY_PRESSURE)
    assert_equal(_line(p.some), "123/40/8/4120")
    assert_equal(_line(p.full), "50/10/0/1501")


def test_cpu_pressure_of_an_older_kernel_has_no_full_line() raises:
    var p = parse_pressure("some avg10=0.00 avg60=0.00 avg300=0.00 total=0\n")
    assert_equal(_line(p.some), "0/0/0/0")
    assert_equal(_line(p.full), "None")
    var none = parse_pressure("")
    assert_equal(_line(none.some), "None")
    assert_equal(_line(none.full), "None")


def test_pressure_averages_in_hundredths() raises:
    assert_equal(_some("some avg10=100.00 avg60=5 avg300=0.5 total=1"), "10000/500/50/1")
    assert_equal(
        _some("some avg10=1.239 avg60=2. avg300=0.07 total=2"),
        "123/200/7/2",
        "past two decimals dropped; a bare dot",
    )
    assert_equal(
        _some("some total=3 avg300=0.01 avg60=0.02 avg10=0.03"),
        "3/2/1/3",
        "any order",
    )
    assert_equal(
        _some("some avg10=0.10 avg60=0.20 avg300=0.30 total=4 extra=9\n"),
        "10/20/30/4",
        "an unknown field is skipped",
    )


def test_pressure_lines_that_do_not_parse_are_absent() raises:
    var cases = List[String]()
    cases.append("some avg10=0.00 avg60=0.00 total=1")  # no avg300
    cases.append("some avg10=0.00 avg60=0.00 avg300=0.00")  # no total
    cases.append("some avg60=0.00 avg300=0.00 total=1")  # no avg10
    cases.append("some avg10=0.00 avg300=0.00 total=1")  # no avg60
    cases.append("some avg10=x avg60=0.00 avg300=0.00 total=1")
    cases.append("some avg10=.5 avg60=0.00 avg300=0.00 total=1")
    cases.append("some avg10=0.0x avg60=0.00 avg300=0.00 total=1")
    cases.append("some avg10=1.2.3 avg60=0.00 avg300=0.00 total=1")  # two dots
    cases.append("some avg10=0.00 avg60=0.00 avg300=0.00 total=-1")
    cases.append("some avg10=42949672.00 avg60=0 avg300=0 total=1")
    for i in range(len(cases)):
        assert_equal(_some(cases[i]), "None", cases[i])
    # The largest average that still fits.
    assert_equal(
        _some("some avg10=42949671.99 avg60=0 avg300=0 total=1"),
        "4294967199/0/0/1",
    )


def test_the_first_line_of_each_kind_counts() raises:
    var p = parse_pressure(
        "\nother avg10=1 avg60=1 avg300=1 total=1\n"
        + "full avg10=0.01 avg60=0 avg300=0 total=7\n"
        + "some avg10=x\n"
        + "some avg10=9 avg60=9 avg300=9 total=9\n"
        + "full avg10=8 avg60=8 avg300=8 total=8\n"
    )
    assert_equal(_line(p.some), "None", "the first some line does not parse")
    assert_equal(_line(p.full), "1/0/0/7")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
