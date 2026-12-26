# =============================================================================
# macos_sys/tests/test_answers_system.mojo -- how the host, audit, sandbox,
# mount and file calls read what the shim answers, on made-up answers.
# =============================================================================
#
# As test_answers_processes does for the process calls: the function each
# public call hands its answers to, given answers no live system is asked
# for, so the tests run on any system. The errnos used (EPERM 1, ENOENT 2,
# ESRCH 3) are the same on Linux and Darwin.
#
# Holds the fields of the timebase, CPU ticks and VM pages taken from their
# own slots and a failed Mach call named by its kern_return_t; a sysctl's
# value and its errno; an audit session's id, a gone process's None and an
# EPERM raised; the sandbox parameters packed as the shim reads them and
# every refusal made before the call (a NUL, a key with no value, too many),
# the library's message as the refusal's reason, cut to its buffer; the
# mount points read from their packed names, the room they are read into;
# `FileFlags`' combination, containment and text; and which sync a barrier
# made, or its errno.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.sys_error import Errno

from macos_sys.audit import _session_answer, _session_of_answer
from macos_sys.files import FileFlags, SyncKind, _flags_answer, _sync_answer
from macos_sys.host import (
    CpuTicks,
    Timebase,
    VmPages,
    _cpu_answer,
    _sysctl_answer,
    _timebase_answer,
    _vm_answer,
)
from macos_sys.mounts import _mount_room, _mounted_answer, _names
from macos_sys.sandbox import _SANDBOX_MAX_PARAMS, _packed, _sandbox_answer

comptime _EPERM: Int64 = -1
comptime _ENOENT: Int64 = -2
comptime _ESRCH: Int64 = -3


def _text_bytes(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    for b in text.as_bytes():
        out.append(b)
    return out^


def test_the_timebase_takes_its_numerator_and_denominator_in_order() raises:
    var words: List[Int64] = [Int64(125), Int64(3)]
    assert_equal(String(_timebase_answer(Int64(0), words)), "Timebase(125/3)")
    var why = String()
    try:
        _ = _timebase_answer(Int64(5), words)
    except e:
        why = String(e)
    assert_equal(why, "mach_timebase_info: kern_return_t 5")


def test_cpu_ticks_take_each_state_from_its_own_slot() raises:
    var words: List[Int64] = [Int64(10), Int64(20), Int64(30), Int64(40)]
    assert_equal(
        String(_cpu_answer(Int64(0), words)),
        "CpuTicks(user=10, system=20, idle=30, nice=40)",
    )
    var why = String()
    try:
        _ = _cpu_answer(Int64(4), words)
    except e:
        why = String(e)
    assert_equal(why, "host_statistics(HOST_CPU_LOAD_INFO): kern_return_t 4")


def test_vm_pages_take_each_count_from_its_own_slot() raises:
    var words: List[Int64] = [Int64(1), Int64(2), Int64(3), Int64(4)]
    assert_equal(
        String(_vm_answer(Int64(0), words)),
        "VmPages(internal=1, purgeable=2, wired=3, compressed=4)",
    )
    var why = String()
    try:
        _ = _vm_answer(_EPERM, words)
    except e:
        why = String(e)
    assert_equal(why, "host_statistics64(HOST_VM_INFO64): EPERM (errno 1)")


def test_a_sysctl_answers_its_value_or_its_errno() raises:
    var words: List[Int64] = [Int64(-1)]
    assert_equal(_sysctl_answer("kern.securelevel", Int64(0), words), Int64(-1))
    var why = String()
    try:
        _ = _sysctl_answer("no.such", _ENOENT, words)
    except e:
        why = String(e)
    assert_equal(why, "sysctlbyname('no.such'): ENOENT (errno 2)")


def test_a_new_audit_session_answers_its_id_or_its_errno() raises:
    var words: List[Int64] = [Int64(100042)]
    assert_equal(_session_answer(UInt32(501), Int64(0), words), Int32(100042))
    var why = String()
    try:
        _ = _session_answer(UInt32(501), _EPERM, words)
    except e:
        why = String(e)
    assert_equal(why, "setaudit_addr(auid 501, AU_ASSIGN_ASID): EPERM (errno 1)")


def test_the_session_of_a_gone_process_is_none_and_eperm_raises() raises:
    var words: List[Int64] = [Int64(7)]
    assert_equal(_session_of_answer(Int32(9), Int64(0), words).value(), Int32(7))
    assert_false(Bool(_session_of_answer(Int32(9), _ESRCH, words)))
    var why = String()
    try:
        _ = _session_of_answer(Int32(9), _EPERM, words)
    except e:
        why = String(e)
    assert_equal(why, "auditon(A_GETPINFO_ADDR, 9): EPERM (errno 1)")


def test_sandbox_parameters_are_packed_each_with_its_nul() raises:
    var packed = _packed("(version 1)", ["DIR", "/tmp/x", "N", ""])
    assert_equal(len(packed), 4 + 7 + 2 + 1)
    var expected = _text_bytes("DIR")
    expected.append(0)
    for b in "/tmp/x".as_bytes():
        expected.append(b)
    expected.append(0)
    expected.append(UInt8(ord("N")))
    expected.append(0)
    expected.append(0)
    for i in range(len(expected)):
        assert_equal(packed[i], expected[i])
    assert_equal(len(_packed("(version 1)", List[String]())), 0)


def test_sandbox_refusals_before_the_call() raises:
    var odd = String()
    try:
        _ = _packed("(version 1)", ["KEY"])
    except e:
        odd = String(e)
    assert_equal(
        odd, "sandbox_init_with_parameters: 1 parameter strings: a key has no value"
    )
    var many = List[String]()
    for _ in range(_SANDBOX_MAX_PARAMS + 2):
        many.append("k")
    var too_many = String()
    try:
        _ = _packed("(version 1)", many)
    except e:
        too_many = String(e)
    assert_equal(
        too_many,
        "sandbox_init_with_parameters: 66 parameter strings: more than 64",
    )
    var most = List[String]()
    for _ in range(_SANDBOX_MAX_PARAMS):
        most.append("k")
    assert_equal(len(_packed("(version 1)", most)), 2 * _SANDBOX_MAX_PARAMS)
    var profile = String()
    try:
        _ = _packed("(version 1)\x00(deny default)", List[String]())
    except e:
        profile = String(e)
    assert_equal(
        profile, "sandbox_init_with_parameters: the profile holds a NUL byte"
    )
    var param = String()
    try:
        _ = _packed("(version 1)", ["K", "a\x00b"])
    except e:
        param = String(e)
    assert_equal(
        param, "sandbox_init_with_parameters: parameter 1 holds a NUL byte"
    )


def test_a_refused_profile_is_raised_with_the_library_message() raises:
    _sandbox_answer(Int64(0), List[UInt8]())
    var message = _text_bytes("unbound variable: nonsense")
    var why = String()
    try:
        _sandbox_answer(Int64(1 + len(message)), message)
    except e:
        why = String(e)
    assert_equal(why, "sandbox_init_with_parameters: unbound variable: nonsense")
    # A length past the buffer is cut to the buffer.
    var cut = String()
    try:
        _sandbox_answer(Int64(100), _text_bytes("abc"))
    except e:
        cut = String(e)
    assert_equal(cut, "sandbox_init_with_parameters: abc")
    var errno = String()
    try:
        _sandbox_answer(_EPERM, message)
    except e:
        errno = String(e)
    assert_equal(errno, "sandbox_init_with_parameters: EPERM (errno 1)")


def test_mount_points_are_read_from_their_packed_names() raises:
    var bytes = _text_bytes("/")
    bytes.append(0)
    for b in "/System/Volumes/Data".as_bytes():
        bytes.append(b)
    bytes.append(0)
    for _ in range(16):
        bytes.append(0)
    var names = _mounted_answer(Int64(2), Int64(2), bytes)
    assert_equal(len(names), 2)
    assert_equal(names[0], "/")
    assert_equal(names[1], "/System/Volumes/Data")
    assert_equal(len(_names(0, bytes)), 0)
    # A count past the names the buffer holds stops at its end.
    var unended = _text_bytes("/a")
    assert_equal(len(_names(3, unended)), 0)


def test_a_failed_mount_count_or_read_is_raised_by_its_errno() raises:
    var count = String()
    try:
        _ = _mounted_answer(_EPERM, Int64(0), List[UInt8]())
    except e:
        count = String(e)
    assert_equal(count, "getfsstat(NULL, 0, MNT_NOWAIT): EPERM (errno 1)")
    var read = String()
    try:
        _ = _mounted_answer(Int64(3), _EPERM, List[UInt8]())
    except e:
        read = String(e)
    assert_equal(read, "getfsstat(MNT_NOWAIT): EPERM (errno 1)")


def test_the_mount_room_is_the_count_and_8_more_and_never_negative() raises:
    assert_equal(_mount_room(Int64(12)), 20)
    assert_equal(_mount_room(Int64(-38)), 8)


def test_file_flags_combine_and_contain() raises:
    var both = FileFlags.IMMUTABLE | FileFlags.APPEND
    assert_true(both.contains(FileFlags.IMMUTABLE))
    assert_true(both.contains(FileFlags.APPEND))
    assert_true(both.contains(FileFlags.NONE))
    assert_false(FileFlags.IMMUTABLE.contains(FileFlags.APPEND))
    assert_false(FileFlags.NONE.contains(FileFlags.IMMUTABLE))
    assert_true(both == FileFlags.APPEND | FileFlags.IMMUTABLE)
    assert_false(both == FileFlags.IMMUTABLE)
    assert_equal(String(FileFlags.NONE), "NONE")
    assert_equal(String(FileFlags.IMMUTABLE), "IMMUTABLE")
    assert_equal(String(FileFlags.APPEND), "APPEND")
    assert_equal(String(both), "IMMUTABLE | APPEND")


def test_flags_are_read_from_their_slot_or_raised_by_errno() raises:
    var words: List[Int64] = [Int64(2)]
    assert_true(
        _flags_answer("fstatat(fd 3, 'f')", Int64(0), words) == FileFlags.APPEND
    )
    var why = String()
    try:
        _ = _flags_answer("fstatat(fd 3, 'f')", _ENOENT, words)
    except e:
        why = String(e)
    assert_equal(why, "fstatat(fd 3, 'f'): ENOENT (errno 2)")


def test_a_sync_answers_which_command_the_kernel_took() raises:
    var call = String("fcntl(fd 3, F_BARRIERFSYNC)")
    assert_true(_sync_answer(call, Int64(0)) == SyncKind.BARRIER)
    assert_true(_sync_answer(call, Int64(1)) == SyncKind.FULL)
    assert_false(SyncKind.BARRIER == SyncKind.FULL)
    assert_equal(String(SyncKind.BARRIER), "F_BARRIERFSYNC")
    assert_equal(String(SyncKind.FULL), "F_FULLFSYNC")
    var why = String()
    try:
        _ = _sync_answer(call, _EPERM)
    except e:
        why = String(e)
        assert_true(e.errno == Errno.EPERM)
    assert_equal(why, "fcntl(fd 3, F_BARRIERFSYNC): EPERM (errno 1)")


def test_the_host_structs_write_their_fields() raises:
    assert_equal(String(Timebase(1, 1)), "Timebase(1/1)")
    assert_equal(
        String(CpuTicks(1, 2, 3, 4)), "CpuTicks(user=1, system=2, idle=3, nice=4)"
    )
    assert_equal(
        String(VmPages(5, 6, 7, 8)),
        "VmPages(internal=5, purgeable=6, wired=7, compressed=8)",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
