# =============================================================================
# macos_sys/tests/test_host.mojo -- the Mach clock, the host's counters and
# sysctl, against the host the test runs on.
# =============================================================================
#
# On Darwin: the timebase is a ratio of two positive numbers; the CPU has
# been busy and idle since boot and two readings never go back; the
# non-file pages (internal, wired, compressed) are some memory and less than
# the Mac has (`hw.memsize`, an 8-byte sysctl), with a page of 4 or 16 KiB;
# `hw.ncpu` is a positive 4-byte sysctl; a name the kernel does not have is
# ENOENT and a text sysctl shorter than 8 bytes (`kern.ostype`) is EINVAL.
#
# On any other system each call is refused ENOSYS with its name. A sysctl
# name holding a NUL byte is refused before the call on every system.
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from libc.sys_error import Errno

from macos_sys import (
    cpu_load_ticks,
    sysctl_int,
    timebase,
    vm_page_bytes,
    vm_pages,
)


def test_the_timebase_is_a_ratio_of_two_positive_numbers() raises:
    comptime if CompilationTarget.is_macos():
        var t = timebase()
        assert_true(t.numer > 0 and t.denom > 0, String(t))
    else:
        var why = String()
        try:
            _ = timebase()
        except e:
            why = String(e)
            assert_true(e.errno == Errno.ENOSYS)
        assert_equal(why, "mach_timebase_info: ENOSYS (errno 38)")


def test_the_cpu_ticks_are_read_and_never_go_back() raises:
    comptime if CompilationTarget.is_macos():
        var first = cpu_load_ticks()
        assert_true(first.user > 0 and first.idle > 0, String(first))
        var second = cpu_load_ticks()
        assert_true(
            second.user >= first.user
            and second.system >= first.system
            and second.idle >= first.idle
            and second.nice >= first.nice,
            String(second),
        )
    else:
        var why = String()
        try:
            _ = cpu_load_ticks()
        except e:
            why = String(e)
        assert_equal(why, "host_statistics(HOST_CPU_LOAD_INFO): ENOSYS (errno 38)")


def test_the_non_file_pages_are_some_memory_and_less_than_the_mac_has() raises:
    comptime if CompilationTarget.is_macos():
        var page = vm_page_bytes()
        assert_true(page == 4096 or page == 16384, String(page))
        var pages = vm_pages()
        assert_true(pages.internal > 0 and pages.wired > 0, String(pages))
        var memory = UInt64(sysctl_int("hw.memsize"))
        var nonfile = (pages.internal + pages.wired + pages.compressed) * page
        assert_true(
            nonfile > 0 and nonfile < memory,
            String(nonfile) + " of " + String(memory),
        )
    else:
        var why = String()
        try:
            _ = vm_pages()
        except e:
            why = String(e)
        assert_equal(why, "host_statistics64(HOST_VM_INFO64): ENOSYS (errno 38)")
        var page = String()
        try:
            _ = vm_page_bytes()
        except e:
            page = String(e)
        assert_equal(page, "vm_page_size: ENOSYS (errno 38)")


def test_an_integer_sysctl_is_read_and_others_are_refused() raises:
    var nul = String()
    try:
        _ = sysctl_int("hw.\x00ncpu")
    except e:
        nul = String(e)
    assert_equal(nul, "sysctlbyname: the name holds a NUL byte")
    comptime if CompilationTarget.is_macos():
        assert_true(sysctl_int("hw.ncpu") > 0)
        var missing = String()
        try:
            _ = sysctl_int("komira.no.such.name")
        except e:
            missing = String(e)
            assert_true(e.errno == Errno.ENOENT)
        assert_equal(
            missing, "sysctlbyname('komira.no.such.name'): ENOENT (errno 2)"
        )
        var text = String()
        try:
            _ = sysctl_int("kern.ostype")
        except e:
            text = String(e)
            assert_true(e.errno == Errno.EINVAL)
        assert_equal(text, "sysctlbyname('kern.ostype'): EINVAL (errno 22)")
    else:
        var why = String()
        try:
            _ = sysctl_int("hw.ncpu")
        except e:
            why = String(e)
        assert_equal(why, "sysctlbyname('hw.ncpu'): ENOSYS (errno 38)")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
