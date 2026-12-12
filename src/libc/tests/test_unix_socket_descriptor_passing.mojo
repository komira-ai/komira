# =============================================================================
# test_unix_socket_descriptor_passing.mojo
# =============================================================================
#
# `libc.unix_socket` over a socketpair: a descriptor sent with a frame
# arrives as a new descriptor for the same open file, a frame sent with no
# descriptor arrives with none, and each refusal names its cause.
#
# Every case works on real sockets and, where a file is needed, on a file in
# its own fresh directory (mkdtemp), which it removes.
#
# Mojo ends a value's life at its last use, and `owner.raw()` is a use that
# returns a plain number: a socket pair or file whose last use is `.raw()`
# would be closed before the call that takes the number. So each case ends
# with `_ = owner^` for every owner whose descriptor it passed.
# =============================================================================

from std.ffi import ErrNo, external_call
from std.io import RawFileDescriptor
from std.os import remove, rmdir
from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.errno_text import errno_text
from libc.owned_fd import OwnedFd
from libc.unix_socket import (
    SocketKind,
    recv_frame,
    send_frame,
    unix_socketpair,
)


# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------


def _bytes(text: String) -> List[UInt8]:
    return List[UInt8](text.as_bytes())


def _text(bytes: List[UInt8], count: Int) -> String:
    var out = String()
    for i in range(count):
        out += chr(Int(bytes[i]))
    return out^


def _raw(handle: FileHandle) -> Int32:
    return Int32(RawFileDescriptor(handle).value)


def _read_text(fd: Int32, count: Int) raises -> String:
    """Read up to `count` bytes at `fd`'s own offset (which this advances)."""
    var buf = List[UInt8](length=count, fill=0)
    var reader = RawFileDescriptor(fd)
    var n = reader.read_bytes(Span(buf))
    return _text(buf, n)


def _failure_of_send(
    sock: Int32, data: List[UInt8], descriptor: Optional[Int32]
) -> String:
    try:
        _ = send_frame(sock, Span(data), descriptor)
    except e:
        return String(e)
    return "no error"


def _failure_of_recv(sock: Int32, size: Int) -> String:
    var buf = List[UInt8](length=size, fill=0)
    try:
        _ = recv_frame(sock, Span(buf))
    except e:
        return String(e)
    return "no error"


def _one_end_with_its_peer_closed(keep_second: Bool) raises -> OwnedFd:
    """One end of a fresh stream pair whose other end is closed: the end is
    duplicated, then the pair (both of its descriptors) is dropped."""
    var pair = unix_socketpair()
    var end = pair.second.raw() if keep_second else pair.first.raw()
    var kept = external_call["dup", Int32](end)
    _ = pair^
    if kept < 0:
        raise Error("dup(2) failed")
    return OwnedFd(kept)


def _errno(code: ErrNo) -> Int:
    return Int(code.value)


# -----------------------------------------------------------------------------
# The descriptor and the frame
# -----------------------------------------------------------------------------


def test_a_descriptor_sent_over_a_socketpair_reads_the_same_file() raises:
    var dir = mkdtemp()
    var path = dir + "/data.txt"
    with open(path, "w") as f:
        f.write("hello, world")
    try:
        var original = open(path, "r")
        var pair = unix_socketpair()
        var payload = _bytes("F")
        assert_equal(
            send_frame(pair.first.raw(), Span(payload), Optional(_raw(original))),
            1,
        )

        var buf = List[UInt8](length=1, fill=0)
        var frame = recv_frame(pair.second.raw(), Span(buf))
        assert_equal(frame.byte_count, 1)
        assert_equal(_text(buf, 1), "F")
        assert_true(Bool(frame.descriptor), "the frame carried a descriptor")
        var received = frame.descriptor.take()
        assert_true(
            received.raw() != _raw(original),
            "the receiver gets a descriptor of its own",
        )

        # The same open file, not a copy and not a re-open: the two share
        # one file offset, so a read through one moves the other on.
        assert_equal(_read_text(received.raw(), 5), "hello")
        assert_equal(_read_text(_raw(original), 7), ", world")
        assert_equal(_read_text(received.raw(), 7), "", "both at the end")
        _ = received^
        _ = original^
        _ = pair^
    finally:
        remove(path)
        rmdir(dir)


def test_a_frame_with_no_descriptor_gets_none() raises:
    var dir = mkdtemp()
    var path = dir + "/data.txt"
    with open(path, "w") as f:
        f.write("x")
    try:
        var file = open(path, "r")
        var pair = unix_socketpair()
        var plain = _bytes("ab")
        var carrying = _bytes("cde")
        var after = _bytes("fg")
        _ = send_frame(pair.first.raw(), Span(plain))
        _ = send_frame(pair.first.raw(), Span(carrying), Optional(_raw(file)))
        _ = send_frame(pair.first.raw(), Span(after), None)

        # A stream has no frame boundaries: each frame is read with a buffer
        # of exactly its length, as a length-prefixed protocol reads it.
        var two = List[UInt8](length=2, fill=0)
        var three = List[UInt8](length=3, fill=0)
        var first = recv_frame(pair.second.raw(), Span(two))
        assert_equal(first.byte_count, 2)
        assert_equal(_text(two, 2), "ab")
        assert_false(Bool(first.descriptor), "a frame sent with none gets none")

        var second = recv_frame(pair.second.raw(), Span(three))
        assert_equal(second.byte_count, 3)
        assert_equal(_text(three, 3), "cde")
        assert_true(Bool(second.descriptor), "the frame sent with one gets it")

        var third = recv_frame(pair.second.raw(), Span(two))
        assert_equal(third.byte_count, 2)
        assert_equal(_text(two, 2), "fg")
        assert_false(
            Bool(third.descriptor),
            "the frame after a descriptor's frame gets none",
        )
        _ = file^
        _ = pair^
    finally:
        remove(path)
        rmdir(dir)


def test_a_datagram_pair_keeps_each_frame_and_its_descriptor() raises:
    var pair = unix_socketpair(SocketKind.DATAGRAM)
    var other = unix_socketpair()
    var short = _bytes("one")
    var long = _bytes("three")
    _ = send_frame(pair.first.raw(), Span(short))
    _ = send_frame(pair.first.raw(), Span(long), Optional(other.first.raw()))

    # A buffer larger than both frames: a datagram never joins the next one.
    var buf = List[UInt8](length=64, fill=0)
    var first = recv_frame(pair.second.raw(), Span(buf))
    assert_equal(first.byte_count, 3)
    assert_equal(_text(buf, 3), "one")
    assert_false(Bool(first.descriptor))

    var second = recv_frame(pair.second.raw(), Span(buf))
    assert_equal(second.byte_count, 5)
    assert_equal(_text(buf, 5), "three")
    assert_true(Bool(second.descriptor))

    # The received descriptor is the socket that was sent: a frame written
    # into it arrives at that socket's peer.
    var sock = second.descriptor.take()
    var ping = _bytes("ping")
    _ = send_frame(sock.raw(), Span(ping))
    var got = recv_frame(other.second.raw(), Span(buf))
    assert_equal(got.byte_count, 4)
    assert_equal(_text(buf, 4), "ping")
    _ = sock^
    _ = pair^
    _ = other^


def test_a_non_blocking_send_past_the_buffer_returns_the_count_sent() raises:
    var pair = unix_socketpair()
    var carried = unix_socketpair()
    assert_equal(
        external_call["komira_fcntl_set_nonblock", Int32](pair.first.raw()), 0
    )
    var big = List[UInt8](length=8 * 1024 * 1024, fill=7)
    var sent = send_frame(pair.first.raw(), Span(big), Optional(carried.first.raw()))
    assert_true(sent > 0, "some bytes fit")
    assert_true(sent < len(big), "not all of 8 MiB fit: " + String(sent))

    assert_equal(
        _failure_of_send(pair.first.raw(), big, None),
        "send_frame: sendmsg(2) failed: " + errno_text(_errno(ErrNo.EAGAIN)),
        "a full non-blocking socket answers EAGAIN",
    )

    # The descriptor travels with the first byte.
    var buf = List[UInt8](length=4096, fill=0)
    var frame = recv_frame(pair.second.raw(), Span(buf))
    assert_true(frame.byte_count > 0)
    assert_true(Bool(frame.descriptor), "the first bytes carry the descriptor")
    _ = pair^
    _ = carried^


# -----------------------------------------------------------------------------
# End of stream, and refusals
# -----------------------------------------------------------------------------


def test_a_closed_peer_reads_as_end_of_stream_with_no_descriptor() raises:
    var reader = _one_end_with_its_peer_closed(keep_second=True)
    var buf = List[UInt8](length=8, fill=0)
    var frame = recv_frame(reader.raw(), Span(buf))
    assert_equal(frame.byte_count, 0)
    assert_false(Bool(frame.descriptor))
    _ = reader^


def test_a_send_to_a_closed_peer_is_epipe_and_no_signal() raises:
    var writer = _one_end_with_its_peer_closed(keep_second=False)
    # A SIGPIPE would end this process here, and the test with it.
    assert_equal(
        _failure_of_send(writer.raw(), _bytes("lost"), None),
        "send_frame: sendmsg(2) failed: " + errno_text(_errno(ErrNo.EPIPE)),
    )
    _ = writer^


def test_a_descriptor_with_no_bytes_is_refused() raises:
    var pair = unix_socketpair()
    assert_equal(
        _failure_of_send(
            pair.first.raw(), List[UInt8](), Optional(pair.second.raw())
        ),
        "send_frame: a descriptor needs at least one byte to travel with",
    )
    _ = pair^


def test_a_negative_descriptor_is_refused() raises:
    var pair = unix_socketpair()
    assert_equal(
        _failure_of_send(pair.first.raw(), _bytes("x"), Optional(Int32(-1))),
        "send_frame: descriptor -1 is not a descriptor; send no descriptor"
        " instead",
    )
    _ = pair^


def test_a_descriptor_that_is_not_open_is_ebadf() raises:
    var pair = unix_socketpair()
    # Far above any descriptor limit, so never open.
    assert_equal(
        _failure_of_send(
            pair.first.raw(), _bytes("x"), Optional(Int32(1 << 30))
        ),
        "send_frame: sendmsg(2) failed: " + errno_text(_errno(ErrNo.EBADF)),
    )
    _ = pair^


def test_an_empty_receive_buffer_is_refused() raises:
    var pair = unix_socketpair()
    assert_equal(
        _failure_of_recv(pair.second.raw(), 0),
        "recv_frame: the buffer is empty",
    )
    _ = pair^


def test_a_receive_on_a_file_is_enotsock() raises:
    var dir = mkdtemp()
    var path = dir + "/data.txt"
    with open(path, "w") as f:
        f.write("x")
    try:
        var file = open(path, "r")
        assert_equal(
            _failure_of_recv(_raw(file), 8),
            "recv_frame: recvmsg(2) failed: "
            + errno_text(_errno(ErrNo.ENOTSOCK)),
        )
        _ = file^
    finally:
        remove(path)
        rmdir(dir)


def _rlimit_nofile() -> Int32:
    """RLIMIT_NOFILE: 8 on macOS (where 7 is RLIMIT_NPROC), 7 on Linux."""
    comptime if CompilationTarget.is_macos():
        return Int32(8)
    else:
        return Int32(7)


def test_out_of_descriptors_is_emfile() raises:
    # `struct rlimit` is two 64-bit values (soft, hard) on Linux and macOS.
    var limits = Array[UInt64, 2](fill=UInt64(0))
    # SAFETY: `limits` is a local that outlives the call; getrlimit(2) writes
    # its two values and keeps no pointer.
    assert_equal(
        external_call["getrlimit", Int32](_rlimit_nofile(), limits.unsafe_ptr()), 0
    )
    var none = Array[UInt64, 2](fill=UInt64(0))
    none[1] = limits[1]
    # SAFETY: `none` is a local that outlives the call; setrlimit(2) reads it.
    assert_equal(
        external_call["setrlimit", Int32](_rlimit_nofile(), none.unsafe_ptr()), 0
    )
    var message = String("no error")
    try:
        _ = unix_socketpair()
    except e:
        message = String(e)
    # SAFETY: as above; this puts the soft limit back.
    _ = external_call["setrlimit", Int32](_rlimit_nofile(), limits.unsafe_ptr())
    assert_equal(
        message,
        "unix_socketpair: socketpair(2) failed: "
        + errno_text(_errno(ErrNo.EMFILE)),
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
