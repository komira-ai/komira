# =============================================================================
# macos_sys/tests/test_answers_processes.mojo -- how the process calls read
# what the shim answers, on made-up answers.
# =============================================================================
#
# Every public function of processes.mojo makes its calls and hands the
# answers to one function that decides (`_listed`, `_short_answer`,
# `_start_answer`, `_rusage_answer`, `_open_files_answer`). These tests give
# those functions answers no live system is asked for, so they run on any
# system: an errno (as -errno), ESRCH, the shim's short answer, a listing
# that filled its room, a zombie, start times at the top of UInt64. The
# errnos used (EPERM 1, ENOENT 2, ESRCH 3) are the same on Linux and
# Darwin.
#
# Holds `MacSysError`'s text, the room `all_pids` reads into, a pid listing
# cut to what was written and refused when it filled the room, a gone
# process read as None and every other failure raised, the fields of each
# struct taken from their own slots, a command name read to its NUL, and the
# start time's unit and saturation.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.sys_error import Errno

from macos_sys.error import MacSysError, _checked, _mach_checked, _no_nul
from macos_sys.processes import (
    ProcRusage,
    ProcShortInfo,
    _c_text,
    _listed,
    _open_files_answer,
    _pid_room,
    _rusage_answer,
    _short_answer,
    _start_answer,
)

comptime _EPERM: Int64 = -1
comptime _ENOENT: Int64 = -2
comptime _ESRCH: Int64 = -3


def _bytes(text: String, length: Int) -> List[UInt8]:
    """`text`'s bytes, then NULs up to `length`."""
    var out = List[UInt8](length=length, fill=UInt8(0))
    var i = 0
    for b in text.as_bytes():
        out[i] = b
        i += 1
    return out^


def test_an_errno_failure_writes_the_call_and_the_errno_name() raises:
    var e = MacSysError("proc_pidinfo(41, PROC_PIDTBSDINFO)", Int32(1))
    assert_equal(String(e), "proc_pidinfo(41, PROC_PIDTBSDINFO): EPERM (errno 1)")
    assert_equal(e.code, Int32(1))
    assert_true(e.errno == Errno.EPERM)
    assert_equal(e.reason, "")


def test_a_refusal_writes_the_call_and_its_reason() raises:
    var e = MacSysError.refused("sandbox_init_with_parameters", "bad profile")
    assert_equal(String(e), "sandbox_init_with_parameters: bad profile")
    assert_equal(e.code, Int32(0))
    assert_true(e.errno == Errno.OTHER)
    assert_equal(e.reason, "bad profile")


def test_checked_passes_a_success_and_raises_minus_errno() raises:
    assert_equal(_checked("x", Int64(0)), Int64(0))
    assert_equal(_checked("x", Int64(7)), Int64(7))
    var why = String()
    try:
        _ = _checked("unmount('/a')", _ENOENT)
    except e:
        why = String(e)
    assert_equal(why, "unmount('/a'): ENOENT (errno 2)")


def test_mach_checked_names_a_kern_return_and_an_errno() raises:
    _mach_checked("mach_timebase_info", Int64(0))
    var kern = String()
    try:
        _mach_checked("mach_timebase_info", Int64(5))
    except e:
        kern = String(e)
    assert_equal(kern, "mach_timebase_info: kern_return_t 5")
    var errno = String()
    try:
        _mach_checked("mach_timebase_info", _EPERM)
    except e:
        errno = String(e)
    assert_equal(errno, "mach_timebase_info: EPERM (errno 1)")


def test_a_text_holding_a_nul_is_refused_before_any_call() raises:
    _no_nul("unmount", "the path", "/Volumes/a")
    var why = String()
    try:
        _no_nul("unmount", "the path", "/Volumes/a\x00b")
    except e:
        why = String(e)
    assert_equal(why, "unmount: the path holds a NUL byte")


def test_the_pid_room_is_the_count_and_256_more_and_never_negative() raises:
    assert_equal(_pid_room(Int64(1000)), 1256)
    assert_equal(_pid_room(Int64(0)), 256)
    assert_equal(_pid_room(Int64(-38)), 256)


def test_a_pid_listing_is_cut_to_what_was_written() raises:
    var room = List[Int32](length=8, fill=Int32(0))
    room[0] = 1
    room[1] = 77
    room[2] = 412
    var pids = _listed(Int64(2), Int64(3), room^)
    assert_equal(len(pids), 3)
    assert_equal(pids[0], Int32(1))
    assert_equal(pids[1], Int32(77))
    assert_equal(pids[2], Int32(412))


def test_a_pid_listing_that_fills_its_room_is_refused() raises:
    var why = String()
    try:
        _ = _listed(Int64(2), Int64(8), List[Int32](length=8, fill=Int32(0)))
    except e:
        why = String(e)
    assert_equal(
        why,
        "proc_listallpids: more than 6 processes started while the pids were"
        " read",
    )


def test_a_failed_count_or_listing_is_raised_by_its_errno() raises:
    var count = String()
    try:
        _ = _listed(_EPERM, Int64(0), List[Int32](length=4, fill=Int32(0)))
    except e:
        count = String(e)
    assert_equal(count, "proc_listallpids(NULL, 0): EPERM (errno 1)")
    var listing = String()
    try:
        _ = _listed(Int64(1), _EPERM, List[Int32](length=4, fill=Int32(0)))
    except e:
        listing = String(e)
    assert_equal(listing, "proc_listallpids: EPERM (errno 1)")


def test_a_command_name_is_read_to_its_nul() raises:
    assert_equal(_c_text(_bytes("cat", 17)), "cat")
    assert_equal(_c_text(_bytes("", 17)), "")
    var full = List[UInt8]()
    for b in "sixteen-bytes-ab".as_bytes():
        full.append(b)
    assert_equal(_c_text(full), "sixteen-bytes-ab")


def test_short_info_takes_each_field_from_its_own_slot() raises:
    var words: List[Int64] = [Int64(412), Int64(501), Int64(0), Int64(0)]
    var got = _short_answer(Int32(412), Int64(0), words, _bytes("sh", 17))
    assert_true(Bool(got))
    assert_equal(
        String(got.value()),
        "ProcShortInfo(pid=412, uid=501, ruid=0, zombie=False, name=sh)",
    )
    var zombie: List[Int64] = [Int64(9), Int64(0), Int64(0), Int64(1)]
    var gone = _short_answer(Int32(9), Int64(0), zombie, _bytes("x", 17))
    assert_true(gone.value().zombie)


def test_short_info_of_a_gone_process_is_none_and_other_failures_raise() raises:
    var words = List[Int64](length=4, fill=Int64(0))
    var name = List[UInt8](length=17, fill=UInt8(0))
    assert_false(Bool(_short_answer(Int32(9), _ESRCH, words, name)))
    var denied = String()
    try:
        _ = _short_answer(Int32(9), _EPERM, words, name)
    except e:
        denied = String(e)
    assert_equal(denied, "proc_pidinfo(9, PROC_PIDT_SHORTBSDINFO): EPERM (errno 1)")
    var short = String()
    try:
        _ = _short_answer(Int32(9), Int64(1), words, name)
    except e:
        short = String(e)
    assert_equal(
        short,
        "proc_pidinfo(9, PROC_PIDT_SHORTBSDINFO): an answer shorter than its"
        " struct",
    )


def test_a_start_time_is_in_microseconds() raises:
    var words: List[Int64] = [Int64(1_790_000_000), Int64(250_001), Int64(0)]
    var got = _start_answer(Int32(5), Int64(0), words)
    assert_equal(got.value(), UInt64(1_790_000_000_250_001))


def test_a_zombie_or_a_gone_process_has_no_start_time() raises:
    var zombie: List[Int64] = [Int64(1_790_000_000), Int64(1), Int64(1)]
    assert_false(Bool(_start_answer(Int32(5), Int64(0), zombie)))
    var words = List[Int64](length=3, fill=Int64(0))
    assert_false(Bool(_start_answer(Int32(5), _ESRCH, words)))
    var why = String()
    try:
        _ = _start_answer(Int32(5), Int64(1), words)
    except e:
        why = String(e)
    assert_equal(why, "proc_pidinfo(5, PROC_PIDTBSDINFO): an answer shorter than its struct")


def test_a_start_time_saturates_at_the_top_of_uint64() raises:
    # Seconds whose microseconds pass the top.
    var far: List[Int64] = [Int64.MAX, Int64(0), Int64(0)]
    assert_equal(_start_answer(Int32(5), Int64(0), far).value(), UInt64.MAX)
    # Seconds that fit, whose microseconds then pass the top.
    var top_seconds = Int64(UInt64.MAX // 1_000_000)
    var edge: List[Int64] = [top_seconds, Int64(999_999), Int64(0)]
    assert_equal(_start_answer(Int32(5), Int64(0), edge).value(), UInt64.MAX)
    # Exactly at the last whole second, with no microseconds: no saturation.
    var exact: List[Int64] = [top_seconds, Int64(0), Int64(0)]
    assert_equal(
        _start_answer(Int32(5), Int64(0), exact).value(),
        UInt64(top_seconds) * 1_000_000,
    )


def test_rusage_takes_each_field_from_its_own_slot() raises:
    var words: List[Int64] = [
        Int64(11),
        Int64(22),
        Int64(33),
        Int64(44),
        Int64(5_000),
        Int64(6_000),
    ]
    var got = _rusage_answer(Int32(7), Int64(0), words)
    assert_equal(
        String(got.value()),
        "ProcRusage(user_ticks=11, system_ticks=22, child_user_ticks=33,"
        " child_system_ticks=44, resident_bytes=5000, footprint_bytes=6000)",
    )
    assert_false(Bool(_rusage_answer(Int32(7), _ESRCH, words)))
    var why = String()
    try:
        _ = _rusage_answer(Int32(7), _EPERM, words)
    except e:
        why = String(e)
    assert_equal(why, "proc_pid_rusage(7, RUSAGE_INFO_V2): EPERM (errno 1)")


def test_open_files_is_the_count_none_when_gone_and_raises_otherwise() raises:
    assert_equal(_open_files_answer(Int32(3), Int64(7)).value(), UInt64(7))
    # One open descriptor is a count, not the shim's short answer.
    assert_equal(_open_files_answer(Int32(3), Int64(1)).value(), UInt64(1))
    assert_equal(_open_files_answer(Int32(3), Int64(0)).value(), UInt64(0))
    assert_false(Bool(_open_files_answer(Int32(3), _ESRCH)))
    var why = String()
    try:
        _ = _open_files_answer(Int32(3), _EPERM)
    except e:
        why = String(e)
    assert_equal(why, "proc_pidinfo(3, PROC_PIDLISTFDS): EPERM (errno 1)")


def test_the_structs_write_their_fields() raises:
    assert_equal(
        String(ProcShortInfo(Int32(4), 501, 20, True, "cat")),
        "ProcShortInfo(pid=4, uid=501, ruid=20, zombie=True, name=cat)",
    )
    assert_equal(
        String(ProcRusage(1, 2, 3, 4, 5, 6)),
        "ProcRusage(user_ticks=1, system_ticks=2, child_user_ticks=3,"
        " child_system_ticks=4, resident_bytes=5, footprint_bytes=6)",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
