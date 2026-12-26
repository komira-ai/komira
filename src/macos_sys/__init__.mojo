# =============================================================================
# macos_sys -- Darwin's calls behind safe functions.
# =============================================================================
#
#   * The process table through libproc: `all_pids`, `short_info`
#     (`ProcShortInfo`), `start_time_usec`, `rusage_of` (`ProcRusage`),
#     `open_files_of` (processes.mojo).
#   * The Mach clock and the host's counters: `timebase` (`Timebase`),
#     `cpu_load_ticks` (`CpuTicks`), `vm_pages` (`VmPages`) and
#     `vm_page_bytes`; and `sysctl_int` (host.mojo).
#   * Audit sessions: `new_audit_session`, `audit_session_of` (audit.mojo).
#   * The Seatbelt profile: `apply_sandbox_profile` (sandbox.mojo).
#   * The mount table: `mounted`, `unmount_forced` (mounts.mojo).
#   * Files: `barrier_fsync` (`SyncKind`); the user flags (`FileFlags`,
#     `flags_at`, `change_flags_at`, `change_fd_flags`); ACLs
#     (`remove_acl_at`, `has_acl`) (files.mojo); APFS clones (`clone_at`,
#     `clone_fd_at`, clone.mojo).
#
# Every call raises a `MacSysError` (error.mojo) that names the call and
# why. The calls go through one C shim, `_macos_shim.c`, called from
# `_ffi.mojo` only. On a system that is not Darwin the shim answers every
# call with ENOSYS, so the package builds everywhere and its callers get a
# refusal that names the call.
#
# Deps: `libc` (the `Errno` of `MacSysError`, and the errno names it
# writes).
# =============================================================================

from macos_sys.audit import audit_session_of, new_audit_session
from macos_sys.clone import clone_at, clone_fd_at
from macos_sys.error import MacSysError
from macos_sys.files import (
    FileFlags,
    SyncKind,
    barrier_fsync,
    change_fd_flags,
    change_flags_at,
    flags_at,
    has_acl,
    remove_acl_at,
)
from macos_sys.host import (
    CpuTicks,
    Timebase,
    VmPages,
    cpu_load_ticks,
    sysctl_int,
    timebase,
    vm_page_bytes,
    vm_pages,
)
from macos_sys.mounts import mounted, unmount_forced
from macos_sys.processes import (
    ProcRusage,
    ProcShortInfo,
    all_pids,
    open_files_of,
    rusage_of,
    short_info,
    start_time_usec,
)
from macos_sys.sandbox import apply_sandbox_profile
