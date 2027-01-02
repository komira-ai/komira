# =============================================================================
# test_graceful_shutdown_signals.mojo
# =============================================================================
# Behaviour of async_rt.reactor.graceful_shutdown:
#   * running_version returns the given version, and "unknown" for an empty one.
#   * health_body is the JSON object {"status":"ok","version":"<v>"}.
#   * ignore_sigpipe makes a raised SIGPIPE survivable and reports success.
#   * install_sigterm_handler reports success, is idempotent, and afterwards a
#     SIGTERM sets the one-way shutdown flag instead of terminating the process.
# =============================================================================

from std.ffi import external_call
from std.testing import assert_equal, assert_true, assert_false, TestSuite

from async_rt.reactor.graceful_shutdown import (
    health_body,
    ignore_sigpipe,
    install_sigterm_handler,
    running_version,
    shutdown_requested,
)


def test_running_version_passes_through_a_version() raises:
    assert_equal(running_version(String("1.4.2")), String("1.4.2"))


def test_running_version_empty_is_unknown() raises:
    assert_equal(running_version(String("")), String("unknown"))


def test_health_body_carries_version() raises:
    assert_equal(
        health_body(String("1.4.2")),
        String('{"status":"ok","version":"1.4.2"}'),
    )


def test_health_body_empty_version_is_unknown() raises:
    assert_equal(
        health_body(String("")),
        String('{"status":"ok","version":"unknown"}'),
    )


def test_ignore_sigpipe_survives_raised_sigpipe() raises:
    assert_true(ignore_sigpipe())
    assert_true(ignore_sigpipe())  # idempotent
    # SIGPIPE is 13 on Linux and macOS; with SIG_IGN the process lives on.
    var rc = external_call["raise", Int32](Int32(13))
    assert_equal(Int(rc), 0)


def test_sigterm_sets_one_way_shutdown_flag() raises:
    assert_true(install_sigterm_handler())
    assert_true(install_sigterm_handler())  # idempotent
    assert_false(shutdown_requested())
    # SIGTERM is 15 on Linux and macOS; the handler only sets the flag.
    var rc = external_call["raise", Int32](Int32(15))
    assert_equal(Int(rc), 0)
    assert_true(shutdown_requested())
    assert_true(shutdown_requested())  # stays set


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
