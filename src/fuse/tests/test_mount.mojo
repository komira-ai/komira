# =============================================================================
# fuse/tests/test_mount.mojo — what a mount, an unmount and an abort refuse,
# without `/dev/fuse` and without running any program.
# =============================================================================
#
# The cases follow `crates/tsfuse/tests/mount_integration.rs` (SHA-256
# 49c7c89d956091d2f96932eff8ba7eedc16b2d9f2ce2ff06c7efb9968844af92) and the
# unit tests of `crates/tsfuse/src/mount.rs` (SHA-256
# 8652ee1f6e44f685f006f1eebcfff60baaf6289b1ba1eb70197aa5c6123a95c3) of
# komira-ai/tierstore. Every device and helper path below is in the test's
# scratch folder and does not exist, so a test passes only if the refusal
# comes before the device is opened or the helper started. Each test holds
# that:
#   * a mount on a missing folder is refused `MOUNTPOINT_MISSING` by
#     `mount`, `mount_syscall` and `mount_fusermount`, and one on a file
#     `MOUNTPOINT_NOT_DIRECTORY`, before the device or the helper;
#   * invalid options are refused `INVALID_OPTION` before the mount point is
#     looked at;
#   * a device that cannot be opened fails `mount_syscall` and `mount` with
#     `OPEN`: `mount` does not fall back to the helper for it;
#   * a helper that cannot be started is refused `SPAWN`, naming it;
#   * the connection of a mount point is the kernel's device number of it
#     (`MKDEV`: 12 bits of major above 20 of minor); a missing one is refused
#     `CONNECTION`, and `abort` reads it first;
#   * `abort` writes `1` to `<connections>/<id>/abort`, and a missing file is
#     refused `ABORT`, naming it;
#   * `umount2(2)` of a folder that is not a mount point is refused `UNMOUNT`,
#     lazy or not, naming the folder;
#   * `mount` turns to the helper exactly when `mount(2)` answered EPERM:
#     another errno is refused `SYSCALL` and no helper runs, and 0 is a mount
#     made by `SYSCALL` holding the descriptor `mount(2)` was given;
#   * a helper run is a mount by `FUSERMOUNT` holding the descriptor the
#     helper passed when it exited 0; it is refused `NO_DESCRIPTOR` when it
#     passed none, `HELPER` with its status (and its stderr, when it wrote
#     any) when it exited non-zero, and `SPAWN` or `SOCKET` when the run
#     failed;
#   * every refusal and method writes its name; an adopted mount keeps its
#     folder and method.
# =============================================================================

from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_true

from fuse import (
    ConnectionId,
    FuseDevice,
    Mount,
    MountMethod,
    MountOptions,
    MountRefusal,
    Mounter,
)
from fuse._sys import _HelperRun
from fuse.mount import _Syscall
from libc.owned_fd import OwnedFd
from libc.path_calls import lstat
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


def _absent_tools(dir: String) -> Mounter:
    """A mounter whose device and helper are missing paths in `dir`."""
    return Mounter(
        device=dir + "/absent/fuse",
        fusermount=dir + "/absent/fusermount3",
        connections=dir + "/connections",
    )


def _options() -> MountOptions:
    var o = MountOptions.tree("fuse-test")
    o.allow_other = False
    return o^


def _refusal(name: String, mounter: Mounter, mp: String, options: MountOptions, how: Int) -> String:
    """`<REFUSAL>: <message>` of mount (`how` 0), mount_syscall (1) or
    mount_fusermount (2); empty if nothing was raised."""
    try:
        if how == 0:
            _ = mounter.mount(mp, options)
        elif how == 1:
            _ = mounter.mount_syscall(mp, options)
        else:
            _ = mounter.mount_fusermount(mp, options)
    except e:
        return String(e.refusal) + ": " + e.message
    return "nothing raised by " + name


def test_a_mount_on_a_missing_folder_is_refused() raises:
    var dir = _scratch("mount-missing")
    var mp = dir + "/absent"
    var tools = _absent_tools(dir)
    for how in range(3):
        assert_equal(
            _refusal("a mount", tools, mp, _options(), how),
            "MOUNTPOINT_MISSING: the mount point " + mp + " does not exist",
        )


def test_a_mount_on_a_file_is_refused() raises:
    var dir = _scratch("mount-file")
    var mp = dir + "/file"
    with open(mp, "w") as f:
        f.write("x")
    var tools = _absent_tools(dir)
    for how in range(3):
        assert_equal(
            _refusal("a mount", tools, mp, _options(), how),
            "MOUNTPOINT_NOT_DIRECTORY: the mount point " + mp + " is not a folder",
        )


def test_invalid_options_are_refused_before_the_mount_point_is_looked_at() raises:
    var dir = _scratch("mount-badopt")
    var bad = _options()
    bad.fsname = "a,b"
    var tools = _absent_tools(dir)
    for how in range(3):
        assert_true(
            _refusal("a mount", tools, dir + "/absent", bad, how).startswith(
                "INVALID_OPTION: mount option fsname="
            )
        )


def test_a_device_that_cannot_be_opened_fails_the_mount_without_the_helper() raises:
    var dir = _scratch("mount-nodev")
    var mp = _scratch("mount-nodev/mnt")
    var tools = _absent_tools(dir)
    var want = "OPEN: opening " + dir + "/absent/fuse failed: ENOENT (errno 2)"
    assert_equal(_refusal("mount_syscall", tools, mp, _options(), 1), want)
    assert_equal(_refusal("mount", tools, mp, _options(), 0), want)


def test_a_helper_that_cannot_be_started_is_refused_spawn() raises:
    var dir = _scratch("mount-nohelper")
    var mp = _scratch("mount-nohelper/mnt")
    var tools = _absent_tools(dir)
    assert_equal(
        _refusal("mount_fusermount", tools, mp, _options(), 2),
        "SPAWN: starting " + dir + "/absent/fusermount3 failed: ENOENT (errno 2)",
    )
    var unmount = String()
    try:
        Mount.adopt(mp, MountMethod.FUSERMOUNT, tools).unmount(lazy=True)
    except e:
        assert_true(e.refusal == MountRefusal.SPAWN)
        assert_equal(e.errno, 2)
        unmount = e.message
    assert_equal(
        unmount, "starting " + dir + "/absent/fusermount3 failed: ENOENT (errno 2)"
    )


def _mkdev(st_dev: Int) -> UInt32:
    """The kernel's device number of glibc's `st_dev`."""
    var major = ((st_dev >> 8) & 0xFFF) | ((st_dev >> 32) & ~0xFFF)
    var minor = (st_dev & 0xFF) | ((st_dev >> 12) & ~0xFF)
    return UInt32((major << 20) | (minor & 0xFFFFF))


def test_abort_writes_the_abort_file_of_the_mounts_connection() raises:
    var dir = _scratch("mount-abort")
    var mp = _scratch("mount-abort/mnt")
    var tools = _absent_tools(dir)
    var mount = Mount.adopt(mp, MountMethod.SYSCALL, tools)
    var id = mount.connection()
    assert_equal(id.value, _mkdev(lstat(mp).value().device))
    var abort = dir + "/connections/" + String(id) + "/abort"

    var missing = String()
    try:
        mount.abort()
    except e:
        assert_true(e.refusal == MountRefusal.ABORT)
        assert_equal(e.errno, 2)
        missing = e.message
    assert_equal(
        missing,
        "aborting the FUSE connection through " + abort + " failed: ENOENT (errno 2)",
    )

    makedirs(dir + "/connections/" + String(id), exist_ok=True)
    with open(abort, "w") as f:
        f.write("")
    mount.abort()
    with open(abort, "r") as f:
        assert_equal(f.read(), "1")


def test_the_connection_of_a_missing_mount_point_is_refused() raises:
    var dir = _scratch("mount-noconn")
    var mp = dir + "/absent"
    var mount = Mount.adopt(mp, MountMethod.FUSERMOUNT, _absent_tools(dir))
    var got = String()
    try:
        _ = mount.connection()
    except e:
        assert_true(e.refusal == MountRefusal.CONNECTION)
        got = e.message
    assert_equal(
        got, "reading the connection of " + mp + " failed: ENOENT (errno 2)"
    )
    var refusal = String()
    try:
        mount.abort()
    except e:
        refusal = String(e.refusal)
    assert_equal(refusal, "CONNECTION")


def test_unmounting_a_folder_that_is_not_mounted_is_refused() raises:
    var dir = _scratch("mount-notmounted")
    var mp = _scratch("mount-notmounted/mnt")
    var tools = _absent_tools(dir)
    for lazy in range(2):
        var got = String()
        try:
            Mount.adopt(mp, MountMethod.SYSCALL, tools).unmount(lazy=lazy == 1)
        except e:
            assert_true(e.refusal == MountRefusal.UNMOUNT)
            # EPERM for a user without CAP_SYS_ADMIN, EINVAL for root.
            assert_true(e.errno == 1 or e.errno == 22, String(e.errno))
            got = e.message
        assert_true(got.startswith("unmounting " + mp + " failed: E"), got)


def _a_device() raises -> FuseDevice:
    """A descriptor standing in for the device: one end of a socket pair
    (the other end closes)."""
    var pair = unix_socketpair(SocketKind.DATAGRAM)
    var dev = FuseDevice.from_fd(_own(pair.first.raw()))
    _ = pair^
    return dev^


def _outcome_of_syscall(tools: Mounter, rc: Int64, mp: String) raises -> String:
    """What `mount` does after `mount(2)` answered `rc`."""
    var device = _a_device()
    try:
        var made = tools._after_syscall(_Syscall(rc, device^), mp, _options())
        return String(made.mount.method()) + " at " + made.mount.mountpoint()
    except e:
        return String(e.refusal) + ": " + e.message


def test_mount_turns_to_the_helper_exactly_on_eperm() raises:
    var dir = _scratch("mount-eperm")
    var mp = _scratch("mount-eperm/mnt")
    var tools = _absent_tools(dir)
    # EPERM: the helper's turn (and the helper is missing, so it is SPAWN).
    assert_equal(
        _outcome_of_syscall(tools, -1, mp),
        "SPAWN: starting " + dir + "/absent/fusermount3 failed: ENOENT (errno 2)",
    )
    # Another errno: refused, and no helper ran.
    assert_equal(
        _outcome_of_syscall(tools, -22, mp),
        "SYSCALL: mount(2) of FUSE at " + mp + " failed: EINVAL (errno 22)",
    )
    assert_equal(_outcome_of_syscall(tools, 0, mp), "SYSCALL at " + mp)


def test_mount_2_made_holds_the_descriptor_it_was_given() raises:
    var dir = _scratch("mount-made")
    var device = _a_device()
    var fd = device.raw()
    var made = _absent_tools(dir)._made(_Syscall(0, device^), dir)
    assert_equal(made.device.raw(), fd)
    assert_true(made.mount.method() == MountMethod.SYSCALL)
    assert_equal(made.mount.mountpoint(), dir)


def _outcome_of_helper(
    rc: Int64, phase: Int, status: Int64, stderr: String, var fd: OwnedFd
) raises -> String:
    var tools = Mounter(fusermount="/h/fusermount3")
    try:
        var made = tools._helper_mounted(
            _HelperRun(rc, phase, status, stderr, fd^), "/m"
        )
        return String(made.mount.method()) + " fd " + String(made.device.raw())
    except e:
        return String(e.refusal) + " " + String(e.errno) + ": " + e.message


def test_a_helper_run_is_a_mount_only_when_it_passed_a_descriptor() raises:
    var pair = unix_socketpair(SocketKind.DATAGRAM)
    var passed = _own(pair.first.raw())
    _ = pair^
    var fd = passed.raw()
    assert_equal(
        _outcome_of_helper(0, 0, 0, "", passed^), "FUSERMOUNT fd " + String(fd)
    )
    assert_equal(
        _outcome_of_helper(0, 0, 0, "", OwnedFd(-1)),
        "NO_DESCRIPTOR 0: /h/fusermount3 mounted /m and passed no FUSE descriptor",
    )
    assert_equal(
        _outcome_of_helper(0, 0, 1, "", OwnedFd(-1)),
        "HELPER 0: /h/fusermount3 for /m failed (exit status 1)",
    )
    assert_equal(
        _outcome_of_helper(0, 0, 137, "fusermount3: bad mount point", OwnedFd(-1)),
        "HELPER 0: /h/fusermount3 for /m failed (exit status 137):"
        " fusermount3: bad mount point",
    )
    assert_equal(
        _outcome_of_helper(-2, 0, -1, "", OwnedFd(-1)),
        "SPAWN 2: starting /h/fusermount3 failed: ENOENT (errno 2)",
    )
    assert_equal(
        _outcome_of_helper(-24, 1, -1, "", OwnedFd(-1)),
        "SOCKET 24: the socket of /h/fusermount3 failed: EMFILE (errno 24)",
    )


def test_every_refusal_and_method_writes_its_name() raises:
    var refusals: List[MountRefusal] = [
        MountRefusal.INVALID_OPTION,
        MountRefusal.MOUNTPOINT_MISSING,
        MountRefusal.MOUNTPOINT_NOT_DIRECTORY,
        MountRefusal.OPEN,
        MountRefusal.CLONE,
        MountRefusal.SYSCALL,
        MountRefusal.SPAWN,
        MountRefusal.HELPER,
        MountRefusal.NO_DESCRIPTOR,
        MountRefusal.SOCKET,
        MountRefusal.UNMOUNT,
        MountRefusal.CONNECTION,
        MountRefusal.ABORT,
        MountRefusal.READ,
        MountRefusal.WRITE,
        MountRefusal.PIPE,
        MountRefusal.DATA,
        MountRefusal.OUT_OF_RANGE,
        MountRefusal.HANDOVER,
        MountRefusal.TERMS,
    ]
    var names: List[String] = [
        "INVALID_OPTION",
        "MOUNTPOINT_MISSING",
        "MOUNTPOINT_NOT_DIRECTORY",
        "OPEN",
        "CLONE",
        "SYSCALL",
        "SPAWN",
        "HELPER",
        "NO_DESCRIPTOR",
        "SOCKET",
        "UNMOUNT",
        "CONNECTION",
        "ABORT",
        "READ",
        "WRITE",
        "PIPE",
        "DATA",
        "OUT_OF_RANGE",
        "HANDOVER",
        "TERMS",
    ]
    for i in range(len(names)):
        assert_equal(String(refusals[i]), names[i])
        assert_true(refusals[i] == refusals[i])
        assert_true(refusals[i] != refusals[(i + 1) % len(names)])
    assert_equal(String(MountMethod.SYSCALL), "SYSCALL")
    assert_equal(String(MountMethod.FUSERMOUNT), "FUSERMOUNT")
    assert_true(MountMethod.SYSCALL != MountMethod.FUSERMOUNT)
    assert_equal(String(ConnectionId(42)), "42")


def test_an_adopted_mount_keeps_its_folder_and_method() raises:
    var m = Mount.adopt("/m", MountMethod.FUSERMOUNT, Mounter())
    assert_equal(m.mountpoint(), "/m")
    assert_true(m.method() == MountMethod.FUSERMOUNT)
    var tools = Mounter()
    assert_equal(tools.device, "/dev/fuse")
    assert_equal(tools.fusermount, "fusermount3")
    assert_equal(tools.connections, "/sys/fs/fuse/connections")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
