# =============================================================================
# test_io_error_variants.mojo
# =============================================================================
# The IO-substrate error structs hold the fields they are built with, copies
# are independent of their source, and IoError.unsupported_backend refuses
# with its named error message.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_raises

from async_rt.errors.io_error import (
    AsyncError,
    BroadcastSendError,
    CancelledError,
    ChannelClosed,
    IoError,
    TimeoutError,
    TryRecvError,
    TrySendError,
)


def test_async_error_message_round_trip_and_copy() raises:
    var e = AsyncError(msg=String("double join"))
    var c = e.copy()
    c.msg = String("other")
    assert_equal(e.msg, String("double join"))
    assert_equal(c.msg, String("other"))


def test_io_error_fields() raises:
    var e = IoError(fd=Int32(5), errno=Int32(104), msg=String("reset"))
    assert_equal(Int(e.fd), 5)
    assert_equal(Int(e.errno), 104)
    assert_equal(e.msg, String("reset"))


def test_io_error_copy_is_independent() raises:
    var a = IoError(fd=Int32(1), errno=Int32(2), msg=String("a"))
    var b = a.copy()
    b.fd = Int32(9)
    b.msg = String("b")
    assert_equal(Int(a.fd), 1)
    assert_equal(a.msg, String("a"))
    assert_equal(Int(b.fd), 9)


def test_unsupported_backend_refuses_with_named_message() raises:
    with assert_raises(contains="not implemented"):
        _ = IoError.unsupported_backend(String("kqueue"))


def test_timeout_error_fields() raises:
    var e = TimeoutError(op_id=Int64(12), dur_ns=Int64(2_500_000_000))
    assert_equal(Int(e.op_id), 12)
    assert_equal(Int(e.dur_ns), 2_500_000_000)


def test_cancelled_error_fields() raises:
    var e = CancelledError(op_id=Int64(8), reason=String("shutdown"))
    assert_equal(Int(e.op_id), 8)
    assert_equal(e.reason, String("shutdown"))


def test_channel_closed_message() raises:
    var e = ChannelClosed(msg=String("receiver dropped"))
    assert_equal(e.msg, String("receiver dropped"))


def test_broadcast_send_error_kind() raises:
    var e = BroadcastSendError(kind=UInt8(0))
    assert_equal(Int(e.kind), 0)


def test_try_send_error_kind_and_message() raises:
    var full = TrySendError(kind=UInt8(0), msg=String("full"))
    var closed = TrySendError(kind=UInt8(1), msg=String("closed"))
    assert_equal(Int(full.kind), 0)
    assert_equal(full.msg, String("full"))
    assert_equal(Int(closed.kind), 1)
    assert_equal(closed.msg, String("closed"))


def test_try_recv_error_kind_and_message() raises:
    var empty = TryRecvError(kind=UInt8(0), msg=String("empty"))
    var closed = TryRecvError(kind=UInt8(1), msg=String("closed"))
    assert_equal(Int(empty.kind), 0)
    assert_equal(empty.msg, String("empty"))
    assert_equal(Int(closed.kind), 1)
    assert_equal(closed.msg, String("closed"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
