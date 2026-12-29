# =============================================================================
# macos_sys/tests/test_clone.mojo -- APFS clones, of files this test makes.
# =============================================================================
#
# On Darwin (with the test's scratch folder on APFS, as a Mac's is):
#   - a clone of a file holds the same bytes, and a write to it leaves the
#     original as it was;
#   - a clone onto a name that is taken is refused EEXIST, the name left
#     holding what it held;
#   - a folder is cloned with everything below it;
#   - an open file is cloned through its descriptor;
#   - a link is cloned as a link, not as the file it leads to.
#
# On any other system each call is refused ENOSYS by name. A name holding a
# NUL byte is refused before the call on every system.
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from libc.at_calls import OpenFlags, at_cwd, fstatat, mkdirat, openat, symlinkat
from libc.owned_fd import OwnedFd
from libc.path_calls import FileKind
from libc.sys_error import Errno
from runtime_paths import test_tmpdir

from macos_sys import clone_at, clone_fd_at


def _payload() -> String:
    var text = String()
    for i in range(4096):
        text += String(i % 10)
    return text^


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _dir(name: String) raises -> String:
    var path = test_tmpdir() + "/" + name
    _ = mkdirat(at_cwd(), path, 0o700)
    return path^


def test_a_clone_holds_the_bytes_and_is_written_on_its_own() raises:
    var base = _dir("file")
    _write(base + "/src", _payload())
    var nul = String()
    try:
        clone_at(at_cwd(), base + "/src", at_cwd(), base + "/a\x00b")
    except e:
        nul = String(e)
    assert_true(nul.endswith("the destination holds a NUL byte"), nul)
    comptime if CompilationTarget.is_macos():
        clone_at(at_cwd(), base + "/src", at_cwd(), base + "/dst")
        assert_equal(_read(base + "/dst"), _payload())
        _write(base + "/dst", "changed")
        assert_equal(_read(base + "/src"), _payload())
        var taken = String()
        try:
            clone_at(at_cwd(), base + "/src", at_cwd(), base + "/dst")
        except e:
            taken = String(e)
            assert_true(e.errno == Errno.EEXIST)
        assert_true(taken.endswith("EEXIST (errno 17)"), taken)
        assert_equal(_read(base + "/dst"), "changed")
    else:
        var why = String()
        try:
            clone_at(at_cwd(), base + "/src", at_cwd(), base + "/dst")
        except e:
            why = String(e)
            assert_true(e.errno == Errno.ENOSYS)
        assert_equal(
            why,
            "clonefileat(fd "
            + String(at_cwd())
            + ", '"
            + base
            + "/src', fd "
            + String(at_cwd())
            + ", '"
            + base
            + "/dst'): ENOSYS (errno 38)",
        )


def test_a_folder_is_cloned_with_everything_below_it() raises:
    comptime if CompilationTarget.is_macos():
        var base = _dir("tree")
        _ = mkdirat(at_cwd(), base + "/t", 0o700)
        _ = mkdirat(at_cwd(), base + "/t/a", 0o700)
        _write(base + "/t/a/f", "x")
        clone_at(at_cwd(), base + "/t", at_cwd(), base + "/copy")
        assert_equal(_read(base + "/copy/a/f"), "x")
    else:
        # A tree is one call with a folder for its source; its refusal is
        # the file's, held above.
        var base = _dir("tree")
        var why = String()
        try:
            clone_at(at_cwd(), base, at_cwd(), base + "_copy")
        except e:
            why = String(e)
        assert_true(why.endswith("ENOSYS (errno 38)"), why)


def test_an_open_file_is_cloned_through_its_descriptor() raises:
    var base = _dir("fd")
    _write(base + "/src", _payload())
    var src = openat(at_cwd(), base + "/src", OpenFlags.READ_ONLY)
    var dir = openat(at_cwd(), base, OpenFlags.DIRECTORY)
    var nul = String()
    try:
        clone_fd_at(src.raw(), dir.raw(), "a\x00b")
    except e:
        nul = String(e)
    assert_true(nul.endswith("the destination holds a NUL byte"), nul)
    comptime if CompilationTarget.is_macos():
        clone_fd_at(src.raw(), dir.raw(), "dst")
        assert_equal(_read(base + "/dst"), _payload())
    else:
        var why = String()
        try:
            clone_fd_at(src.raw(), dir.raw(), "dst")
        except e:
            why = String(e)
        assert_equal(
            why,
            "fclonefileat(fd "
            + String(src.raw())
            + ", fd "
            + String(dir.raw())
            + ", 'dst'): ENOSYS (errno 38)",
        )
    # The descriptors stay open to here: each call above is given one
    # by its number, which does not keep it alive.
    _ = src^
    _ = dir^


def test_a_link_is_cloned_as_a_link() raises:
    comptime if CompilationTarget.is_macos():
        var base = _dir("link")
        _write(base + "/target", "x")
        symlinkat("target", at_cwd(), base + "/l")
        clone_at(at_cwd(), base + "/l", at_cwd(), base + "/l2")
        var kind = fstatat(at_cwd(), base + "/l2").value().kind
        assert_true(kind == FileKind.SYMLINK)
    else:
        # The flag that keeps a link a link is the shim's; the call's
        # refusal is held above.
        var base = _dir("link")
        var why = String()
        try:
            clone_at(at_cwd(), base + "/l", at_cwd(), base + "/l2")
        except e:
            why = String(e)
        assert_true(why.endswith("ENOSYS (errno 38)"), why)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
