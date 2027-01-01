# =============================================================================
# test_at_calls.mojo: the *at family and the errno a SysError carries
# =============================================================================
#
# On scratch files under $TEST_TMPDIR (private to this run): `openat` with
# NO_FOLLOW refuses a symbolic link (ELOOP) that it follows without it, with
# DIRECTORY refuses a file (ENOTDIR), with CREATE | EXCLUSIVE refuses a name
# that exists (EEXIST); `mkdirat` over a name answers EXISTS and leaves it as
# it was; `unlinkat`, `renameat`, `symlinkat`, `fstatat`, `fchownat` and
# `fchmodat` do what they say and fail with the errno of the call, by exact
# text; a path holding a NUL byte is refused before any call. The errno kinds
# are checked against the name of every errno the platform has.
#
# The refusal to give a file to another user is a non-root case: under root
# it is skipped with the reason printed, and libc_kernel_integration checks
# the root side against the capabilities the process holds.
# =============================================================================

from std.os import mkdir
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.at_calls import (
    MkdirAnswer,
    OpenFlags,
    Resolve,
    at_cwd,
    fchmodat,
    fchownat,
    fstatat,
    mkdirat,
    openat,
    renameat,
    symlinkat,
    unlinkat,
)
from libc.errno_text import _errno_name
from libc.file_calls import fstat
from libc.owned_fd import OwnedFd
from libc.path_calls import FileKind, readlink
from libc.posix import _read_env
from libc.process_calls import geteuid
from libc.sys_error import Errno, SysError


def _scratch(tag: String) raises -> String:
    """A new directory for one test under $TEST_TMPDIR, which the runner
    makes private to this run."""
    var root = _read_env("TEST_TMPDIR")
    if root.byte_length() == 0:
        raise Error("TEST_TMPDIR is unset: run under the test runner")
    var d = root + "/at_calls_" + tag
    mkdir(d)
    return d


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _dir(path: String) raises -> OwnedFd:
    return openat(at_cwd(), path, OpenFlags.DIRECTORY | OpenFlags.NO_FOLLOW)


def _nul(before: String, after: String) -> String:
    """`before`, a NUL byte, then `after`."""
    return before + chr(0) + after


def _fd(fd: Int32) -> String:
    return "fd " + String(Int(fd))


def _errno_tail(e: SysError) -> String:
    return _errno_name(e.code) + " (errno " + String(Int(e.code)) + ")"


def _no_error() -> SysError:
    return SysError("no error", Int32(0))


def _openat_error(dir: Int32, path: String, flags: OpenFlags) -> SysError:
    try:
        var fd = openat(dir, path, flags)
        _ = fd^
    except e:
        return e.copy()
    return _no_error()


def _mkdirat_error(dir: Int32, name: String) -> SysError:
    try:
        _ = mkdirat(dir, name, 0o755)
    except e:
        return e.copy()
    return _no_error()


def _unlinkat_error(dir: Int32, name: String, directory: Bool) -> SysError:
    try:
        unlinkat(dir, name, directory)
    except e:
        return e.copy()
    return _no_error()


def _renameat_error(dir: Int32, old: String, new: String) -> SysError:
    try:
        renameat(dir, old, dir, new)
    except e:
        return e.copy()
    return _no_error()


def _symlinkat_error(target: String, dir: Int32, name: String) -> SysError:
    try:
        symlinkat(target, dir, name)
    except e:
        return e.copy()
    return _no_error()


def _fstatat_error(dir: Int32, name: String) -> SysError:
    try:
        _ = fstatat(dir, name)
    except e:
        return e.copy()
    return _no_error()


def _fchownat_error(dir: Int32, name: String, uid: UInt32, gid: UInt32) -> SysError:
    try:
        fchownat(dir, name, uid, gid)
    except e:
        return e.copy()
    return _no_error()


def _fchmodat_error(dir: Int32, name: String, mode: Int) -> SysError:
    try:
        fchmodat(dir, name, mode)
    except e:
        return e.copy()
    return _no_error()


def test_openat_refuses_a_symbolic_link_with_no_follow() raises:
    var d = _scratch("nofollow")
    _write(d + "/real", "secret")
    mkdir(d + "/sub")
    var dir = _dir(d)
    symlinkat("real", dir.raw(), "link")
    symlinkat("sub", dir.raw(), "dir_link")
    var e = _openat_error(dir.raw(), "link", OpenFlags.NO_FOLLOW)
    assert_true(e.errno == Errno.ELOOP, String(e))
    assert_equal(
        String(e), "openat(" + _fd(dir.raw()) + ", 'link'): " + _errno_tail(e)
    )
    # A link to a directory, opened as a directory that must not be a link.
    var as_dir = _openat_error(
        dir.raw(), "dir_link", OpenFlags.DIRECTORY | OpenFlags.NO_FOLLOW
    )
    assert_true(
        as_dir.errno == Errno.ELOOP or as_dir.errno == Errno.ENOTDIR,
        String(as_dir),
    )
    # Without NO_FOLLOW the same name opens the file it names.
    var followed = openat(dir.raw(), "link", OpenFlags.READ_ONLY)
    assert_equal(fstat(followed.raw()).size, 6)
    assert_true(fstat(followed.raw()).kind == FileKind.REGULAR)
    _ = followed^
    _ = dir^


def test_openat_refuses_a_file_as_a_directory() raises:
    var d = _scratch("notdir")
    _write(d + "/file", "x")
    var dir = _dir(d)
    var e = _openat_error(dir.raw(), "file", OpenFlags.DIRECTORY)
    assert_true(e.errno == Errno.ENOTDIR, String(e))
    var missing = _openat_error(dir.raw(), "absent", OpenFlags.READ_ONLY)
    assert_true(missing.errno == Errno.ENOENT, String(missing))
    assert_equal(
        String(missing),
        "openat(" + _fd(dir.raw()) + ", 'absent'): ENOENT (errno 2)",
    )
    _ = dir^


def test_openat_creates_once_and_refuses_an_existing_name() raises:
    var d = _scratch("create")
    var dir = _dir(d)
    var flags = OpenFlags.WRITE_ONLY | OpenFlags.CREATE | OpenFlags.EXCLUSIVE
    var made = openat(dir.raw(), "new", flags, 0o600)
    var st = fstat(made.raw())
    assert_true(st.kind == FileKind.REGULAR)
    assert_equal(st.size, 0)
    assert_equal(st.mode & 0o077, 0, "nobody but the owner may read it")
    _ = made^
    var again = _openat_error(dir.raw(), "new", flags)
    assert_true(again.errno == Errno.EEXIST, String(again))
    # TRUNCATE empties a file that has bytes; APPEND and READ_WRITE open it.
    _write(d + "/full", "0123456789")
    var cut = openat(
        dir.raw(), "full", OpenFlags.WRITE_ONLY | OpenFlags.TRUNCATE
    )
    _ = cut^
    assert_equal(_read(d + "/full"), "")
    var rw = openat(
        dir.raw(),
        "full",
        OpenFlags.READ_WRITE | OpenFlags.APPEND | OpenFlags.NONBLOCK,
    )
    _ = rw^
    _ = dir^


def test_openat_refuses_flags_that_conflict_and_a_nul() raises:
    var d = _scratch("refusals")
    var dir = _dir(d)
    var both = _openat_error(
        dir.raw(), "x", OpenFlags.WRITE_ONLY | OpenFlags.READ_WRITE
    )
    assert_true(both.errno == Errno.EINVAL, String(both))
    var unknown = _openat_error(dir.raw(), "x", OpenFlags(0x4000))
    assert_true(unknown.errno == Errno.EINVAL, String(unknown))
    var nul = _openat_error(dir.raw(), _nul("a", "b"), OpenFlags.READ_ONLY)
    assert_true(nul.errno == Errno.EINVAL, String(nul))
    assert_equal(
        String(nul), "openat: the path holds a NUL byte: " + _errno_tail(nul)
    )
    _ = dir^


def test_mkdirat_over_a_name_answers_exists() raises:
    var d = _scratch("mkdir")
    _write(d + "/file", "kept")
    var dir = _dir(d)
    assert_true(mkdirat(dir.raw(), "new", 0o755) == MkdirAnswer.MADE)
    assert_true(fstatat(dir.raw(), "new").value().kind == FileKind.DIRECTORY)
    assert_true(
        mkdirat(dir.raw(), "new", 0o755) == MkdirAnswer.EXISTS,
        "a directory that exists",
    )
    assert_true(
        mkdirat(dir.raw(), "file", 0o755) == MkdirAnswer.EXISTS,
        "a file that exists",
    )
    assert_equal(_read(d + "/file"), "kept", "the file is left as it was")
    symlinkat("nowhere", dir.raw(), "dangling")
    assert_true(
        mkdirat(dir.raw(), "dangling", 0o755) == MkdirAnswer.EXISTS,
        "a link, even one to nothing",
    )
    assert_true(
        fstatat(dir.raw(), "dangling").value().kind == FileKind.SYMLINK
    )
    var missing = _mkdirat_error(dir.raw(), "absent/sub")
    assert_equal(
        String(missing),
        "mkdirat(" + _fd(dir.raw()) + ", 'absent/sub'): ENOENT (errno 2)",
    )
    assert_true(_mkdirat_error(dir.raw(), _nul("a", "b")).errno == Errno.EINVAL)
    assert_false(MkdirAnswer.MADE == MkdirAnswer.EXISTS)
    _ = dir^


def test_unlinkat_removes_a_file_or_an_empty_directory() raises:
    var d = _scratch("unlink")
    _write(d + "/file", "x")
    mkdir(d + "/sub")
    var dir = _dir(d)
    var as_dir = _unlinkat_error(dir.raw(), "file", True)
    assert_true(as_dir.errno == Errno.ENOTDIR, String(as_dir))
    var as_file = _unlinkat_error(dir.raw(), "sub", False)
    assert_equal(
        String(as_file),
        "unlinkat(" + _fd(dir.raw()) + ", 'sub'): " + _errno_tail(as_file),
    )
    assert_true(as_file.code != 0, "a directory is not removed as a file")
    unlinkat(dir.raw(), "file", False)
    unlinkat(dir.raw(), "sub", True)
    assert_false(Bool(fstatat(dir.raw(), "file")))
    assert_false(Bool(fstatat(dir.raw(), "sub")))
    var gone = _unlinkat_error(dir.raw(), "file", False)
    assert_true(gone.errno == Errno.ENOENT, String(gone))
    assert_true(_unlinkat_error(dir.raw(), _nul("a", "b"), False).errno == Errno.EINVAL)
    _ = dir^


def test_renameat_replaces_the_target() raises:
    var d = _scratch("rename")
    _write(d + "/a", "new bytes")
    _write(d + "/b", "old bytes")
    var dir = _dir(d)
    renameat(dir.raw(), "a", dir.raw(), "b")
    assert_equal(_read(d + "/b"), "new bytes")
    assert_false(Bool(fstatat(dir.raw(), "a")))
    var missing = _renameat_error(dir.raw(), "a", "c")
    assert_equal(
        String(missing),
        "renameat(" + _fd(dir.raw()) + ", 'a', " + _fd(dir.raw())
        + ", 'c'): ENOENT (errno 2)",
    )
    assert_true(_renameat_error(dir.raw(), _nul("a", ""), "c").errno == Errno.EINVAL)
    assert_true(_renameat_error(dir.raw(), "b", _nul("c", "")).errno == Errno.EINVAL)
    _ = dir^


def test_symlinkat_stores_the_target_as_given() raises:
    var d = _scratch("symlink")
    var dir = _dir(d)
    symlinkat("../nowhere", dir.raw(), "l")
    assert_equal(readlink(d + "/l"), "../nowhere")
    var st = fstatat(dir.raw(), "l").value()
    assert_true(st.kind == FileKind.SYMLINK, "fstatat does not follow")
    var taken = _symlinkat_error("elsewhere", dir.raw(), "l")
    assert_true(taken.errno == Errno.EEXIST, String(taken))
    assert_equal(
        String(taken),
        "symlinkat('elsewhere', " + _fd(dir.raw()) + ", 'l'): EEXIST (errno 17)",
    )
    assert_equal(readlink(d + "/l"), "../nowhere", "the link is not replaced")
    assert_true(_symlinkat_error(_nul("a", ""), dir.raw(), "m").errno == Errno.EINVAL)
    assert_true(_symlinkat_error("a", dir.raw(), _nul("m", "")).errno == Errno.EINVAL)
    _ = dir^


def test_fstatat_reports_the_owner_and_a_missing_name_is_none() raises:
    var d = _scratch("fstatat")
    _write(d + "/f", "hello")
    var dir = _dir(d)
    var st = fstatat(dir.raw(), "f").value()
    assert_true(st.kind == FileKind.REGULAR)
    assert_equal(st.size, 5)
    assert_equal(Int(st.uid), Int(geteuid()), "made by this process")
    assert_false(Bool(fstatat(dir.raw(), "absent")))
    # A name that cannot be read is not a missing one.
    var through_file = _fstatat_error(dir.raw(), "f/x")
    assert_true(through_file.errno == Errno.ENOTDIR, String(through_file))
    assert_equal(
        String(through_file),
        "fstatat(" + _fd(dir.raw()) + ", 'f/x'): " + _errno_tail(through_file),
    )
    assert_true(_fstatat_error(dir.raw(), _nul("", "")).errno == Errno.EINVAL)
    # The current directory, by AT_FDCWD.
    var here = fstatat(at_cwd(), ".").value()
    assert_true(here.kind == FileKind.DIRECTORY)
    _ = dir^


def test_fchownat_to_its_own_owner_and_fchmodat_set_the_bits() raises:
    var d = _scratch("chown")
    _write(d + "/f", "x")
    var dir = _dir(d)
    var st = fstatat(dir.raw(), "f").value()
    fchownat(dir.raw(), "f", st.uid, st.gid)
    fchmodat(dir.raw(), "f", 0o604)
    assert_equal(fstatat(dir.raw(), "f").value().mode, 0o604)
    fchmodat(dir.raw(), "f", 0)
    assert_equal(fstatat(dir.raw(), "f").value().mode, 0)
    var missing = _fchmodat_error(dir.raw(), "absent", 0o755)
    assert_equal(
        String(missing),
        "fchmodat(" + _fd(dir.raw()) + ", 'absent', mode 0o755): ENOENT"
        " (errno 2)",
    )
    var zero = _fchmodat_error(dir.raw(), "absent", 0)
    assert_equal(
        String(zero),
        "fchmodat(" + _fd(dir.raw()) + ", 'absent', mode 0o0): ENOENT (errno 2)",
    )
    var gone = _fchownat_error(dir.raw(), "absent", UInt32(7), UInt32(8))
    assert_equal(
        String(gone),
        "fchownat(" + _fd(dir.raw()) + ", 'absent', uid 7, gid 8): ENOENT"
        " (errno 2)",
    )
    assert_true(_fchmodat_error(dir.raw(), _nul("", ""), 0).errno == Errno.EINVAL)
    assert_true(
        _fchownat_error(dir.raw(), _nul("", ""), UInt32(0), UInt32(0)).errno
        == Errno.EINVAL
    )
    # A symbolic link is given away itself, not the file it names.
    symlinkat("f", dir.raw(), "l")
    fchownat(dir.raw(), "l", st.uid, st.gid)
    _ = dir^


def test_fchownat_to_another_user_is_refused_without_root() raises:
    var d = _scratch("chown_other")
    _write(d + "/f", "x")
    var dir = _dir(d)
    var st = fstatat(dir.raw(), "f").value()
    var e = _fchownat_error(dir.raw(), "f", UInt32(0), st.gid)
    assert_true(e.errno == Errno.EPERM, String(e))
    assert_equal(
        String(e),
        "fchownat(" + _fd(dir.raw()) + ", 'f', uid 0, gid "
        + String(Int(st.gid)) + "): EPERM (errno 1)",
    )
    _ = dir^


def _names() -> List[String]:
    """The name of the errno each kind of `Errno` stands for, in the order of
    its members (`_kinds`)."""
    return [
        "EACCES",
        "EAGAIN",
        "EBADF",
        "EEXIST",
        "EINVAL",
        "EIO",
        "ELOOP",
        "ENOENT",
        "ENOSYS",
        "ENOTBLK",
        "ENOTCONN",
        "ENOTDIR",
        "ENOTTY",
        "EPERM",
        "ESRCH",
        "ESTALE",
        "EXDEV",
        "ENOSPC",
        "EDQUOT",
    ]


def _kinds() -> List[Errno]:
    """The members of `Errno` other than `OTHER`, in their order."""
    return [
        Errno.EACCES,
        Errno.EAGAIN,
        Errno.EBADF,
        Errno.EEXIST,
        Errno.EINVAL,
        Errno.EIO,
        Errno.ELOOP,
        Errno.ENOENT,
        Errno.ENOSYS,
        Errno.ENOTBLK,
        Errno.ENOTCONN,
        Errno.ENOTDIR,
        Errno.ENOTTY,
        Errno.EPERM,
        Errno.ESRCH,
        Errno.ESTALE,
        Errno.EXDEV,
        Errno.ENOSPC,
        Errno.EDQUOT,
    ]


def test_every_errno_maps_to_its_kind_by_name() raises:
    # Every errno the platform names maps to the kind of that name, and to
    # OTHER when no kind has it; each kind is met under exactly one errno.
    var names = _names()
    var kinds = _kinds()
    assert_equal(len(names), len(kinds))
    var met = List[Int](length=len(kinds), fill=0)
    for code in range(0, 200):
        var name = _errno_name(Int32(code))
        var e = SysError("probe", Int32(code))
        var expected = Errno.OTHER
        for k in range(len(names)):
            if names[k] == name:
                expected = kinds[k]
                met[k] += 1
        assert_true(e.errno == expected, name)
    for k in range(len(names)):
        assert_equal(met[k], 1, names[k])
    var noent = SysError("stat('/x')", Int32(2))
    assert_equal(String(noent), "stat('/x'): ENOENT (errno 2)")
    assert_equal(noent.call, "stat('/x')")
    assert_equal(Int(noent.code), 2)


def test_flags_and_scopes_compare_by_value() raises:
    assert_true(OpenFlags.READ_ONLY | OpenFlags.NO_FOLLOW == OpenFlags.NO_FOLLOW)
    assert_false(OpenFlags.DIRECTORY == OpenFlags.PATH)
    assert_false(Resolve.BENEATH == Resolve.IN_ROOT)


def main() raises:
    var suite = TestSuite()
    suite.test[test_openat_refuses_a_symbolic_link_with_no_follow]()
    suite.test[test_openat_refuses_a_file_as_a_directory]()
    suite.test[test_openat_creates_once_and_refuses_an_existing_name]()
    suite.test[test_openat_refuses_flags_that_conflict_and_a_nul]()
    suite.test[test_mkdirat_over_a_name_answers_exists]()
    suite.test[test_unlinkat_removes_a_file_or_an_empty_directory]()
    suite.test[test_renameat_replaces_the_target]()
    suite.test[test_symlinkat_stores_the_target_as_given]()
    suite.test[test_fstatat_reports_the_owner_and_a_missing_name_is_none]()
    suite.test[test_fchownat_to_its_own_owner_and_fchmodat_set_the_bits]()
    if geteuid() == 0:
        print(
            "SKIP test_fchownat_to_another_user_is_refused_without_root: runs"
            " as root (euid 0), which may give a file away; the root side is"
            " libc_kernel_integration's, by CAP_CHOWN"
        )
        suite.test[test_fchownat_to_another_user_is_refused_without_root]()
        suite.skip[test_fchownat_to_another_user_is_refused_without_root]()
    else:
        suite.test[test_fchownat_to_another_user_is_refused_without_root]()
    suite.test[test_every_errno_maps_to_its_kind_by_name]()
    suite.test[test_flags_and_scopes_compare_by_value]()
    suite^.run()
