# =============================================================================
# test_signal_flags.mojo
# =============================================================================
#
# One flag per signal (reactor/graceful_shutdown.mojo over `_posix_shim.c`):
# SIGTERM, SIGINT and SIGHUP each set a flag of their own, and SIGHUP is caught
# only once `install_sighup_handler` has run. `shutdown_requested` keeps its
# meaning: set by SIGTERM or SIGINT, never by SIGHUP.
#
# The flags are the process's own and never clear, so the whole sequence is
# one case, in a test binary of its own: each signal is raised in turn
# (`raise(3)` runs the handler on the calling thread before it returns) and
# after each one every flag is read.
# =============================================================================

from std.ffi import external_call
from std.testing import TestSuite, assert_false, assert_true

from async_rt.reactor.graceful_shutdown import (
    install_sighup_handler,
    install_sigterm_handler,
    shutdown_requested,
    sighup_received,
    sigint_received,
    sigterm_received,
)


# The numbers of <signal.h>, the same on Linux and macOS.
comptime _SIGHUP: Int32 = 1
comptime _SIGINT: Int32 = 2
comptime _SIGTERM: Int32 = 15


def _raise(signal: Int32) raises:
    var rc = external_call["raise", Int32](signal)
    if rc != 0:
        raise Error("raise(" + String(signal) + ") failed: " + String(rc))


def test_sigint_and_sighup_each_set_their_own_flag() raises:
    assert_true(install_sigterm_handler())
    assert_true(install_sighup_handler())
    assert_false(sigterm_received())
    assert_false(sigint_received())
    assert_false(sighup_received())
    assert_false(shutdown_requested())

    _raise(_SIGHUP)
    assert_true(sighup_received())
    assert_false(sigint_received())
    assert_false(sigterm_received())
    assert_false(shutdown_requested())  # a hangup is not a drain

    _raise(_SIGINT)
    assert_true(sigint_received())
    assert_true(sighup_received())
    assert_false(sigterm_received())
    assert_true(shutdown_requested())  # SIGINT still asks for the drain

    _raise(_SIGTERM)
    assert_true(sigterm_received())
    assert_true(sigint_received())
    assert_true(sighup_received())
    assert_true(shutdown_requested())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
