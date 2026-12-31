# =============================================================================
# test_sockets_close_on_exec.mojo
# =============================================================================
#
# Every kind of socket libc makes is close-on-exec, so a program the process
# starts with exec inherits none of them: both ends of a stream and of a
# datagram `unix_socketpair`; a `unix_listen` listener, the `unix_connect`
# client and the connection `unix_accept` takes from it; a `udp_bind` socket;
# and a `unix_datagram_bind` socket. Each case reads FD_CLOEXEC with
# `close_on_exec` (fcntl F_GETFD).
#
# The cases that bind a socket path work in a fresh directory (mkdtemp),
# entered so that the names are short relative paths (an AF_UNIX address
# holds at most 107 path bytes on Linux and 103 on macOS); each removes its
# files and goes back. On a macOS host whose sandbox refuses to bind a Unix
# socket path (EPERM), those cases say so and return; the rest run
# everywhere.
#
# Mojo ends a value's life at its last use, and `owner.raw()` returns a plain
# number, so each case ends the life of the sockets whose numbers it passed
# with `_ = owner^` after the last call that takes them.
# =============================================================================

from std.ffi import ErrNo
from std.os import chdir, remove, rmdir
from std.os.path import exists
from std.pathlib import cwd
from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_true

from libc.errno_text import errno_text
from libc.fd_calls import close_on_exec
from libc.udp_socket import Ipv4Address, UdpEndpoint, udp_bind
from libc.unix_datagram import UnixAddress, unix_datagram_bind
from libc.unix_socket import (
    SocketKind,
    unix_accept,
    unix_connect,
    unix_listen,
    unix_socketpair,
)


# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------


struct _Scratch(Movable):
    """A fresh directory, entered; `leave` removes the named files and the
    directory and goes back to where the case started."""

    var dir: String
    var home: String

    def __init__(out self) raises:
        self.home = String(cwd())
        self.dir = mkdtemp()
        chdir(self.dir)

    def leave(self, names: List[String]) raises:
        for name in names:
            if exists(name):
                remove(name)
        chdir(self.home)
        rmdir(self.dir)


def _names(name: String) -> List[String]:
    var names = List[String]()
    names.append(name)
    return names^


def _bind_is_refused_here(test_name: String) raises -> Bool:
    """True, after saying so on standard output, when this macOS host refuses
    to bind a socket path in the working directory with EPERM (the build
    workers' sandbox). Always False on Linux, and False on macOS for a bind
    that works or fails any other way, so the case runs and its own bind
    names that failure."""
    comptime if CompilationTarget.is_macos():
        var failure = String()
        try:
            var probe = unix_listen("bind_probe.sock")
            _ = probe^
        except e:
            failure = String(e)
        if exists("bind_probe.sock"):
            remove("bind_probe.sock")
        if failure != "unix_listen('bind_probe.sock'): " + errno_text(
            Int(ErrNo.EPERM.value)
        ):
            return False
        print(
            test_name
            + ": skipped on this macOS host, whose sandbox refuses to bind a"
            " Unix socket path (bind(2) fails with EPERM)"
        )
        return True
    else:
        return False


# -----------------------------------------------------------------------------
# Cases
# -----------------------------------------------------------------------------


def test_both_ends_of_a_stream_socket_pair_are_close_on_exec() raises:
    var pair = unix_socketpair(SocketKind.STREAM)
    assert_true(close_on_exec(pair.first.raw()), "first end")
    assert_true(close_on_exec(pair.second.raw()), "second end")
    _ = pair^


def test_both_ends_of_a_datagram_socket_pair_are_close_on_exec() raises:
    var pair = unix_socketpair(SocketKind.DATAGRAM)
    assert_true(close_on_exec(pair.first.raw()), "first end")
    assert_true(close_on_exec(pair.second.raw()), "second end")
    _ = pair^


def test_unix_listener_client_and_accepted_socket_are_close_on_exec() raises:
    var scratch = _Scratch()
    try:
        if _bind_is_refused_here(
            "test_unix_listener_client_and_accepted_socket_are_close_on_exec"
        ):
            return
        var listener = unix_listen("s.sock", backlog=4)
        var client = unix_connect("s.sock")
        var server = unix_accept(listener.raw())
        assert_true(close_on_exec(listener.raw()), "listener")
        assert_true(close_on_exec(client.raw()), "client")
        assert_true(close_on_exec(server.raw()), "accepted socket")
        _ = server^
        _ = client^
        _ = listener^
    finally:
        scratch.leave(_names("s.sock"))


def test_a_udp_socket_is_close_on_exec() raises:
    var fd = udp_bind(UdpEndpoint(Ipv4Address.LOOPBACK, UInt16(0)))
    assert_true(close_on_exec(fd.raw()))
    _ = fd^


def test_a_bound_unix_datagram_socket_is_close_on_exec() raises:
    var scratch = _Scratch()
    try:
        if _bind_is_refused_here(
            "test_a_bound_unix_datagram_socket_is_close_on_exec"
        ):
            return
        var fd = unix_datagram_bind(UnixAddress.path("d.sock"))
        assert_true(close_on_exec(fd.raw()))
        _ = fd^
    finally:
        scratch.leave(_names("d.sock"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
