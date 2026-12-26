# =============================================================================
# test_unix_socket_listen.mojo
# =============================================================================
#
# `unix_listen`, `unix_connect` and `unix_accept` on socket files in a fresh
# directory (mkdtemp) that each case removes. A socket address holds at most
# 107 path bytes on Linux and 103 on macOS, and a scratch directory's
# absolute path can be longer, so each case enters its directory and names
# its sockets relative to it, then returns to the directory it started in.
#
# The macOS build workers run each test under a sandbox profile that lets a
# process connect to a Unix socket but not bind one: there `bind(2)` of a
# socket path fails with EPERM in every directory. On macOS each case that
# binds first tries one bind in its directory, and when that fails with
# exactly EPERM it returns at once, saying so on standard output. On Linux,
# and on a Mac that allows the bind, every case runs. The refusals that need
# no bind (a missing path, a path too long or empty, accept on a socket that
# does not listen) run everywhere.
#
# Mojo ends a value's life at its last use, and `owner.raw()` is a use that
# returns a plain number, so each case ends with `_ = owner^` for every socket
# whose descriptor it passed: otherwise the socket would be closed before the
# call that takes the number.
# =============================================================================

from std.ffi import ErrNo
from std.os import chdir, remove, rmdir
from std.os.path import exists
from std.pathlib import cwd
from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.errno_text import errno_text
from libc.unix_socket import (
    recv_frame,
    send_frame,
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


def _errno(code: ErrNo) -> Int:
    return Int(code.value)


def _failure_of_listen(path: String) -> String:
    try:
        _ = unix_listen(path)
    except e:
        return String(e)
    return "no error"


def _failure_of_connect(path: String) -> String:
    try:
        _ = unix_connect(path)
    except e:
        return String(e)
    return "no error"


def _bind_is_refused_here(test_name: String) raises -> Bool:
    """True, after saying so on standard output, when this macOS host refuses
    to bind a socket path in the working directory with EPERM (the build
    workers' sandbox). Always False on Linux, and False on macOS for a bind
    that works or fails any other way, so the case runs and its own
    `unix_listen` names that failure."""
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
            _errno(ErrNo.EPERM)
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


def _max_path_bytes() -> Int:
    """The longest path an AF_UNIX address holds (its `sun_path` less the
    NUL)."""
    comptime if CompilationTarget.is_macos():
        return 103
    else:
        return 107


# -----------------------------------------------------------------------------
# Cases
# -----------------------------------------------------------------------------


def test_a_listener_accepts_a_connection_that_passes_a_descriptor() raises:
    var scratch = _Scratch()
    if _bind_is_refused_here(
        "test_a_listener_accepts_a_connection_that_passes_a_descriptor"
    ):
        scratch.leave(List[String]())
        return
    try:
        var listener = unix_listen("s.sock", backlog=4)
        var client = unix_connect("s.sock")
        var server = unix_accept(listener.raw())

        # The client sends one end of a fresh pair over the connection; the
        # server writes into what it received, and the pair's other end
        # reads it.
        var pair = unix_socketpair()
        var hello = List[UInt8]("hi".as_bytes())
        _ = send_frame(client.raw(), Span(hello), Optional(pair.first.raw()))
        var buf = List[UInt8](length=2, fill=0)
        var frame = recv_frame(server.raw(), Span(buf))
        assert_equal(frame.byte_count, 2)
        assert_true(Bool(frame.descriptor))
        var passed = frame.descriptor.take()
        var word = List[UInt8]("ok".as_bytes())
        _ = send_frame(passed.raw(), Span(word))
        var got = recv_frame(pair.second.raw(), Span(buf))
        assert_equal(got.byte_count, 2)
        assert_equal(buf[0], UInt8(ord("o")))
        assert_equal(buf[1], UInt8(ord("k")))
        _ = listener^
        _ = client^
        _ = server^
        _ = passed^
        _ = pair^
    finally:
        scratch.leave(_names("s.sock"))


def test_listening_on_a_path_that_exists_is_eaddrinuse() raises:
    var scratch = _Scratch()
    if _bind_is_refused_here(
        "test_listening_on_a_path_that_exists_is_eaddrinuse"
    ):
        scratch.leave(List[String]())
        return
    try:
        var first = unix_listen("s.sock")
        assert_equal(
            _failure_of_listen("s.sock"),
            "unix_listen('s.sock'): " + errno_text(_errno(ErrNo.EADDRINUSE)),
        )
        assert_true(exists("s.sock"), "the existing socket file stays")
        # The first listener still takes connections.
        var client = unix_connect("s.sock")
        var server = unix_accept(first.raw())
        assert_true(client.is_valid() and server.is_valid())
        _ = first^
    finally:
        scratch.leave(_names("s.sock"))


def test_connecting_to_a_missing_path_is_enoent() raises:
    var scratch = _Scratch()
    try:
        assert_equal(
            _failure_of_connect("none.sock"),
            "unix_connect('none.sock'): " + errno_text(_errno(ErrNo.ENOENT)),
        )
    finally:
        scratch.leave(List[String]())


def test_connecting_to_a_socket_file_nobody_listens_on_is_econnrefused() raises:
    var scratch = _Scratch()
    if _bind_is_refused_here(
        "test_connecting_to_a_socket_file_nobody_listens_on_is_econnrefused"
    ):
        scratch.leave(List[String]())
        return
    try:
        _ = unix_listen("gone.sock")  # closed at once; the file stays
        assert_true(exists("gone.sock"))
        assert_equal(
            _failure_of_connect("gone.sock"),
            "unix_connect('gone.sock'): "
            + errno_text(_errno(ErrNo.ECONNREFUSED)),
        )
    finally:
        scratch.leave(_names("gone.sock"))


def test_the_longest_path_an_address_holds_is_accepted() raises:
    var scratch = _Scratch()
    if _bind_is_refused_here(
        "test_the_longest_path_an_address_holds_is_accepted"
    ):
        scratch.leave(List[String]())
        return
    var longest = String("a") * _max_path_bytes()
    try:
        var listener = unix_listen(longest)
        var client = unix_connect(longest)
        assert_true(listener.is_valid() and client.is_valid())
        assert_true(exists(longest), "the socket file is at the longest path")
    finally:
        scratch.leave(_names(longest))


def test_a_path_one_byte_longer_than_an_address_holds_is_enametoolong() raises:
    var scratch = _Scratch()
    var too_long = String("a") * (_max_path_bytes() + 1)
    try:
        var refused = errno_text(_errno(ErrNo.ENAMETOOLONG))
        assert_equal(
            _failure_of_listen(too_long),
            "unix_listen('" + too_long + "'): " + refused,
        )
        assert_equal(
            _failure_of_connect(too_long),
            "unix_connect('" + too_long + "'): " + refused,
        )
        assert_false(exists(too_long), "nothing was bound at the long path")
    finally:
        scratch.leave(List[String]())


def test_an_empty_path_is_einval() raises:
    var refused = errno_text(_errno(ErrNo.EINVAL))
    assert_equal(_failure_of_listen(""), "unix_listen(''): " + refused)
    assert_equal(_failure_of_connect(""), "unix_connect(''): " + refused)


def test_accept_on_a_socket_that_does_not_listen_is_einval() raises:
    var pair = unix_socketpair()
    var message = String("no error")
    try:
        _ = unix_accept(pair.first.raw())
    except e:
        message = String(e)
    _ = pair^
    assert_equal(
        message,
        "unix_accept: accept(2) failed: " + errno_text(_errno(ErrNo.EINVAL)),
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
