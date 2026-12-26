# =============================================================================
# test_namespaces_and_mounts.mojo: setns, bind_in_netns, unshare, the mount API
# =============================================================================
#
# What any user sees, on scratch files under $TEST_TMPDIR (private to this
# run): `setns` with a descriptor of a plain file is refused (EINVAL), and so
# is `bind_in_netns`, naming its setns step, which leaves no listener; a
# descriptor that is not open answers EBADF; a mount point holding a NUL
# byte is refused before any call. `NsListeners` hands out each listener once.
#
# `unshare`, `open_tree_clone`, `mount_setattr` and `move_mount` need
# CAP_SYS_ADMIN: refused (EPERM) for a user that is not root. Under root those
# cases are skipped with the reason printed, and libc_kernel_integration
# checks both sides against the capabilities the process holds (it reads
# /proc, which a unit test does not).
#
# The namespaces, bind_in_netns and the mount API are Linux's: on macOS the
# cases that make those calls check instead that each answers ENOSYS, by
# exact text (bind_in_netns naming its setns step). A NUL byte in a mount
# point is refused before any call, on both.
# =============================================================================

from std.ffi import ErrNo
from std.os import mkdir
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.at_calls import OpenFlags, at_cwd, openat
from libc.errno_text import _errno_text
from libc.mount_calls import MountAttrs, move_mount, mount_setattr, open_tree_clone
from libc.namespaces import Namespace, NsListeners, bind_in_netns, setns, unshare
from libc.owned_fd import OwnedFd
from libc.posix import _read_env
from libc.process_calls import geteuid
from libc.sys_error import Errno, SysError


def _scratch(tag: String) raises -> String:
    """A new directory for one test under $TEST_TMPDIR, which the runner
    makes private to this run."""
    var root = _read_env("TEST_TMPDIR")
    if root.byte_length() == 0:
        raise Error("TEST_TMPDIR is unset: run under the test runner")
    var d = root + "/ns_mounts_" + tag
    mkdir(d)
    return d


def _plain_file(d: String) raises -> OwnedFd:
    with open(d + "/plain", "w") as f:
        f.write("not a namespace")
    return openat(at_cwd(), d + "/plain", OpenFlags.READ_ONLY)


def _no_error() -> SysError:
    return SysError("no error", Int32(0))


def _enosys(call: String) -> String:
    """How a `SysError` of `call` writes when the platform has no such call:
    `<call>: ENOSYS (errno <this platform's ENOSYS>)`."""
    return call + ": " + _errno_text(Int32(Int(ErrNo.ENOSYS.value)))


def _setns_error(fd: Int32, ns: Namespace) -> SysError:
    try:
        setns(fd, ns)
    except e:
        return e.copy()
    return _no_error()


def _bind_error(fd: Int32, ports: List[UInt16]) -> SysError:
    try:
        var made = bind_in_netns(fd, Span(ports))
        _ = made^
    except e:
        return e.copy()
    return _no_error()


def _unshare_error(ns: Namespace) -> SysError:
    try:
        unshare(ns)
    except e:
        return e.copy()
    return _no_error()


def _open_tree_error(fd: Int32) -> SysError:
    try:
        var tree = open_tree_clone(fd)
        _ = tree^
    except e:
        return e.copy()
    return _no_error()


def _setattr_error(fd: Int32, attrs: MountAttrs) -> SysError:
    try:
        mount_setattr(fd, attrs)
    except e:
        return e.copy()
    return _no_error()


def _move_error(fd: Int32, point: String) -> SysError:
    try:
        move_mount(fd, point)
    except e:
        return e.copy()
    return _no_error()


def _fd(fd: Int32) -> String:
    return "fd " + String(Int(fd))


def test_setns_with_a_plain_file_is_refused() raises:
    var d = _scratch("setns")
    var file = _plain_file(d)
    comptime if CompilationTarget.is_macos():
        var on_mac = _setns_error(file.raw(), Namespace.NET)
        assert_true(on_mac.errno == Errno.ENOSYS, String(on_mac))
        assert_equal(String(on_mac), _enosys("setns(" + _fd(file.raw()) + ", net)"))
        assert_equal(
            String(_setns_error(file.raw(), Namespace.MOUNT)),
            _enosys("setns(" + _fd(file.raw()) + ", mount)"),
        )
        _ = file^
        assert_equal(
            String(_setns_error(Int32(-1), Namespace.NET)), _enosys("setns(fd -1, net)")
        )
    else:
        var net = _setns_error(file.raw(), Namespace.NET)
        assert_true(net.errno == Errno.EINVAL, String(net))
        assert_equal(String(net), "setns(" + _fd(file.raw()) + ", net): EINVAL (errno 22)")
        var mnt = _setns_error(file.raw(), Namespace.MOUNT)
        assert_equal(
            String(mnt), "setns(" + _fd(file.raw()) + ", mount): EINVAL (errno 22)"
        )
        _ = file^
        var closed = _setns_error(Int32(-1), Namespace.NET)
        assert_true(closed.errno == Errno.EBADF, String(closed))
        var unknown = _setns_error(Int32(-1), Namespace(9))
        assert_true(unknown.errno == Errno.EINVAL, String(unknown))
    assert_false(Namespace.NET == Namespace.MOUNT)


def test_bind_in_netns_with_a_plain_file_names_its_setns_step() raises:
    var d = _scratch("bind")
    var file = _plain_file(d)
    var ports: List[UInt16] = [0, 0]
    comptime if CompilationTarget.is_macos():
        var on_mac = _bind_error(file.raw(), ports)
        assert_true(on_mac.errno == Errno.ENOSYS, String(on_mac))
        assert_equal(
            String(on_mac), _enosys("bind_in_netns(" + _fd(file.raw()) + "): setns")
        )
        _ = file^
    else:
        var e = _bind_error(file.raw(), ports)
        assert_true(e.errno == Errno.EINVAL, String(e))
        assert_equal(
            String(e), "bind_in_netns(" + _fd(file.raw()) + "): setns: EINVAL (errno 22)"
        )
        _ = file^
        var closed = _bind_error(Int32(-1), ports)
        assert_equal(String(closed), "bind_in_netns(fd -1): setns: EBADF (errno 9)")


def test_ns_listeners_hand_out_each_listener_once() raises:
    var fds: List[Int32] = [-1]
    var ports: List[UInt16] = [8080]
    var made = NsListeners(fds^, ports^)
    assert_equal(len(made), 1)
    assert_equal(Int(made.port(0)), 8080)
    var first = made.take(0)
    assert_false(first.is_valid(), "the slot held no descriptor")
    var second = made.take(0)
    assert_false(second.is_valid(), "a slot is handed out once")
    _ = first^
    _ = second^
    _ = made^


def test_a_mount_point_holding_a_nul_is_refused() raises:
    var e = _move_error(Int32(-1), "/a" + chr(0) + "b")
    assert_true(e.errno == Errno.EINVAL, String(e))
    assert_equal(
        String(e), "move_mount: the point holds a NUL byte: EINVAL (errno 22)"
    )


def test_namespaces_and_mounts_are_refused_without_root() raises:
    var d = _scratch("eperm")
    comptime if CompilationTarget.is_macos():
        # macOS has no O_PATH: the directory is opened to read.
        var on_mac = openat(at_cwd(), d, OpenFlags.DIRECTORY | OpenFlags.READ_ONLY)
        var u = _unshare_error(Namespace.MOUNT)
        assert_true(u.errno == Errno.ENOSYS, String(u))
        assert_equal(String(u), _enosys("unshare(mount)"))
        assert_equal(String(_unshare_error(Namespace.NET)), _enosys("unshare(net)"))
        assert_equal(
            String(_open_tree_error(on_mac.raw())),
            _enosys("open_tree_clone(" + _fd(on_mac.raw()) + ")"),
        )
        assert_equal(
            String(_setattr_error(on_mac.raw(), MountAttrs(True, True))),
            _enosys(
                "mount_setattr(" + _fd(on_mac.raw()) + ", read_only True, no_exec True)"
            ),
        )
        assert_equal(
            String(_move_error(on_mac.raw(), d)),
            _enosys("move_mount(" + _fd(on_mac.raw()) + ", '" + d + "')"),
        )
        _ = on_mac^
    else:
        var dir = openat(at_cwd(), d, OpenFlags.DIRECTORY | OpenFlags.PATH)
        assert_equal(String(_unshare_error(Namespace.MOUNT)), "unshare(mount): EPERM (errno 1)")
        assert_equal(String(_unshare_error(Namespace.NET)), "unshare(net): EPERM (errno 1)")
        assert_equal(
            String(_open_tree_error(dir.raw())),
            "open_tree_clone(" + _fd(dir.raw()) + "): EPERM (errno 1)",
        )
        assert_equal(
            String(_setattr_error(dir.raw(), MountAttrs(True, True))),
            "mount_setattr(" + _fd(dir.raw()) + ", read_only True, no_exec True):"
            " EPERM (errno 1)",
        )
        assert_equal(
            String(_setattr_error(dir.raw(), MountAttrs(False, False))),
            "mount_setattr(" + _fd(dir.raw()) + ", read_only False, no_exec"
            " False): EPERM (errno 1)",
        )
        assert_equal(
            String(_move_error(dir.raw(), d)),
            "move_mount(" + _fd(dir.raw()) + ", '" + d + "'): EPERM (errno 1)",
        )
        _ = dir^
    assert_false(MountAttrs(True, False) == MountAttrs(False, False))


def main() raises:
    var suite = TestSuite()
    suite.test[test_setns_with_a_plain_file_is_refused]()
    suite.test[test_bind_in_netns_with_a_plain_file_names_its_setns_step]()
    suite.test[test_ns_listeners_hand_out_each_listener_once]()
    suite.test[test_a_mount_point_holding_a_nul_is_refused]()
    if geteuid() == 0:
        print(
            "SKIP test_namespaces_and_mounts_are_refused_without_root: runs as"
            " root (euid 0), which may hold CAP_SYS_ADMIN; both sides are"
            " libc_kernel_integration's, by CAP_SYS_ADMIN"
        )
        suite.test[test_namespaces_and_mounts_are_refused_without_root]()
        suite.skip[test_namespaces_and_mounts_are_refused_without_root]()
    else:
        suite.test[test_namespaces_and_mounts_are_refused_without_root]()
    suite^.run()
