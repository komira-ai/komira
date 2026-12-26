# =============================================================================
# macos_sys/host.mojo -- the Mach clock, the host's counters, and sysctl.
# =============================================================================
#
#   * `timebase`: the ratio of the Mach clock's ticks to nanoseconds
#     (`mach_timebase_info`): ticks times `numer` over `denom` are
#     nanoseconds. `rusage_of`'s CPU times are in these ticks.
#   * `cpu_load_ticks`: the host's CPU ticks of each state, summed over its
#     CPUs (`host_statistics`, `HOST_CPU_LOAD_INFO`).
#   * `vm_pages`: the VM statistics a host's non-file memory is counted from
#     (`host_statistics64`, `HOST_VM_INFO64`): the internal (anonymous),
#     purgeable, wired and compressed pages; `vm_page_bytes` is the size of
#     their page.
#   * `sysctl_int`: an integer sysctl by name (`sysctlbyname`), of 4 or 8
#     bytes: `kern.securelevel`, `hw.memsize`.
#
# The host's name port the Mach calls take (`mach_host_self`) is taken by
# the shim for each call and released after it.
# =============================================================================

from macos_sys._ffi import (
    _cpu_load,
    _page_bytes,
    _sysctl_int,
    _timebase,
    _vm_pages,
)
from macos_sys.error import MacSysError, _checked, _mach_checked, _no_nul


@fieldwise_init
struct Timebase(ImplicitlyCopyable, Movable, Writable):
    """The Mach clock's ratio: ticks times `numer` over `denom` are
    nanoseconds."""

    var numer: UInt32
    var denom: UInt32

    def write_to(self, mut writer: Some[Writer]):
        writer.write("Timebase(", self.numer, "/", self.denom, ")")


@fieldwise_init
struct CpuTicks(ImplicitlyCopyable, Movable, Writable):
    """The host's CPU ticks of each state since boot, summed over its CPUs."""

    var user: UInt64
    var system: UInt64
    var idle: UInt64
    var nice: UInt64

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "CpuTicks(user=",
            self.user,
            ", system=",
            self.system,
            ", idle=",
            self.idle,
            ", nice=",
            self.nice,
            ")",
        )


@fieldwise_init
struct VmPages(ImplicitlyCopyable, Movable, Writable):
    """The pages of the host's VM statistics its non-file memory is counted
    from, each a count of pages of `vm_page_bytes()` bytes."""

    var internal: UInt64
    """Anonymous pages: what processes hold that no file backs."""
    var purgeable: UInt64
    """Pages a process marked as ones the system may drop."""
    var wired: UInt64
    """Pages the kernel holds in memory."""
    var compressed: UInt64
    """Pages the compressor holds."""

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "VmPages(internal=",
            self.internal,
            ", purgeable=",
            self.purgeable,
            ", wired=",
            self.wired,
            ", compressed=",
            self.compressed,
            ")",
        )


def _timebase_answer(rc: Int64, words: List[Int64]) raises MacSysError -> Timebase:
    _mach_checked("mach_timebase_info", rc)
    return Timebase(UInt32(words[0]), UInt32(words[1]))


def timebase() raises MacSysError -> Timebase:
    """The Mach clock's ratio of ticks to nanoseconds.

    Raises a `MacSysError`: the call's kern_return_t as its reason, or ENOSYS
    on a system that is not Darwin.
    """
    var words = List[Int64](length=2, fill=Int64(0))
    var rc = _timebase(words)
    return _timebase_answer(rc, words)


def _cpu_answer(rc: Int64, words: List[Int64]) raises MacSysError -> CpuTicks:
    _mach_checked("host_statistics(HOST_CPU_LOAD_INFO)", rc)
    return CpuTicks(
        UInt64(words[0]), UInt64(words[1]), UInt64(words[2]), UInt64(words[3])
    )


def cpu_load_ticks() raises MacSysError -> CpuTicks:
    """The host's CPU ticks of each state since boot, summed over its CPUs.

    Raises a `MacSysError`: the call's kern_return_t as its reason, or ENOSYS
    on a system that is not Darwin.
    """
    var words = List[Int64](length=4, fill=Int64(0))
    var rc = _cpu_load(words)
    return _cpu_answer(rc, words)


def _vm_answer(rc: Int64, words: List[Int64]) raises MacSysError -> VmPages:
    _mach_checked("host_statistics64(HOST_VM_INFO64)", rc)
    return VmPages(
        UInt64(words[0]), UInt64(words[1]), UInt64(words[2]), UInt64(words[3])
    )


def vm_pages() raises MacSysError -> VmPages:
    """The host's internal, purgeable, wired and compressed pages now.

    Raises a `MacSysError`: the call's kern_return_t as its reason, or ENOSYS
    on a system that is not Darwin.
    """
    var words = List[Int64](length=4, fill=Int64(0))
    var rc = _vm_pages(words)
    return _vm_answer(rc, words)


def vm_page_bytes() raises MacSysError -> UInt64:
    """The bytes of a page of the VM statistics (`vm_page_size`).

    Raises a `MacSysError`: ENOSYS on a system that is not Darwin.
    """
    return UInt64(_checked("vm_page_size", _page_bytes()))


def _sysctl_answer(name: String, rc: Int64, words: List[Int64]) raises MacSysError -> Int64:
    _ = _checked("sysctlbyname('" + name + "')", rc)
    return words[0]


def sysctl_int(name: String) raises MacSysError -> Int64:
    """The value of the integer sysctl `name`, of 4 bytes (sign-extended) or
    8.

    Raises a `MacSysError`: ENOENT for a name the kernel does not have,
    EINVAL for a value of another size (a text shorter than 8 bytes),
    ENOMEM for one longer than 8 bytes, ENOSYS on a system that is not
    Darwin; a name that holds a NUL byte, refused before the call.
    """
    _no_nul("sysctlbyname", "the name", name)
    var words = List[Int64](length=1, fill=Int64(0))
    var rc = _sysctl_int(name, words)
    return _sysctl_answer(name, rc, words)
