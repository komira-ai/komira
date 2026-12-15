# =============================================================================
# hostkeeper_hook/tests/test_state_record.mojo -- the record in the state
# folder: reading it (and refusing what is not a record of this schema), the
# two-step atomic save, and the records the Rust crate wrote.
#
# `fixtures/note_*.json` are the bytes the Rust crate's save wrote (see
# fixtures/README.md): each loads as the record it holds, and the save of that
# record writes the file's bytes exactly.
# =============================================================================

# FFI-BOUNDARY: this test sets up its scratch folders with libc (`chmod`, `mkfifo`).
# Every pointer passed is a NUL-terminated path or a buffer owned by a local
# `String` or `List` of the calling helper, alive across the synchronous call;
# libc keeps none of them, and nothing is allocated that the test must free.

from json import parse_json_value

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


struct Shaped(Copyable, Document, Movable):
    """A record of schema 3 that writes any JSON text it is given: arrays,
    empty arrays and objects, nested objects."""

    comptime SCHEMA: UInt32 = 3
    comptime Reason = TestReason

    var text: String

    def __init__(out self, text: String):
        self.text = text

    @staticmethod
    def locked() -> TestReason:
        return TestReason.LOCKED

    @staticmethod
    def state_invalid() -> TestReason:
        return TestReason.STATE_INVALID

    def to_json(self) raises -> JsonValue:
        return parse_json_value(self.text)

    @staticmethod
    def from_json(value: JsonValue) raises -> Self:
        return Self("")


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


def _parse_message(text: String) raises -> String:
    """What the JSON parser says of `text`, which does not parse."""
    try:
        _ = parse_json_value(text)
    except err:
        return String(err)
    raise Error("expected the text not to parse")


def _corrupt_detail(name: String, body: String) raises -> String:
    """The text of the `Corrupt` error `load` gives for `body`."""
    var tmp = _cell(name)
    _write_record(tmp, body)
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    var err = _load_err(held)
    assert_true(err.kind == StateErrorKind.CORRUPT, msg=String(err))
    assert_equal(String(err), "the record is not readable: " + err.detail)
    assert_equal(err.errno, 0)
    return err.detail


def test_the_record_path_is_record_json_in_the_directory() raises:
    var tmp = _cell("record-path")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    assert_equal(held.record_path(), tmp + "/record.json")


def test_a_directory_with_no_record_loads_as_none() raises:
    var tmp = _cell("record-none")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    assert_false(Bool(held.load()))
    assert_false(exists(tmp + "/" + RECORD_FILE))


def test_a_saved_record_loads_back_and_leaves_no_temporary_file() raises:
    var tmp = _cell("record-roundtrip")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    held.save(Note("first"))
    _assert_note(held.load(), "first")
    assert_equal(
        _record_text(tmp), '{\n  "schema": 3,\n  "name": "first"\n}\n'
    )
    assert_false(exists(tmp + "/" + TEMP_FILE))


def test_a_second_save_replaces_the_first_whole() raises:
    var tmp = _cell("record-replace")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    held.save(Note("a much longer name than the next"))
    held.save(Note("b"))
    _assert_note(held.load(), "b")
    assert_equal(_record_text(tmp), '{\n  "schema": 3,\n  "name": "b"\n}\n')


def test_a_save_stopped_after_the_first_half_leaves_the_old_record_until_commit() raises:
    var tmp = _cell("record-two-halves")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    held.save(Note("old"))
    held.write_temp(Note("new"))
    _assert_note(held.load(), "old")
    assert_true(isfile(tmp + "/" + TEMP_FILE))
    held.commit()
    _assert_note(held.load(), "new")
    assert_false(exists(tmp + "/" + TEMP_FILE))


def test_a_leftover_temporary_file_is_truncated_by_the_next_save() raises:
    var tmp = _cell("record-temp-truncated")
    _write(tmp + "/" + TEMP_FILE, "x" * 4096)
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    held.save(Note("n"))
    _assert_note(held.load(), "n")
    assert_equal(_record_text(tmp), '{\n  "schema": 3,\n  "name": "n"\n}\n')


def test_a_commit_without_a_temporary_file_is_an_io_error_naming_the_record() raises:
    var tmp = _cell("record-commit-no-temp")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    held.save(Note("kept"))
    var err = _commit_err(held)
    var record = tmp + "/" + RECORD_FILE
    _assert_io_errno(err, record, _enoent())
    assert_equal(String(err), record + ": No such file or directory (os error 2)")
    _assert_note(held.load(), "kept")


def test_a_record_that_cannot_be_serialised_fails_the_save_as_an_io_error() raises:
    var tmp = _cell("record-unwritable")
    var stat = AsRoot()
    var held = Held[Unwritable].open(tmp, stat)
    var message = String()
    var kind = StateErrorKind.CORRUPT
    try:
        held.save(Unwritable(3))
    except err:
        message = String(err)
        kind = err.kind
    assert_equal(message, tmp + "/" + TEMP_FILE + ": cannot serialize")
    assert_true(kind == StateErrorKind.IO)
    assert_false(exists(tmp + "/" + TEMP_FILE))


def test_a_save_writes_arrays_and_empty_values_as_serde_json_pretty_does() raises:
    var tmp = _cell("record-shapes")
    var stat = AsRoot()
    var held = Held[Shaped].open(tmp, stat)
    held.save(
        Shaped(
            '{"schema":3,"list":["a",1,[true,null]],"none":[],"empty":{},'
            + '"inner":{"k":"v"}}'
        )
    )
    assert_equal(
        _record_text(tmp),
        '{\n  "schema": 3,\n  "list": [\n    "a",\n    1,\n    [\n      true,\n'
        + '      null\n    ]\n  ],\n  "none": [],\n  "empty": {},\n'
        + '  "inner": {\n    "k": "v"\n  }\n}\n',
    )


def test_a_temporary_file_that_is_not_a_regular_file_fails_the_save() raises:
    var kinds = List[String]()
    kinds.append("link")
    kinds.append("dir")
    for kind in kinds:
        var tmp = _cell("record-temp-odd-" + kind)
        var temp = tmp + "/" + TEMP_FILE
        if kind == "link":
            _link("/nonexistent-target", temp)
        else:
            makedirs(temp, exist_ok=True)
        var stat = AsRoot()
        var held = Held[Note].open(tmp, stat)
        var err = _save_err(held, Note("n"))
        _assert_io(err, temp)
        assert_false(exists(tmp + "/" + RECORD_FILE), msg=kind)


def test_a_pipe_in_the_temporary_files_place_is_refused_as_not_a_regular_file() raises:
    var tmp = _cell("record-temp-fifo-message")
    var temp = tmp + "/" + TEMP_FILE
    _mkfifo(temp)
    var reader = _open_in(tmp, TEMP_FILE, _OPEN_READ)
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    var err = _write_temp_err(held, Note("n"))
    assert_equal(String(err), temp + ": not a regular file")
    _assert_io(err, temp)
    assert_equal(err.errno, 0)
    _ = _close(reader)


def test_a_pipe_in_the_records_place_is_corrupt_and_is_not_waited_on() raises:
    var tmp = _cell("record-fifo")
    _mkfifo(tmp + "/" + RECORD_FILE)
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    var err = _load_err(held)
    assert_equal(String(err), "the record is not readable: not a regular file")
    _assert_reason(err, TestReason.STATE_INVALID)


def test_a_directory_in_the_records_place_is_corrupt() raises:
    var tmp = _cell("record-dir")
    makedirs(tmp + "/" + RECORD_FILE, exist_ok=True)
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    var err = _load_err(held)
    assert_true(err.kind == StateErrorKind.CORRUPT, msg=String(err))
    assert_equal(err.detail, "not a regular file")


def test_a_link_in_the_records_place_is_not_followed() raises:
    var tmp = _cell("record-link")
    var target = tmp + "/elsewhere.json"
    _write(target, _record_of(3))
    var record = tmp + "/" + RECORD_FILE
    _link(target, record)
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    var err = _load_err(held)
    _assert_io(err, record)


def test_a_record_over_the_size_limit_is_corrupt_and_one_at_the_limit_is_read() raises:
    var tmp = _cell("record-size")
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    var body = _record_of(3)
    var at_limit = body + " " * (RECORD_MAX - body.byte_length())
    assert_equal(at_limit.byte_length(), RECORD_MAX)
    _write_record(tmp, at_limit)
    _assert_note(held.load(), "kept")

    _write_record(tmp, at_limit + " ")
    var err = _load_err(held)
    assert_equal(
        String(err), "the record is not readable: more than 65536 bytes"
    )


def test_a_record_that_is_not_json_or_has_no_schema_is_corrupt() raises:
    assert_equal(
        _corrupt_detail("record-not-json", "this is not json"),
        _parse_message("this is not json"),
    )
    assert_equal(_corrupt_detail("record-empty", ""), _parse_message(""))
    assert_equal(
        _corrupt_detail("record-no-schema", '{"name": "x"}'),
        "missing field `schema`",
    )
    assert_equal(
        _corrupt_detail("record-not-an-object", '["schema", 3]'),
        "the record is not a JSON object",
    )


def test_a_record_with_a_schema_that_is_not_a_u32_is_corrupt() raises:
    var want = "invalid schema: expected an integer from 0 to 4294967295"
    var bodies = List[String]()
    bodies.append('{"schema": "3", "name": "x"}')
    bodies.append('{"schema": 3.0, "name": "x"}')
    bodies.append('{"schema": 3e0, "name": "x"}')
    bodies.append('{"schema": -1, "name": "x"}')
    bodies.append('{"schema": 4294967296, "name": "x"}')
    bodies.append('{"schema": 99999999999999999999999, "name": "x"}')
    bodies.append('{"schema": null, "name": "x"}')
    for i in range(len(bodies)):
        assert_equal(_corrupt_detail("record-bad-schema-" + String(i), bodies[i]), want)


def test_a_record_that_names_its_schema_twice_is_corrupt() raises:
    assert_equal(
        _corrupt_detail(
            "record-two-schemas", '{"schema": 3, "name": "x", "schema": 3}'
        ),
        "duplicate field `schema`",
    )


def test_a_record_of_a_newer_schema_is_read_only() raises:
    var tmp = _cell("record-newer")
    _write_record(tmp, _record_of(4))
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    var err = _load_err(held)
    assert_true(err.kind == StateErrorKind.NEWER, msg=String(err))
    assert_equal(err.found, UInt32(4))
    assert_equal(err.schema, UInt32(3))
    assert_equal(
        String(err),
        "the record has schema 4, newer than 3: read-only to this hook",
    )
    _assert_reason(err, TestReason.STATE_INVALID)


def test_a_newer_record_with_fields_unknown_to_the_hook_is_still_newer() raises:
    var tmp = _cell("record-newer-fields")
    _write_record(tmp, '{"schema": 9, "future": [1, 2, 3]}')
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    var err = _load_err(held)
    assert_true(err.kind == StateErrorKind.NEWER, msg=String(err))
    assert_equal(err.found, UInt32(9))


def test_the_largest_schema_is_newer_not_invalid() raises:
    var tmp = _cell("record-newer-largest")
    _write_record(tmp, '{"schema": 4294967295}')
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    var err = _load_err(held)
    assert_true(err.kind == StateErrorKind.NEWER, msg=String(err))
    assert_equal(err.found, UInt32(4294967295))


def test_a_record_of_an_older_schema_is_corrupt() raises:
    assert_equal(
        _corrupt_detail("record-older", _record_of(2)),
        "schema 2 is not one this hook wrote",
    )
    assert_equal(
        _corrupt_detail("record-schema-zero", _record_of(0)),
        "schema 0 is not one this hook wrote",
    )


def test_a_record_of_this_schema_with_a_body_the_type_refuses_is_corrupt() raises:
    assert_equal(
        _corrupt_detail(
            "record-unknown-field",
            '{"schema": 3, "name": "x", "extra": 1}',
        ),
        "unknown field `extra`",
    )
    assert_equal(
        _corrupt_detail("record-wrong-type", '{"schema": 3, "name": 7}'),
        "name is not a string",
    )
    assert_equal(
        _corrupt_detail("record-missing-field", '{"schema": 3}'),
        "missing field `name`",
    )


def _refused(name: String, body: String) raises:
    var tmp = _cell("record-refused-" + name)
    _write_record(tmp, body)
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    var note = Note("n")
    var loaded = _load_err(held)
    var results = List[StateError]()
    results.append(_save_err(held, note))
    results.append(_write_temp_err(held, note))
    results.append(_commit_err(held))
    results.append(_delete_err(held))
    results.append(_aside_err(held, "record.aside.json"))
    for err in results:
        assert_true(err.kind == loaded.kind, msg=name + ": " + String(err))
        assert_equal(String(err), String(loaded))
    assert_equal(_record_text(tmp), body, msg=name)
    assert_false(exists(tmp + "/" + TEMP_FILE), msg=name)
    assert_false(exists(tmp + "/record.aside.json"), msg=name)


def test_nothing_replaces_or_deletes_a_record_that_is_refused() raises:
    _refused("newer", _record_of(4))
    _refused("corrupt", "garbage")


# =============================================================================
# The records the Rust crate wrote.
# =============================================================================


def _fixture_loads(file: String, name: String) raises:
    var text = _read(_FIXTURES + file)
    var tmp = _cell("record-rust-reads-" + name)
    _write_record(tmp, text)
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    _assert_note(held.load(), name)
    _assert_note(peek[Note, AsRoot](tmp, stat), name)


def _fixture_is_written(file: String, name: String) raises:
    var text = _read(_FIXTURES + file)
    var tmp = _cell("record-rust-bytes-" + name)
    var stat = AsRoot()
    var held = Held[Note].open(tmp, stat)
    held.save(Note(name))
    assert_equal(_record_text(tmp), text, msg=file)


def test_a_record_written_by_the_rust_crate_reads_back() raises:
    _fixture_loads("note_first.json", "first")
    _fixture_loads("note_b.json", "b")
    _fixture_loads("note_kept.json", "kept")


def test_the_save_writes_the_bytes_the_rust_crate_wrote() raises:
    _fixture_is_written("note_first.json", "first")
    _fixture_is_written("note_b.json", "b")
    _fixture_is_written("note_kept.json", "kept")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
