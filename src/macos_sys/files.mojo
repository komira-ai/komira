# =============================================================================
# macos_sys/files.mojo -- F_BARRIERFSYNC, the user flags, and ACLs.
# =============================================================================
#
#   * `barrier_fsync`: syncs a file with `F_BARRIERFSYNC`: its data is
#     written, and every later write of the disk is ordered after it. A file
#     system that refuses the call (ENOTSUP, ENOTTY) gets the full sync of
#     `F_FULLFSYNC` instead. The `SyncKind` it returns says which of the
#     two the kernel took.
#   * The user flags that lock a file: `FileFlags` names `IMMUTABLE`
#     (`uchg`: no write, no rename, no removal) and `APPEND` (`uappnd`: only
#     appends). `flags_at` reads them of a name in a directory, and
#     `change_flags_at` sets and clears them, keeping every other flag of the
#     file, neither following a link at the name's end (`fstatat` and
#     `setattrlistat` with `FSOPT_NOFOLLOW`; Darwin has no `chflagsat`);
#     `change_fd_flags` does the same for an open file (`fchflags`). Nothing
#     is changed, and no call made, when no flag would change. A directory
#     given as `libc.at_calls.at_cwd()` reads a name as a path.
#   * ACLs: `remove_acl_at` replaces the ACL of a name in a directory with an
#     empty one, which removes it, without following a link at its end
#     (`acl_set_link_np` on the directory's path, `F_GETPATH`, and the name);
#     a name that is not there is done. An ACL that denies `delete` refuses
#     a removal, root's too, until it is gone. `has_acl` says whether an
#     open file has one (`acl_get_fd_np`).
# =============================================================================

from macos_sys._ffi import (
    _barrier_fsync,
    _change_fd_flags,
    _change_flags_at,
    _flags_at,
    _has_acl,
    _remove_acl_at,
)
from macos_sys.error import MacSysError, _checked, _no_nul


@fieldwise_init
struct FileFlags(Equatable, ImplicitlyCopyable, Movable, Writable):
    """User flags of a file: combine with `|`. The shim maps these bits to
    Darwin's `UF_*` flags; `NONE` is no flag."""

    var _bits: Int32

    comptime NONE = FileFlags(0)
    comptime IMMUTABLE = FileFlags(1)
    """`UF_IMMUTABLE` (`uchg`): the file may not be written, renamed or
    removed."""
    comptime APPEND = FileFlags(2)
    """`UF_APPEND` (`uappnd`): the file may only be appended to."""

    def __or__(self, other: Self) -> Self:
        return FileFlags(self._bits | other._bits)

    def __eq__(self, other: Self) -> Bool:
        return self._bits == other._bits

    def contains(self, other: Self) -> Bool:
        """Whether every flag of `other` is set here."""
        return self._bits & other._bits == other._bits

    def write_to(self, mut writer: Some[Writer]):
        if self._bits == 0:
            writer.write("NONE")
            return
        var sep = ""
        if self._bits & 1 != 0:
            writer.write("IMMUTABLE")
            sep = " | "
        if self._bits & 2 != 0:
            writer.write(sep, "APPEND")


@fieldwise_init
struct SyncKind(Equatable, ImplicitlyCopyable, Movable, Writable):
    """Which sync `barrier_fsync` made: `BARRIER` (`F_BARRIERFSYNC`) or, on a
    file system that refuses it, `FULL` (`F_FULLFSYNC`)."""

    var _kind: Int64

    comptime BARRIER = SyncKind(0)
    """`F_BARRIERFSYNC`: the data is written, and later writes are ordered
    after it."""
    comptime FULL = SyncKind(1)
    """`F_FULLFSYNC`: the data is written and the disk's cache flushed."""

    def __eq__(self, other: Self) -> Bool:
        return self._kind == other._kind

    def write_to(self, mut writer: Some[Writer]):
        writer.write("F_FULLFSYNC" if self._kind != 0 else "F_BARRIERFSYNC")


def _at_call(call: String, dirfd: Int32, name: String) -> String:
    return call + "(fd " + String(dirfd) + ", '" + name + "')"


def _sync_answer(call: String, rc: Int64) raises MacSysError -> SyncKind:
    return SyncKind(_checked(call, rc))


def barrier_fsync(fd: Int32) raises MacSysError -> SyncKind:
    """Syncs the open file `fd` with `F_BARRIERFSYNC` (`F_FULLFSYNC` where
    the file system refuses it), and says which of the two it made.

    Raises a `MacSysError`: EBADF for a descriptor that is not open, any
    other failed call by its errno (a descriptor that is not a file, such as
    a pipe's, is refused by the kernel), ENOSYS on a system that is not
    Darwin.
    """
    return _sync_answer(
        "fcntl(fd " + String(fd) + ", F_BARRIERFSYNC)", _barrier_fsync(fd)
    )


def _flags_answer(call: String, rc: Int64, words: List[Int64]) raises MacSysError -> FileFlags:
    _ = _checked(call, rc)
    return FileFlags(Int32(words[0]))


def flags_at(dirfd: Int32, name: String) raises MacSysError -> FileFlags:
    """The user flags `FileFlags` names of `name` in the directory `dirfd`,
    not following a link at its end.

    Raises a `MacSysError`: ENOENT for a name that is not there, any other
    failed call by its errno, ENOSYS on a system that is not Darwin; a name
    that holds a NUL byte, refused before the call.
    """
    var call = _at_call("fstatat", dirfd, name)
    _no_nul(call, "the name", name)
    var words = List[Int64](length=1, fill=Int64(0))
    var rc = _flags_at(dirfd, name, words)
    return _flags_answer(call, rc, words)


def change_flags_at(
    dirfd: Int32, name: String, set: FileFlags, clear: FileFlags
) raises MacSysError:
    """Sets the flags `set` and clears the flags `clear` of `name` in the
    directory `dirfd`, keeping the file's other flags, not following a link
    at its end. A flag in both is cleared.

    Raises a `MacSysError`: ENOENT for a name that is not there, EPERM for a
    flag the caller may not change, any other failed call by its errno,
    ENOSYS on a system that is not Darwin; a name that holds a NUL byte,
    refused before the call.
    """
    var call = _at_call("setattrlistat", dirfd, name) + " flags"
    _no_nul(call, "the name", name)
    _ = _checked(call, _change_flags_at(dirfd, name, set._bits, clear._bits))


def change_fd_flags(fd: Int32, set: FileFlags, clear: FileFlags) raises MacSysError:
    """Sets the flags `set` and clears the flags `clear` of the open file
    `fd`, keeping its other flags. A flag in both is cleared.

    Raises a `MacSysError`: EBADF for a descriptor that is not open, EPERM
    for a flag the caller may not change, any other failed call by its
    errno, ENOSYS on a system that is not Darwin.
    """
    _ = _checked(
        "fchflags(fd " + String(fd) + ")",
        _change_fd_flags(fd, set._bits, clear._bits),
    )


def remove_acl_at(dirfd: Int32, name: String) raises MacSysError:
    """Removes the ACL of `name` in the directory `dirfd` (replaces it with
    an empty one), not following a link at its end; a name that is not
    there is done.

    Raises a `MacSysError`: EPERM where the system refuses (an entry System
    Integrity Protection guards), any other failed call by its errno,
    ENOSYS on a system that is not Darwin; a name that holds a NUL byte,
    refused before the call.
    """
    var call = _at_call("acl_set_link_np", dirfd, name)
    _no_nul(call, "the name", name)
    _ = _checked(call, _remove_acl_at(dirfd, name))


def has_acl(fd: Int32) raises MacSysError -> Bool:
    """Whether the open file `fd` has an ACL.

    Raises a `MacSysError`: EBADF for a descriptor that is not open, any
    other failed call by its errno, ENOSYS on a system that is not Darwin.
    """
    return _checked("acl_get_fd_np(fd " + String(fd) + ")", _has_acl(fd)) == 1
