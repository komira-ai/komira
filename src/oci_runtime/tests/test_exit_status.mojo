# =============================================================================
# oci_runtime/tests/test_exit_status.mojo — how a `crun` process ended.
# =============================================================================
#
# Holds that a wait status is read as Linux encodes it and as jobscheduler's
# Rust driver reports it (`code_of`): an exit's code (0, 1, 255) as it is; a
# death by signal `n` as `128 + n` (137 for `SIGKILL`, what the
# out-of-memory classification looks for, so a killed `crun` is never an
# exit 0; 143 for `SIGTERM`; a core dump's flag does not change the signal);
# a stop or a continue as neither, 128. Holds too the text each writes.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from oci_runtime import CrunExit


def test_an_exit_is_its_code() raises:
    var codes: List[Int32] = [0, 1, 3, 255]
    for i in range(len(codes)):
        var end = CrunExit.from_wait_status(codes[i] << 8)
        assert_equal(end.code.value(), codes[i])
        assert_false(Bool(end.signal))
        assert_equal(end.shell_code(), codes[i])
        assert_equal(String(end), String("exit ", codes[i]))


def test_a_signal_is_128_plus_its_number() raises:
    var kill = CrunExit.from_wait_status(9)
    assert_false(Bool(kill.code))
    assert_equal(kill.signal.value(), 9)
    assert_equal(kill.shell_code(), 137)
    assert_equal(String(kill), "signal 9")
    assert_equal(CrunExit.from_wait_status(15).shell_code(), 143)
    # SIGSEGV with its core-dump flag (0x80): still signal 11.
    var dumped = CrunExit.from_wait_status(0x80 | 11)
    assert_equal(dumped.signal.value(), 11)
    assert_equal(dumped.shell_code(), 139)
    assert_equal(CrunExit.from_wait_status(64).shell_code(), 192)


def test_a_stop_or_a_continue_is_neither() raises:
    # Stopped by SIGSTOP (19): 0x137f; continued: 0xffff.
    var statuses: List[Int32] = [0x137F, 0xFFFF]
    for i in range(len(statuses)):
        var end = CrunExit.from_wait_status(statuses[i])
        assert_false(Bool(end.code))
        assert_false(Bool(end.signal))
        assert_equal(end.shell_code(), 128)
        assert_equal(String(end), "no exit")


def test_an_end_made_from_its_parts_reads_the_same() raises:
    """A caller whose reaper already split the status (an exit code or a
    signal) makes the same end."""
    var exited = CrunExit(Optional[Int32](2), None)
    assert_equal(exited.shell_code(), 2)
    var signalled = CrunExit(None, Optional[Int32](6))
    assert_equal(signalled.shell_code(), 134)
    assert_true(Bool(signalled.signal))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
