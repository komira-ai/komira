# =============================================================================
# test_trusted_open.mojo: the trusted open, which refuses by name
# =============================================================================
#
# On scratch files under $TEST_TMPDIR (private to this run): a symbolic link
# to a good file is refused as `TrustRefusal.LINK`, never followed; a FIFO
# is refused as `NOT_REGULAR` without waiting for a writer (with no
# O_NONBLOCK the open would block forever and the test would never end); a
# directory is refused as `NOT_REGULAR`; a file owned by another uid than
# the rule's is refused as `OWNER`; a file whose mode has a bit the rule
# forbids, or lacks one it requires, is refused as `MODE`, the sticky bit
# and the set-user-id bit included. A file of the right owner and mode
# opens, and the descriptor holds that file (same inode as the path). A
# missing path and a path holding a NUL byte are `SYSTEM` refusals with the
# errno. Every refusal is checked by its exact text.
#
# The set-user-id case needs a file that carries the bit, and a file system
# may drop it on chmod without an error (the macOS workers' scratch volume
# keeps 0o1600 but turns 0o4600 into 0o600). `main` makes such a file first;
# where the bit is not kept the case prints `SKIP <test>: <reason>` and is
# skipped. The sticky bit, which both kernels keep on a regular file, is the
# forbidden high bit every platform runs.
#
# The rules are the two hostkeeper reads files with: the owner's file that
# nobody else may write (forbidden 0o022), and the secret file of mode
# exactly 0600 or 0400 (forbidden 0o7177, required 0o400).
#
# chmod and mkfifo are called directly here, the way test_path_calls.mojo
# does: each takes a NUL-terminated path in a list the helper owns.
# =============================================================================

from std.ffi import external_call
from std.os import mkdir
from std.testing import TestSuite, assert_equal, assert_true

from libc.at_calls import at_cwd, symlinkat
from libc.file_calls import fstat
from libc.path_calls import FileKind, lstat
from libc.posix import _read_env
from libc.process_calls import geteuid
from libc.sys_error import Errno
from libc.trusted_open import TrustError, TrustRefusal, TrustRule, open_trusted


# The rule of a file only its owner may write: no write bit for the group or
# for others.
comptime _OWNER_ONLY_WRITES = 0o022
# The rule of a secret file: mode exactly 0600 or 0400, so every bit but the
# owner's read and write is forbidden, and the owner's read is required.
comptime _SECRET_FORBIDDEN = 0o7177
comptime _SECRET_REQUIRED = 0o400


def _scratch(tag: String) raises -> String:
    """A new directory for one test under $TEST_TMPDIR, which the runner
    makes private to this run."""
    var root = _read_env("TEST_TMPDIR")
    if root.byte_length() == 0:
        raise Error("TEST_TMPDIR is unset: run under the test runner")
    var d = root + "/trusted_open_" + tag
    mkdir(d)
    return d


def _c(text: String) -> List[UInt8]:
    """`text` as a NUL-terminated byte list."""
    var out = List[UInt8]()
    for b in text.as_bytes():
        out.append(b)
    out.append(0)
    return out^


# FFI-BOUNDARY: libc's `chmod(const char *path, mode_t mode)` and
# `mkfifo(const char *path, mode_t mode)`, called by the two fixtures below
# to make the scratch files the cases need. Each fixture owns its path
# buffer `p`, a NUL-terminated list it frees when it returns, after the
# synchronous call; the kernel reads the path during the call and keeps no
# pointer.


def _chmod(path: String, mode: Int) raises:
    var p = _c(path)
    # SAFETY: `p` is a NUL-terminated local that outlives the synchronous
    # call, which reads it and keeps no pointer. mode_t is 32 bits on Linux
    # and 16 on macOS; the value fits both.
    var rc = external_call["chmod", Int32](p.unsafe_ptr(), UInt32(mode))
    if rc != 0:
        raise Error("chmod(" + path + ") failed")


def _mkfifo(path: String) raises:
    var p = _c(path)
    # SAFETY: `p` is a NUL-terminated local that outlives the synchronous
    # call, which reads it and keeps no pointer.
    var rc = external_call["mkfifo", Int32](p.unsafe_ptr(), UInt32(0o600))
    if rc != 0:
        raise Error("mkfifo(" + path + ") failed")


def _file(dir: String, name: String, mode: Int) raises -> String:
    """A regular file `name` in `dir` with exactly the permission bits
    `mode`, owned by this process's user."""
    var path = dir + "/" + name
    with open(path, "w") as f:
        f.write("trusted bytes\n")
    _chmod(path, mode)
    return path


def _owner_rule() -> TrustRule:
    return TrustRule(owner=geteuid(), forbidden=_OWNER_ONLY_WRITES)


def _secret_rule() -> TrustRule:
    return TrustRule(
        owner=geteuid(), forbidden=_SECRET_FORBIDDEN, required=_SECRET_REQUIRED
    )


def _no_error() -> TrustError:
    return TrustError(TrustRefusal.SYSTEM, "", "no error")


def _refusal(path: String, rule: TrustRule) -> TrustError:
    """What `open_trusted` raised for `path` under `rule`, or a SYSTEM error
    reading "no error" when it opened."""
    try:
        _ = open_trusted(path, rule)
    except e:
        return e.copy()
    return _no_error()


def test_a_symbolic_link_is_refused_by_name() raises:
    var d = _scratch("link")
    var target = _file(d, "target", 0o600)
    symlinkat(target, at_cwd(), d + "/link")
    var e = _refusal(d + "/link", _owner_rule())
    assert_true(e.refusal == TrustRefusal.LINK, String(e))
    assert_true(e.system.value().errno == Errno.ELOOP, String(e))
    assert_equal(
        String(e),
        "open_trusted('" + d + "/link'): a symbolic link, not followed",
    )
    # The file the link names opens under the same rule: the link alone was
    # refused.
    var fd = open_trusted(target, _owner_rule())
    assert_true(fd.is_valid())


def test_a_fifo_is_refused_without_waiting_for_a_writer() raises:
    var d = _scratch("fifo")
    _mkfifo(d + "/pipe")
    var e = _refusal(d + "/pipe", _owner_rule())
    assert_true(e.refusal == TrustRefusal.NOT_REGULAR, String(e))
    assert_equal(
        String(e),
        "open_trusted('" + d + "/pipe'): not a regular file (a FIFO or a"
        " device)",
    )


def test_a_directory_is_refused_as_not_regular() raises:
    var d = _scratch("dir")
    mkdir(d + "/sub")
    _chmod(d + "/sub", 0o700)
    var e = _refusal(d + "/sub", _owner_rule())
    assert_true(e.refusal == TrustRefusal.NOT_REGULAR, String(e))
    assert_equal(
        String(e),
        "open_trusted('" + d + "/sub'): not a regular file (a directory)",
    )


def test_a_file_of_another_owner_is_refused() raises:
    var d = _scratch("owner")
    var path = _file(d, "f", 0o600)
    var me = geteuid()
    var other = me + 1
    var e = _refusal(path, TrustRule(owner=other, forbidden=_OWNER_ONLY_WRITES))
    assert_true(e.refusal == TrustRefusal.OWNER, String(e))
    assert_equal(
        String(e),
        "open_trusted('" + path + "'): owned by uid " + String(Int(me))
        + ", not uid " + String(Int(other)),
    )


def test_a_file_others_may_write_is_refused() raises:
    var d = _scratch("writable")
    var group = _file(d, "group", 0o664)
    var e = _refusal(group, _owner_rule())
    assert_true(e.refusal == TrustRefusal.MODE, String(e))
    assert_equal(
        String(e),
        "open_trusted('" + group + "'): mode 0o664 has bits 0o20 the rule"
        " forbids",
    )
    var others = _file(d, "others", 0o646)
    assert_equal(
        String(_refusal(others, _owner_rule())),
        "open_trusted('" + others + "'): mode 0o646 has bits 0o2 the rule"
        " forbids",
    )


def test_the_secret_rule_takes_0600_and_0400_only() raises:
    var d = _scratch("secret")
    var readable = _file(d, "readable", 0o644)
    assert_equal(
        String(_refusal(readable, _secret_rule())),
        "open_trusted('" + readable + "'): mode 0o644 has bits 0o44 the rule"
        " forbids",
    )
    var sticky = _file(d, "sticky", 0o1600)
    assert_equal(
        String(_refusal(sticky, _secret_rule())),
        "open_trusted('" + sticky + "'): mode 0o1600 has bits 0o1000 the rule"
        " forbids",
    )
    var owner_rw = _file(d, "owner_rw", 0o600)
    assert_true(open_trusted(owner_rw, _secret_rule()).is_valid(), owner_rw)
    var owner_r = _file(d, "owner_r", 0o400)
    assert_true(open_trusted(owner_r, _secret_rule()).is_valid(), owner_r)


def test_a_set_user_id_file_is_refused_by_the_secret_rule() raises:
    var d = _scratch("setuid")
    var setuid = _file(d, "setuid", 0o4600)
    var e = _refusal(setuid, _secret_rule())
    assert_true(e.refusal == TrustRefusal.MODE, String(e))
    assert_equal(
        String(e),
        "open_trusted('" + setuid + "'): mode 0o4600 has bits 0o4000 the rule"
        " forbids",
    )


def _set_user_id_kept() raises -> Bool:
    """Whether chmod keeps the set-user-id bit of a regular file under
    $TEST_TMPDIR: some file systems drop it without an error."""
    var d = _scratch("setuid_probe")
    var path = _file(d, "f", 0o4600)
    return (lstat(path).value().mode & 0o4000) != 0


def test_a_file_that_lacks_a_required_bit_is_refused() raises:
    # A file its owner can read: a rule that requires a bit the owner's read
    # does not give (here the group's read) is broken by mode, not by the
    # open. (A mode without the owner's read is refused by the open itself,
    # EACCES, unless the caller is root.)
    var d = _scratch("required")
    var path = _file(d, "f", 0o600)
    var rule = TrustRule(owner=geteuid(), forbidden=0o002, required=0o040)
    var e = _refusal(path, rule)
    assert_true(e.refusal == TrustRefusal.MODE, String(e))
    assert_equal(
        String(e),
        "open_trusted('" + path + "'): mode 0o600 lacks bits 0o40 the rule"
        " requires",
    )


def test_a_file_of_the_right_owner_and_mode_opens_that_file() raises:
    var d = _scratch("opens")
    var path = _file(d, "f", 0o644)
    var fd = open_trusted(path, _owner_rule())
    var held = fstat(fd.raw())
    _ = fd^
    var named = lstat(path).value()
    assert_true(held.kind == FileKind.REGULAR)
    assert_equal(held.inode, named.inode)
    assert_equal(held.device, named.device)
    assert_equal(held.uid, geteuid())
    assert_equal(held.mode, 0o644)


def test_a_missing_path_or_a_nul_is_a_system_refusal() raises:
    var d = _scratch("missing")
    var e = _refusal(d + "/absent", _owner_rule())
    assert_true(e.refusal == TrustRefusal.SYSTEM, String(e))
    assert_true(e.system.value().errno == Errno.ENOENT, String(e))
    assert_equal(
        String(e), "open_trusted('" + d + "/absent'): ENOENT (errno 2)"
    )
    var nul = _refusal(d + chr(0), _owner_rule())
    assert_true(nul.refusal == TrustRefusal.SYSTEM, String(nul))
    assert_true(nul.system.value().errno == Errno.EINVAL, String(nul))
    assert_equal(
        String(nul), "open_trusted: the path holds a NUL byte: EINVAL (errno 22)"
    )


def main() raises:
    var set_user_id_kept = _set_user_id_kept()
    var suite = TestSuite()
    suite.test[test_a_symbolic_link_is_refused_by_name]()
    suite.test[test_a_fifo_is_refused_without_waiting_for_a_writer]()
    suite.test[test_a_directory_is_refused_as_not_regular]()
    suite.test[test_a_file_of_another_owner_is_refused]()
    suite.test[test_a_file_others_may_write_is_refused]()
    suite.test[test_the_secret_rule_takes_0600_and_0400_only]()
    suite.test[test_a_set_user_id_file_is_refused_by_the_secret_rule]()
    if not set_user_id_kept:
        print(
            "SKIP test_a_set_user_id_file_is_refused_by_the_secret_rule: chmod"
            " on the file system of TEST_TMPDIR does not keep the set-user-id"
            " bit"
        )
        suite.skip[test_a_set_user_id_file_is_refused_by_the_secret_rule]()
    suite.test[test_a_file_that_lacks_a_required_bit_is_refused]()
    suite.test[test_a_file_of_the_right_owner_and_mode_opens_that_file]()
    suite.test[test_a_missing_path_or_a_nul_is_a_system_refusal]()
    suite^.run()
