# =============================================================================
# hostkeeper_hook/tests/test_state_record_files.mojo -- what is done with the
# record besides saving it: setting it aside under another name, deleting it,
# reading it without the lock (`peek`), and the guarantee that every file
# operation goes through the folder as it was opened, not through its path.
# =============================================================================

# FFI-BOUNDARY: this test sets up its scratch folders with libc (`chmod`, `mkfifo`).
# Every pointer passed is a NUL-terminated path or a buffer owned by a local
# `String` or `List` of the calling helper, alive across the synchronous call;
# libc keeps none of them, and nothing is allocated that the test must free.

from hostkeeper_hook._ffi import _mkdirat, _unlink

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


struct Unwritable(Copyable, Document, Movable):
    """A record that cannot be written out: its serialisation always fails."""

    comptime SCHEMA: UInt32 = 3
    comptime Reason = TestReason

    var schema: UInt32

    def __init__(out self, schema: UInt32):
        self.schema = schema

    @staticmethod
    def locked() -> TestReason:
        return TestReason.LOCKED

    @staticmethod
    def state_invalid() -> TestReason:
        return TestReason.STATE_INVALID

    def to_json(self) raises -> JsonValue:
        raise Error("cannot serialize")

    @staticmethod
    def from_json(value: JsonValue) raises -> Self:
        return Self(3)


comptime _FIXTURES = "src/hostkeeper_hook/tests/fixtures/"


def _record_of(schema: Int) -> String:
    """A record of schema `schema` with the name "kept", as a person writes
    it (one space after each colon and comma, no newline)."""
    return '{"schema": ' + String(schema) + ', "name": "kept"}'


def _record_text(dir: String) raises -> String:
    return _read(dir + "/" + RECORD_FILE)


def _write_record(dir: String, body: String) raises:
    _write(dir + "/" + RECORD_FILE, body)


def _load_err(held: Held[Note]) raises StateError -> StateError:
    try:
        _ = held.load()
    except err:
        return err^
    raise StateError.invalid("expected the load to be refused")


def _save_err(held: Held[Note], record: Note) raises StateError -> StateError:
    try:
        held.save(record)
    except err:
        return err^
    raise StateError.invalid("expected the save to be refused")


def _write_temp_err(
    held: Held[Note], record: Note
) raises StateError -> StateError:
    try:
        held.write_temp(record)
    except err:
        return err^
    raise StateError.invalid("expected the write to be refused")


def _commit_err(held: Held[Note]) raises StateError -> StateError:
    try:
        held.commit()
    except err:
        return err^
    raise StateError.invalid("expected the commit to be refused")


def _delete_err(held: Held[Note]) raises StateError -> StateError:
    try:
        held.delete()
    except err:
        return err^
    raise StateError.invalid("expected the delete to be refused")


def _aside_err(held: Held[Note], name: String) raises StateError -> StateError:
    try:
        _ = held.set_aside(name)
    except err:
        return err^
    raise StateError.invalid("expected the set-aside to be refused")


def test_a_record_set_aside_keeps_its_bytes_under_the_new_name_and_leaves_no_record() raises:
    var tmp = _cell("aside-moves")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    held.save(Note("old"))
    held.write_temp(Note("half"))
    var before = _record_text(tmp)
    var moved = held.set_aside("record.superseded.json")
    assert_equal(moved, tmp + "/record.superseded.json")
    assert_equal(_read(moved), before)
    assert_false(Bool(held.load()))
    assert_true(isfile(tmp + "/" + TEMP_FILE))
    assert_true(isfile(tmp + "/" + LOCK_FILE))
    # A save after it makes a record of its own and leaves the one set aside
    # alone.
    held.save(Note("new"))
    _assert_note(held.load(), "new")
    assert_equal(_read(moved), before)


def test_a_set_aside_onto_a_name_that_is_taken_changes_nothing() raises:
    var tmp = _cell("aside-taken")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    held.save(Note("old"))
    var taken = tmp + "/record.superseded.json"
    _write(taken, "earlier")
    var before = _record_text(tmp)
    var err = _aside_err(held, "record.superseded.json")
    _assert_io_errno(err, taken, _eexist())
    _assert_reason(err, TestReason.STATE_INVALID)
    assert_equal(_record_text(tmp), before)
    assert_equal(_read(taken), "earlier")


def test_a_set_aside_with_no_record_is_an_io_error_and_makes_nothing() raises:
    var tmp = _cell("aside-none")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    var err = _aside_err(held, "record.superseded.json")
    _assert_io_errno(err, tmp + "/record.superseded.json", _enoent())
    assert_false(exists(tmp + "/record.superseded.json"))


def test_a_set_aside_takes_only_a_plain_file_name_of_its_own() raises:
    var tmp = _cell("aside-names")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    held.save(Note("old"))
    var before = _record_text(tmp)
    var names = List[String]()
    names.append("")
    names.append(".")
    names.append("..")
    names.append("sub/aside.json")
    names.append("aside.json/")
    names.append("/aside.json")
    names.append(String(RECORD_FILE))
    names.append(String(TEMP_FILE))
    names.append(String(LOCK_FILE))
    for name in names:
        var err = _aside_err(held, name)
        _assert_io_errno(err, _join(tmp, name), 0)
        assert_equal(err.detail, "not a plain file name of its own")
        assert_equal(
            String(err),
            _join(tmp, name) + ": not a plain file name of its own",
        )
        assert_equal(_record_text(tmp), before, msg=name)
    # An absolute name is the path of the error as it stands.
    assert_equal(_aside_err(held, "/aside.json").path, "/aside.json")
    assert_equal(_aside_err(held, "").path, tmp + "/")


def test_deleting_where_there_is_no_record_does_nothing() raises:
    var tmp = _cell("delete-none")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    held.delete()
    assert_false(Bool(held.load()))


def test_deleting_removes_the_record_and_a_leftover_temporary_file() raises:
    var tmp = _cell("delete-both")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    held.save(Note("n"))
    held.write_temp(Note("m"))
    held.delete()
    assert_false(exists(tmp + "/" + RECORD_FILE))
    assert_false(exists(tmp + "/" + TEMP_FILE))
    assert_true(isfile(tmp + "/lock"))
    assert_false(Bool(held.load()))


def test_deleting_removes_a_temporary_file_when_there_is_no_record() raises:
    var tmp = _cell("delete-temp-only")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    held.write_temp(Note("n"))
    held.delete()
    assert_false(exists(tmp + "/" + TEMP_FILE))


def test_a_delete_that_cannot_unlink_a_name_is_an_io_error_naming_it() raises:
    var tmp = _cell("delete-cannot-unlink")
    var temp = tmp + "/" + TEMP_FILE
    makedirs(temp, exist_ok=True)
    _write(temp + "/inside", "x")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    var err = _delete_err(held)
    _assert_io(err, temp)
    _assert_reason(err, TestReason.STATE_INVALID)


# =============================================================================
# The read that takes no lock.
# =============================================================================


def test_peek_reads_the_record_while_another_step_holds_the_lock() raises:
    var tmp = _cell("peek-while-held")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    assert_false(Bool(peek[Note, AsRoot](tmp, stat)))
    held.save(Note("seen"))
    _assert_note(peek[Note, AsRoot](tmp, stat), "seen")
    held.save(Note("later"))
    _assert_note(peek[Note, AsRoot](tmp, stat), "later")


def test_peek_at_a_directory_with_no_record_is_none() raises:
    var tmp = _cell("peek-none")
    var stat = AsRoot()
    assert_false(Bool(peek[Note, AsRoot](tmp, stat)))
    assert_true(_empty(tmp))


def test_peek_refuses_a_record_as_load_does() raises:
    var tmp = _cell("peek-refused")
    var stat = AsRoot()
    _write_record(tmp, _record_of(4))
    var newer = _peek_err(tmp, stat)
    assert_true(newer.kind == StateErrorKind.NEWER, msg=String(newer))
    assert_equal(newer.found, UInt32(4))
    _write_record(tmp, _record_of(1))
    var older = _peek_err(tmp, stat)
    assert_equal(
        String(older),
        "the record is not readable: schema 1 is not one this hook wrote",
    )
    _write_record(tmp, '{"schema": 3, "name": 7}')
    var body = _peek_err(tmp, stat)
    assert_equal(
        String(body), "the record is not readable: name is not a string"
    )
    var rc = _unlink_record(tmp)
    assert_equal(rc, 0)
    _mkfifo(tmp + "/" + RECORD_FILE)
    var pipe = _peek_err(tmp, stat)
    assert_equal(
        String(pipe), "the record is not readable: not a regular file"
    )


def _unlink_record(dir: String) -> Int:
    return Int(_unlink(dir + "/" + RECORD_FILE))


# =============================================================================
# Everything goes through the folder as it was opened.
# =============================================================================


def test_a_state_directory_swapped_for_a_link_after_the_open_redirects_nothing() raises:
    var tmp = _cell("record-swapped")
    var state = tmp + "/state"
    makedirs(state, exist_ok=True)
    var stat = AsRoot()
    var held = Held[Note].open(state, stat)
    var moved = tmp + "/moved"
    assert_equal(_rename(state, moved), Int32(0))
    var elsewhere = tmp + "/elsewhere"
    makedirs(elsewhere, exist_ok=True)
    _link(elsewhere, state)

    held.save(Note("kept"))
    _assert_note(held.load(), "kept")
    assert_equal(_record_text(moved), _read(_FIXTURES + "note_kept.json"))
    assert_false(exists(moved + "/" + TEMP_FILE))
    var aside = held.set_aside("record.old")
    assert_equal(aside, state + "/record.old")
    assert_true(isfile(moved + "/record.old"))
    held.save(Note("again"))
    held.delete()
    assert_false(exists(moved + "/" + RECORD_FILE))
    assert_true(_empty(elsewhere))


def test_what_a_hook_makes_through_the_held_descriptor_is_in_the_directory_opened() raises:
    var tmp = _cell("record-dir-fd")
    var state = tmp + "/state"
    makedirs(state, exist_ok=True)
    var stat = AsRoot()
    var held = Held[Note].open(state, stat)
    var moved = tmp + "/moved"
    assert_equal(_rename(state, moved), Int32(0))
    var elsewhere = tmp + "/elsewhere"
    makedirs(elsewhere, exist_ok=True)
    _link(elsewhere, state)

    assert_equal(_mkdirat(held.dir_fd(), "own", 0o700), Int32(0))
    # The held folder lives past the descriptor's last use.
    _ = held^
    assert_true(isdir(moved + "/own"))
    assert_true(_empty(elsewhere))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
