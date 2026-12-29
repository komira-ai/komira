# =============================================================================
# test_openat2.mojo: openat2 with RESOLVE_BENEATH and RESOLVE_IN_ROOT
# =============================================================================
#
# On a scratch tree under $TEST_TMPDIR (private to this run): a root
# directory with `sub/`, a file, a link that stays inside and links that lead
# out. Beneath the root, `..` above it, an absolute path and a link that leads
# out are each refused with EXDEV, while `sub/..`, a link inside and the empty
# path open what they name (checked by inode). In root, `..` stays at the
# root and an absolute link is read inside it. A missing name, a file opened
# as a directory, CREATE and a NUL byte are refused, each by exact text.
#
# openat2(2) and O_PATH are Linux's, and on macOS openat2 raises ENOSYS. The
# case `test_openat2_on_this_platform` checks that on macOS (and that CREATE
# and a NUL byte are still refused first, with EINVAL); the other cases
# return at once there, saying so on standard output.
# =============================================================================

from std.ffi import ErrNo
from std.os import mkdir
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from libc.at_calls import OpenFlags, Resolve, at_cwd, openat, openat2, symlinkat
from libc.errno_text import _errno_name, _errno_text
from libc.file_calls import fstat
from libc.owned_fd import OwnedFd
from libc.posix import _read_env
from libc.sys_error import Errno, SysError


def _scratch(tag: String) raises -> String:
    """A new tree for one test under $TEST_TMPDIR, which the runner makes
    private to this run: `<d>/root/sub/`, `<d>/root/file`, and
    `<d>/outside/`."""
    var base = _read_env("TEST_TMPDIR")
    if base.byte_length() == 0:
        raise Error("TEST_TMPDIR is unset: run under the test runner")
    var d = base + "/openat2_" + tag
    mkdir(d)
    mkdir(d + "/root")
    mkdir(d + "/root/sub")
    mkdir(d + "/outside")
    with open(d + "/root/file", "w") as f:
        f.write("inside")
    return d


def _dir_path() -> OpenFlags:
    """A directory, opened for its name alone (O_PATH)."""
    return OpenFlags.DIRECTORY | OpenFlags.PATH


def _open_root(d: String) raises -> OwnedFd:
    return openat(at_cwd(), d + "/root", _dir_path() | OpenFlags.NO_FOLLOW)


def _inode_of(fd: OwnedFd) raises -> Int:
    return fstat(fd.raw()).inode


def _inode_at(path: String) raises -> Int:
    var fd = openat(at_cwd(), path, OpenFlags.PATH)
    var inode = fstat(fd.raw()).inode
    _ = fd^
    return inode


def _error(dir: Int32, path: String, flags: OpenFlags, scope: Resolve) -> SysError:
    try:
        var fd = openat2(dir, path, flags, scope)
        _ = fd^
    except e:
        return e.copy()
    return SysError("no error", Int32(0))


def _tail(e: SysError) -> String:
    return _errno_name(e.code) + " (errno " + String(Int(e.code)) + ")"


def _skipped_on_macos(test_name: String) -> Bool:
    comptime if CompilationTarget.is_macos():
        print(
            test_name
            + ": skipped on macOS, where openat2(2) and O_PATH do not exist"
            " (test_openat2_on_this_platform checks that openat2 raises ENOSYS"
            " there)"
        )
        return True
    else:
        return False


def test_openat2_beneath_refuses_dot_dot() raises:
    if _skipped_on_macos("test_openat2_beneath_refuses_dot_dot"):
        return
    var d = _scratch("dotdot")
    var root = _open_root(d)
    var up = _error(root.raw(), "..", _dir_path(), Resolve.BENEATH)
    assert_true(up.errno == Errno.EXDEV, String(up))
    assert_equal(
        String(up),
        "openat2(fd " + String(Int(root.raw())) + ", '..', beneath): "
        + _tail(up),
    )
    var deep = _error(root.raw(), "sub/../..", _dir_path(), Resolve.BENEATH)
    assert_true(deep.errno == Errno.EXDEV, String(deep))
    var sideways = _error(
        root.raw(), "sub/../../outside", _dir_path(), Resolve.BENEATH
    )
    assert_true(sideways.errno == Errno.EXDEV, String(sideways))
    # A `..` that stays inside is followed.
    var back = openat2(root.raw(), "sub/..", _dir_path(), Resolve.BENEATH)
    assert_equal(_inode_of(back), _inode_of(root))
    _ = back^
    _ = root^


def test_openat2_beneath_refuses_absolute_paths_and_links_out() raises:
    if _skipped_on_macos("test_openat2_beneath_refuses_absolute_paths_and_links_out"):
        return
    var d = _scratch("links")
    var root = _open_root(d)
    var absolute = _error(root.raw(), d + "/root/sub", _dir_path(), Resolve.BENEATH)
    assert_true(absolute.errno == Errno.EXDEV, String(absolute))
    symlinkat("../outside", root.raw(), "climbs")
    symlinkat(d + "/outside", root.raw(), "jumps")
    symlinkat("sub", root.raw(), "stays")
    var climbs = _error(root.raw(), "climbs", _dir_path(), Resolve.BENEATH)
    assert_true(climbs.errno == Errno.EXDEV, String(climbs))
    var jumps = _error(root.raw(), "jumps", _dir_path(), Resolve.BENEATH)
    assert_true(jumps.errno == Errno.EXDEV, String(jumps))
    # A link that stays inside is followed to what it names.
    var stays = openat2(root.raw(), "stays", _dir_path(), Resolve.BENEATH)
    assert_equal(_inode_of(stays), _inode_at(d + "/root/sub"))
    _ = stays^
    _ = root^


def test_openat2_opens_the_directory_itself_for_an_empty_path() raises:
    if _skipped_on_macos("test_openat2_opens_the_directory_itself_for_an_empty_path"):
        return
    var d = _scratch("empty")
    var root = _open_root(d)
    var itself = openat2(root.raw(), "", _dir_path(), Resolve.BENEATH)
    assert_equal(_inode_of(itself), _inode_of(root))
    _ = itself^
    # A file beneath, opened to read.
    var file = openat2(root.raw(), "file", OpenFlags.READ_ONLY, Resolve.BENEATH)
    assert_equal(fstat(file.raw()).size, 6)
    _ = file^
    _ = root^


def test_openat2_in_root_reads_the_tree_as_slash() raises:
    if _skipped_on_macos("test_openat2_in_root_reads_the_tree_as_slash"):
        return
    var d = _scratch("in_root")
    var root = _open_root(d)
    var up = openat2(root.raw(), "..", _dir_path(), Resolve.IN_ROOT)
    assert_equal(_inode_of(up), _inode_of(root), "`..` at the root stays")
    _ = up^
    symlinkat("/sub", root.raw(), "absolute")
    var inside = openat2(root.raw(), "absolute", _dir_path(), Resolve.IN_ROOT)
    assert_equal(
        _inode_of(inside),
        _inode_at(d + "/root/sub"),
        "an absolute link is read inside the root",
    )
    _ = inside^
    var missing = _error(root.raw(), "nope", _dir_path(), Resolve.IN_ROOT)
    assert_equal(
        String(missing),
        "openat2(fd " + String(Int(root.raw())) + ", 'nope', in root): ENOENT"
        " (errno 2)",
    )
    _ = root^


def test_openat2_refuses_a_file_as_a_directory_create_and_a_nul() raises:
    if _skipped_on_macos("test_openat2_refuses_a_file_as_a_directory_create_and_a_nul"):
        return
    var d = _scratch("refusals")
    var root = _open_root(d)
    var file = _error(root.raw(), "file", OpenFlags.DIRECTORY, Resolve.BENEATH)
    assert_true(file.errno == Errno.ENOTDIR, String(file))
    var missing = _error(root.raw(), "absent", _dir_path(), Resolve.BENEATH)
    assert_true(missing.errno == Errno.ENOENT, String(missing))
    var create = _error(
        root.raw(), "new", OpenFlags.CREATE | OpenFlags.WRITE_ONLY, Resolve.BENEATH
    )
    assert_true(create.errno == Errno.EINVAL, String(create))
    var both = _error(
        root.raw(), "file", OpenFlags.WRITE_ONLY | OpenFlags.READ_WRITE, Resolve.BENEATH
    )
    assert_true(both.errno == Errno.EINVAL, String(both))
    var scope = _error(root.raw(), "file", OpenFlags.READ_ONLY, Resolve(9))
    assert_true(scope.errno == Errno.EINVAL, String(scope))
    var nul = _error(root.raw(), "a" + chr(0) + "b", _dir_path(), Resolve.BENEATH)
    assert_equal(String(nul), "openat2: the path holds a NUL byte: " + _tail(nul))
    _ = root^


def test_openat2_on_this_platform() raises:
    var d = _scratch("platform")
    # A directory opened to read, which macOS can open as well (no O_PATH).
    var read_dir = OpenFlags.DIRECTORY | OpenFlags.READ_ONLY
    var root = openat(at_cwd(), d + "/root", read_dir | OpenFlags.NO_FOLLOW)
    var fd = "openat2(fd " + String(Int(root.raw())) + ", 'sub', "
    comptime if CompilationTarget.is_macos():
        var enosys = _errno_text(Int32(Int(ErrNo.ENOSYS.value)))
        var beneath = _error(root.raw(), "sub", read_dir, Resolve.BENEATH)
        assert_true(beneath.errno == Errno.ENOSYS, String(beneath))
        assert_equal(String(beneath), fd + "beneath): " + enosys)
        var in_root = _error(root.raw(), "sub", read_dir, Resolve.IN_ROOT)
        assert_true(in_root.errno == Errno.ENOSYS, String(in_root))
        assert_equal(String(in_root), fd + "in root): " + enosys)
    else:
        var beneath = openat2(root.raw(), "sub", read_dir, Resolve.BENEATH)
        assert_equal(_inode_of(beneath), _inode_at(d + "/root/sub"))
        _ = beneath^
        var in_root = openat2(root.raw(), "sub", read_dir, Resolve.IN_ROOT)
        assert_equal(_inode_of(in_root), _inode_at(d + "/root/sub"))
        _ = in_root^
    # Refused before the platform's call, on both.
    var create = _error(
        root.raw(), "new", OpenFlags.CREATE | OpenFlags.WRITE_ONLY, Resolve.BENEATH
    )
    assert_equal(
        String(create),
        "openat2(fd " + String(Int(root.raw())) + ", 'new', beneath): EINVAL"
        " (errno 22)",
    )
    var nul = _error(root.raw(), "a" + chr(0) + "b", read_dir, Resolve.IN_ROOT)
    assert_equal(
        String(nul), "openat2: the path holds a NUL byte: EINVAL (errno 22)"
    )
    _ = root^


def main() raises:
    var suite = TestSuite()
    suite.test[test_openat2_beneath_refuses_dot_dot]()
    suite.test[test_openat2_beneath_refuses_absolute_paths_and_links_out]()
    suite.test[test_openat2_opens_the_directory_itself_for_an_empty_path]()
    suite.test[test_openat2_in_root_reads_the_tree_as_slash]()
    suite.test[test_openat2_refuses_a_file_as_a_directory_create_and_a_nul]()
    suite.test[test_openat2_on_this_platform]()
    suite^.run()
