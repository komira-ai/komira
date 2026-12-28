# =============================================================================
# hostkeeper_hook/tests/test_state_make.mojo -- the making of a missing state
# folder, and of the missing folders above it, by `Held.open_or_make`: what it
# makes, with which mode and group, what it refuses to make over, and what
# `open` and `peek`, which make nothing, do instead.
#
# The folders are real ones in the test's scratch folder; the owner the checks
# see comes from a fake look (`Rooted`) that shows the real mode and says root
# owns everything at and under the scratch folder.
# =============================================================================

# FFI-BOUNDARY: this test sets up its scratch folders with libc (`chmod`, `chown`, `getegid`, `getgroups`, `mkfifo`).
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


def _own_group() -> UInt32:
    return external_call["getegid", UInt32]()


def _tree(name: String) raises -> String:
    """A scratch folder of its own of mode 0755, as a root-owned folder a
    hook's path passes through is, so that `Rooted` shows the checks what is
    made under it as it really is."""
    var tmp = _cell(name)
    _chmod(tmp, 0o755)
    return tmp^


def _look(path: String) raises -> List[Int64]:
    """The kind, owner, group and permission bits of the folder `path` (not
    followed when it is a link: that fails)."""
    var fd = _open_dir_path(path)
    if fd < 0:
        raise Error(path + " is not a directory")
    var out = List[Int64](length=4, fill=Int64(0))
    var rc = _fstat(fd, out)
    _ = _close(fd)
    if rc != 0:
        raise Error("test: cannot look at " + path)
    return out^


def _assert_mode_and_group(path: String, mode: Int, gid: UInt32) raises:
    var seen = _look(path)
    assert_equal(Int(seen[3]), mode, msg=path)
    assert_equal(UInt32(seen[2]), gid, msg=path)


def _other_group() -> Int:
    """A group the process is in other than its own; -1 when it has none."""
    var groups = List[UInt32](length=256, fill=UInt32(0))
    # SAFETY: `groups` is a local buffer of 256 entries; getgroups writes at
    # most that many during the synchronous call and keeps no pointer.
    var n = Int(
        external_call["getgroups", Int32](Int32(256), groups.unsafe_ptr())
    )
    for i in range(n):
        if groups[i] != _own_group():
            return Int(groups[i])
    return -1


def test_open_or_make_makes_a_missing_state_directory_mode_0700_and_locks_it() raises:
    var tmp = _cell("state-make-missing")
    var state = tmp + "/state"
    var stat = AsRoot()
    var held = Held[Note].open_or_make(state, stat)
    var seen = _look(state)
    assert_equal(Int(seen[3]), 0o700)
    assert_true(_holds(state, _just(LOCK_FILE)))
    assert_false(Bool(held.load()))
    assert_false(_directory_free(state), msg="the directory it made is locked")
    # A second step meanwhile is refused by the lock, as for a directory that
    # was there.
    var err = _make_err(state, stat)
    _assert_reason(err, TestReason.LOCKED)
    assert_true(held.dir_fd() >= 0)


def test_open_or_make_opens_a_state_directory_that_is_there_and_changes_nothing() raises:
    var tmp = _cell("state-make-there")
    var state = tmp + "/state"
    _dir_with_mode(state, 0o700)
    _write(state + "/" + RECORD_FILE, '{"schema": 3, "name": "kept"}')
    var stat = AsRoot()
    var held = Held[Note].open_or_make(state, stat)
    _assert_note(held.load(), "kept")
    var both = List[String]()
    both.append(String(LOCK_FILE))
    both.append(String(RECORD_FILE))
    assert_true(_holds(state, both))
    assert_equal(Int(_look(state)[3]), 0o700)


def test_open_or_make_makes_every_missing_directory_of_the_path() raises:
    var tmp = _tree("state-make-path")
    var top = tmp + "/js-agent"
    var deeper = top + "/deeper"
    var state = deeper + "/update"
    var stat = Rooted(tmp)
    var held = Held[Note].open_or_make(state, stat)
    assert_false(Bool(held.load()))
    _assert_mode_and_group(top, 0o755, _own_group())
    _assert_mode_and_group(deeper, 0o755, _own_group())
    _assert_mode_and_group(state, 0o700, _own_group())
    assert_true(_holds(tmp, _just("js-agent")))
    assert_true(_holds(top, _just("deeper")))
    assert_true(_holds(deeper, _just("update")))
    assert_true(_holds(state, _just(LOCK_FILE)))
    assert_false(_directory_free(state), msg="the directory it made is locked")
    _ = held^


def test_open_or_make_finishes_a_directory_a_killed_make_left() raises:
    var tmp = _tree("state-make-left")
    var state = tmp + "/state"
    _dir_with_mode(tmp + "/.state.making", 0o777)
    var stat = Rooted(tmp)
    var held = Held[Note].open_or_make(state, stat)
    _assert_mode_and_group(state, 0o700, _own_group())
    assert_true(_holds(tmp, _just("state")))
    assert_true(held.dir_fd() >= 0)


def test_open_or_make_refuses_a_file_at_the_making_name() raises:
    var tmp = _cell("state-make-left-file")
    var state = tmp + "/state"
    _write(tmp + "/.state.making", "x")
    var stat = AsRoot()
    var err = _make_err(state, stat)
    _assert_io(err, state)
    _assert_reason(err, TestReason.STATE_INVALID)
    assert_true(_holds(tmp, _just(".state.making")))


def test_a_made_directory_is_in_the_hooks_group_not_its_parents() raises:
    var other = _other_group()
    if other < 0:
        print(
            "skipped: the test process is in no group but its own, so no"
            " parent can have another"
        )
        return
    var tmp = _tree("state-make-group")
    var parent = tmp + "/parent"
    makedirs(parent, exist_ok=True)
    var p = parent
    # SAFETY: `p` pins the NUL-terminated path for the synchronous call;
    # chown keeps no pointer. An owner of -1 leaves the owner as it is.
    var rc = external_call["chown", Int32](
        p.as_c_string_slice().unsafe_ptr(), UInt32(0xFFFFFFFF), UInt32(other)
    )
    assert_equal(rc, Int32(0))
    _chmod(parent, 0o2755)
    var state = parent + "/state"
    var stat = Rooted(tmp)
    var held = Held[Note].open_or_make(state, stat)
    _assert_mode_and_group(state, 0o700, _own_group())
    assert_true(held.dir_fd() >= 0)


def test_open_or_make_refuses_a_link_at_the_making_name_and_follows_nothing() raises:
    var tmp = _tree("state-make-left-link")
    var elsewhere = tmp + "/elsewhere"
    _dir_with_mode(elsewhere, 0o777)
    _link(elsewhere, tmp + "/.state.making")
    var state = tmp + "/state"
    var stat = Rooted(tmp)
    var err = _make_err(state, stat)
    _assert_io(err, state)
    assert_false(exists(state))
    assert_equal(Int(_look(elsewhere)[3]), 0o777)


def test_open_or_make_still_refuses_a_directory_that_is_there_and_not_private() raises:
    var tmp = _tree("state-make-open-there")
    var state = tmp + "/state"
    _dir_with_mode(state, 0o755)
    var stat = Rooted(tmp)
    var err = _make_err(state, stat)
    _assert_dir(err, state, DirProblem.mode_of(0o755))
    _assert_reason(err, TestReason.STATE_INVALID)
    assert_equal(Int(_look(state)[3]), 0o755)
    assert_true(_empty(state))

    var loose = tmp + "/open"
    _dir_with_mode(loose, 0o777)
    var second = _make_err(loose + "/below/state", stat)
    _assert_ancestor(second, loose, DirProblem.writable(0o777))
    assert_true(_empty(loose))


def test_a_directory_above_that_cannot_be_made_is_an_io_error_naming_it() raises:
    var tmp = _cell("state-make-parent-refused")
    var parent = tmp + "/" + "p" * 250
    var stat = AsRoot()
    var err = _make_err(parent + "/state", stat)
    _assert_io_errno(err, parent, _enametoolong())
    assert_true(_empty(tmp))


def test_open_or_make_makes_nothing_in_a_parent_the_check_refuses() raises:
    var tmp = _cell("state-make-bad-parent")
    var parent = tmp + "/parent"
    makedirs(parent, exist_ok=True)
    var stat = Seeing(parent, _stat_of(False, True, 0, 0, 0o777))
    var err = _make_err(parent + "/state", stat)
    _assert_ancestor(err, parent, DirProblem.writable(0o777))
    assert_true(_empty(parent))


def test_open_or_make_refuses_a_link_in_the_place_of_the_state_directory_and_makes_nothing() raises:
    var tmp = _cell("state-make-link")
    var link = tmp + "/state"
    var target = tmp + "/nowhere"
    _link(target, link)
    var stat = AsRoot()
    var err = _make_err(link, stat)
    _assert_dir(err, link, DirProblem.symlink())
    assert_false(exists(target))
    assert_true(_holds(tmp, _just("state")))


def test_open_or_make_refuses_a_file_in_the_place_of_the_state_directory() raises:
    var tmp = _cell("state-make-file")
    var file = tmp + "/state"
    _write(file, "x")
    var stat = AsRoot()
    var err = _make_err(file, stat)
    _assert_dir(err, file, DirProblem.not_directory())
    assert_equal(_read(file), "x")


def test_a_state_directory_that_cannot_be_made_is_an_io_error_naming_it() raises:
    var tmp = _cell("state-make-refused")
    var state = tmp + "/" + "s" * 300
    var stat = AsRoot()
    var err = _make_err(state, stat)
    _assert_io_errno(err, state, _enametoolong())
    _assert_reason(err, TestReason.STATE_INVALID)
    assert_true(_empty(tmp))


def test_open_and_peek_make_no_missing_state_directory() raises:
    var tmp = _cell("state-open-makes-nothing")
    var state = tmp + "/state"
    var stat = AsRoot()
    var opened = _open_err(state, stat)
    _assert_io_errno(opened, state, _enoent())
    var peeked = _peek_err(state, stat)
    _assert_io_errno(peeked, state, _enoent())
    assert_true(_empty(tmp))


# =============================================================================
# Folders above the state folder that the hook may pass through but not list.
# =============================================================================


def _walk[
    S: StatFn
](dir: String, mut stat: S, make: Bool) raises -> String:
    """What a walk to `dir` came to: `held` when it opened (and made, with
    `make`) the state folder, the refusal's line otherwise. A test reads it
    after it has given back the modes it took away, so that a refusal does
    not leave a folder the scratch clean-up cannot list."""
    try:
        if make:
            var made = Held[Note].open_or_make(dir, stat)
            _ = made^
        else:
            var held = Held[Note].open(dir, stat)
            _ = held^
    except err:
        return String(err)
    return "held"


def test_open_passes_through_a_parent_it_may_search_but_not_list() raises:
    var tmp = _tree("state-open-search-only")
    var parent = tmp + "/parent"
    var state = parent + "/state"
    _dir_with_mode(state, 0o700)
    _chmod(parent, 0o311)
    var stat = Rooted(tmp)
    var opened = _walk(state, stat, False)
    _chmod(parent, 0o755)
    assert_equal(opened, "held")
    assert_true(_holds(state, _just(LOCK_FILE)))


def test_open_or_make_makes_a_state_directory_past_a_folder_it_may_search_but_not_list() raises:
    var tmp = _tree("state-make-search-only")
    var above = tmp + "/above"
    var parent = above + "/parent"
    var state = parent + "/state"
    _dir_with_mode(parent, 0o755)
    _chmod(above, 0o311)
    var stat = Rooted(tmp)
    var made = _walk(state, stat, True)
    _chmod(above, 0o755)
    assert_equal(made, "held")
    _assert_mode_and_group(state, 0o700, _own_group())
    assert_true(_holds(parent, _just("state")))
    assert_true(_holds(state, _just(LOCK_FILE)))


def test_the_state_directory_itself_must_be_readable_to_be_held() raises:
    var tmp = _tree("state-open-unreadable")
    var state = tmp + "/state"
    _dir_with_mode(state, 0o300)
    var stat = Rooted(tmp)
    var opened = _walk(state, stat, False)
    var made = _walk(state, stat, True)
    _chmod(state, 0o700)
    # Only the folders above it are passed through: the state folder is
    # opened to be locked and synced, which a folder the hook may not read
    # refuses, and nothing is made in it.
    assert_equal(opened, state + ": Permission denied (os error 13)")
    assert_equal(made, state + ": Permission denied (os error 13)")
    assert_true(_empty(state))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
