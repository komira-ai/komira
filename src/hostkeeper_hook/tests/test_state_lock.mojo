# =============================================================================
# hostkeeper_hook/tests/test_state_lock.mojo -- the two locks of the state
# folder and their release, the lock file that is not a regular file, and the
# read of the record that takes no lock (`peek`).
#
# Another holder is another open file of the same process: a lock belongs to
# an open file, so a second `open` of a held folder is refused as a second
# step would be.
# =============================================================================

# FFI-BOUNDARY: this test sets up its scratch folders with libc (`chmod`, `mkfifo`).
# Every pointer passed is a NUL-terminated path or a buffer owned by a local
# `String` or `List` of the calling helper, alive across the synchronous call;
# libc keeps none of them, and nothing is allocated that the test must free.

from std.ffi import external_call
from std.os import listdir, makedirs, mkdir
from std.os.path import exists, isdir, isfile
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from json import JsonValue
from runtime_paths import test_tmpdir

from hostkeeper_hook._ffi import (
    _OPEN_CREATE,
    _OPEN_READ,
    _close,
    _eexist,
    _enametoolong,
    _enoent,
    _flock,
    _fstat,
    _open_dir_path,
    _open_file_at,
    _os_error,
    _rename,
    _symlink,
)
from hostkeeper_hook.link import real_path
from hostkeeper_hook.os_error import OsError
from hostkeeper_hook.report import ReasonToken
from hostkeeper_hook.state import Held, peek
from hostkeeper_hook.state_dir import (
    LOCK_FILE,
    RECORD_FILE,
    RECORD_MAX,
    TEMP_FILE,
    DirProblem,
    DirStat,
    Document,
    FdStat,
    StatFn,
    StateError,
    StateErrorKind,
    _components,
    _join,
    check_ancestor,
    check_dir,
    fd_stat,
)


# =============================================================================
# The record the tests keep: schema 3, nothing else the state code cares
# about, with the hook's reasons.
# =============================================================================


@fieldwise_init
struct TestReason(Equatable, ReasonToken):
    var _value: Int

    comptime LOCKED = TestReason(0)
    comptime STATE_INVALID = TestReason(1)

    def as_str(self) -> StaticString:
        if self._value == 0:
            return "locked"
        return "state_invalid"

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value


struct Note(Copyable, Document, Movable):
    comptime SCHEMA: UInt32 = 3
    comptime Reason = TestReason

    var schema: UInt32
    var name: String

    def __init__(out self, name: String):
        self.schema = 3
        self.name = name

    @staticmethod
    def locked() -> TestReason:
        return TestReason.LOCKED

    @staticmethod
    def state_invalid() -> TestReason:
        return TestReason.STATE_INVALID

    def to_json(self) raises -> JsonValue:
        var object = JsonValue.empty_object()
        object.set_member("schema", JsonValue.from_u64(UInt64(self.schema)))
        object.set_member("name", JsonValue.from_string(self.name))
        return object^

    @staticmethod
    def from_json(value: JsonValue) raises -> Self:
        for i in range(value.num_members()):
            var key = value.key_at(i)
            if key != "schema" and key != "name":
                raise Error("unknown field `" + key + "`")
        if not value.has("name"):
            raise Error("missing field `name`")
        var name = value.get("name")
        if not name.is_string():
            raise Error("name is not a string")
        return Self(name.as_string())


# =============================================================================
# The fake looks at a folder (what `fd_stat` is for a root-run hook).
# =============================================================================


def _root_0700() -> DirStat:
    return DirStat(False, True, 0, 0, 0o700)


def _stat_of(
    is_symlink: Bool, is_dir: Bool, uid: UInt32, gid: UInt32, mode: UInt32
) -> DirStat:
    return DirStat(is_symlink, is_dir, uid, gid, mode)


struct AsRoot(Movable, StatFn):
    """Says every folder is as it must be, whoever runs the test."""

    def __init__(out self):
        pass

    def stat(mut self, path: String, fd: Int32) raises OsError -> DirStat:
        return _root_0700()


struct Seeing(Movable, StatFn):
    """Answers `seen` for `target` and as root does for every other path."""

    var target: String
    var seen: DirStat

    def __init__(out self, target: String, seen: DirStat):
        self.target = target
        self.seen = seen

    def stat(mut self, path: String, fd: Int32) raises OsError -> DirStat:
        if path == self.target:
            return self.seen
        return _root_0700()


struct FailingAt(Movable, StatFn):
    """Fails at `target` and answers as root does elsewhere."""

    var target: String

    def __init__(out self, target: String):
        self.target = target

    def stat(mut self, path: String, fd: Int32) raises OsError -> DirStat:
        if path == self.target:
            raise OsError.own("stat refused")
        return _root_0700()


struct Rooted(Movable, StatFn):
    """Shows what is at and under `tree` as it really is, except that root
    owns it (the test is not root), and everything above it as a root-owned
    0755 folder."""

    var tree: String

    def __init__(out self, tree: String):
        self.tree = tree

    def stat(mut self, path: String, fd: Int32) raises OsError -> DirStat:
        if path == self.tree or path.startswith(self.tree + "/"):
            var real = fd_stat(fd)
            return DirStat(False, real.is_dir, 0, 0, real.mode)
        return DirStat(False, True, 0, 0, 0o755)


struct Counting(Movable, StatFn):
    """Says every folder is as it must be, and counts the looks."""

    var calls: Int

    def __init__(out self):
        self.calls = 0

    def stat(mut self, path: String, fd: Int32) raises OsError -> DirStat:
        self.calls += 1
        return _root_0700()


# =============================================================================
# Scratch folders and the odd things a test puts where the state folder's
# files go.
# =============================================================================


def _cell(name: String) raises -> String:
    """A scratch folder of its own, by its real path."""
    var base = test_tmpdir()
    var real = real_path(base)
    var root = real.value() if real else base
    var path = root + "/" + name
    makedirs(path, exist_ok=True)
    return path^


def _chmod(path: String, mode: Int) raises:
    var p = path
    # SAFETY: `p` pins the NUL-terminated path for the synchronous call;
    # chmod keeps no pointer.
    var rc = external_call["chmod", Int32](
        p.as_c_string_slice().unsafe_ptr(), UInt32(mode)
    )
    if rc != 0:
        raise Error("test: chmod failed for '" + path + "'")


def _dir_with_mode(path: String, mode: Int) raises:
    """Makes every folder of `path` that is not there (mode 0755) and gives
    the last one `mode`."""
    var parts = _components(path)
    var here = String()
    for i in range(len(parts)):
        here += "/" + parts[i]
        var last = i + 1 == len(parts)
        if not exists(here):
            mkdir(here)
            _chmod(here, mode if last else 0o755)
        elif last:
            _chmod(here, mode)


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _read(path: String) raises -> String:
    var text = String()
    with open(path, "r") as f:
        text = f.read()
    return text^


def _link(target: String, path: String) raises:
    var rc = _symlink(target, path)
    if rc != 0:
        raise Error("test: symlink failed for '" + path + "'")


def _mkfifo(path: String) raises:
    var p = path
    # SAFETY: `p` pins the NUL-terminated path for the synchronous call;
    # mkfifo keeps no pointer.
    var rc = external_call["mkfifo", Int32](
        p.as_c_string_slice().unsafe_ptr(), UInt32(0o600)
    )
    if rc != 0:
        raise Error("test: mkfifo failed for '" + path + "'")


def _open_in(dir: String, name: String, how: Int32) raises -> Int32:
    """The file `name` of `dir`, opened for reading (or as `how` says) the
    way the package opens a file: never waiting for the other end of a
    pipe."""
    var dir_fd = _open_dir_path(dir)
    if dir_fd < 0:
        raise Error("test: cannot open " + dir)
    var fd = _open_file_at(dir_fd, name, how)
    _ = _close(dir_fd)
    if fd < 0:
        raise Error("test: cannot open " + name + " in " + dir)
    return fd


def _names(dir: String) raises -> List[String]:
    """The names in `dir`, sorted."""
    var names = listdir(dir)
    for i in range(1, len(names)):
        var j = i
        while j > 0 and names[j - 1] > names[j]:
            var held = names[j]
            names[j] = names[j - 1]
            names[j - 1] = held
            j -= 1
    return names^


def _holds(dir: String, expected: List[String]) raises -> Bool:
    """Whether `dir` holds exactly the names `expected` (sorted)."""
    var names = _names(dir)
    if len(names) != len(expected):
        return False
    for i in range(len(names)):
        if names[i] != expected[i]:
            return False
    return True


def _just(name: String) -> List[String]:
    var names = List[String]()
    names.append(name)
    return names^


def _empty(dir: String) raises -> Bool:
    return len(listdir(dir)) == 0


def _directory_free(dir: String) raises -> Bool:
    """Whether a holder other than the step can take the folder's lock now."""
    var fd = _open_dir_path(dir)
    if fd < 0:
        raise Error("test: cannot open " + dir)
    var taken = _flock(fd, True)
    if taken == 0:
        _ = _flock(fd, False)
    _ = _close(fd)
    return taken == 0


def _lock_file_free(dir: String) raises -> Bool:
    """Whether a holder other than the step can take the lock file's lock
    now."""
    var fd = _open_in(dir, LOCK_FILE, _OPEN_CREATE)
    var taken = _flock(fd, True)
    if taken == 0:
        _ = _flock(fd, False)
    _ = _close(fd)
    return taken == 0


# =============================================================================
# What an operation that must be refused says.
# =============================================================================


def _open_err[
    S: StatFn
](dir: String, mut stat: S) raises StateError -> StateError:
    try:
        var held = Held[Note].open(dir, stat)
        _ = held^
    except err:
        return err^
    raise StateError.invalid("expected the open to be refused")


def _make_err[
    S: StatFn
](dir: String, mut stat: S) raises StateError -> StateError:
    try:
        var held = Held[Note].open_or_make(dir, stat)
        _ = held^
    except err:
        return err^
    raise StateError.invalid("expected the make to be refused")


def _peek_err[
    S: StatFn
](dir: String, mut stat: S) raises StateError -> StateError:
    try:
        _ = peek[Note, S](dir, stat)
    except err:
        return err^
    raise StateError.invalid("expected the peek to be refused")


def _is_kind(err: StateError, kind: StateErrorKind) -> Bool:
    return err.kind == kind


def _assert_dir(err: StateError, path: String, problem: DirProblem) raises:
    var shown = String(err)
    assert_true(err.kind == StateErrorKind.DIR, msg=shown)
    assert_equal(err.path, path)
    assert_true(err.problem == problem, msg=shown)


def _assert_ancestor(
    err: StateError, path: String, problem: DirProblem
) raises:
    var shown = String(err)
    assert_true(err.kind == StateErrorKind.ANCESTOR, msg=shown)
    assert_equal(err.path, path)
    assert_true(err.problem == problem, msg=shown)


def _assert_io(err: StateError, path: String) raises:
    var shown = String(err)
    assert_true(err.kind == StateErrorKind.IO, msg=shown)
    assert_equal(err.path, path)


def _assert_io_errno(err: StateError, path: String, errno: Int) raises:
    _assert_io(err, path)
    assert_equal(err.errno, errno)


def _assert_reason(err: StateError, want: TestReason) raises:
    assert_true(err.reason[Note]() == want, msg=String(err))


def _assert_note(found: Optional[Note], name: String) raises:
    assert_true(Bool(found), msg="expected a record, found none")
    assert_equal(found.value().name, name)
    assert_equal(found.value().schema, UInt32(3))


def _would_block_errno(dir: String) raises -> Int:
    """The errno of a lock of `dir` that is refused because another open
    file holds it, as an independent probe sees it (the platform's own
    EWOULDBLOCK)."""
    var probe = _open_dir_path(dir)
    var rc = _flock(probe, True)
    _ = _close(probe)
    if rc >= 0:
        raise Error("test: the folder is not locked by anyone")
    return -Int(rc)


def test_a_second_holder_of_the_state_lock_is_refused() raises:
    var tmp = _cell("state-lock-second-holder")
    var stat = AsRoot()
    var first = Held[Note].open(tmp, stat)
    var second = _open_err(tmp, stat)
    assert_true(second.kind == StateErrorKind.LOCK, msg=String(second))
    assert_true(second.is_lock())
    assert_equal(second.path, tmp)
    var errno = _would_block_errno(tmp)
    assert_equal(second.errno, errno)
    assert_equal(
        String(second),
        "cannot lock " + tmp + ": " + _os_error(-errno).message,
    )
    _assert_reason(second, TestReason.LOCKED)
    # The first holder is still the holder.
    assert_true(first.dir_fd() >= 0)
    _ = first^
    var third = Held[Note].open(tmp, stat)
    assert_true(third.dir_fd() >= 0)


def test_a_directory_held_elsewhere_refuses_the_step_before_anything_is_made_in_it() raises:
    var tmp = _cell("state-lock-dir-held")
    var other = _open_dir_path(tmp)
    assert_equal(_flock(other, True), Int32(0))
    var stat = AsRoot()
    var err = _open_err(tmp, stat)
    assert_true(err.kind == StateErrorKind.LOCK, msg=String(err))
    assert_equal(err.path, tmp)
    assert_equal(err.errno, _would_block_errno(tmp))
    _assert_reason(err, TestReason.LOCKED)
    assert_equal(
        String(err),
        "cannot lock " + tmp + ": " + _os_error(-err.errno).message,
    )
    assert_false(exists(tmp + "/" + LOCK_FILE))
    _ = _flock(other, False)
    _ = _close(other)
    var held = Held[Note].open(tmp, stat)
    assert_true(held.dir_fd() >= 0)


def test_a_lock_file_held_elsewhere_refuses_the_step_and_releases_the_directory() raises:
    var tmp = _cell("state-lock-file-held")
    var old = _open_in(tmp, LOCK_FILE, _OPEN_CREATE)
    assert_equal(_flock(old, True), Int32(0))
    var stat = AsRoot()
    var err = _open_err(tmp, stat)
    assert_true(err.kind == StateErrorKind.LOCK, msg=String(err))
    assert_equal(err.path, tmp + "/" + LOCK_FILE)
    var probe = _open_in(tmp, LOCK_FILE, _OPEN_CREATE)
    var refused = _flock(probe, True)
    _ = _close(probe)
    assert_true(refused < 0)
    assert_equal(err.errno, -Int(refused))
    _assert_reason(err, TestReason.LOCKED)
    assert_true(_directory_free(tmp), msg="the directory is released")
    _ = _flock(old, False)
    _ = _close(old)
    var held = Held[Note].open(tmp, stat)
    assert_true(held.dir_fd() >= 0)


def test_a_step_holds_both_locks_while_it_lives() raises:
    var tmp = _cell("state-lock-both")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    assert_false(_directory_free(tmp))
    assert_false(_lock_file_free(tmp))
    assert_true(held.dir_fd() >= 0)


def test_dropping_the_step_releases_both_locks() raises:
    var tmp = _cell("state-lock-drop")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    var second = _open_err(tmp, stat)
    assert_true(second.is_lock(), msg=String(second))
    assert_true(held.dir_fd() >= 0)
    _ = held^
    assert_true(_directory_free(tmp))
    assert_true(_lock_file_free(tmp))
    var again = Held[Note].open(tmp, stat)
    assert_true(again.dir_fd() >= 0)


def test_a_failed_open_leaves_no_lock_behind() raises:
    var tmp = _cell("state-lock-failed-open")
    var seen = Seeing(tmp, _stat_of(False, True, 1000, 0, 0o700))
    var err = _open_err(tmp, seen)
    assert_true(err.kind == StateErrorKind.DIR, msg=String(err))
    assert_true(_directory_free(tmp))


def _lock_slot(kind: String, tmp: String) raises -> Int32:
    """Puts the odd thing `kind` where the lock file goes; the descriptor of
    a reader of it (-1 for none)."""
    var lock = tmp + "/" + LOCK_FILE
    if kind == "dir":
        makedirs(lock, exist_ok=True)
    elif kind == "link":
        _link("/nonexistent-target", lock)
    else:
        _mkfifo(lock)
        if kind == "fifo-read":
            return _open_in(tmp, LOCK_FILE, _OPEN_READ)
    return Int32(-1)


def test_a_lock_file_that_is_not_a_regular_file_fails_the_step_and_releases_the_directory() raises:
    var kinds = List[String]()
    kinds.append("dir")
    kinds.append("link")
    kinds.append("fifo-unread")
    kinds.append("fifo-read")
    for kind in kinds:
        var tmp = _cell("state-lock-odd-" + kind)
        var lock = tmp + "/" + LOCK_FILE
        var reader = _lock_slot(kind, tmp)
        var stat = AsRoot()
        var err = _open_err(tmp, stat)
        _assert_io(err, lock)
        if kind == "fifo-read":
            assert_equal(String(err), lock + ": not a regular file")
            assert_equal(err.errno, 0)
        _assert_reason(err, TestReason.STATE_INVALID)
        assert_true(_directory_free(tmp), msg=kind + ": directory released")
        if reader >= 0:
            _ = _close(reader)


# =============================================================================
# The read that takes no lock.
# =============================================================================


def test_peek_refuses_a_directory_as_open_does() raises:
    var tmp = _cell("state-peek-dir-errors")
    var never = Counting()
    var relative = _peek_err("relative", never)
    _assert_dir(relative, "relative", DirProblem.not_plain())
    assert_equal(never.calls, 0)

    var link = tmp + "/link"
    _link(tmp + "/nowhere", link)
    var root = AsRoot()
    var through = _peek_err(link + "/state", root)
    _assert_ancestor(through, link, DirProblem.symlink())

    var other = Seeing(tmp, _stat_of(False, True, 1000, 0, 0o700))
    var owned = _peek_err(tmp, other)
    _assert_dir(owned, tmp, DirProblem.owner(1000, 0))

    var missing = _peek_err(tmp + "/missing", root)
    _assert_io_errno(missing, tmp + "/missing", _enoent())

    var failing = FailingAt("/")
    var failed = _peek_err(tmp, failing)
    _assert_io(failed, "/")


def test_peek_makes_nothing_in_the_directory() raises:
    var tmp = _cell("state-peek-no-lock-file")
    var stat = AsRoot()
    var found = peek[Note, AsRoot](tmp, stat)
    assert_false(Bool(found))
    assert_true(_empty(tmp))


def test_peek_takes_no_lock() raises:
    var tmp = _cell("state-peek-no-lock")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    var found = peek[Note, AsRoot](tmp, stat)
    assert_false(Bool(found))
    assert_true(held.dir_fd() >= 0)
    _ = held^
    assert_true(_directory_free(tmp))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
