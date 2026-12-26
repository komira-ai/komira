# =============================================================================
# process_calls.mojo: the ids, limits and priority of a process; kill; execv
# =============================================================================
#
# `geteuid` and `getegid`; `setuid`, `setgid` and `setgroups`, which set the
# real, effective and saved ids together, so a dropped privilege cannot be
# taken back; `setrlimit` of one `Resource`; `getpriority` and
# `setpriority`, the nice value; `kill` and `kill_group`; and `execv`.
#
# Threads: `setuid`, `setgid` and `setgroups` are the system calls
# themselves and change the calling thread only, as the Rust agent's
# `set_thread_res_uid` does (glibc's setuid(3) would change every thread of
# the process): a thread that searches a directory as a job's user takes the
# ids for good and ends, and the rest of the process keeps its own.
# `getpriority` and `setpriority` read and set the calling thread's nice.
# These five are Linux's: on macOS each raises ENOSYS.
#
# A failure raises a `SysError` naming the call and its arguments:
# "setuid(0): EPERM (errno 1)". An argument the kernel would read as
# something else is refused before any call, with EINVAL: a pid below 1 for
# `kill` (0 and -1 name a group and every process), a group below 2 for
# `kill_group` (1 would be sent as -1, every process), an `execv` with no
# argument, or a path or an argument holding a NUL byte.
#
# FFI-BOUNDARY: `komira_libc_geteuid`, `komira_libc_getegid`,
# `komira_libc_setuid`, `komira_libc_setgid`, `komira_libc_setrlimit`,
# `komira_libc_setpriority` and `komira_libc_kill` take and return integers
# only. `komira_libc_setgroups` reads the caller's span of ids,
# `komira_libc_getpriority` writes one value into a local list, and
# `komira_libc_execv` reads a NUL-terminated path and a local byte list of
# NUL-ended arguments, out of which it builds the argument vector it frees
# when the exec fails (native/komira_libc_host.c). The calling function owns
# each buffer and frees it when it returns; the C side keeps no pointer.
# =============================================================================

from std.ffi import external_call

from libc.sys_error import SysError, _check_no_nul, _einval, _quoted


@fieldwise_init
struct Resource(Equatable, ImplicitlyCopyable):
    """A resource `setrlimit` limits: `FILE_SIZE` (RLIMIT_FSIZE, the largest
    file the process may write, in bytes), `PROCESSES` (RLIMIT_NPROC, the
    processes its real user may have) and `OPEN_FILES` (RLIMIT_NOFILE, one
    more than the largest descriptor it may open)."""

    var _kind: Int32

    comptime FILE_SIZE = Resource(1)
    comptime PROCESSES = Resource(2)
    comptime OPEN_FILES = Resource(3)

    def __eq__(self, other: Self) -> Bool:
        return self._kind == other._kind


@fieldwise_init
struct Signal(Equatable, ImplicitlyCopyable):
    """A signal `kill` sends: `KILL` (SIGKILL, which cannot be caught) or
    `TERM` (SIGTERM, a request to end)."""

    var _kind: Int32

    comptime KILL = Signal(1)
    comptime TERM = Signal(2)

    def __eq__(self, other: Self) -> Bool:
        return self._kind == other._kind


def geteuid() -> UInt32:
    """The effective user id of this process."""
    return external_call["komira_libc_geteuid", UInt32]()


def getegid() -> UInt32:
    """The effective group id of this process."""
    return external_call["komira_libc_getegid", UInt32]()


def setuid(uid: UInt32) raises SysError:
    """Make the real, effective and saved user id `uid` of the calling
    thread only (see the module header). Only a caller with
    CAP_SETUID may name an id other than its own.

    Raises a `SysError` (EPERM when the caller may not; ENOSYS on macOS).
    """
    var e = external_call["komira_libc_setuid", Int32](uid)
    if e != 0:
        raise SysError("setuid(" + String(Int(uid)) + ")", e)


def setgid(gid: UInt32) raises SysError:
    """Make the real, effective and saved group id `gid` of the calling
    thread only. Only a caller with CAP_SETGID may name an id other
    than its own.

    Raises a `SysError` (EPERM when the caller may not; ENOSYS on macOS).
    """
    var e = external_call["komira_libc_setgid", Int32](gid)
    if e != 0:
        raise SysError("setgid(" + String(Int(gid)) + ")", e)


def setgroups(gids: Span[UInt32, _]) raises SysError:
    """Make `gids` the supplementary groups of the calling thread only; an
    empty span leaves none. Only a caller with CAP_SETGID may.

    Raises a `SysError` (EPERM when the caller may not, EINVAL for more than
    the kernel's NGROUPS_MAX; ENOSYS on macOS).
    """
    # SAFETY: `gids` is borrowed for the synchronous call, which reads
    # `len(gids)` ids from it (none when empty) and keeps no pointer.
    var e = external_call["komira_libc_setgroups", Int32](
        gids.unsafe_ptr(), Int64(len(gids))
    )
    if e != 0:
        var listed = String()
        for i in range(len(gids)):
            if i > 0:
                listed += ", "
            listed += String(Int(gids[i]))
        raise SysError("setgroups([" + listed + "])", e)


def _resource_name(resource: Resource) -> String:
    if resource == Resource.FILE_SIZE:
        return "RLIMIT_FSIZE"
    if resource == Resource.PROCESSES:
        return "RLIMIT_NPROC"
    return "RLIMIT_NOFILE"


def setrlimit(resource: Resource, soft: UInt64, hard: UInt64) raises SysError:
    """Limit `resource` to `soft`, which the process may raise up to `hard`
    (setrlimit(2)). Any caller may lower either; only a caller with
    CAP_SYS_RESOURCE may raise `hard`. Setting both to one value fixes the
    limit for the process and every child it starts.

    Raises a `SysError` (EINVAL when `soft` is above `hard`, EPERM when the
    caller may not raise `hard`).
    """
    var e = external_call["komira_libc_setrlimit", Int32](
        resource._kind, soft, hard
    )
    if e != 0:
        raise SysError(
            "setrlimit(" + _resource_name(resource) + ", soft " + String(soft)
            + ", hard " + String(hard) + ")",
            e,
        )


def getpriority() raises SysError -> Int:
    """The nice value of the calling thread, from -20 (first served) to 19
    (last) (getpriority(2), PRIO_PROCESS).

    Raises a `SysError` when the call fails (ENOSYS on macOS).
    """
    var out = List[Int64](length=1, fill=Int64(0))
    # SAFETY: `out` is a local of one slot that outlives the synchronous
    # call, which writes it and keeps no pointer.
    var e = external_call["komira_libc_getpriority", Int32](out.unsafe_ptr())
    if e != 0:
        raise SysError("getpriority()", e)
    return Int(out[0])


def setpriority(nice: Int) raises SysError:
    """Set the nice value of the calling thread to `nice` (setpriority(2),
    PRIO_PROCESS). The kernel keeps it within -20 to
    19. Any caller may raise it; only a caller with CAP_SYS_NICE may lower
    it.

    Raises a `SysError` (EACCES or EPERM when the caller may not lower it;
    ENOSYS on macOS).
    """
    var e = external_call["komira_libc_setpriority", Int32](Int32(nice))
    if e != 0:
        raise SysError("setpriority(" + String(nice) + ")", e)


def _signal_name(signal: Signal) -> String:
    if signal == Signal.KILL:
        return "SIGKILL"
    return "SIGTERM"


def kill(pid: Int32, signal: Signal) raises SysError:
    """Send `signal` to the process `pid` (kill(2)). A pid below 1 is refused
    before any call (EINVAL): kill(2) reads 0 as the caller's own group and
    -1 as every process.

    Raises a `SysError`: ESRCH when there is no such process (one already
    gone), EPERM when the caller may not signal it.
    """
    var e = external_call["komira_libc_kill", Int32](
        pid, signal._kind, Int32(0)
    )
    if e != 0:
        raise SysError(
            "kill(" + String(Int(pid)) + ", " + _signal_name(signal) + ")", e
        )


def kill_group(pgid: Int32, signal: Signal) raises SysError:
    """Send `signal` to every process of the process group `pgid` (kill(2) of
    `-pgid`). A group id below 2 is refused before any call (EINVAL): 0
    would be kill(0), the caller's own group, and 1 would be kill(-1), every
    process the caller may signal.

    Raises a `SysError`: ESRCH when no process is in the group.
    """
    var e = external_call["komira_libc_kill", Int32](
        pgid, signal._kind, Int32(1)
    )
    if e != 0:
        raise SysError(
            "kill_group(" + String(Int(pgid)) + ", " + _signal_name(signal)
            + ")",
            e,
        )


def execv(path: String, args: List[String]) raises SysError:
    """Replace this process with the program `path` (execv(3)): `args` is its
    argument vector, the first being the name it is run as, and the
    environment is this process's. Returns only by raising, when the exec
    failed.

    Raises a `SysError`: ENOENT for a missing program, EACCES for a file
    that is not executable, EINVAL for no argument at all or for a path or
    an argument holding a NUL byte (before any call).
    """
    var call = "execv(" + _quoted(path) + ")"
    _check_no_nul(call, "the path", path)
    var packed = List[UInt8]()
    for i in range(len(args)):
        _check_no_nul(call, "argument " + String(i), args[i])
        for b in args[i].as_bytes():
            packed.append(b)
        packed.append(0)
    if len(args) == 0:
        raise SysError(call + ": no argument, not even the program's name", _einval())
    var p = path
    # SAFETY: `p` owns its NUL-terminated buffer and `packed` its bytes; both
    # are locals that outlive the synchronous call. On success the process
    # image is replaced; on failure the C side has freed the vector it built
    # and keeps no pointer.
    var e = external_call["komira_libc_execv", Int32](
        p.as_c_string_span().ptr(),
        packed.unsafe_ptr(),
        Int64(len(packed)),
        Int64(len(args)),
    )
    raise SysError(call^, e)
