# macos_sys

Darwin's system calls behind safe functions: the process table through
libproc, the Mach clock and the host's counters, `sysctlbyname`, audit
sessions, the Seatbelt profile, the mount table and its unmount,
`F_BARRIERFSYNC`, the user flags of a file, ACLs and APFS clones. They are
the calls the macOS side of komira-ai/jobscheduler's agent makes in Rust
(`js-agent`'s `mac_supervisor`, `mac_sweep`, `mac_usage`, `mac_accounts`
and `usage` modules, `js-treestore`, `js-mac-probe`, `js-vmm`), ported for
its Mojo rewrite.

Every function raises a `MacSysError` that names the call, with its
arguments, and why: the errno it answered (`code`, and `errno`, libc's
`Errno`, the same on every platform) or a reason in words. A process that
is not there is `None`, never a failure, and a failure is never `None`.

The calls go through one C shim, `_macos_shim.c`. **On a system that is not
Darwin every call answers ENOSYS**: the package builds there, so a program
that runs on both can depend on it, and its callers get a refusal that
names the call. Its tests run on Linux in the pull request's check (the
reading of every answer, and the refusal of every call) and on macOS in
the macOS build of every library after the merge (each call against a
process or a file the test made).

| item | what it is |
|---|---|
| `all_pids` | every process's pid (`proc_listallpids`) |
| `short_info`, `ProcShortInfo` | a process's pid, effective and real uid, whether it is a zombie, and its name (`PROC_PIDT_SHORTBSDINFO`) |
| `start_time_usec` | when a live process started, in microseconds since the epoch (`PROC_PIDTBSDINFO`) |
| `rusage_of`, `ProcRusage` | a process's CPU times in Mach ticks, resident set and footprint (`proc_pid_rusage`, `RUSAGE_INFO_V2`) |
| `open_files_of` | how many descriptors a process holds (`PROC_PIDLISTFDS`) |
| `timebase`, `Timebase` | the Mach clock's ratio of ticks to nanoseconds (`mach_timebase_info`) |
| `cpu_load_ticks`, `CpuTicks` | the host's CPU ticks of each state (`host_statistics`, `HOST_CPU_LOAD_INFO`) |
| `vm_pages`, `VmPages`, `vm_page_bytes` | the host's internal, purgeable, wired and compressed pages, and their size (`host_statistics64`, `HOST_VM_INFO64`) |
| `sysctl_int` | an integer sysctl by name (`sysctlbyname`) |
| `new_audit_session`, `audit_session_of` | a new audit session for this process, and the session of a process (root only) |
| `apply_sandbox_profile` | a Seatbelt profile and its parameters applied to this process for good (`sandbox_init_with_parameters`) |
| `mounted`, `unmount_forced` | the mount points (`getfsstat`), and a forced unmount that does not follow a link |
| `barrier_fsync`, `SyncKind` | `F_BARRIERFSYNC`, or `F_FULLFSYNC` where the file system refuses it, and which of the two the kernel took |
| `FileFlags`, `flags_at`, `change_flags_at`, `change_fd_flags` | the `uchg` and `uappnd` flags of a file, read and changed without following a link |
| `remove_acl_at`, `has_acl` | an ACL removed without following a link, and whether a file has one |
| `clone_at`, `clone_fd_at` | APFS clones of a file or a tree, by name or descriptor, a link cloned as a link |
| `MacSysError` | the error of every call |

## Examples

Read the process table, and what each live process of this user has used.
On a system that is not Darwin the first call is refused ENOSYS:

<!-- mojo-hidden from std.testing import assert_true -->
```mojo
from std.sys.info import CompilationTarget
from libc.process_calls import geteuid
from libc.sys_error import Errno
from macos_sys import (
    all_pids,
    open_files_of,
    rusage_of,
    short_info,
    start_time_usec,
    timebase,
)

try:
    var ratio = timebase()
    for pid in all_pids():
        var info = short_info(pid)
        if not info or info.value().zombie or info.value().uid != geteuid():
            continue  # gone, waiting to be reaped, or another user's
        var used = rusage_of(pid)
        if used:
            var cpu_ns = (
                (used.value().user_ticks + used.value().system_ticks)
                * UInt64(ratio.numer)
                // UInt64(ratio.denom)
            )
            var started = start_time_usec(pid).or_else(0)
            var files = open_files_of(pid).or_else(0)
            print(info.value().name, cpu_ns, started, files)
except e:
    comptime if CompilationTarget.is_linux():
        assert_true(e.errno == Errno.ENOSYS)
        assert_true(String(e) == "mach_timebase_info: ENOSYS (errno 38)")
```

The host's counters and an integer sysctl:

<!-- mojo-hidden from std.testing import assert_true -->
```mojo
from std.sys.info import CompilationTarget
from libc.sys_error import Errno
from macos_sys import cpu_load_ticks, sysctl_int, vm_page_bytes, vm_pages

try:
    var ticks = cpu_load_ticks()
    var pages = vm_pages()
    var nonfile = (
        pages.internal - min(pages.purgeable, pages.internal)
        + pages.wired
        + pages.compressed
    ) * vm_page_bytes()
    print(ticks.user + ticks.system + ticks.nice, nonfile, sysctl_int("hw.memsize"))
except e:
    comptime if CompilationTarget.is_linux():
        assert_true(e.errno == Errno.ENOSYS)
```

Lock a file with `uchg`, clone it by name and by descriptor, unlock and sync
it, and remove its ACL if it has one:

<!-- mojo-hidden from std.testing import assert_true -->
```mojo
from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from libc.at_calls import OpenFlags, at_cwd, openat
from libc.sys_error import Errno
from macos_sys import (
    FileFlags,
    MacSysError,
    SyncKind,
    barrier_fsync,
    change_fd_flags,
    change_flags_at,
    clone_at,
    clone_fd_at,
    flags_at,
    has_acl,
    remove_acl_at,
)

var dir = mkdtemp()
with open(dir + "/src", "w") as f:
    f.write("payload")
var folder = openat(at_cwd(), dir, OpenFlags.DIRECTORY)
var source = openat(folder.raw(), "src", OpenFlags.READ_ONLY)
try:
    change_flags_at(folder.raw(), "src", FileFlags.IMMUTABLE, FileFlags.NONE)
    if not flags_at(folder.raw(), "src").contains(FileFlags.IMMUTABLE):
        raise MacSysError.refused("flags_at", "uchg is not set")
    clone_at(folder.raw(), "src", folder.raw(), "copy")
    clone_fd_at(source.raw(), folder.raw(), "copy2")
    change_fd_flags(source.raw(), FileFlags.NONE, FileFlags.IMMUTABLE)
    if barrier_fsync(source.raw()) == SyncKind.FULL:
        print("this file system flushed the whole disk cache instead")
    if has_acl(source.raw()):
        remove_acl_at(folder.raw(), "src")
except e:
    comptime if CompilationTarget.is_linux():
        assert_true(e.errno == Errno.ENOSYS)
# A call given `fd.raw()` does not keep `fd` open: they are kept to here.
_ = source^
_ = folder^
```

The mount table, a Seatbelt profile and an audit session. A profile is
applied for good; this one allows everything. A new audit session is
root's, and EPERM for anyone else:

<!-- mojo-hidden from std.testing import assert_true -->
```mojo
from std.sys.info import CompilationTarget
from libc.sys_error import Errno
from macos_sys import (
    apply_sandbox_profile,
    audit_session_of,
    mounted,
    new_audit_session,
    unmount_forced,
)

try:
    for point in mounted():
        if point.startswith("/Volumes/komira-example-"):
            unmount_forced(point)
    apply_sandbox_profile('(version 1)(allow default)', ["UNUSED", "1"])
except e:
    comptime if CompilationTarget.is_linux():
        assert_true(e.errno == Errno.ENOSYS)
try:
    var asid = new_audit_session(UInt32(0))
    print(asid, audit_session_of(Int32(1)).or_else(-1))
except e:
    assert_true(e.errno == Errno.EPERM or e.errno == Errno.ENOSYS)
```
