# =============================================================================
# fuse/tests/test_kernel_integration.mojo — mounts against the kernel: the
# descriptor a mount hands back, its clones, and the unmount that ends them.
# =============================================================================
#
# An integration target: it opens `/dev/fuse` and mounts, through
# `mount(2)` as root or `fusermount3` as a user. Where it cannot, each test
# prints `skipped:` and why (`/dev/fuse` cannot be opened, `fusermount3` is
# not installed or refuses this user, or the platform is not Linux) and does
# not run; the job's own lack is named, never hidden. The cases follow
# `crates/tsfuse/tests/mount_integration.rs` (SHA-256
# 49c7c89d956091d2f96932eff8ba7eedc16b2d9f2ce2ff06c7efb9968844af92) of
# komira-ai/tierstore. Each test holds that:
#   * a mount hands back a descriptor of its connection: the kernel's INIT is
#     the first frame read on it, and INIT answered, the descriptor clones;
#     the connection is the device number of the mount point;
#   * every clone belongs to that connection: the unmount ends the original
#     and each clone, whose reads then answer 0 (a request someone sent the
#     mount before it was gone is answered ENOSYS on the way);
#   * a `/dev/fuse` descriptor no mount made cannot be cloned: the kernel
#     refuses the ioctl (EINVAL in its source, EPERM on some kernels).
#
# Nothing here waits on a timer: a read is of a frame the kernel has already
# queued (INIT), or follows the lazy unmount, which returns at once; after it
# the reads answer what was still queued (ENOSYS) until the connection has
# ended, at most `_DRAIN_LIMIT` frames. A test that fails between the mount
# and its unmount still unmounts, lazily, as its `_Unmounting` drops.
# =============================================================================

from std.os import makedirs
from std.sys import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from fuse import (
    Errno,
    FuseDevice,
    InitConfig,
    InitOut,
    Mount,
    Mounted,
    MountOptions,
    MountRefusal,
    Mounter,
    Opcode,
    OutHeader,
    parse_operation,
    parse_request,
)
from libc.path_calls import lstat
from runtime_paths import test_tmpdir

# A read of /dev/fuse needs room for the largest request (1 MiB of WRITE
# data and its header); the kernel refuses a smaller buffer.
comptime _READ_BUFFER = (1 << 20) + 4096

# The most frames a drain answers before it says the connection did not end.
comptime _DRAIN_LIMIT = 64


struct _Unmounting(Movable):
    """A mount the test unmounts: by `unmount()`, or lazily when it drops
    without that (a failed assertion), so no failure leaves a mount behind."""

    var _mount: Mount
    var _done: Bool

    def __init__(out self, var mount: Mount):
        self._mount = mount^
        self._done = False

    def unmount(mut self) raises:
        self._done = True
        self._mount.unmount(lazy=True)

    def __del__(deinit self):
        if not self._done:
            try:
                self._mount.unmount(lazy=True)
            except:
                pass


def _drain(device: FuseDevice) raises -> Int:
    """Reads until the connection has ended, answering each request still
    queued with ENOSYS (FORGET, BATCH_FORGET and INTERRUPT take no answer);
    the number of requests read. Raises after `_DRAIN_LIMIT` of them."""
    var buf = List[UInt8](length=_READ_BUFFER, fill=0)
    for count in range(_DRAIN_LIMIT):
        var n = device.read_frame(Span(buf))
        if n == 0:
            return count
        var header = parse_request(Span(buf)[0:n]).header
        var op = Opcode.from_code(header.opcode)
        if not op or not op.value().no_reply():
            device.write_reply(Span(OutHeader.failure(header.unique, Errno(38)).encode()))
    raise Error("the connection did not end after " + String(_DRAIN_LIMIT) + " requests")


def _scratch(name: String) raises -> String:
    var path = test_tmpdir() + "/" + name
    makedirs(path, exist_ok=True)
    return path^


def _options() -> MountOptions:
    """A tree mount a user may make through fusermount3: `allow_other` needs
    `user_allow_other` in the system's FUSE configuration."""
    var o = MountOptions.tree("fuse-test")
    o.allow_other = False
    return o^


def _mount_or_skip(mp: String) raises -> Optional[Mounted]:
    """The mount at `mp`, or None when this job cannot mount, said on
    stdout."""
    comptime if not CompilationTarget.is_linux():
        print("skipped: FUSE mounts are a Linux mechanism")
        return None
    try:
        return Mounter().mount(mp, _options())
    except e:
        if e.refusal == MountRefusal.OPEN:
            print("skipped: /dev/fuse cannot be opened: " + e.message)
            return None
        if e.refusal == MountRefusal.SPAWN:
            print("skipped: fusermount3 cannot be started: " + e.message)
            return None
        if e.refusal == MountRefusal.HELPER:
            print("skipped: fusermount3 refuses this user: " + e.message)
            return None
        raise Error(String(e.refusal) + ": " + e.message)


def _answer_init(device: FuseDevice) raises:
    """Reads INIT, the first frame of a new connection, and answers it."""
    var buf = List[UInt8](length=_READ_BUFFER, fill=0)
    var n = device.read_frame(Span(buf))
    assert_true(n > 0)
    var request = parse_request(Span(buf)[0:n])
    var op = parse_operation(request)
    assert_true(op.opcode == Opcode.INIT)
    var outcome = InitConfig.tree().negotiate(op.init_in())
    assert_true(outcome.accepted())
    var reply = OutHeader.success(request.header.unique, InitOut.SIZE).encode()
    outcome.reply.encode_into(reply)
    device.write_reply(Span(reply))


def test_a_mount_hands_back_its_connection_and_the_unmount_ends_every_clone() raises:
    var mp = _scratch("kernel-mount/mnt")
    var made = _mount_or_skip(mp)
    if not made:
        return
    var mounted = made.take()
    var `guard` = _Unmounting(mounted.mount.copy())
    assert_equal(mounted.mount.mountpoint(), mp)
    _answer_init(mounted.device)
    var a = mounted.device.clone_reader()
    var b = mounted.device.clone_reader()
    assert_true(a.raw() != b.raw())

    `guard`.unmount()
    _ = _drain(mounted.device)
    var buf = List[UInt8](length=_READ_BUFFER, fill=0)
    assert_equal(mounted.device.read_frame(Span(buf)), 0)
    assert_equal(a.read_frame(Span(buf)), 0)
    assert_equal(b.read_frame(Span(buf)), 0)


def test_the_connection_is_the_device_number_of_the_mount_point() raises:
    var mp = _scratch("kernel-connection/mnt")
    var made = _mount_or_skip(mp)
    if not made:
        return
    var mounted = made.take()
    var `guard` = _Unmounting(mounted.mount.copy())
    _answer_init(mounted.device)
    var id = mounted.mount.connection()
    var dev = lstat(mp).value().device
    var major = ((dev >> 8) & 0xFFF) | ((dev >> 32) & ~0xFFF)
    var minor = (dev & 0xFF) | ((dev >> 12) & ~0xFF)
    assert_equal(id.value, UInt32((major << 20) | (minor & 0xFFFFF)))
    `guard`.unmount()
    _ = _drain(mounted.device)


def test_a_device_no_mount_made_cannot_be_cloned() raises:
    comptime if not CompilationTarget.is_linux():
        print("skipped: /dev/fuse is a Linux device")
        return
    var unbound: FuseDevice
    try:
        unbound = FuseDevice.open()
    except e:
        print("skipped: /dev/fuse cannot be opened: " + e.message)
        return
    var errno = Int32(0)
    try:
        _ = unbound.clone_reader()
    except e:
        assert_true(e.refusal == MountRefusal.CLONE)
        errno = e.errno
    assert_true(errno == 1 or errno == 22, String(errno))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
