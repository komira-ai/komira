# =============================================================================
# test_path_calls.mojo: lstat, readlink, statvfs, and the errno and UTF-8
# helpers the calls share
# =============================================================================
#
# On scratch paths under $TEST_TMPDIR (private to this run): lstat reports a
# file's kind, its permission bits (the special ones as the host's own
# stat(2) reads them back), size and link count; a symbolic
# link is described (a dangling one too) and not followed; a missing path is
# None while a path through a file raises ENOTDIR; readlink returns a target
# as stored and refuses a file, a missing path and a target that is not
# UTF-8; statvfs reports a consistent space and refuses a missing path.
# Errors are compared by exact text.
#
# FFI-BOUNDARY: the test makes its fixtures with libc's `symlink`, `chmod`
# and `mkfifo`: each takes a NUL-terminated path in a list the helper owns
# and frees, kept by no call; none returns a resource.
# =============================================================================

from std.ffi import external_call
from std.os import mkdir, stat
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.errno_text import _errno_name, _errno_text
from libc.path_calls import (
    FileKind,
    FsUsage,
    FileStat,
    _valid_utf8,
    lstat,
    readlink,
    statvfs,
)
from libc.posix import _read_env


def _scratch(tag: String) raises -> String:
    """A new directory for one test under $TEST_TMPDIR, which the runner
    makes private to this run."""
    var root = _read_env("TEST_TMPDIR")
    if root.byte_length() == 0:
        raise Error("TEST_TMPDIR is unset: run under the test runner")
    var d = root + "/path_calls_" + tag
    mkdir(d)
    return d


def _c(bytes: Span[UInt8, _]) -> List[UInt8]:
    """`bytes` and a NUL: a C path, which may hold any bytes."""
    var out = List[UInt8](capacity=len(bytes) + 1)
    for i in range(len(bytes)):
        out.append(bytes[i])
    out.append(UInt8(0))
    return out^


def _symlink_bytes(target: Span[UInt8, _], path: String) -> Bool:
    """symlink(2) with a target of raw bytes; False when the file system
    refuses it."""
    var t = _c(target)
    var p = _c(path.as_bytes())
    # SAFETY: `t` and `p` are NUL-terminated locals that outlive the
    # synchronous call, which copies both.
    var rc = external_call["symlink", Int32](t.unsafe_ptr(), p.unsafe_ptr())
    return rc == 0


def _symlink(target: String, path: String) raises:
    if not _symlink_bytes(target.as_bytes(), path):
        raise Error("symlink(" + target + ", " + path + ") failed")


def _chmod(path: String, mode: Int) raises:
    var p = _c(path.as_bytes())
    # SAFETY: `p` is a NUL-terminated local that outlives the synchronous
    # call. mode_t is 32 bits on Linux and 16 on macOS; the value fits both.
    var rc = external_call["chmod", Int32](p.unsafe_ptr(), UInt32(mode))
    if rc != 0:
        raise Error("chmod(" + path + ") failed")


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _bytes(*values: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for v in values:
        out.append(UInt8(v))
    return out^


def test_lstat_reports_a_file() raises:
    var d = _scratch("file")
    _write(d + "/f", "hello")
    _chmod(d + "/f", 0o640)
    var st = lstat(d + "/f").value()
    assert_true(st.kind == FileKind.REGULAR)
    assert_equal(st.mode, 0o640)
    assert_equal(st.size, 5)
    assert_equal(st.link_count, 1)
    assert_true(st.mtime_ns > 0)
    assert_true(st.inode > 0)
    # The owner and the group are the ones the host's own stat(2) reads.
    var host = stat(d + "/f")
    assert_equal(Int(st.uid), Int(host.st_uid))
    assert_equal(Int(st.gid), Int(host.st_gid))
    # The set-user-id bit is a permission bit too, but a host may clear it
    # (a job sandbox that refuses set-user-id files does): lstat must report
    # the bits the file really has, as the host's own stat(2) reads them back.
    _chmod(d + "/f", 0o4755)
    var kept = Int(stat(d + "/f").st_mode) & 0o7777
    assert_equal(kept & 0o777, 0o755)
    assert_equal(lstat(d + "/f").value().mode, kept)
    assert_true(st == st)
    assert_false(st != st)


def test_lstat_reports_a_directory_with_its_sticky_bit() raises:
    var d = _scratch("dir")
    mkdir(d + "/sub")
    _chmod(d + "/sub", 0o1750)
    var st = lstat(d + "/sub").value()
    assert_true(st.kind == FileKind.DIRECTORY)
    assert_equal(st.mode, 0o1750)


def test_lstat_describes_a_symlink_and_does_not_follow_it() raises:
    var d = _scratch("link")
    _write(d + "/target", "a longer body than the name")
    _symlink("target", d + "/to_target")
    _symlink("nowhere/at/all", d + "/dangling")
    var st = lstat(d + "/to_target").value()
    assert_true(st.kind == FileKind.SYMLINK)
    assert_equal(st.size, 6, "a link's size is its target's length")
    var dangling = lstat(d + "/dangling").value()
    assert_true(dangling.kind == FileKind.SYMLINK)
    assert_equal(dangling.size, 14)


def test_lstat_of_a_missing_path_is_none() raises:
    var d = _scratch("missing")
    assert_false(Bool(lstat(d + "/absent")))


def test_lstat_through_a_file_raises_enotdir() raises:
    var d = _scratch("enotdir")
    _write(d + "/f", "x")
    var message = String("no error")
    try:
        _ = lstat(d + "/f/inside")
    except e:
        message = String(e)
    assert_equal(message, "lstat('" + d + "/f/inside'): ENOTDIR (errno 20)")


def test_other_kinds_answer_other() raises:
    var d = _scratch("fifo")
    var pipe = d + "/pipe"
    var p = _c(pipe.as_bytes())
    # SAFETY: `p` is a NUL-terminated local that outlives the synchronous
    # call, which copies it.
    var rc = external_call["mkfifo", Int32](p.unsafe_ptr(), UInt32(0o600))
    assert_equal(Int(rc), 0, "mkfifo")
    assert_true(lstat(d + "/pipe").value().kind == FileKind.OTHER)


def test_readlink_returns_the_target_as_stored() raises:
    var d = _scratch("readlink")
    _symlink("a/b/../c", d + "/l")
    assert_equal(readlink(d + "/l"), "a/b/../c")
    var long_target = String("")
    for _ in range(100):
        long_target += "0123456789"
    _symlink(long_target, d + "/long")
    assert_equal(readlink(d + "/long"), long_target)
    _symlink("café", d + "/accent")
    assert_equal(readlink(d + "/accent"), "café")


def test_readlink_refuses_a_file_and_a_missing_path() raises:
    var d = _scratch("readlink_bad")
    _write(d + "/f", "x")
    var file_error = String("no error")
    try:
        _ = readlink(d + "/f")
    except e:
        file_error = String(e)
    assert_equal(file_error, "readlink('" + d + "/f'): EINVAL (errno 22)")
    var missing_error = String("no error")
    try:
        _ = readlink(d + "/absent")
    except e:
        missing_error = String(e)
    assert_equal(missing_error, "readlink('" + d + "/absent'): ENOENT (errno 2)")


def test_readlink_refuses_a_target_that_is_not_utf8() raises:
    var d = _scratch("readlink_utf8")
    var target = _bytes(0x61, 0xFF, 0x62)
    var made = _symlink_bytes(Span(target), d + "/bad")
    if not made:
        # Some file systems refuse such a name themselves; then no target
        # can reach readlink, which is what the refusal guards.
        print("the file system refused a target that is not UTF-8")
        return
    var message = String("no error")
    try:
        _ = readlink(d + "/bad")
    except e:
        message = String(e)
    assert_equal(message, "readlink('" + d + "/bad'): the target is not UTF-8")


def test_statvfs_reports_a_consistent_space() raises:
    var d = _scratch("statvfs")
    var usage = statvfs(d)
    assert_true(usage.block_size > 0)
    assert_true(usage.total_bytes > 0)
    assert_true(usage.free_bytes <= usage.total_bytes)
    assert_true(usage.available_bytes <= usage.free_bytes)
    assert_true(usage.free_inodes <= usage.total_inodes)
    assert_true(usage == usage)
    assert_false(usage != usage)
    assert_true(usage != FsUsage(0, 0, 0, 0, 0, 0))


def test_statvfs_of_a_missing_path_raises_enoent() raises:
    var d = _scratch("statvfs_missing")
    var message = String("no error")
    try:
        _ = statvfs(d + "/absent")
    except e:
        message = String(e)
    assert_equal(message, "statvfs('" + d + "/absent'): ENOENT (errno 2)")


def test_errno_text_names_the_errno() raises:
    assert_equal(_errno_text(Int32(2)), "ENOENT (errno 2)")
    assert_equal(_errno_name(Int32(17)), "EEXIST")
    assert_equal(_errno_name(Int32(99999)), "E?")


def test_file_stats_and_kinds_compare_by_value() raises:
    var a = FileStat(FileKind.REGULAR, 0o644, 1, 2, 3, 4, 1, 1000, 1000)
    var b = FileStat(FileKind.REGULAR, 0o644, 1, 2, 3, 4, 2, 1000, 1000)
    assert_true(a != b)
    assert_false(a == b)
    # The owner and the group are facts of their own.
    var other_owner = FileStat(FileKind.REGULAR, 0o644, 1, 2, 3, 4, 1, 0, 1000)
    var other_group = FileStat(FileKind.REGULAR, 0o644, 1, 2, 3, 4, 1, 1000, 0)
    assert_true(a != other_owner)
    assert_true(a != other_group)
    assert_true(a == FileStat(FileKind.REGULAR, 0o644, 1, 2, 3, 4, 1, 1000, 1000))
    assert_true(FileKind.REGULAR != FileKind.DIRECTORY)


def test_valid_utf8_accepts_well_formed_text() raises:
    assert_true(_valid_utf8(Span(_bytes())))
    assert_true(_valid_utf8("plain".as_bytes()))
    # Two, three and four bytes, at the edges of each range.
    assert_true(_valid_utf8(Span(_bytes(0xC2, 0x80))))
    assert_true(_valid_utf8(Span(_bytes(0xDF, 0xBF))))
    assert_true(_valid_utf8(Span(_bytes(0xE0, 0xA0, 0x80))))
    assert_true(_valid_utf8(Span(_bytes(0xE1, 0x80, 0x80))))
    assert_true(_valid_utf8(Span(_bytes(0xED, 0x9F, 0xBF))))
    assert_true(_valid_utf8(Span(_bytes(0xEF, 0xBF, 0xBF))))
    assert_true(_valid_utf8(Span(_bytes(0xF0, 0x90, 0x80, 0x80))))
    assert_true(_valid_utf8(Span(_bytes(0xF3, 0xBF, 0xBF, 0xBF))))
    assert_true(_valid_utf8(Span(_bytes(0xF4, 0x8F, 0xBF, 0xBF))))


def test_valid_utf8_refuses_malformed_text() raises:
    # A continuation byte with no lead, and leads that are never valid.
    assert_false(_valid_utf8(Span(_bytes(0x80))))
    assert_false(_valid_utf8(Span(_bytes(0xC0, 0x80))))
    assert_false(_valid_utf8(Span(_bytes(0xC1, 0xBF))))
    assert_false(_valid_utf8(Span(_bytes(0xF5, 0x80, 0x80, 0x80))))
    assert_false(_valid_utf8(Span(_bytes(0xFF))))
    # Overlong three- and four-byte forms.
    assert_false(_valid_utf8(Span(_bytes(0xE0, 0x9F, 0xBF))))
    assert_false(_valid_utf8(Span(_bytes(0xF0, 0x8F, 0xBF, 0xBF))))
    # A surrogate, and a value above U+10FFFF.
    assert_false(_valid_utf8(Span(_bytes(0xED, 0xA0, 0x80))))
    assert_false(_valid_utf8(Span(_bytes(0xF4, 0x90, 0x80, 0x80))))
    # A sequence cut short, and a bad later continuation byte.
    assert_false(_valid_utf8(Span(_bytes(0xE1, 0x80))))
    assert_false(_valid_utf8(Span(_bytes(0xE1, 0x80, 0x41))))
    assert_false(_valid_utf8(Span(_bytes(0xF1, 0x80, 0x80, 0xC0))))
    assert_false(_valid_utf8(Span(_bytes(0xC2, 0x41))))


def main() raises:
    var suite = TestSuite()
    suite.test[test_lstat_reports_a_file]()
    suite.test[test_lstat_reports_a_directory_with_its_sticky_bit]()
    suite.test[test_lstat_describes_a_symlink_and_does_not_follow_it]()
    suite.test[test_lstat_of_a_missing_path_is_none]()
    suite.test[test_lstat_through_a_file_raises_enotdir]()
    suite.test[test_other_kinds_answer_other]()
    suite.test[test_readlink_returns_the_target_as_stored]()
    suite.test[test_readlink_refuses_a_file_and_a_missing_path]()
    suite.test[test_readlink_refuses_a_target_that_is_not_utf8]()
    suite.test[test_statvfs_reports_a_consistent_space]()
    suite.test[test_statvfs_of_a_missing_path_raises_enoent]()
    suite.test[test_errno_text_names_the_errno]()
    suite.test[test_file_stats_and_kinds_compare_by_value]()
    suite.test[test_valid_utf8_accepts_well_formed_text]()
    suite.test[test_valid_utf8_refuses_malformed_text]()
    suite^.run()
