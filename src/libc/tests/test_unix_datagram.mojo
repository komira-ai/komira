# =============================================================================
# test_unix_datagram.mojo
# =============================================================================
#
# `libc.unix_datagram`: one datagram sent to an AF_UNIX datagram socket, as a
# service tells systemd it is ready (`READY=1` to the socket systemd names),
# and the bound socket that receives it.
#
# The cases:
#   * a datagram sent to a path reaches the socket bound there, whole;
#   * a send to a path where nothing is answers ENOENT, and to a file that
#     is no socket ECONNREFUSED on Linux and ENOTSOCK on macOS, each naming
#     the path;
#   * a send to a socket whose queue is full answers EAGAIN at once (the send
#     never waits: a readiness notice must not hang a start);
#   * an empty path (EINVAL), a path too long for an AF_UNIX address
#     (ENAMETOOLONG) and a path holding a NUL byte (EINVAL, before any call)
#     are refused, for a send and for a bind;
#   * a bind to a path that is taken is refused (EADDRINUSE), and the file
#     there is left as it was;
#   * on Linux a datagram sent to an abstract name reaches the socket bound
#     to it, and an empty abstract name is refused (EINVAL); macOS has no
#     abstract names and refuses them (ENOSYS);
#   * an address writes as `'path'` or `'@name'`.
#
# The cases that bind a path work in a fresh directory (mkdtemp), entered so
# that socket names are short relative paths (an AF_UNIX address holds at most
# 107 path bytes on Linux and 103 on macOS); each removes its files and goes
# back. On a macOS host whose sandbox refuses to bind a Unix socket path
# (EPERM), those cases say so and return; the rest run everywhere.
#
# Mojo ends a value's life at its last use, and `owner.raw()` returns a plain
# number, so each case ends the life of the sockets whose numbers it passed
# with `_ = owner^` after the call.
# =============================================================================

from std.ffi import ErrNo
from std.os import chdir, remove, rmdir
from std.os.path import exists
from std.pathlib import cwd
from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.errno_text import _errno_text as _libc_errno_text
from libc.sys_error import Errno, SysError
from libc.unix_datagram import (
    UnixAddress,
    unix_datagram_bind,
    unix_datagram_send,
)
from libc.unix_socket import recv_frame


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


def _bytes(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    for b in text.as_bytes():
        out.append(b)
    return out^


def _text(buf: List[UInt8], count: Int) -> String:
    var out = String()
    for i in range(count):
        out += chr(Int(buf[i]))
    return out^


def _errno_text(name: String, code: ErrNo) -> String:
    """`<NAME> (errno <n>)`, as a `SysError` writes its errno."""
    return name + " (errno " + String(Int(code.value)) + ")"


def _no_error() -> SysError:
    return SysError("no error", Int32(0))


def _send_error(address: UnixAddress, data: Span[UInt8, _]) -> SysError:
    try:
        _ = unix_datagram_send(address, data)
    except e:
        return e.copy()
    return _no_error()


def _bind_error(address: UnixAddress) -> SysError:
    try:
        var fd = unix_datagram_bind(address)
        _ = fd^
    except e:
        return e.copy()
    return _no_error()


def _not_a_socket_errno() -> ErrNo:
    """The errno of a send to a file that is no socket: ECONNREFUSED on Linux
    (nothing is bound there); ENOTSOCK on macOS, whose kernel refuses a path
    that is no socket before it looks for a receiver."""
    comptime if CompilationTarget.is_macos():
        return ErrNo.ENOTSOCK
    else:
        return ErrNo.ECONNREFUSED


def _bind_is_refused_here(test_name: String) raises -> Bool:
    """True, after saying so on standard output, when this macOS host refuses
    to bind a socket path in the working directory with EPERM (the build
    workers' sandbox). Always False on Linux, and False on macOS for a bind
    that works or fails any other way, so the case runs and its own bind
    names that failure."""
    comptime if CompilationTarget.is_macos():
        var refused = _bind_error(UnixAddress.path("bind_probe.sock"))
        if exists("bind_probe.sock"):
            remove("bind_probe.sock")
        if not (refused.code == Int32(ErrNo.EPERM.value)):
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
# Cases: a socket path
# -----------------------------------------------------------------------------


def test_a_datagram_reaches_the_socket_at_its_path() raises:
    """`READY=1` sent to a path arrives whole, as one datagram, at the
    socket bound there; the send answers the bytes it sent."""
    var scratch = _Scratch()
    if _bind_is_refused_here("test_a_datagram_reaches_the_socket_at_its_path"):
        scratch.leave(_names("notify.sock"))
        return
    var receiver = unix_datagram_bind(UnixAddress.path("notify.sock"))
    var ready = _bytes("READY=1")
    var watchdog = _bytes("WATCHDOG=1")
    assert_equal(
        unix_datagram_send(UnixAddress.path("notify.sock"), Span(ready)), 7
    )
    assert_equal(
        unix_datagram_send(UnixAddress.path("notify.sock"), Span(watchdog)), 10
    )
    var buf = List[UInt8](length=64, fill=0)
    var first = recv_frame(receiver.raw(), Span(buf))
    assert_equal(first.byte_count, 7)
    assert_equal(_text(buf, 7), "READY=1")
    var second = recv_frame(receiver.raw(), Span(buf))
    assert_equal(second.byte_count, 10)
    assert_equal(_text(buf, 10), "WATCHDOG=1")
    _ = receiver^
    scratch.leave(_names("notify.sock"))


def test_a_send_to_a_missing_socket_path_answers_enoent() raises:
    """A send to a path where no file is answers ENOENT, naming the call and
    the path: the error a service reports when the socket systemd named is
    gone."""
    var scratch = _Scratch()
    var data = _bytes("READY=1")
    var e = _send_error(UnixAddress.path("missing.sock"), Span(data))
    assert_true(e.errno == Errno.ENOENT)
    assert_equal(
        String(e),
        "unix_datagram_send('missing.sock'): "
        + _errno_text("ENOENT", ErrNo.ENOENT),
    )
    scratch.leave(_names("missing.sock"))


def test_a_send_to_a_file_that_is_no_socket_is_refused() raises:
    """A send to a regular file is refused, naming the path, with the errno
    of the platform (`_not_a_socket_errno`); the file is left as it was."""
    var scratch = _Scratch()
    with open("plain", "w") as f:
        f.write("x")
    var data = _bytes("READY=1")
    var refused = Int32(_not_a_socket_errno().value)
    var e = _send_error(UnixAddress.path("plain"), Span(data))
    assert_true(e.code == refused, String(e))
    assert_equal(
        String(e), "unix_datagram_send('plain'): " + _libc_errno_text(refused)
    )
    with open("plain", "r") as f:
        assert_equal(f.read(), "x")
    scratch.leave(_names("plain"))


def test_a_send_to_a_full_socket_answers_eagain() raises:
    """Datagrams sent to a socket nobody reads fill its queue; the send that
    finds it full answers EAGAIN at once instead of waiting for room. The
    loop is bounded: a queue that never fills fails the case. Linux's; macOS
    answers a full queue with ENOBUFS."""
    var scratch = _Scratch()
    var receiver = unix_datagram_bind(UnixAddress.path("full.sock"))
    var data = _bytes("WATCHDOG=1")
    var sent = 0
    var e = _no_error()
    for _ in range(1_000_000):
        e = _send_error(UnixAddress.path("full.sock"), Span(data))
        if e.code != Int32(0):
            break
        sent += 1
    assert_true(sent > 0)
    assert_true(e.errno == Errno.EAGAIN, String(e))
    assert_equal(
        String(e),
        "unix_datagram_send('full.sock'): " + _errno_text("EAGAIN", ErrNo.EAGAIN),
    )
    _ = receiver^
    scratch.leave(_names("full.sock"))


def test_a_path_that_cannot_be_an_address_is_refused() raises:
    """An empty path is refused with EINVAL and a path of 200 bytes, too
    long for an AF_UNIX address, with ENAMETOOLONG; a path holding a NUL
    byte, which C would read as its end, is refused with EINVAL before any
    call. The same for a bind as for a send."""
    var data = _bytes("READY=1")
    var long = String()
    for _ in range(200):
        long += "s"

    var empty = _send_error(UnixAddress.path(""), Span(data))
    assert_true(empty.errno == Errno.EINVAL)
    assert_equal(
        String(empty),
        "unix_datagram_send(''): " + _errno_text("EINVAL", ErrNo.EINVAL),
    )
    var too_long = _send_error(UnixAddress.path(long), Span(data))
    assert_true(too_long.code == Int32(ErrNo.ENAMETOOLONG.value))
    assert_equal(
        String(too_long),
        "unix_datagram_send('" + long + "'): "
        + _errno_text("ENAMETOOLONG", ErrNo.ENAMETOOLONG),
    )
    var nul = _send_error(UnixAddress.path("a" + chr(0) + "b"), Span(data))
    assert_true(nul.errno == Errno.EINVAL)
    assert_equal(
        String(nul),
        "unix_datagram_send: the path holds a NUL byte: "
        + _errno_text("EINVAL", ErrNo.EINVAL),
    )

    var bind_empty = _bind_error(UnixAddress.path(""))
    assert_equal(
        String(bind_empty),
        "unix_datagram_bind(''): " + _errno_text("EINVAL", ErrNo.EINVAL),
    )
    var bind_long = _bind_error(UnixAddress.path(long))
    assert_equal(
        String(bind_long),
        "unix_datagram_bind('" + long + "'): "
        + _errno_text("ENAMETOOLONG", ErrNo.ENAMETOOLONG),
    )
    var bind_nul = _bind_error(UnixAddress.path("a" + chr(0) + "b"))
    assert_equal(
        String(bind_nul),
        "unix_datagram_bind: the path holds a NUL byte: "
        + _errno_text("EINVAL", ErrNo.EINVAL),
    )


def test_a_bind_to_a_taken_path_is_refused() raises:
    """A bind to a path where a file is already is refused with EADDRINUSE,
    naming the path; the file is never removed."""
    var scratch = _Scratch()
    if _bind_is_refused_here("test_a_bind_to_a_taken_path_is_refused"):
        scratch.leave(_names("taken"))
        return
    with open("taken", "w") as f:
        f.write("mine")
    var e = _bind_error(UnixAddress.path("taken"))
    assert_true(e.code == Int32(ErrNo.EADDRINUSE.value))
    assert_equal(
        String(e),
        "unix_datagram_bind('taken'): "
        + _errno_text("EADDRINUSE", ErrNo.EADDRINUSE),
    )
    with open("taken", "r") as f:
        assert_equal(f.read(), "mine")
    scratch.leave(_names("taken"))


# -----------------------------------------------------------------------------
# Cases: an abstract name
# -----------------------------------------------------------------------------


def test_a_datagram_reaches_the_socket_at_an_abstract_name() raises:
    """On Linux a datagram sent to an abstract name (systemd's `@name`)
    arrives at the socket bound to that name; no file is made. An empty
    abstract name is refused with EINVAL."""
    # Abstract names are shared by every process of the network namespace:
    # the random last name of this case's fresh directory makes one no other
    # run holds, short enough for an address whatever the directory's path.
    var scratch = _Scratch()
    var parts = scratch.dir.split("/")
    var name = "komira-libc-" + String(parts[len(parts) - 1])
    var receiver = unix_datagram_bind(UnixAddress.abstract_name(name))
    var ready = _bytes("READY=1")
    assert_equal(
        unix_datagram_send(UnixAddress.abstract_name(name), Span(ready)), 7
    )
    var buf = List[UInt8](length=16, fill=0)
    assert_equal(recv_frame(receiver.raw(), Span(buf)).byte_count, 7)
    assert_equal(_text(buf, 7), "READY=1")
    assert_false(exists(name))
    _ = receiver^

    var empty = _send_error(UnixAddress.abstract_name(""), Span(ready))
    assert_true(empty.errno == Errno.EINVAL)
    assert_equal(
        String(empty),
        "unix_datagram_send('@'): " + _errno_text("EINVAL", ErrNo.EINVAL),
    )
    scratch.leave(List[String]())


def test_an_abstract_name_is_refused_on_macos() raises:
    """macOS has no abstract socket names: a send to one and a bind to one
    are each refused with ENOSYS, naming the name."""
    var data = _bytes("READY=1")
    var send = _send_error(UnixAddress.abstract_name("n"), Span(data))
    assert_true(send.errno == Errno.ENOSYS)
    assert_equal(
        String(send),
        "unix_datagram_send('@n'): " + _errno_text("ENOSYS", ErrNo.ENOSYS),
    )
    var bind = _bind_error(UnixAddress.abstract_name("n"))
    assert_true(bind.errno == Errno.ENOSYS)
    assert_equal(
        String(bind),
        "unix_datagram_bind('@n'): " + _errno_text("ENOSYS", ErrNo.ENOSYS),
    )


def test_an_address_writes_as_its_path_or_its_name() raises:
    """A path writes quoted, an abstract name quoted after `@`; two
    addresses are equal only with the same name and the same kind."""
    assert_equal(String(UnixAddress.path("run/notify")), "'run/notify'")
    assert_equal(String(UnixAddress.abstract_name("notify")), "'@notify'")
    assert_true(UnixAddress.path("n") == UnixAddress.path("n"))
    assert_false(UnixAddress.path("n") == UnixAddress.abstract_name("n"))
    assert_false(UnixAddress.path("n") == UnixAddress.path("m"))


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_datagram_reaches_the_socket_at_its_path]()
    suite.test[test_a_send_to_a_missing_socket_path_answers_enoent]()
    suite.test[test_a_send_to_a_file_that_is_no_socket_is_refused]()
    suite.test[test_a_path_that_cannot_be_an_address_is_refused]()
    suite.test[test_a_bind_to_a_taken_path_is_refused]()
    suite.test[test_an_address_writes_as_its_path_or_its_name]()
    comptime if CompilationTarget.is_linux():
        suite.test[test_a_send_to_a_full_socket_answers_eagain]()
        suite.test[test_a_datagram_reaches_the_socket_at_an_abstract_name]()
        suite.test[test_an_abstract_name_is_refused_on_macos]()
        print(
            "SKIP test_an_abstract_name_is_refused_on_macos: Linux has"
            " abstract socket names"
        )
        suite.skip[test_an_abstract_name_is_refused_on_macos]()
    else:
        suite.test[test_a_send_to_a_full_socket_answers_eagain]()
        print(
            "SKIP test_a_send_to_a_full_socket_answers_eagain: macOS answers"
            " a full datagram queue with ENOBUFS"
        )
        suite.skip[test_a_send_to_a_full_socket_answers_eagain]()
        suite.test[test_a_datagram_reaches_the_socket_at_an_abstract_name]()
        print(
            "SKIP test_a_datagram_reaches_the_socket_at_an_abstract_name:"
            " macOS has no abstract socket names"
        )
        suite.skip[test_a_datagram_reaches_the_socket_at_an_abstract_name]()
        suite.test[test_an_abstract_name_is_refused_on_macos]()
    suite^.run()
