# =============================================================================
# macos_sys/_ffi.mojo -- the calls into _macos_shim.c.
# =============================================================================
#
# FFI-BOUNDARY: this module is the package's only caller of its C shim
#   (`_macos_shim.c`, cxx_library `komira_macos_sys_posix`). Every pointer it
#   passes is one of three things, each owned by the caller of the function
#   here and valid for the synchronous call only: a NUL-terminated copy of a
#   string, held in a local `var` across the call; a `List[Int64]` of the
#   slots the shim function names; or a `List[UInt8]` or `List[Int32]`
#   buffer the shim writes at most `len` entries of. The shim keeps no
#   pointer; what it allocates (a list the kernel's answer is read into, the
#   ACL and the sandbox message the libraries make) it frees before it
#   returns. No wildcard origin, no address cast, nothing here is public.
#
# Each function returns what the shim returns: 0 or a count on success,
# -errno on failure, a positive kern_return_t for a failed Mach call, and
# the two other answers the shim names (`_SHORT`, and 1 + the length of the
# sandbox's message). On a system that is not Darwin every call answers
# -ENOSYS.
# =============================================================================

from std.ffi import external_call

comptime _SHORT: Int64 = 1
"""The answer of a proc_pidinfo shorter than its struct (MACOS_SYS_SHORT)."""


def _pid_count() -> Int64:
    return external_call["komira_macos_sys_pid_count", Int64]()


def _list_pids(mut out: List[Int32]) -> Int64:
    # SAFETY: `out` is the caller's list of `len(out)` pids, alive for the
    # synchronous call; the shim writes at most that many and keeps no
    # pointer.
    return external_call["komira_macos_sys_list_pids", Int64](
        out.unsafe_ptr(), Int64(len(out))
    )


def _short_info(pid: Int32, mut out: List[Int64], mut name: List[UInt8]) -> Int64:
    """Fills `out` (four slots: pid, uid, ruid, zombie) and `name`."""
    out.resize(4, Int64(0))
    # SAFETY: `out` holds four slots and `name` `len(name)` bytes, both the
    # caller's and alive for the synchronous call; the shim writes within
    # them and keeps no pointer.
    return Int64(
        external_call["komira_macos_sys_short_info", Int32](
            pid, out.unsafe_ptr(), name.unsafe_ptr(), Int64(len(name))
        )
    )


def _start_time(pid: Int32, mut out: List[Int64]) -> Int64:
    """Fills `out` (three slots: seconds, microseconds, zombie)."""
    out.resize(3, Int64(0))
    # SAFETY: `out` holds three slots of the caller's, alive for the
    # synchronous call; the shim writes them and keeps no pointer.
    return Int64(
        external_call["komira_macos_sys_start_time", Int32](
            pid, out.unsafe_ptr()
        )
    )


def _rusage(pid: Int32, mut out: List[Int64]) -> Int64:
    """Fills `out` (six slots: four times in ticks, then two sizes)."""
    out.resize(6, Int64(0))
    # SAFETY: `out` holds six slots of the caller's, alive for the
    # synchronous call; the shim writes them and keeps no pointer.
    return Int64(
        external_call["komira_macos_sys_rusage", Int32](pid, out.unsafe_ptr())
    )


def _open_files(pid: Int32) -> Int64:
    return external_call["komira_macos_sys_open_files", Int64](pid)


def _timebase(mut out: List[Int64]) -> Int64:
    """Fills `out` (two slots: numerator, denominator)."""
    out.resize(2, Int64(0))
    # SAFETY: `out` holds two slots of the caller's, alive for the
    # synchronous call; the shim writes them and keeps no pointer.
    return Int64(
        external_call["komira_macos_sys_timebase", Int32](out.unsafe_ptr())
    )


def _cpu_load(mut out: List[Int64]) -> Int64:
    """Fills `out` (four slots: user, system, idle, nice)."""
    out.resize(4, Int64(0))
    # SAFETY: `out` holds four slots of the caller's, alive for the
    # synchronous call; the shim writes them and keeps no pointer.
    return Int64(
        external_call["komira_macos_sys_cpu_load", Int32](out.unsafe_ptr())
    )


def _vm_pages(mut out: List[Int64]) -> Int64:
    """Fills `out` (four slots: internal, purgeable, wired, compressed)."""
    out.resize(4, Int64(0))
    # SAFETY: `out` holds four slots of the caller's, alive for the
    # synchronous call; the shim writes them and keeps no pointer.
    return Int64(
        external_call["komira_macos_sys_vm_pages", Int32](out.unsafe_ptr())
    )


def _page_bytes() -> Int64:
    return external_call["komira_macos_sys_page_bytes", Int64]()


def _sysctl_int(name: String, mut out: List[Int64]) -> Int64:
    """Fills `out` (one slot: the value)."""
    out.resize(1, Int64(0))
    var n = name
    # SAFETY: `n` pins the NUL-terminated name and `out` holds one slot of
    # the caller's, both for the synchronous call only; the shim keeps no
    # pointer.
    var rc = external_call["komira_macos_sys_sysctl_int", Int32](
        n.as_c_string_slice().unsafe_ptr(), out.unsafe_ptr()
    )
    _ = n
    return Int64(rc)


def _audit_new_session(auid: UInt32, mut out: List[Int64]) -> Int64:
    """Fills `out` (one slot: the new session's id)."""
    out.resize(1, Int64(0))
    # SAFETY: `out` holds one slot of the caller's, alive for the synchronous
    # call; the shim writes it and keeps no pointer.
    return Int64(
        external_call["komira_macos_sys_audit_new_session", Int32](
            auid, out.unsafe_ptr()
        )
    )


def _audit_session_of(pid: Int32, mut out: List[Int64]) -> Int64:
    """Fills `out` (one slot: the session's id)."""
    out.resize(1, Int64(0))
    # SAFETY: `out` holds one slot of the caller's, alive for the synchronous
    # call; the shim writes it and keeps no pointer.
    return Int64(
        external_call["komira_macos_sys_audit_session_of", Int32](
            pid, out.unsafe_ptr()
        )
    )


def _sandbox_apply(
    profile: String, params: List[UInt8], count: Int, mut msg: List[UInt8]
) -> Int64:
    var p = profile
    # SAFETY: `p` pins the NUL-terminated profile, `params` (borrowed for
    # this function) holds the `len(params)` bytes of the parameters and
    # `msg` the caller's `len(msg)` bytes, all alive for the synchronous call;
    # the shim reads the first two, writes at most `len(msg)` bytes of the
    # third, and keeps no pointer.
    var rc = external_call["komira_macos_sys_sandbox_apply", Int64](
        p.as_c_string_slice().unsafe_ptr(),
        params.unsafe_ptr(),
        Int64(len(params)),
        Int32(count),
        msg.unsafe_ptr(),
        Int64(len(msg)),
    )
    _ = p
    return rc


def _mount_count() -> Int64:
    return external_call["komira_macos_sys_mount_count", Int64]()


def _mount_points(mut out: List[UInt8], room: Int) -> Int64:
    # SAFETY: `out` is the caller's buffer of `len(out)` bytes, alive for the
    # synchronous call; the shim writes at most that many and keeps no
    # pointer.
    return external_call["komira_macos_sys_mount_points", Int64](
        out.unsafe_ptr(), Int64(len(out)), Int64(room)
    )


def _unmount_forced(path: String) -> Int64:
    var p = path
    # SAFETY: `p` pins the NUL-terminated path for the synchronous call.
    var rc = external_call["komira_macos_sys_unmount_forced", Int32](
        p.as_c_string_slice().unsafe_ptr()
    )
    _ = p
    return Int64(rc)


def _barrier_fsync(fd: Int32) -> Int64:
    return Int64(external_call["komira_macos_sys_barrier_fsync", Int32](fd))


def _flags_at(dirfd: Int32, name: String, mut out: List[Int64]) -> Int64:
    """Fills `out` (one slot: the flag bits)."""
    out.resize(1, Int64(0))
    var n = name
    # SAFETY: `n` pins the NUL-terminated name and `out` holds one slot of
    # the caller's, both for the synchronous call only.
    var rc = external_call["komira_macos_sys_flags_at", Int32](
        dirfd, n.as_c_string_slice().unsafe_ptr(), out.unsafe_ptr()
    )
    _ = n
    return Int64(rc)


def _change_flags_at(dirfd: Int32, name: String, set: Int32, clear: Int32) -> Int64:
    var n = name
    # SAFETY: `n` pins the NUL-terminated name for the synchronous call.
    var rc = external_call["komira_macos_sys_change_flags_at", Int32](
        dirfd, n.as_c_string_slice().unsafe_ptr(), set, clear
    )
    _ = n
    return Int64(rc)


def _change_fd_flags(fd: Int32, set: Int32, clear: Int32) -> Int64:
    return Int64(
        external_call["komira_macos_sys_change_fd_flags", Int32](fd, set, clear)
    )


def _remove_acl_at(dirfd: Int32, name: String) -> Int64:
    var n = name
    # SAFETY: `n` pins the NUL-terminated name for the synchronous call.
    var rc = external_call["komira_macos_sys_remove_acl_at", Int32](
        dirfd, n.as_c_string_slice().unsafe_ptr()
    )
    _ = n
    return Int64(rc)


def _has_acl(fd: Int32) -> Int64:
    return Int64(external_call["komira_macos_sys_has_acl", Int32](fd))


def _clone_at(src_dirfd: Int32, src: String, dst_dirfd: Int32, dst: String) -> Int64:
    var s = src
    var d = dst
    # SAFETY: `s` and `d` pin the NUL-terminated names for the synchronous
    # call.
    var rc = external_call["komira_macos_sys_clone_at", Int32](
        src_dirfd,
        s.as_c_string_slice().unsafe_ptr(),
        dst_dirfd,
        d.as_c_string_slice().unsafe_ptr(),
    )
    _ = s
    _ = d
    return Int64(rc)


def _clone_fd_at(src_fd: Int32, dst_dirfd: Int32, dst: String) -> Int64:
    var d = dst
    # SAFETY: `d` pins the NUL-terminated name for the synchronous call.
    var rc = external_call["komira_macos_sys_clone_fd_at", Int32](
        src_fd, dst_dirfd, d.as_c_string_slice().unsafe_ptr()
    )
    _ = d
    return Int64(rc)
