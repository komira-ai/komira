# The connect errnos of reactor/socket_io.mojo, read by the values of the
# platform the test is built for (over reactor/_posix_shim.c's <errno.h>):
#
#   errno_is_connection_refused  ECONNREFUSED: Linux 111, macOS 61;
#   errno_is_connected           EISCONN:      Linux 106, macOS 56;
#   errno_is_already_connecting  EALREADY:     Linux 114, macOS 37.
#
# Each recognises its own value and no other: not the other platform's value
# for the same errno, not the other two errnos, and not 0 (no error). The
# test runs on linux x86_64 in the pull request's check and on darwin-arm64
# in release-macos.yml's build of //release:darwin_src_libs, so each
# platform's row is held where it applies.

from std.sys.info import CompilationTarget
from std.testing import assert_equal

from async_rt.reactor.socket_io import (
    errno_is_already_connecting,
    errno_is_connected,
    errno_is_connection_refused,
)


def _which(err: Int32) -> String:
    """The predicates that recognise `err`, in a fixed order, comma-joined."""
    var out = String("")
    if errno_is_connection_refused(err):
        out += "refused,"
    if errno_is_connected(err):
        out += "connected,"
    if errno_is_already_connecting(err):
        out += "already,"
    return out


def test_this_platforms_values() raises:
    comptime if CompilationTarget.is_macos():
        assert_equal(_which(Int32(61)), "refused,")
        assert_equal(_which(Int32(56)), "connected,")
        assert_equal(_which(Int32(37)), "already,")
    else:
        assert_equal(_which(Int32(111)), "refused,")
        assert_equal(_which(Int32(106)), "connected,")
        assert_equal(_which(Int32(114)), "already,")


def test_other_platforms_values() raises:
    comptime if CompilationTarget.is_macos():
        assert_equal(_which(Int32(111)), "")
        assert_equal(_which(Int32(106)), "")
        assert_equal(_which(Int32(114)), "")
    else:
        assert_equal(_which(Int32(61)), "")
        assert_equal(_which(Int32(56)), "")
        assert_equal(_which(Int32(37)), "")


def test_no_error() raises:
    assert_equal(_which(Int32(0)), "")


def main() raises:
    test_this_platforms_values()
    test_other_platforms_values()
    test_no_error()
    print("PASS async_rt test_connect_errno_per_os")
