# =============================================================================
# test_dir_walk.mojo: list_dir and walk_dir
# =============================================================================
#
# On scratch trees under $TEST_TMPDIR (private to this run): list_dir gives
# every entry with its kind, permission bits and size, in byte order of the
# names; walk_dir gives every entry below the root by relative path,
# bottom-up, and never enters a symbolic link (a link to its own folder
# does not loop); a missing root and a root that is a file raise by exact
# text; a directory whose records outgrow the first buffer is read again
# whole, and one that keeps outgrowing it raises; a name that is not UTF-8
# is refused by name.
#
# FFI-BOUNDARY: the test makes its fixtures with libc's `symlink`, `chmod`,
# `creat` and `close`: each takes a NUL-terminated path in a list the
# helper owns and frees, kept by no call; the one descriptor `creat` gives
# is closed by the same test.
# =============================================================================

from std.ffi import external_call
from std.os import mkdir
from std.testing import TestSuite, assert_equal, assert_true

from libc.dir_walk import DirEntry, _list_dir_reading, list_dir, walk_dir
from libc.path_calls import FileKind
from libc.posix import _read_env


def _scratch(tag: String) raises -> String:
    """A new directory for one test under $TEST_TMPDIR, which the runner
    makes private to this run."""
    var root = _read_env("TEST_TMPDIR")
    if root.byte_length() == 0:
        raise Error("TEST_TMPDIR is unset: run under the test runner")
    var d = root + "/dir_walk_" + tag
    mkdir(d)
    return d


def _c(bytes: Span[UInt8, _]) -> List[UInt8]:
    """`bytes` and a NUL: a C path, which may hold any bytes."""
    var out = List[UInt8](capacity=len(bytes) + 1)
    for i in range(len(bytes)):
        out.append(bytes[i])
    out.append(UInt8(0))
    return out^


def _symlink(target: String, path: String) raises:
    var t = _c(target.as_bytes())
    var p = _c(path.as_bytes())
    # SAFETY: `t` and `p` are NUL-terminated locals that outlive the
    # synchronous call, which copies both.
    var rc = external_call["symlink", Int32](t.unsafe_ptr(), p.unsafe_ptr())
    if rc != 0:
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


def _paths(entries: List[DirEntry]) -> String:
    """The entries' paths joined with "|", to compare a whole listing."""
    var out = String("")
    for i in range(len(entries)):
        if i > 0:
            out += "|"
        out += entries[i].path
    return out^


def _error_of_list(path: String) -> String:
    try:
        _ = list_dir(path)
    except e:
        return String(e)
    return String("no error")


def _error_of_walk(path: String) -> String:
    try:
        _ = walk_dir(path)
    except e:
        return String(e)
    return String("no error")


def test_list_dir_gives_each_entry_in_byte_order() raises:
    var d = _scratch("list")
    _write(d + "/b", "abc")
    _chmod(d + "/b", 0o600)
    mkdir(d + "/a")
    _symlink("a", d + "/c")
    _write(d + "/Z", "")
    _write(d + "/é", "")
    var entries = list_dir(d)
    assert_equal(_paths(entries), "Z|a|b|c|é")
    assert_true(entries[1].stat.kind == FileKind.DIRECTORY)
    assert_true(entries[2].stat.kind == FileKind.REGULAR)
    assert_equal(entries[2].stat.mode, 0o600)
    assert_equal(entries[2].stat.size, 3)
    assert_true(entries[3].stat.kind == FileKind.SYMLINK)
    assert_equal(entries[3].stat.size, 1)


def test_list_dir_of_an_empty_directory_is_empty() raises:
    var d = _scratch("empty")
    assert_equal(len(list_dir(d)), 0)
    assert_equal(len(walk_dir(d)), 0)


def test_walk_dir_is_bottom_up_and_does_not_follow_links() raises:
    var d = _scratch("walk")
    mkdir(d + "/a")
    _write(d + "/a/x", "1")
    mkdir(d + "/a/y")
    _write(d + "/a/y/z", "22")
    _write(d + "/b", "333")
    # A link to the root's own folder: entering it would never end.
    _symlink(".", d + "/a/loop")
    _symlink("a", d + "/l")
    var entries = walk_dir(d)
    assert_equal(_paths(entries), "a/loop|a/x|a/y/z|a/y|a|b|l")
    assert_true(entries[0].stat.kind == FileKind.SYMLINK)
    assert_equal(entries[2].stat.size, 2)
    assert_true(entries[3].stat.kind == FileKind.DIRECTORY)
    assert_true(entries[6].stat.kind == FileKind.SYMLINK)


def test_a_missing_root_raises_enoent() raises:
    var d = _scratch("missing")
    var expected = "list_dir('" + d + "/absent'): ENOENT (errno 2)"
    assert_equal(_error_of_list(d + "/absent"), expected)
    assert_equal(_error_of_walk(d + "/absent"), expected)


def test_a_file_as_root_raises_enotdir() raises:
    var d = _scratch("file_root")
    _write(d + "/f", "x")
    assert_equal(
        _error_of_list(d + "/f"), "list_dir('" + d + "/f'): ENOTDIR (errno 20)"
    )


def test_records_past_the_first_buffer_are_read_again_whole() raises:
    var d = _scratch("grow")
    _write(d + "/one", "")
    _write(d + "/two", "")
    var entries = _list_dir_reading(d, 1, 2)
    assert_equal(_paths(entries), "one|two")
    var message = String("no error")
    try:
        _ = _list_dir_reading(d, 1, 1)
    except e:
        message = String(e)
    assert_equal(
        message,
        "list_dir('" + d + "'): the entries did not fit in the buffer after"
        " 1 reads; the directory kept growing",
    )


def test_a_directory_larger_than_the_first_buffer_lists_whole() raises:
    var d = _scratch("large")
    # 1,200 records of over 100 bytes each outgrow the first 64 KiB buffer.
    var stem = String("a_name_long_enough_that_the_records_outgrow_the_buffer_")
    for i in range(1200):
        var n = String(i)
        while n.byte_length() < 4:
            n = "0" + n.copy()
        _write(d + "/" + stem + n, "")
    var entries = list_dir(d)
    assert_equal(len(entries), 1200)
    assert_equal(entries[0].path, stem + "0000")
    assert_equal(entries[1199].path, stem + "1199")


def test_a_name_that_is_not_utf8_is_refused() raises:
    var d = _scratch("not_utf8")
    var prefix = d + "/a"
    var name = List[UInt8]()
    var prefix_bytes = prefix.as_bytes()
    for i in range(len(prefix_bytes)):
        name.append(prefix_bytes[i])
    name.append(UInt8(0xFF))
    name.append(UInt8(0))
    # SAFETY: `name` is a NUL-terminated local that outlives the synchronous
    # call, which copies it.
    var fd = external_call["creat", Int32](name.unsafe_ptr(), UInt32(0o644))
    if fd < 0:
        # Some file systems refuse such a name themselves; then no such
        # name can reach list_dir, which is what the refusal guards.
        print("the file system refused a name that is not UTF-8")
        assert_equal(len(list_dir(d)), 0)
        return
    _ = external_call["close", Int32](fd)
    assert_equal(
        _error_of_list(d),
        "list_dir('" + d + "'): an entry's name is not UTF-8",
    )


def main() raises:
    var suite = TestSuite()
    suite.test[test_list_dir_gives_each_entry_in_byte_order]()
    suite.test[test_list_dir_of_an_empty_directory_is_empty]()
    suite.test[test_walk_dir_is_bottom_up_and_does_not_follow_links]()
    suite.test[test_a_missing_root_raises_enoent]()
    suite.test[test_a_file_as_root_raises_enotdir]()
    suite.test[test_records_past_the_first_buffer_are_read_again_whole]()
    suite.test[test_a_directory_larger_than_the_first_buffer_lists_whole]()
    suite.test[test_a_name_that_is_not_utf8_is_refused]()
    suite^.run()
