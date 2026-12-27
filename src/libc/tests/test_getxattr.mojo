# =============================================================================
# test_getxattr.mojo: getxattr_size, the size of an extended attribute
# =============================================================================
#
# On scratch files under $TEST_TMPDIR (private to this run): a file with no
# such attribute answers `None`; a file given the attribute answers its
# length, 0 for an empty value; a symbolic link to that file answers `None`
# (the link itself is asked, never followed); a missing path raises ENOENT
# and a name holding a NUL byte EINVAL, by exact text.
#
# The attribute is set with setxattr(2), called directly here the way
# test_path_calls.mojo calls symlink: the package reads attributes and does
# not write them. A `user.` name, which any owner may set on Linux; on macOS
# any name is a user's. When the file system of $TEST_TMPDIR refuses
# extended attributes, the cases that need one print `SKIP <test>: <reason>`
# and are skipped.
# =============================================================================

from std.ffi import external_call
from std.os import mkdir
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.at_calls import at_cwd, symlinkat
from libc.posix import _read_env
from libc.sys_error import Errno, SysError
from libc.xattr_calls import getxattr_size


comptime _NAME = "user.komira-test-attribute"
comptime _VALUE = "quarantined"


def _scratch(tag: String) raises -> String:
    """A new directory for one test under $TEST_TMPDIR, which the runner
    makes private to this run."""
    var root = _read_env("TEST_TMPDIR")
    if root.byte_length() == 0:
        raise Error("TEST_TMPDIR is unset: run under the test runner")
    var d = root + "/getxattr_" + tag
    mkdir(d)
    return d


def _c(text: String) -> List[UInt8]:
    """`text` as a NUL-terminated byte list."""
    var out = List[UInt8]()
    for b in text.as_bytes():
        out.append(b)
    out.append(0)
    return out^


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _set_attribute(path: String, name: String, value: String) -> Bool:
    """setxattr(2) of `name` = `value` on `path`; False when the file system
    refuses it."""
    # FFI-BOUNDARY: libc's `setxattr(const char *path, const char *name,
    # const void *value, size_t size, int flags)` on Linux, and
    # `setxattr(const char *path, const char *name, const void *value,
    # size_t size, u_int32_t position, int options)` on macOS. The three
    # buffers `p`, `n` and `v` are lists this function owns and frees when
    # it returns, after the synchronous call; the kernel copies the two
    # NUL-terminated strings and the value's first `size` bytes, and keeps
    # no pointer. Only this test sets an attribute: the package reads them.
    var p = _c(path)
    var n = _c(name)
    var v = _c(value)
    var rc: Int32
    comptime if CompilationTarget.is_macos():
        # SAFETY: `p`, `n` and `v` are locals that outlive the synchronous
        # call, which copies the value's first `len(value)` bytes and the two
        # NUL-terminated strings and keeps no pointer. position 0, options 0.
        rc = external_call["setxattr", Int32](
            p.unsafe_ptr(),
            n.unsafe_ptr(),
            v.unsafe_ptr(),
            value.byte_length(),
            UInt32(0),
            Int32(0),
        )
    else:
        # SAFETY: as above; flags 0 (create or replace).
        rc = external_call["setxattr", Int32](
            p.unsafe_ptr(),
            n.unsafe_ptr(),
            v.unsafe_ptr(),
            value.byte_length(),
            Int32(0),
        )
    return rc == 0


def _attributes_supported() raises -> Bool:
    var d = _scratch("probe")
    _write(d + "/f", "x")
    return _set_attribute(d + "/f", _NAME, _VALUE)


def _no_error() -> SysError:
    return SysError("no error", Int32(0))


def _getxattr_error(path: String, name: String) -> SysError:
    try:
        _ = getxattr_size(path, name)
    except e:
        return e.copy()
    return _no_error()


def test_a_file_without_the_attribute_answers_none() raises:
    var d = _scratch("absent")
    _write(d + "/f", "plain")
    assert_false(Bool(getxattr_size(d + "/f", _NAME)))


def test_a_file_with_the_attribute_answers_its_length() raises:
    var d = _scratch("present")
    _write(d + "/f", "staged")
    assert_true(_set_attribute(d + "/f", _NAME, _VALUE))
    var size = getxattr_size(d + "/f", _NAME)
    assert_true(Bool(size))
    assert_equal(size.value(), String(_VALUE).byte_length())
    # Another name on the same file is still absent.
    assert_false(Bool(getxattr_size(d + "/f", "user.komira-other")))
    # An attribute whose value is empty is present, of size 0.
    assert_true(_set_attribute(d + "/f", "user.komira-empty", ""))
    var empty = getxattr_size(d + "/f", "user.komira-empty")
    assert_true(Bool(empty))
    assert_equal(empty.value(), 0)


def test_a_link_is_asked_itself_not_followed() raises:
    var d = _scratch("link")
    _write(d + "/target", "staged")
    assert_true(_set_attribute(d + "/target", _NAME, _VALUE))
    symlinkat(d + "/target", at_cwd(), d + "/link")
    assert_true(Bool(getxattr_size(d + "/target", _NAME)))
    assert_false(Bool(getxattr_size(d + "/link", _NAME)))


def test_a_missing_path_or_a_nul_is_refused() raises:
    var d = _scratch("missing")
    var missing = _getxattr_error(d + "/absent", _NAME)
    assert_true(missing.errno == Errno.ENOENT, String(missing))
    assert_equal(
        String(missing),
        "getxattr('" + d + "/absent', '" + _NAME + "'): ENOENT (errno 2)",
    )
    var nul_name = _getxattr_error(d, "user.a" + chr(0) + "b")
    assert_true(nul_name.errno == Errno.EINVAL, String(nul_name))
    assert_equal(
        String(nul_name),
        "getxattr: the name holds a NUL byte: EINVAL (errno 22)",
    )
    var nul_path = _getxattr_error(d + chr(0), _NAME)
    assert_equal(
        String(nul_path),
        "getxattr: the path holds a NUL byte: EINVAL (errno 22)",
    )


def main() raises:
    var supported = _attributes_supported()
    var suite = TestSuite()
    if supported:
        suite.test[test_a_file_without_the_attribute_answers_none]()
        suite.test[test_a_file_with_the_attribute_answers_its_length]()
        suite.test[test_a_link_is_asked_itself_not_followed]()
    else:
        print(
            "SKIP test_a_file_without_the_attribute_answers_none,"
            " test_a_file_with_the_attribute_answers_its_length,"
            " test_a_link_is_asked_itself_not_followed: the file system of"
            " TEST_TMPDIR refuses setxattr of a user attribute"
        )
        suite.skip[test_a_file_without_the_attribute_answers_none]()
        suite.skip[test_a_file_with_the_attribute_answers_its_length]()
        suite.skip[test_a_link_is_asked_itself_not_followed]()
    suite.test[test_a_missing_path_or_a_nul_is_refused]()
    suite^.run()
