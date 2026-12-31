# =============================================================================
# at_calls.mojo: calls on a name relative to a directory descriptor
# =============================================================================
#
# The *at family: `openat`, `mkdirat`, `unlinkat`, `renameat`, `symlinkat`,
# `fstatat`, `fchownat` and `fchmodat`, and `openat2`, which resolves a path
# without ever leaving a directory (`Resolve.BENEATH`) or as if the directory
# were `/` (`Resolve.IN_ROOT`). A caller that walks a tree with them opens
# each directory once and names everything relative to that descriptor, so a
# directory swapped for a symbolic link on the way is refused, not followed
# (`OpenFlags.NO_FOLLOW` with `OpenFlags.DIRECTORY`).
#
# A directory is a descriptor lent as a plain `Int32` (`OwnedFd.raw()`, or
# `at_cwd()` for the current directory); no call here closes it. As with every
# borrowed descriptor in this package, the caller keeps its owner alive until
# the call returns: end the owner's life after the call with `_ = owner^`.
# A call that opens returns an `OwnedFd`, close-on-exec, which closes the
# descriptor when it is dropped.
#
# A failure raises a `SysError` naming the call and its arguments:
# "openat(fd 5, 'link'): ELOOP (errno 40)". Two answers a caller acts on are
# values instead: `mkdirat` over a name that exists answers
# `MkdirAnswer.EXISTS`, and `fstatat` of a missing name answers `None`.
#
# FFI-BOUNDARY: `komira_libc_at_fdcwd`, `komira_libc_openat`,
# `komira_libc_openat2`, `komira_libc_mkdirat`, `komira_libc_unlinkat`,
# `komira_libc_renameat`, `komira_libc_symlinkat`, `komira_libc_fstatat`,
# `komira_libc_fchownat` and `komira_libc_fchmodat`
# (native/komira_libc_at.c) take NUL-terminated strings and an out buffer
# that the calling function owns as locals and frees when it returns; the C
# side reads the strings and writes the buffer during the call and keeps no
# pointer. A descriptor the C side returns is owned by the `OwnedFd` it is
# wrapped in here.
# =============================================================================

from std.ffi import external_call

from libc.owned_fd import OwnedFd
from libc.path_calls import FileStat, _STAT_FACTS, _stat_from_facts
from libc.sys_error import Errno, SysError, _check_no_nul, _fd_name, _quoted


@fieldwise_init
struct OpenFlags(Equatable, ImplicitlyCopyable):
    """How `openat` and `openat2` open: combine with `|`. `READ_ONLY` is the
    default access, `WRITE_ONLY` and `READ_WRITE` the others (not both).
    `NO_FOLLOW` refuses a symbolic link in the last component (ELOOP),
    `DIRECTORY` anything but a directory (ENOTDIR), and `PATH` opens for the
    name alone (O_PATH, Linux only). Every descriptor is close-on-exec. The
    C shim maps these bits to the platform's flags and refuses any other."""

    var _bits: Int32

    comptime READ_ONLY = OpenFlags(0)
    comptime WRITE_ONLY = OpenFlags(0x001)
    comptime READ_WRITE = OpenFlags(0x002)
    comptime CREATE = OpenFlags(0x004)
    comptime EXCLUSIVE = OpenFlags(0x008)
    comptime TRUNCATE = OpenFlags(0x010)
    comptime APPEND = OpenFlags(0x020)
    comptime NO_FOLLOW = OpenFlags(0x040)
    comptime DIRECTORY = OpenFlags(0x080)
    comptime PATH = OpenFlags(0x100)
    comptime NONBLOCK = OpenFlags(0x200)

    def __or__(self, other: Self) -> Self:
        return OpenFlags(self._bits | other._bits)

    def __eq__(self, other: Self) -> Bool:
        return self._bits == other._bits


@fieldwise_init
struct Resolve(Equatable, ImplicitlyCopyable):
    """How `openat2` reads a path against its directory. `BENEATH`: every
    component, links included, must stay inside it; an absolute path, a
    `..` above it or a link that leads out is refused (EXDEV). `IN_ROOT`:
    the directory is `/` for the path, so `..` at it stays there and an
    absolute link is read inside it. Neither follows a magic link of
    `/proc` (ELOOP)."""

    var _scope: Int32

    comptime BENEATH = Resolve(1)
    comptime IN_ROOT = Resolve(2)

    def __eq__(self, other: Self) -> Bool:
        return self._scope == other._scope


struct MkdirAnswer(Equatable, ImplicitlyCopyable, Movable):
    """What `mkdirat` answers: `MADE` (the directory is new) or `EXISTS`
    (the name was taken, by a directory or anything else, and is left as it
    was)."""

    var _exists: Bool

    comptime MADE = MkdirAnswer(False)
    comptime EXISTS = MkdirAnswer(True)

    def __init__(out self, exists: Bool):
        self._exists = exists

    def __eq__(self, other: Self) -> Bool:
        return self._exists == other._exists


def at_cwd() -> Int32:
    """The directory descriptor that names the current directory (AT_FDCWD):
    a relative name given with it is looked up from there, as a plain path
    would be."""
    return external_call["komira_libc_at_fdcwd", Int32]()


def _at_text(call: String, dir: Int32, name: String) -> String:
    return call + "(" + _fd_name(dir) + ", " + _quoted(name) + ")"


def openat(
    dir: Int32, path: String, flags: OpenFlags, mode: Int = 0o600
) raises SysError -> OwnedFd:
    """Open `path` relative to the directory `dir` (openat(2)) with `flags`;
    `mode` is the permission bits of a file `OpenFlags.CREATE` makes (the
    umask applies). The descriptor is close-on-exec.

    Raises a `SysError`: ELOOP for a symbolic link with `NO_FOLLOW`, ENOTDIR
    for a file with `DIRECTORY`, EEXIST for an existing name with `CREATE |
    EXCLUSIVE`, ENOENT for a missing one, EINVAL for `WRITE_ONLY |
    READ_WRITE` or a path holding a NUL byte.
    """
    _check_no_nul("openat", "the path", path)
    var p = path
    # SAFETY: `p` owns its NUL-terminated buffer and outlives the synchronous
    # call; the C side reads the path during the call and keeps no pointer.
    var fd = external_call["komira_libc_openat", Int32](
        dir, p.as_c_string_span().ptr(), flags._bits, Int32(mode)
    )
    if fd < 0:
        raise SysError(_at_text("openat", dir, path), -fd)
    return OwnedFd(fd)


def openat2(
    dir: Int32, path: String, flags: OpenFlags, scope: Resolve
) raises SysError -> OwnedFd:
    """Open `path` relative to the directory `dir` (openat2(2)), every
    component resolved by the kernel as `scope` says, with `flags`. An empty
    path opens `dir` itself. A resolution that a rename or a mount elsewhere
    on the host raced (EAGAIN) is made again, up to 16 times in all, with no
    wait between. The descriptor is close-on-exec.

    Raises a `SysError`: EXDEV for a path that leads out of `dir` under
    `Resolve.BENEATH`, ELOOP for a magic link of `/proc` (or a link with
    `NO_FOLLOW`), ENOENT, ENOTDIR, EAGAIN when renames raced every attempt,
    EINVAL with `OpenFlags.CREATE` (openat2 opens what exists) or for a path
    holding a NUL byte, and ENOSYS where the kernel has no openat2 (before
    Linux 5.6, and on macOS).
    """
    _check_no_nul("openat2", "the path", path)
    var p = path
    # SAFETY: `p` owns its NUL-terminated buffer and outlives the synchronous
    # call; the C side reads the path during the call and keeps no pointer.
    var fd = external_call["komira_libc_openat2", Int32](
        dir, p.as_c_string_span().ptr(), flags._bits, scope._scope
    )
    if fd < 0:
        var how = String("beneath")
        if scope == Resolve.IN_ROOT:
            how = String("in root")
        raise SysError(
            "openat2(" + _fd_name(dir) + ", " + _quoted(path) + ", " + how + ")",
            -fd,
        )
    return OwnedFd(fd)


def mkdirat(dir: Int32, name: String, mode: Int) raises SysError -> MkdirAnswer:
    """Make the directory `name` in the directory `dir` (mkdirat(2)) with the
    permission bits `mode` (the umask applies: set the mode afterwards with
    `fchmodat` to have exactly `mode`).

    A name that exists, whatever it names, answers `MkdirAnswer.EXISTS` and
    is left as it was. Any other failure raises a `SysError` (ENOENT when
    `dir` no longer holds the parent, EACCES, EINVAL for a name holding a
    NUL byte).
    """
    _check_no_nul("mkdirat", "the name", name)
    var n = name
    # SAFETY: `n` owns its NUL-terminated buffer and outlives the synchronous
    # call; the kernel copies the name and keeps no pointer.
    var e = external_call["komira_libc_mkdirat", Int32](
        dir, n.as_c_string_span().ptr(), Int32(mode)
    )
    if e == 0:
        return MkdirAnswer.MADE
    var failed = SysError(_at_text("mkdirat", dir, name), e)
    if failed.errno == Errno.EEXIST:
        return MkdirAnswer.EXISTS
    raise failed^


def unlinkat(dir: Int32, name: String, directory: Bool) raises SysError:
    """Remove `name` from the directory `dir` (unlinkat(2)): an empty
    directory when `directory` (AT_REMOVEDIR), any other file otherwise; a
    symbolic link is removed, not followed.

    Raises a `SysError`: ENOENT for a missing name, EISDIR or ENOTDIR when
    `directory` does not match what the name is, ENOTEMPTY for a directory
    that holds entries, EINVAL for a name holding a NUL byte.
    """
    _check_no_nul("unlinkat", "the name", name)
    var n = name
    var as_dir = Int32(0)
    if directory:
        as_dir = Int32(1)
    # SAFETY: `n` owns its NUL-terminated buffer and outlives the synchronous
    # call; the kernel reads the name and keeps no pointer.
    var e = external_call["komira_libc_unlinkat", Int32](
        dir, n.as_c_string_span().ptr(), as_dir
    )
    if e != 0:
        raise SysError(_at_text("unlinkat", dir, name), e)


def renameat(
    old_dir: Int32, old_name: String, new_dir: Int32, new_name: String
) raises SysError:
    """Give `old_name` in the directory `old_dir` the name `new_name` in the
    directory `new_dir` (renameat(2)), replacing what `new_name` held, in one
    step: a reader sees the old file or the new one, never neither.

    Raises a `SysError`: ENOENT for a missing `old_name`, EXDEV across file
    systems, EISDIR or ENOTEMPTY for a directory in the way, EINVAL for a
    name holding a NUL byte.
    """
    _check_no_nul("renameat", "the old name", old_name)
    _check_no_nul("renameat", "the new name", new_name)
    var a = old_name
    var b = new_name
    # SAFETY: `a` and `b` own their NUL-terminated buffers and outlive the
    # synchronous call; the kernel reads the names and keeps no pointer.
    var e = external_call["komira_libc_renameat", Int32](
        old_dir, a.as_c_string_span().ptr(), new_dir, b.as_c_string_span().ptr()
    )
    if e != 0:
        raise SysError(
            "renameat(" + _fd_name(old_dir) + ", " + _quoted(old_name) + ", "
            + _fd_name(new_dir) + ", " + _quoted(new_name) + ")",
            e,
        )


def symlinkat(target: String, dir: Int32, name: String) raises SysError:
    """Make `name` in the directory `dir` a symbolic link that holds `target`
    (symlinkat(2)); `target` is stored as given and need not exist.

    Raises a `SysError`: EEXIST for a name that exists (it is not replaced),
    ENOENT, EINVAL for a target or a name holding a NUL byte.
    """
    _check_no_nul("symlinkat", "the target", target)
    _check_no_nul("symlinkat", "the name", name)
    var t = target
    var n = name
    # SAFETY: `t` and `n` own their NUL-terminated buffers and outlive the
    # synchronous call; the kernel copies both and keeps no pointer.
    var e = external_call["komira_libc_symlinkat", Int32](
        t.as_c_string_span().ptr(), dir, n.as_c_string_span().ptr()
    )
    if e != 0:
        raise SysError(
            "symlinkat(" + _quoted(target) + ", " + _fd_name(dir) + ", "
            + _quoted(name) + ")",
            e,
        )


def fstatat(dir: Int32, name: String) raises SysError -> Optional[FileStat]:
    """The facts of `name` in the directory `dir` (fstatat(2)), a symbolic
    link described and not followed.

    `None` only when `name` does not exist (ENOENT). Every other failure
    raises a `SysError` (EACCES, ENOTDIR, EINVAL for a name holding a NUL
    byte): a name that cannot be read is not a missing one.
    """
    _check_no_nul("fstatat", "the name", name)
    var n = name
    var facts = List[Int64](length=_STAT_FACTS, fill=Int64(0))
    # SAFETY: `n` owns its NUL-terminated buffer and `facts` its
    # `_STAT_FACTS` slots; both are locals that outlive the synchronous call,
    # which writes the facts and keeps neither pointer.
    var e = external_call["komira_libc_fstatat", Int32](
        dir, n.as_c_string_span().ptr(), facts.unsafe_ptr()
    )
    if e == 0:
        return _stat_from_facts(Span(facts))
    var failed = SysError(_at_text("fstatat", dir, name), e)
    if failed.errno == Errno.ENOENT:
        return None
    raise failed^


def fchownat(dir: Int32, name: String, uid: UInt32, gid: UInt32) raises SysError:
    """Give `name` in the directory `dir` to the user `uid` and the group
    `gid` (fchownat(2)); a symbolic link is changed itself, not followed.

    Raises a `SysError`: EPERM when the caller may not give the file away
    (only a caller with CAP_CHOWN may change its owner), ENOENT, EINVAL for a
    name holding a NUL byte.
    """
    _check_no_nul("fchownat", "the name", name)
    var n = name
    # SAFETY: `n` owns its NUL-terminated buffer and outlives the synchronous
    # call; the kernel reads the name and keeps no pointer.
    var e = external_call["komira_libc_fchownat", Int32](
        dir, n.as_c_string_span().ptr(), uid, gid
    )
    if e != 0:
        raise SysError(
            "fchownat(" + _fd_name(dir) + ", " + _quoted(name) + ", uid "
            + String(Int(uid)) + ", gid " + String(Int(gid)) + ")",
            e,
        )


def fchmodat(dir: Int32, name: String, mode: Int) raises SysError:
    """Set the permission bits of `name` in the directory `dir` to `mode`
    (fchmodat(2)), whatever the umask. A symbolic link is followed: Linux
    cannot change the mode of a link itself.

    Raises a `SysError`: EPERM when the caller does not own the file, ENOENT,
    EINVAL for a name holding a NUL byte.
    """
    _check_no_nul("fchmodat", "the name", name)
    var n = name
    # SAFETY: `n` owns its NUL-terminated buffer and outlives the synchronous
    # call; the kernel reads the name and keeps no pointer.
    var e = external_call["komira_libc_fchmodat", Int32](
        dir, n.as_c_string_span().ptr(), Int32(mode)
    )
    if e != 0:
        raise SysError(
            "fchmodat(" + _fd_name(dir) + ", " + _quoted(name) + ", mode 0o"
            + _octal(mode) + ")",
            e,
        )


def _octal(n: Int) -> String:
    """`n` in base 8 with no prefix: 0o755 is "755"."""
    if n == 0:
        return "0"
    var digits = String()
    var rest = n
    while rest > 0:
        digits = String(rest % 8) + digits.copy()
        rest //= 8
    return digits^
