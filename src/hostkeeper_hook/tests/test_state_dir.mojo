# =============================================================================
# hostkeeper_hook/tests/test_state_dir.mojo -- the state folder of a hook: the
# checks of the folder and of every folder above it, the descriptor's look
# (`fd_stat`), the walk down from `/` (links, files, missing and odd names),
# and the sentences the refusals read as.
#
# The folders are real ones made in the test's scratch folder; the owner and
# group the checks see come from fake looks (`StatFn`), since the test does
# not run as root.
# =============================================================================

# FFI-BOUNDARY: this test sets up its scratch folders with libc (`chmod`, `getuid`, `mkfifo`).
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
    DirProblemKind,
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


# =============================================================================
# The look of a descriptor and the two checks.
# =============================================================================


def test_fd_stat_reports_a_directory_with_its_owner_and_permission_bits() raises:
    var dir = _cell("state-fd-stat-dir")
    _chmod(dir, 0o750)
    var fd = _open_dir_path(dir)
    assert_true(fd >= 0)
    var seen = fd_stat(fd)
    var raw = List[Int64](length=4, fill=Int64(0))
    assert_equal(_fstat(fd, raw), Int32(0))
    _ = _close(fd)
    var uid = external_call["getuid", UInt32]()
    assert_true(
        seen == DirStat(False, True, uid, UInt32(raw[2]), 0o750), msg=String(seen)
    )


def test_fd_stat_reports_a_regular_file_as_not_a_directory() raises:
    var dir = _cell("state-fd-stat-file")
    _write(dir + "/plain", "x")
    var fd = _open_in(dir, "plain", _OPEN_READ)
    var seen = fd_stat(fd)
    _ = _close(fd)
    assert_false(seen.is_dir)
    assert_false(seen.is_symlink)


def test_fd_stat_of_a_closed_descriptor_is_an_os_error() raises:
    var message = String()
    var errno = 0
    try:
        _ = fd_stat(Int32(-1))
    except err:
        message = err.message
        errno = err.errno
    assert_true(errno != 0)
    assert_equal(message, _os_error(-errno).message)


def _expect_ancestor(stat: DirStat, want: DirProblem) raises:
    try:
        check_ancestor(stat)
    except got:
        assert_true(got == want, msg=String(stat) + ": " + String(got))
        return
    raise Error(String(stat) + " passed check_ancestor")


def _ancestor_ok(stat: DirStat) raises:
    try:
        check_ancestor(stat)
    except got:
        raise Error(String(stat) + ": " + String(got))


def test_an_ancestor_is_refused_for_the_first_thing_wrong_with_it() raises:
    _expect_ancestor(_stat_of(True, True, 0, 0, 0o755), DirProblem.symlink())
    _expect_ancestor(_stat_of(True, False, 5, 5, 0o777), DirProblem.symlink())
    _expect_ancestor(
        _stat_of(False, False, 5, 5, 0o777), DirProblem.not_directory()
    )
    _expect_ancestor(
        _stat_of(False, True, 1000, 0, 0o777), DirProblem.not_root_owned(1000)
    )
    _expect_ancestor(
        _stat_of(False, True, 0, 0, 0o775), DirProblem.writable(0o775)
    )
    _expect_ancestor(
        _stat_of(False, True, 0, 0, 0o757), DirProblem.writable(0o757)
    )
    _ancestor_ok(_stat_of(False, True, 0, 0, 0o755))
    _ancestor_ok(_stat_of(False, True, 0, 1000, 0o700))


def _expect_dir(stat: DirStat, want: DirProblem) raises:
    try:
        check_dir(stat)
    except got:
        assert_true(got == want, msg=String(stat) + ": " + String(got))
        return
    raise Error(String(stat) + " passed check_dir")


def test_the_state_directory_is_refused_for_the_first_thing_wrong_with_it() raises:
    _expect_dir(_stat_of(True, False, 5, 5, 0o755), DirProblem.symlink())
    _expect_dir(_stat_of(False, False, 5, 5, 0o755), DirProblem.not_directory())
    _expect_dir(
        _stat_of(False, True, 1000, 0, 0o755), DirProblem.owner(1000, 0)
    )
    _expect_dir(
        _stat_of(False, True, 0, 1000, 0o700), DirProblem.owner(0, 1000)
    )
    _expect_dir(_stat_of(False, True, 0, 0, 0o755), DirProblem.mode_of(0o755))
    _expect_dir(_stat_of(False, True, 0, 0, 0o70), DirProblem.mode_of(0o70))
    try:
        check_dir(_stat_of(False, True, 0, 0, 0o700))
    except got:
        raise Error("root:root 0700 refused: " + String(got))


def test_every_directory_problem_reads_as_its_own_sentence() raises:
    assert_equal(String(DirProblem.symlink()), "is a symbolic link")
    assert_equal(String(DirProblem.not_directory()), "is not a directory")
    assert_equal(String(DirProblem.owner(7, 8)), "is owned by 7:8, not 0:0")
    assert_equal(String(DirProblem.mode_of(0o755)), "has mode 0755, not 0700")
    assert_equal(String(DirProblem.mode_of(0o70)), "has mode 0070, not 0700")
    assert_equal(
        String(DirProblem.not_plain()),
        "is not an absolute path of plain components",
    )
    assert_equal(
        String(DirProblem.not_root_owned(1000)), "is owned by 1000, not by root"
    )
    assert_equal(
        String(DirProblem.writable(0o775)),
        "has mode 0775, writable by its group or by others",
    )
    assert_equal(
        String(DirProblem.writable(0o7775)),
        "has mode 7775, writable by its group or by others",
    )


# =============================================================================
# The errors: one line each, and the reason.
# =============================================================================


def test_every_state_error_reads_as_one_line_and_gives_its_reason() raises:
    var lock = StateError.lock(
        "/s/lock", OsError.own("operation would block")
    )
    assert_equal(String(lock), "cannot lock /s/lock: operation would block")
    assert_true(lock.is_lock())
    _assert_reason(lock, TestReason.LOCKED)

    var dir = StateError.dir("/s", DirProblem.mode_of(0o755))
    assert_equal(String(dir), "state directory /s: has mode 0755, not 0700")
    var ancestor = StateError.ancestor("/a", DirProblem.not_root_owned(9))
    assert_equal(
        String(ancestor),
        "above the state directory, /a: is owned by 9, not by root",
    )
    var io = StateError.io("/s/x", OsError.own("boom"))
    assert_equal(String(io), "/s/x: boom")
    var corrupt = StateError.corrupt("bad bytes")
    assert_equal(String(corrupt), "the record is not readable: bad bytes")
    var newer = StateError.newer(4, 3)
    assert_equal(
        String(newer),
        "the record has schema 4, newer than 3: read-only to this hook",
    )
    var invalid = StateError.invalid("name is empty")
    assert_equal(String(invalid), "the record is not valid: name is empty")
    var others = List[StateError]()
    others.append(dir.copy())
    others.append(ancestor.copy())
    others.append(io.copy())
    others.append(corrupt.copy())
    others.append(newer.copy())
    others.append(invalid.copy())
    for other in others:
        assert_false(other.is_lock())
        _assert_reason(other, TestReason.STATE_INVALID)


def test_the_reason_of_an_error_is_the_hooks_token() raises:
    var lock = StateError.lock("/s", OsError.own("x"))
    assert_equal(String(lock.reason[Note]().as_str()), "locked")
    var other = StateError.corrupt("x")
    assert_equal(String(other.reason[Note]().as_str()), "state_invalid")


def test_the_cause_of_an_error_is_the_error_underneath() raises:
    var invalid = StateError.invalid("name is empty")
    assert_equal(invalid.detail, "name is empty")
    assert_equal(invalid.errno, 0)

    var system = _os_error(-_enoent())
    var lock = StateError.lock("/s", system)
    assert_equal(lock.errno, _enoent())
    assert_equal(lock.detail, system.message)
    var io = StateError.io("/s", system)
    assert_equal(io.errno, _enoent())
    assert_equal(io.detail, system.message)

    var own = StateError.io("/s", OsError.own("refused"))
    assert_equal(own.errno, 0)

    var corrupt = StateError.corrupt("x")
    assert_equal(corrupt.errno, 0)
    assert_equal(corrupt.path, "")
    var newer = StateError.newer(4, 3)
    assert_equal(newer.found, UInt32(4))
    assert_equal(newer.schema, UInt32(3))


# =============================================================================
# Opening a folder.
# =============================================================================


def test_a_good_directory_opens_and_makes_only_its_lock_file() raises:
    var dir = _cell("state-open-ok")
    var stat = AsRoot()
    var held = Held[Note].open(dir, stat)
    assert_equal(held.record_path(), dir + "/record.json")
    assert_true(isfile(dir + "/" + LOCK_FILE))
    assert_false(exists(dir + "/" + RECORD_FILE))
    assert_true(_holds(dir, _just(LOCK_FILE)))
    assert_true(held.dir_fd() >= 0)


def test_a_real_0700_directory_under_a_0755_parent_opens() raises:
    var tmp = _cell("state-open-real")
    _chmod(tmp, 0o755)
    var state = tmp + "/parent/state"
    _dir_with_mode(state, 0o700)
    var stat = Rooted(tmp)
    var held = Held[Note].open(state, stat)
    assert_equal(held.record_path(), state + "/record.json")


def test_a_real_0755_state_directory_is_refused_for_its_mode() raises:
    var tmp = _cell("state-open-mode")
    _chmod(tmp, 0o755)
    var state = tmp + "/state"
    _dir_with_mode(state, 0o755)
    var stat = Rooted(tmp)
    var err = _open_err(state, stat)
    _assert_dir(err, state, DirProblem.mode_of(0o755))
    assert_equal(
        String(err), "state directory " + state + ": has mode 0755, not 0700"
    )
    _assert_reason(err, TestReason.STATE_INVALID)


def test_a_real_parent_writable_by_its_group_is_refused() raises:
    var tmp = _cell("state-open-writable-parent")
    var parent = tmp + "/parent"
    var state = parent + "/state"
    _dir_with_mode(state, 0o700)
    _chmod(parent, 0o775)
    var stat = Rooted(parent)
    var err = _open_err(state, stat)
    _assert_ancestor(err, parent, DirProblem.writable(0o775))


def test_a_path_that_is_not_plain_is_refused_before_anything_is_opened() raises:
    var bad = List[String]()
    bad.append("state")
    bad.append("/var/../state")
    bad.append("/var/./state")
    bad.append("/var//state")
    bad.append("/var/state/")
    for path in bad:
        var stat = Counting()
        var err = _open_err(path, stat)
        _assert_dir(err, path, DirProblem.not_plain())
        assert_equal(
            String(err),
            "state directory "
            + path
            + ": is not an absolute path of plain components",
        )
        assert_equal(stat.calls, 0)


def test_a_dangling_link_above_the_state_directory_is_refused_as_an_ancestor() raises:
    var tmp = _cell("state-open-ancestor-link")
    var link = tmp + "/link"
    _link(tmp + "/nowhere", link)
    var stat = AsRoot()
    var err = _open_err(link + "/state", stat)
    _assert_ancestor(err, link, DirProblem.symlink())
    assert_equal(
        String(err), "above the state directory, " + link + ": is a symbolic link"
    )


def test_a_state_directory_reached_through_a_system_link_is_opened_at_its_real_location() raises:
    var root = _cell("state-open-system-link")
    _chmod(root, 0o755)
    _dir_with_mode(root + "/private/var/lib/state", 0o700)
    _link("private/var", root + "/var")
    var stat = Rooted(root)
    var held = Held[Note].open(root + "/var/lib/state", stat)
    assert_true(exists(root + "/private/var/lib/state/" + LOCK_FILE))
    assert_true(held.dir_fd() >= 0)


def test_a_link_into_a_directory_others_can_write_is_refused_at_its_real_path() raises:
    var root = _cell("state-open-link-writable")
    _dir_with_mode(root + "/shared/state", 0o700)
    _link("shared", root + "/link")
    var stat = Seeing(root + "/shared", _stat_of(False, True, 0, 0, 0o777))
    var err = _open_err(root + "/link/state", stat)
    _assert_ancestor(err, root + "/shared", DirProblem.writable(0o777))
    assert_false(exists(root + "/shared/state/" + LOCK_FILE))


def test_a_link_into_a_directory_another_user_owns_is_refused_at_its_real_path() raises:
    var root = _cell("state-open-link-foreign")
    _dir_with_mode(root + "/theirs/state", 0o700)
    _link("theirs", root + "/link")
    var stat = Seeing(root + "/theirs", _stat_of(False, True, 1000, 1000, 0o755))
    var err = _open_err(root + "/link/state", stat)
    _assert_ancestor(err, root + "/theirs", DirProblem.not_root_owned(1000))


def test_a_missing_state_directory_behind_a_system_link_is_made_at_its_real_location() raises:
    var root = _cell("state-make-system-link")
    _chmod(root, 0o755)
    _dir_with_mode(root + "/private/var", 0o755)
    _link("private/var", root + "/var")
    var stat = Rooted(root)
    var held = Held[Note].open_or_make(root + "/var/lib/state", stat)
    assert_true(exists(root + "/private/var/lib/state/" + LOCK_FILE))
    assert_true(held.dir_fd() >= 0)


def test_the_root_as_the_state_directory_is_refused_for_its_mode() raises:
    var stat = Seeing("/", _stat_of(False, True, 0, 0, 0o755))
    var err = _open_err("/", stat)
    _assert_dir(err, "/", DirProblem.mode_of(0o755))


def test_a_path_through_a_file_is_refused_at_the_file() raises:
    var tmp = _cell("state-open-through-file")
    var file = tmp + "/file"
    _write(file, "x")
    var stat = AsRoot()
    var err = _open_err(file + "/sub/state", stat)
    _assert_ancestor(err, file, DirProblem.not_directory())


def test_a_file_above_the_state_directory_is_refused_as_an_ancestor() raises:
    var tmp = _cell("state-open-ancestor-file")
    var file = tmp + "/file"
    _write(file, "x")
    var stat = AsRoot()
    var err = _open_err(file + "/state", stat)
    _assert_ancestor(err, file, DirProblem.not_directory())


def test_a_symbolic_link_as_the_state_directory_is_refused() raises:
    var tmp = _cell("state-open-last-link")
    makedirs(tmp + "/real", exist_ok=True)
    var link = tmp + "/state"
    _link(tmp + "/real", link)
    var stat = AsRoot()
    var err = _open_err(link, stat)
    _assert_dir(err, link, DirProblem.symlink())
    assert_false(exists(tmp + "/real/" + LOCK_FILE))


def test_a_dangling_link_as_the_state_directory_is_refused_as_a_link() raises:
    var tmp = _cell("state-open-last-dangling")
    var link = tmp + "/state"
    _link(tmp + "/nowhere", link)
    var stat = AsRoot()
    var err = _open_err(link, stat)
    _assert_dir(err, link, DirProblem.symlink())


def test_a_file_as_the_state_directory_is_refused() raises:
    var tmp = _cell("state-open-last-file")
    var file = tmp + "/state"
    _write(file, "x")
    var stat = AsRoot()
    var err = _open_err(file, stat)
    _assert_dir(err, file, DirProblem.not_directory())


def test_a_directory_that_does_not_exist_is_an_io_error_naming_it() raises:
    var tmp = _cell("state-open-missing")
    var last = tmp + "/state"
    var stat = AsRoot()
    var err = _open_err(last, stat)
    _assert_io_errno(err, last, _enoent())
    assert_equal(String(err), last + ": No such file or directory (os error 2)")
    _assert_reason(err, TestReason.STATE_INVALID)

    var above = tmp + "/gone"
    var second = _open_err(above + "/state", stat)
    _assert_io_errno(second, above, _enoent())


def test_an_ancestor_the_stat_finds_wrong_is_refused_naming_it() raises:
    var tmp = _cell("state-open-stat-ancestor")
    var state = tmp + "/state"
    makedirs(state, exist_ok=True)
    var seen = List[DirStat]()
    var want = List[DirProblem]()
    seen.append(_stat_of(False, True, 1000, 0, 0o755))
    want.append(DirProblem.not_root_owned(1000))
    seen.append(_stat_of(False, True, 0, 0, 0o777))
    want.append(DirProblem.writable(0o777))
    seen.append(_stat_of(False, False, 0, 0, 0o755))
    want.append(DirProblem.not_directory())
    seen.append(_stat_of(True, True, 0, 0, 0o755))
    want.append(DirProblem.symlink())
    for i in range(len(seen)):
        var stat = Seeing(tmp, seen[i])
        var err = _open_err(state, stat)
        _assert_ancestor(err, tmp, want[i])


def test_a_state_directory_the_stat_finds_wrong_is_refused_naming_it() raises:
    var tmp = _cell("state-open-stat-last")
    var seen = List[DirStat]()
    var want = List[DirProblem]()
    seen.append(_stat_of(False, True, 1000, 0, 0o700))
    want.append(DirProblem.owner(1000, 0))
    seen.append(_stat_of(False, True, 0, 0, 0o777))
    want.append(DirProblem.mode_of(0o777))
    seen.append(_stat_of(True, True, 0, 0, 0o700))
    want.append(DirProblem.symlink())
    seen.append(_stat_of(False, False, 0, 0, 0o700))
    want.append(DirProblem.not_directory())
    for i in range(len(seen)):
        var stat = Seeing(tmp, seen[i])
        var err = _open_err(tmp, stat)
        _assert_dir(err, tmp, want[i])
    assert_false(exists(tmp + "/" + LOCK_FILE))


def test_a_stat_that_fails_is_an_io_error_naming_where_it_failed() raises:
    var tmp = _cell("state-open-stat-error")
    var at_root = FailingAt("/")
    var err = _open_err(tmp, at_root)
    _assert_io(err, "/")
    assert_equal(String(err), "/: stat refused")

    var at_tmp = FailingAt(tmp)
    var second = _open_err(tmp, at_tmp)
    _assert_io(second, tmp)


def test_the_machines_stat_looks_at_the_descriptor() raises:
    var tmp = _cell("state-open-fd-stat")
    _chmod(tmp, 0o755)
    var stat = FdStat()
    # The scratch folder is not owned by root, so the machine's look refuses
    # it as the state folder (an owner, or a mode, that is not root:root 0700).
    var err = _open_err(tmp, stat)
    assert_true(
        err.kind == StateErrorKind.DIR or err.kind == StateErrorKind.ANCESTOR,
        msg=String(err),
    )


def test_two_looks_at_a_folder_are_equal_only_when_every_field_is() raises:
    var base = DirStat(False, True, 0, 0, 0o700)
    assert_true(base == DirStat(False, True, 0, 0, 0o700))
    assert_false(base == DirStat(True, True, 0, 0, 0o700))
    assert_false(base == DirStat(False, False, 0, 0, 0o700))
    assert_false(base == DirStat(False, True, 1, 0, 0o700))
    assert_false(base == DirStat(False, True, 0, 1, 0o700))
    assert_false(base == DirStat(False, True, 0, 0, 0o755))


def test_two_refusals_are_equal_only_when_every_field_is() raises:
    assert_true(DirProblem.owner(1, 2) == DirProblem.owner(1, 2))
    assert_false(DirProblem.owner(1, 2) == DirProblem.not_root_owned(1))
    assert_false(DirProblem.owner(1, 2) == DirProblem.owner(3, 2))
    assert_false(DirProblem.owner(1, 2) == DirProblem.owner(1, 3))
    assert_false(DirProblem.mode_of(0o750) == DirProblem.mode_of(0o755))


def test_a_look_at_a_folder_writes_each_field_and_the_mode_in_four_octal_digits() raises:
    assert_equal(
        String(DirStat(False, True, 0, 0, 0o700)),
        "DirStat(is_symlink=False, is_dir=True, uid=0, gid=0, mode=0700)",
    )
    assert_equal(
        String(DirStat(True, False, 501, 20, 0o4755)),
        "DirStat(is_symlink=True, is_dir=False, uid=501, gid=20, mode=4755)",
    )
    assert_equal(
        String(DirStat(False, False, 7, 8, 0o17)),
        "DirStat(is_symlink=False, is_dir=False, uid=7, gid=8, mode=0017)",
    )
    assert_equal(
        String(DirStat(False, False, 0, 0, 0)),
        "DirStat(is_symlink=False, is_dir=False, uid=0, gid=0, mode=0000)",
    )


def test_each_refusal_kind_writes_its_number() raises:
    assert_equal(String(DirProblemKind.SYMLINK), "0")
    assert_equal(String(DirProblemKind.NOT_DIRECTORY), "1")
    assert_equal(String(DirProblemKind.OWNER), "2")
    assert_equal(String(DirProblemKind.MODE), "3")
    assert_equal(String(DirProblemKind.NOT_PLAIN), "4")
    assert_equal(String(DirProblemKind.NOT_ROOT_OWNED), "5")
    assert_equal(String(DirProblemKind.WRITABLE), "6")


def test_each_state_error_kind_writes_its_number() raises:
    assert_equal(String(StateErrorKind.DIR), "0")
    assert_equal(String(StateErrorKind.ANCESTOR), "1")
    assert_equal(String(StateErrorKind.LOCK), "2")
    assert_equal(String(StateErrorKind.IO), "3")
    assert_equal(String(StateErrorKind.CORRUPT), "4")
    assert_equal(String(StateErrorKind.NEWER), "5")
    assert_equal(String(StateErrorKind.INVALID), "6")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
