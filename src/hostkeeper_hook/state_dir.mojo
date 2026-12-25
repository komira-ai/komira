# =============================================================================
# hostkeeper_hook/state_dir.mojo -- the state folder of a hook: how it is
# checked, how it is walked to, and why it is refused.
# =============================================================================
#
# The folder is opened once, at its real location (the links above it
# resolved first, so that a Mac's `/var` and `/etc`, links into `/private`, are
# walked through; the folder itself must not be a link), walking down from `/`
# one name at a time without following a link. Every real folder on the way is
# held to the rules (`check_ancestor` above the state folder, `check_dir` for
# it), and checked through the descriptor it was opened as, so what is checked
# is what is returned. A folder above the state folder is opened for search
# alone: it is looked at and passed through, never listed, so the walk needs
# no more right to it than a lookup of the whole path does. The state folder
# is opened read-only, to be locked and synced.
#
# This file holds what the walk needs and what it says: `DirStat` and the two
# checks, `StatFn` (how a folder is looked at), `DirProblem` and `StateError`
# (why a folder or a record is refused), `Document` (the hook's record) and
# `_open_checked`, the walk, with the making of a missing folder. `state.mojo`
# holds the lock and the record.
# =============================================================================

from json import JsonValue

from hostkeeper_hook._ffi import (
    _KIND_DIR,
    _close,
    _eexist,
    _eloop,
    _enoent,
    _enotdir,
    _fchmod,
    _fchown_egid,
    _fstat,
    _fsync_dir_at,
    _is_symlink_at,
    _mkdirat,
    _open_dir_at,
    _open_dir_path,
    _os_error,
    _pass_dir_at,
    _pass_dir_path,
    _renameat,
)
from hostkeeper_hook.link import real_path
from hostkeeper_hook.os_error import OsError
from hostkeeper_hook.plain import is_plain
from hostkeeper_hook.report import ReasonToken

comptime RECORD_FILE = "record.json"
"""The record, directly in the state folder."""

comptime TEMP_FILE = "record.json.tmp"
"""The file a save writes through, renamed over `RECORD_FILE`."""

comptime LOCK_FILE = "lock"
"""The lock file, directly in the state folder."""

comptime RECORD_MAX: Int = 65536
"""The most bytes of a record that are read. A real record is under a
kilobyte."""

comptime _STATE_DIR_MODE: Int = 0o700
comptime _ANCESTOR_MODE: Int = 0o755


# =============================================================================
# What the check looks at.
# =============================================================================


@fieldwise_init
struct DirStat(Copyable, Equatable, ImplicitlyCopyable, Movable, Writable):
    """What the check of the state folder looks at."""

    var is_symlink: Bool
    """The path itself is a symbolic link (it is not followed)."""
    var is_dir: Bool
    """The path is a folder."""
    var uid: UInt32
    """The owner."""
    var gid: UInt32
    """The group."""
    var mode: UInt32
    """The permission bits (`07777` of the mode)."""

    def __eq__(self, other: Self) -> Bool:
        return (
            self.is_symlink == other.is_symlink
            and self.is_dir == other.is_dir
            and self.uid == other.uid
            and self.gid == other.gid
            and self.mode == other.mode
        )

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "DirStat(is_symlink=",
            self.is_symlink,
            ", is_dir=",
            self.is_dir,
            ", uid=",
            self.uid,
            ", gid=",
            self.gid,
            ", mode=",
            _octal4(self.mode),
            ")",
        )


def fd_stat(fd: Int32) raises OsError -> DirStat:
    """The open descriptor `fd` as the check sees it. A folder is opened
    without following a link, so a link is never what is looked at."""
    var out = List[Int64](length=4, fill=Int64(0))
    var rc = _fstat(fd, out)
    if rc < 0:
        raise _os_error(Int(rc))
    return DirStat(
        False,
        out[0] == _KIND_DIR,
        UInt32(out[1]),
        UInt32(out[2]),
        UInt32(out[3]),
    )


# =============================================================================
# Why a folder is refused.
# =============================================================================


@fieldwise_init
struct DirProblemKind(Equatable, ImplicitlyCopyable, Writable):
    """Which way a folder is refused."""

    var _value: Int

    comptime SYMLINK = DirProblemKind(0)
    """It is a symbolic link."""
    comptime NOT_DIRECTORY = DirProblemKind(1)
    """It is not a folder."""
    comptime OWNER = DirProblemKind(2)
    """It is not owned by `root:root`."""
    comptime MODE = DirProblemKind(3)
    """Its mode is not 0700."""
    comptime NOT_PLAIN = DirProblemKind(4)
    """The path is not absolute and plain."""
    comptime NOT_ROOT_OWNED = DirProblemKind(5)
    """An ancestor is not owned by root."""
    comptime WRITABLE = DirProblemKind(6)
    """An ancestor can be written by its group or by others."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self._value)


struct DirProblem(Copyable, Equatable, Movable, Writable):
    """Why the state folder, or a folder above it, is refused. It writes the
    sentence the step's last line carries."""

    var kind: DirProblemKind
    """Which problem."""
    var uid: UInt32
    """`OWNER` and `NOT_ROOT_OWNED`: the owner; 0 otherwise."""
    var gid: UInt32
    """`OWNER`: the group; 0 otherwise."""
    var mode: UInt32
    """`MODE` and `WRITABLE`: the permission bits; 0 otherwise."""

    def __init__(
        out self, kind: DirProblemKind, uid: UInt32, gid: UInt32, mode: UInt32
    ):
        self.kind = kind
        self.uid = uid
        self.gid = gid
        self.mode = mode

    @staticmethod
    def symlink() -> DirProblem:
        """It is a symbolic link."""
        return DirProblem(DirProblemKind.SYMLINK, 0, 0, 0)

    @staticmethod
    def not_directory() -> DirProblem:
        """It is not a folder."""
        return DirProblem(DirProblemKind.NOT_DIRECTORY, 0, 0, 0)

    @staticmethod
    def owner(uid: UInt32, gid: UInt32) -> DirProblem:
        """It is not owned by `root:root` but by `uid:gid`."""
        return DirProblem(DirProblemKind.OWNER, uid, gid, 0)

    @staticmethod
    def mode_of(mode: UInt32) -> DirProblem:
        """Its mode is `mode`, not 0700."""
        return DirProblem(DirProblemKind.MODE, 0, 0, mode)

    @staticmethod
    def not_plain() -> DirProblem:
        """The path is not absolute and plain."""
        return DirProblem(DirProblemKind.NOT_PLAIN, 0, 0, 0)

    @staticmethod
    def not_root_owned(uid: UInt32) -> DirProblem:
        """An ancestor is owned by `uid`, not by root."""
        return DirProblem(DirProblemKind.NOT_ROOT_OWNED, uid, 0, 0)

    @staticmethod
    def writable(mode: UInt32) -> DirProblem:
        """An ancestor's mode, `mode`, lets its group or others write."""
        return DirProblem(DirProblemKind.WRITABLE, 0, 0, mode)

    def __eq__(self, other: Self) -> Bool:
        return (
            self.kind == other.kind
            and self.uid == other.uid
            and self.gid == other.gid
            and self.mode == other.mode
        )

    def write_to(self, mut writer: Some[Writer]):
        if self.kind == DirProblemKind.SYMLINK:
            writer.write("is a symbolic link")
        elif self.kind == DirProblemKind.NOT_DIRECTORY:
            writer.write("is not a directory")
        elif self.kind == DirProblemKind.OWNER:
            writer.write("is owned by ", self.uid, ":", self.gid, ", not 0:0")
        elif self.kind == DirProblemKind.MODE:
            writer.write("has mode ", _octal4(self.mode), ", not 0700")
        elif self.kind == DirProblemKind.NOT_PLAIN:
            writer.write("is not an absolute path of plain components")
        elif self.kind == DirProblemKind.NOT_ROOT_OWNED:
            writer.write("is owned by ", self.uid, ", not by root")
        else:
            writer.write(
                "has mode ",
                _octal4(self.mode),
                ", writable by its group or by others",
            )


def _octal4(mode: UInt32) -> String:
    """`mode` in octal, at least four digits (`{:04o}`)."""
    var rest = Int(mode)
    var digits = String()
    while rest > 0:
        digits = String(rest % 8) + digits.copy()
        rest = rest // 8
    while digits.byte_length() < 4:
        digits = "0" + digits.copy()
    return digits^


def check_ancestor(stat: DirStat) raises DirProblem:
    """Holds an ancestor of the state folder to: a folder, not a link, owned
    by root, not writable by its group or by others. Raises the first
    problem it shows, in that order."""
    if stat.is_symlink:
        raise DirProblem.symlink()
    if not stat.is_dir:
        raise DirProblem.not_directory()
    if stat.uid != 0:
        raise DirProblem.not_root_owned(stat.uid)
    if stat.mode & 0o022 != 0:
        raise DirProblem.writable(stat.mode)


def check_dir(stat: DirStat) raises DirProblem:
    """Holds `stat` to `root:root`, mode 0700, a folder, not a link. Raises
    the first problem it shows, in that order."""
    if stat.is_symlink:
        raise DirProblem.symlink()
    if not stat.is_dir:
        raise DirProblem.not_directory()
    if stat.uid != 0 or stat.gid != 0:
        raise DirProblem.owner(stat.uid, stat.gid)
    if stat.mode != 0o700:
        raise DirProblem.mode_of(stat.mode)


trait StatFn(Deinitable, Movable):
    """How the walk looks at a folder it has opened."""

    def stat(
        mut self, path: String, fd: Int32
    ) raises OsError -> DirStat:
        """The open folder `fd`, which the walk reached as `path`."""
        ...


struct FdStat(Movable, StatFn):
    """`StatFn` on the machine: what the descriptor really is (`fd_stat`)."""

    def __init__(out self):
        pass

    def stat(
        mut self, path: String, fd: Int32
    ) raises OsError -> DirStat:
        return fd_stat(fd)


# =============================================================================
# The hook's record, and why a state is refused.
# =============================================================================


trait Document(Copyable, Deinitable, Movable):
    """A hook's record: what it keeps in the state folder, in the schema it
    writes."""

    comptime SCHEMA: UInt32
    """The schema this hook writes and reads. A record of a newer one is
    read-only to the hook (`StateError.newer`); one of an older one is
    refused (`StateError.corrupt`)."""
    comptime Reason: ReasonToken
    """The hook's reasons."""

    @staticmethod
    def locked() -> Self.Reason:
        """The reason of a lock that another holder has."""
        ...

    @staticmethod
    def state_invalid() -> Self.Reason:
        """The reason of every other `StateError`."""
        ...

    def to_json(self) raises -> JsonValue:
        """The record as a JSON object. A raise is a record that cannot be
        written."""
        ...

    @staticmethod
    def from_json(value: JsonValue) raises -> Self:
        """The record `value` holds, in this schema. A raise is a record the
        hook's type refuses."""
        ...


@fieldwise_init
struct StateErrorKind(Equatable, ImplicitlyCopyable, Writable):
    """Which way the state of a hook could not be used."""

    var _value: Int

    comptime DIR = StateErrorKind(0)
    """The state folder is not as it must be."""
    comptime ANCESTOR = StateErrorKind(1)
    """A folder above the state folder is not as it must be."""
    comptime LOCK = StateErrorKind(2)
    """A lock could not be taken."""
    comptime IO = StateErrorKind(3)
    """A file operation failed."""
    comptime CORRUPT = StateErrorKind(4)
    """The record is not a record."""
    comptime NEWER = StateErrorKind(5)
    """The record is of a newer schema than this hook writes."""
    comptime INVALID = StateErrorKind(6)
    """The record breaks a rule of the hook's own."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self._value)


struct StateError(Copyable, Movable, Writable):
    """Why the state of a hook could not be used. It writes one line naming
    what and where."""

    var kind: StateErrorKind
    """Which way."""
    var path: String
    """`DIR`, `ANCESTOR`, `LOCK`, `IO`: the path. Empty otherwise."""
    var problem: DirProblem
    """`DIR`, `ANCESTOR`: what is wrong. A placeholder otherwise."""
    var errno: Int
    """`LOCK`, `IO`: the system's errno, 0 for a refusal of the package's
    own."""
    var detail: String
    """`LOCK`, `IO`: the `OsError` text; `CORRUPT`: its message; `INVALID`:
    the hook's text."""
    var found: UInt32
    """`NEWER`: the schema the record has."""
    var schema: UInt32
    """`NEWER`: the schema the hook writes."""

    def __init__(
        out self,
        kind: StateErrorKind,
        var path: String,
        var problem: DirProblem,
        errno: Int,
        var detail: String,
        found: UInt32,
        schema: UInt32,
    ):
        self.kind = kind
        self.path = path^
        self.problem = problem^
        self.errno = errno
        self.detail = detail^
        self.found = found
        self.schema = schema

    @staticmethod
    def dir(var path: String, var problem: DirProblem) -> StateError:
        """The state folder at `path` is not as it must be."""
        return StateError(StateErrorKind.DIR, path^, problem^, 0, String(), 0, 0)

    @staticmethod
    def ancestor(var path: String, var problem: DirProblem) -> StateError:
        """The folder `path` above the state folder is not as it must be."""
        return StateError(
            StateErrorKind.ANCESTOR, path^, problem^, 0, String(), 0, 0
        )

    @staticmethod
    def lock(var path: String, why: OsError) -> StateError:
        """The lock at `path` could not be taken."""
        return StateError(
            StateErrorKind.LOCK,
            path^,
            DirProblem.symlink(),
            why.errno,
            why.message,
            0,
            0,
        )

    @staticmethod
    def io(var path: String, why: OsError) -> StateError:
        """A file operation at `path` failed."""
        return StateError(
            StateErrorKind.IO,
            path^,
            DirProblem.symlink(),
            why.errno,
            why.message,
            0,
            0,
        )

    @staticmethod
    def corrupt(var message: String) -> StateError:
        """The record is not a record."""
        return StateError(
            StateErrorKind.CORRUPT,
            String(),
            DirProblem.symlink(),
            0,
            message^,
            0,
            0,
        )

    @staticmethod
    def newer(found: UInt32, schema: UInt32) -> StateError:
        """The record has schema `found`, newer than `schema`, the hook's."""
        return StateError(
            StateErrorKind.NEWER,
            String(),
            DirProblem.symlink(),
            0,
            String(),
            found,
            schema,
        )

    @staticmethod
    def invalid(var message: String) -> StateError:
        """The record breaks a rule of the hook's own, `message`."""
        return StateError(
            StateErrorKind.INVALID,
            String(),
            DirProblem.symlink(),
            0,
            message^,
            0,
            0,
        )

    def is_lock(self) -> Bool:
        """Whether a lock could not be taken (another step holds it)."""
        return self.kind == StateErrorKind.LOCK

    def reason[D: Document](self) -> D.Reason:
        """The reason the step's last line gives: `D.locked()` for a second
        holder, `D.state_invalid()` for everything else."""
        if self.kind == StateErrorKind.LOCK:
            return D.locked()
        return D.state_invalid()

    def write_to(self, mut writer: Some[Writer]):
        if self.kind == StateErrorKind.DIR:
            writer.write("state directory ", self.path, ": ", self.problem)
        elif self.kind == StateErrorKind.ANCESTOR:
            writer.write(
                "above the state directory, ", self.path, ": ", self.problem
            )
        elif self.kind == StateErrorKind.LOCK:
            writer.write("cannot lock ", self.path, ": ", self.detail)
        elif self.kind == StateErrorKind.IO:
            writer.write(self.path, ": ", self.detail)
        elif self.kind == StateErrorKind.CORRUPT:
            writer.write("the record is not readable: ", self.detail)
        elif self.kind == StateErrorKind.NEWER:
            writer.write(
                "the record has schema ",
                self.found,
                ", newer than ",
                self.schema,
                ": read-only to this hook",
            )
        else:
            writer.write("the record is not valid: ", self.detail)


# =============================================================================
# Paths.
# =============================================================================


def _join(dir: String, name: String) -> String:
    """`dir` with `name` below it, as Rust's `Path::join` spells it: a `name`
    that is absolute replaces `dir`."""
    if name.startswith("/"):
        return name
    if dir.endswith("/"):
        return dir + name
    return dir + "/" + name


def _components(path: String) -> List[String]:
    """The names of an absolute path, in order (none for `/`)."""
    var out = List[String]()
    for piece in path.split("/"):
        var part = String(piece)
        if part != "":
            out.append(part^)
    return out^


def _joined(parts: List[String], start: Int, end: Int) -> String:
    """`parts[start:end]` joined by `/`."""
    var out = String()
    for i in range(start, end):
        if i > start:
            out += "/"
        out += parts[i]
    return out^


def _real_location(dir: String) -> String:
    """The real location of `dir`: the folders above it with every link of
    theirs resolved, the last name as it is (so a link as the state folder
    itself stays a link, and is refused). The part of the path that is not
    there yet has no links and is kept as it is, for `open_or_make` to make.
    A path that cannot be resolved for any other reason (a file where a
    folder should be) is left as it is, so that the walk names what is
    wrong."""
    var parts = _components(dir)
    var n = len(parts)
    # `above` is the first `k` names: the parent for k = n - 1, `/` for 0.
    for k in range(n - 1, -1, -1):
        var above = "/" + _joined(parts, 0, k)
        var real = Optional[String]()
        try:
            real = real_path(above)
        except:
            return dir
        if real:
            return _join(real.value(), _joined(parts, k, n))
    return dir


# =============================================================================
# The walk.
# =============================================================================


def _refused(
    rc: Int, parent: Int32, name: String, here: String, last: Bool
) raises StateError -> Int32:
    """The descriptor `rc` of an open of the folder `name` of `parent`, or the
    refusal of `here` (the state folder itself when `last`, an ancestor
    otherwise): a link, not a folder, or the system's answer."""
    if rc >= 0:
        return Int32(rc)
    var errno = -rc
    if errno == _eloop() or errno == _enotdir():
        # Which of the two a link gives depends on the system; ask what it
        # is.
        var problem = DirProblem.not_directory()
        if _is_symlink_at(parent, name) == 1:
            problem = DirProblem.symlink()
        if last:
            raise StateError.dir(here, problem^)
        raise StateError.ancestor(here, problem^)
    raise StateError.io(here, _os_error(rc))


def _io_ok(rc: Int, path: String) raises StateError:
    """Raises the file error naming `path` when `rc`, what a system call
    returned, is a failure (below 0, the negated errno)."""
    if rc < 0:
        raise StateError.io(path, _os_error(rc))


def _make_dir_at(
    parent: Int32, name: String, here: String, mode: Int
) raises StateError:
    """Makes the folder `name` of `parent`, which is not there, with the
    permission bits `mode` and in the group the hook runs as, and syncs
    `parent` so that the new entry survives a crash.

    It is made at `.<name>.making` first (or taken from there when a make
    that was killed left it there), given its group and mode through its
    descriptor, and only then renamed to `name`, never over anything that is
    there: what appears at `name` is finished. Anything that fails is the
    file error naming `here`."""
    var making = "." + name + ".making"
    var made_rc = _mkdirat(parent, making, _STATE_DIR_MODE)
    if made_rc < 0 and -Int(made_rc) != _eexist():
        raise StateError.io(here, _os_error(Int(made_rc)))
    var made = _open_dir_at(parent, making)
    _io_ok(Int(made), here)
    var owned = _fchown_egid(made)
    var moded = _fchmod(made, mode)
    _ = _close(made)
    _io_ok(Int(owned), here)
    _io_ok(Int(moded), here)
    _io_ok(Int(_renameat(parent, making, name, True)), here)
    _io_ok(Int(_fsync_dir_at(parent)), here)


def _enter_dir_at(
    parent: Int32, name: String, here: String, make: Bool, last: Bool
) raises StateError -> Int32:
    """Opens the folder `name` of `parent` without following a link: the
    state folder (`last`) read-only, a folder above it for search alone. With
    `make`, when nothing is at `name`, it is made first: mode 0700 when it is
    the state folder and 0755 when it is one above it."""
    var rc = Int(_enter_open(parent, name, last))
    if rc < 0 and -rc == _enoent() and make:
        _make_dir_at(
            parent, name, here, _STATE_DIR_MODE if last else _ANCESTOR_MODE
        )
        rc = Int(_enter_open(parent, name, last))
    return _refused(rc, parent, name, here, last)


def _enter_open(parent: Int32, name: String, last: Bool) -> Int32:
    """The open of the folder `name` of `parent` the walk makes: read-only for
    the state folder (`last`), which is locked and synced, and for search
    alone above it, where the walk only looks and goes on."""
    if last:
        return _open_dir_at(parent, name)
    return _pass_dir_at(parent, name)


def _open_checked[
    S: StatFn
](dir: String, mut stat: S, make: Bool) raises StateError -> Int32:
    """Opens `dir` (at its real location) by walking down from `/`, one name
    at a time and without following a link, holding each ancestor to
    `check_ancestor` before going into it and the last folder to
    `check_dir`. Every look is at an open descriptor, never at a path, so
    what is checked is what is returned. With `make`, a folder of the path
    that is not there is made in its checked parent, then opened and
    checked as one that was.

    Returns the descriptor of the state folder, which the caller closes. Every
    other descriptor the walk opens is closed before it returns or raises."""
    if not is_plain(dir):
        raise StateError.dir(dir, DirProblem.not_plain())
    var parts = _components(_real_location(dir))
    var here = String("/")
    # `/` is passed through unless it is the state folder itself.
    var root = (
        _open_dir_path("/") if len(parts) == 0 else _pass_dir_path("/")
    )
    _io_ok(Int(root), here)
    var fd = root
    var i = 0
    while True:
        var seen = DirStat(False, False, 0, 0, 0)
        try:
            seen = stat.stat(here, fd)
        except why:
            _ = _close(fd)
            raise StateError.io(here, why)
        if i == len(parts):
            try:
                check_dir(seen)
            except problem:
                _ = _close(fd)
                raise StateError.dir(here, problem^)
            return fd
        try:
            check_ancestor(seen)
        except problem:
            _ = _close(fd)
            raise StateError.ancestor(here, problem^)
        here = _join(here, parts[i])
        var last = i + 1 == len(parts)
        var next = Int32(-1)
        try:
            next = _enter_dir_at(fd, parts[i], here, make, last)
        except refusal:
            _ = _close(fd)
            raise refusal^
        _ = _close(fd)
        fd = next
        i += 1
