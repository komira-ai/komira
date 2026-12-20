# =============================================================================
# fuse/tests/test_device.mojo — a `/dev/fuse` descriptor without the device:
# the open, the clone and one read and one write, on descriptors any job has.
# =============================================================================
#
# The cases follow `crates/tsfuse/src/dev.rs` (SHA-256
# a8c2882f6544d6f3ed00560a0aa190cae2247324feb0654b39e749f323153e59) of
# komira-ai/tierstore, which, like these, stands a datagram socket pair in for
# the device: like `/dev/fuse` it gives one message per read and takes one per
# write. The kernel's own answers are in test_kernel_integration.mojo. Each
# test holds that:
#   * a device path that is missing, or a folder, is refused `OPEN` with the
#     path and the errno's name;
#   * a clone opens the device path first, so a missing path is refused
#     `OPEN` before the ioctl; the ioctl on a descriptor that is not a FUSE
#     device is refused `CLONE`, naming the descriptor it was asked to clone;
#   * `read_frame` takes exactly one message, whole; `write_reply` sends its
#     bytes as one message; a read answers 0 once the other end is gone (a
#     stream pair: a datagram pair's read would wait);
#   * a read or a write that fails is refused `READ` or `WRITE` with the
#     errno's name.
# =============================================================================

from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_true

from fuse import FuseDevice, MountRefusal
from libc.owned_fd import OwnedFd
from libc.unix_socket import SocketKind, recv_frame, send_frame, unix_socketpair
from runtime_paths import test_tmpdir


def _scratch(name: String) raises -> String:
    var path = test_tmpdir() + "/" + name
    makedirs(path, exist_ok=True)
    return path^


def _own(fd: Int32) raises -> OwnedFd:
    """A descriptor of the open file `fd` that the caller owns alone: `fd`
    passed over a socket pair (SCM_RIGHTS), so `fd`'s own owner can drop it.
    `fd`'s owner must stay alive until this returns."""
    var carrier = unix_socketpair(SocketKind.DATAGRAM)
    var one: List[UInt8] = [0]
    _ = send_frame(carrier.first.raw(), Span(one), fd)
    var buf = List[UInt8](length=1, fill=0)
    var got = recv_frame(carrier.second.raw(), Span(buf))
    _ = carrier^  # open until the descriptor has come through
    return got.descriptor.take()


def test_a_missing_device_is_refused_open() raises:
    var path = _scratch("device-missing") + "/absent/fuse"
    var got = String()
    try:
        _ = FuseDevice.open(path)
    except e:
        assert_true(e.refusal == MountRefusal.OPEN)
        assert_equal(e.errno, 2)
        got = e.message
    assert_equal(got, "opening " + path + " failed: ENOENT (errno 2)")


def test_a_folder_is_not_a_device() raises:
    var path = _scratch("device-folder")
    var got = String()
    try:
        _ = FuseDevice.open(path)
    except e:
        assert_true(e.refusal == MountRefusal.OPEN)
        got = e.message
    assert_equal(got, "opening " + path + " failed: EISDIR (errno 21)")


def test_a_clone_opens_the_device_before_the_ioctl() raises:
    var pair = unix_socketpair(SocketKind.DATAGRAM)
    var dev = FuseDevice.from_fd(_own(pair.first.raw()))
    _ = pair^
    var path = _scratch("clone-missing") + "/absent/fuse"
    var refusal = String()
    try:
        _ = dev.clone_reader(path)
    except e:
        refusal = String(e.refusal)
    assert_equal(refusal, "OPEN")


def test_a_descriptor_that_is_not_a_fuse_device_cannot_be_cloned() raises:
    var dir = _scratch("clone-file")
    var file = dir + "/not-a-device"
    with open(file, "w") as f:
        f.write("x")
    var source = FuseDevice.open(file)
    var got = String()
    try:
        _ = source.clone_reader(file)
    except e:
        assert_true(e.refusal == MountRefusal.CLONE)
        assert_true(e.errno > 0)
        got = e.message
    assert_true(
        got.startswith("cloning FUSE descriptor " + String(source.raw()) + " failed: "),
        got,
    )


def test_one_read_takes_one_message_and_a_reply_is_one_message() raises:
    var pair = unix_socketpair(SocketKind.DATAGRAM)
    var kernel = pair.second.raw()
    var dev = FuseDevice.from_fd(_own(pair.first.raw()))
    var first: List[UInt8] = [1, 2, 3, 4, 5]
    var second: List[UInt8] = [9, 8]
    _ = send_frame(kernel, Span(first))
    _ = send_frame(kernel, Span(second))
    var buf = List[UInt8](length=64, fill=0)
    assert_equal(dev.read_frame(Span(buf)), 5)
    assert_equal(buf[4], 5)
    assert_equal(dev.read_frame(Span(buf)), 2)
    assert_equal(buf[0], 9)

    var reply: List[UInt8] = [7, 7, 7]
    dev.write_reply(Span(reply))
    var back = List[UInt8](length=64, fill=0)
    assert_equal(recv_frame(kernel, Span(back)).byte_count, 3)
    assert_equal(back[2], 7)
    _ = pair^  # `kernel` is its second end


def test_a_read_answers_0_once_the_other_end_is_gone() raises:
    # A stream pair: its read answers 0 once the peer closed, as a read of a
    # connection the kernel ended does. (A datagram pair would wait.)
    var pair = unix_socketpair(SocketKind.STREAM)
    var dev = FuseDevice.from_fd(_own(pair.first.raw()))
    _ = pair^  # both ends of the pair close; `dev` holds the only other
    var buf = List[UInt8](length=8, fill=0)
    assert_equal(dev.read_frame(Span(buf)), 0)


def test_a_read_or_a_write_that_fails_is_refused() raises:
    var dev = FuseDevice.from_fd(OwnedFd(-1))
    var buf = List[UInt8](length=8, fill=0)
    var read = String()
    try:
        _ = dev.read_frame(Span(buf))
    except e:
        assert_true(e.refusal == MountRefusal.READ)
        read = e.message
    assert_equal(read, "reading the FUSE device failed: EBADF (errno 9)")
    var write = String()
    try:
        dev.write_reply(Span(buf))
    except e:
        assert_true(e.refusal == MountRefusal.WRITE)
        assert_equal(e.errno, 9)
        write = e.message
    assert_equal(write, "writing a FUSE reply of 8 bytes failed: EBADF (errno 9)")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
