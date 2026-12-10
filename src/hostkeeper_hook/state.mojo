# =============================================================================
# hostkeeper_hook/state.mojo -- the state folder of a hook and the record in
# it: what a step did, kept where the next step (or a rerun of the same one)
# finds it, and the lock that keeps two steps apart.
# =============================================================================
#
# The record is `<state folder>/record.json`, a `Document` of the hook's own.
# The lock is an exclusive `flock` on the state folder itself (the hook
# contract's lock) and one on `<state folder>/lock` (kept so that a hook built
# before the folder lock still excludes this one). Both are taken without
# waiting and held for the whole step, the folder's first, so a second copy, or
# anything that holds the folder, makes the step refuse (reason
# `Document.locked()`) having changed nothing. The folder must be
# `root:root`, mode 0700 and not a symlink, and every folder above it must be
# owned by root and not writable by its group or by others, or the step
# refuses (`Document.state_invalid()`) before it opens anything in it. How the
# folder is walked to and checked is in `state_dir.mojo`.
#
# The lock file, the record and the temporary file are opened, renamed and
# synced relative to the descriptor of the folder as it was opened and
# checked, never by path again, so a path swapped for a link after the open
# redirects nothing. A hook that keeps files of its own in the folder reaches
# them the same way, through `Held.dir_fd`.
#
# A save writes a temporary file in the folder, syncs it, renames it over the
# record and syncs the folder, so the record is the old one or the new one and
# never a part of either. `Held.set_aside` renames the record to another name
# in the folder, never over a file that is there. A record whose schema is
# newer than `Document.SCHEMA` is read-only: it is not loaded, and it is not
# overwritten or moved.
#
# The record is JSON as serde_json's `to_vec_pretty` writes it, plus a final
# newline: two spaces of indent, `"key": value`, members in the order the
# `JsonValue` holds them, `[]` and `{}` for the empty ones.
# =============================================================================

from json import (
    JSON_ARRAY,
    JSON_NUMBER,
    JSON_OBJECT,
    JsonValue,
    parse_json_bytes,
    parse_uint64_text,
    write_json_string,
)

from hostkeeper_hook._ffi import (
    _KIND_REGULAR,
    _OPEN_CREATE,
    _OPEN_READ,
    _OPEN_TRUNCATE,
    _close,
    _enoent,
    _flock,
    _fstat,
    _fsync,
    _open_file_at,
    _os_error,
    _read_up_to,
    _renameat,
    _sync_all,
    _unlinkat,
    _write_all,
)
from hostkeeper_hook.os_error import OsError
from hostkeeper_hook.state_dir import (
    LOCK_FILE,
    RECORD_FILE,
    RECORD_MAX,
    TEMP_FILE,
    Document,
    StateError,
    StatFn,
    _join,
    _open_checked,
)


# =============================================================================
# Reading the record.
# =============================================================================


def _regular(fd: Int32) raises OsError -> Bool:
    """Whether the open `fd` is a regular file: a pipe or a folder put in a
    file's place is not."""
    var out = List[Int64](length=4, fill=Int64(0))
    var rc = _fstat(fd, out)
    if rc < 0:
        raise _os_error(Int(rc))
    return out[0] == _KIND_REGULAR


def _open_regular(
    dir_fd: Int32, name: String, how: Int32, path: String
) raises StateError -> Int32:
    """The file `name` of the folder `dir_fd`, opened as `how` says (never
    through a link, never waiting for the other end of a pipe) and found to
    be a regular file. Anything else is the file error naming `path`."""
    var fd = _open_file_at(dir_fd, name, how)
    if fd < 0:
        raise StateError.io(path, _os_error(Int(fd)))
    var regular = False
    try:
        regular = _regular(fd)
    except why:
        _ = _close(fd)
        raise StateError.io(path, why)
    if not regular:
        _ = _close(fd)
        raise StateError.io(path, OsError.own("not a regular file"))
    return fd


def _schema_of(doc: JsonValue) raises -> UInt32:
    """The `schema` of a record, read before the rest is trusted: the
    top-level value is an object with one member `schema` that is an integer
    from 0 to 2^32 - 1."""
    if not doc.is_object():
        raise Error("the record is not a JSON object")
    var found = False
    var schema = UInt32(0)
    for i in range(len(doc.obj_keys)):
        if doc.obj_keys[i] != "schema":
            continue
        if found:
            raise Error("duplicate field `schema`")
        found = True
        var text = doc.children[i].text
        var good = (
            doc.children[i].kind == JSON_NUMBER
            and doc.children[i].is_integral_number()
            and not text.startswith("-")
        )
        var n = UInt64(0)
        if good:
            try:
                n = parse_uint64_text(text)
            except:
                good = False
        if not good or n > UInt64(4294967295):
            raise Error(
                "invalid schema: expected an integer from 0 to 4294967295"
            )
        schema = UInt32(n)
    if not found:
        raise Error("missing field `schema`")
    return schema


def _load_in[
    D: Document
](dir_fd: Int32, path: String) raises StateError -> Optional[D]:
    """The record in the folder `dir_fd`, whose path is reported as `path`;
    `None` if there is none (see `Held.load`)."""
    # Without following a link and without waiting for a writer: a pipe put
    # in the record's place is refused below, not waited on.
    var fd = _open_file_at(dir_fd, RECORD_FILE, _OPEN_READ)
    if fd < 0:
        if -Int(fd) == _enoent():
            return None
        raise StateError.io(path, _os_error(Int(fd)))
    var regular = False
    try:
        regular = _regular(fd)
    except why:
        _ = _close(fd)
        raise StateError.corrupt(why.message)
    if not regular:
        _ = _close(fd)
        raise StateError.corrupt("not a regular file")
    var bytes = List[UInt8]()
    var n = _read_up_to(fd, RECORD_MAX + 1, bytes)
    _ = _close(fd)
    if n < 0:
        raise StateError.io(path, _os_error(n))
    if n > RECORD_MAX:
        raise StateError.corrupt("more than " + String(RECORD_MAX) + " bytes")
    var doc = JsonValue.null()
    var schema = UInt32(0)
    try:
        doc = parse_json_bytes(bytes)
        schema = _schema_of(doc)
    except why:
        raise StateError.corrupt(String(why))
    if schema > D.SCHEMA:
        raise StateError.newer(schema, D.SCHEMA)
    if schema < D.SCHEMA:
        raise StateError.corrupt(
            "schema " + String(schema) + " is not one this hook wrote"
        )
    try:
        return Optional[D](D.from_json(doc))
    except why:
        raise StateError.corrupt(String(why))


# =============================================================================
# Writing the record: serde_json's pretty form.
# =============================================================================


def _indent(mut buf: List[UInt8], depth: Int):
    for _ in range(depth * 2):
        buf.append(0x20)


def _write_pretty(value: JsonValue, depth: Int, mut buf: List[UInt8]):
    """Appends `value` as `serde_json::to_vec_pretty` writes it."""
    if value.kind == JSON_ARRAY:
        if len(value.children) == 0:
            buf.append(0x5B)  # '['
            buf.append(0x5D)  # ']'
            return
        buf.append(0x5B)
        for i in range(len(value.children)):
            if i > 0:
                buf.append(0x2C)  # ','
            buf.append(0x0A)
            _indent(buf, depth + 1)
            _write_pretty(value.children[i], depth + 1, buf)
        buf.append(0x0A)
        _indent(buf, depth)
        buf.append(0x5D)  # ']'
    elif value.kind == JSON_OBJECT:
        if len(value.children) == 0:
            buf.append(0x7B)  # '{'
            buf.append(0x7D)  # '}'
            return
        buf.append(0x7B)
        for i in range(len(value.children)):
            if i > 0:
                buf.append(0x2C)
            buf.append(0x0A)
            _indent(buf, depth + 1)
            write_json_string(buf, value.obj_keys[i])
            buf.append(0x3A)  # ':'
            buf.append(0x20)
            _write_pretty(value.children[i], depth + 1, buf)
        buf.append(0x0A)
        _indent(buf, depth)
        buf.append(0x7D)
    else:
        value.write_to(buf)


# =============================================================================
# The held folder.
# =============================================================================


struct Held[D: Document](Movable):
    """The state folder, checked and locked. The locks are released when this
    is destroyed.

    They are released with an explicit unlock, then the descriptors are
    closed: a lock belongs to the open file description, which a child forked
    by another thread of this process holds a copy of until it execs, so
    closing alone can leave the folder locked for a moment.

    The folder is held open as a descriptor; `_dir` is only the name it is
    reported by."""

    var _dir: String
    var _fd: Int32
    var _lock: Int32

    def __init__(out self, var dir: String, fd: Int32, lock: Int32):
        """Takes ownership of the two open descriptors `fd` (the folder, its
        lock held) and `lock` (the lock file, its lock held): both are
        released and closed when this is destroyed. `open` and
        `open_or_make` are how a caller gets one."""
        self._dir = dir^
        self._fd = fd
        self._lock = lock

    def __deinit__(deinit self):
        _ = _flock(self._lock, False)
        _ = _flock(self._fd, False)
        _ = _close(self._lock)
        _ = _close(self._fd)

    @staticmethod
    def open[S: StatFn](dir: String, mut stat: S) raises StateError -> Self:
        """Opens `dir` once and takes the two locks, the folder's and then
        the lock file's, without waiting. Every folder from `/` down is
        looked at through `stat` (see `fd_stat`) as it is opened, with its
        path.

        Raises `StateError.dir` if the folder is not `root:root` 0700 and not
        a link or the path is not plain, `StateError.ancestor` if a folder
        above it is a link, not root's or writable by group or others,
        `StateError.lock` if another step holds the lock, `StateError.io`
        otherwise."""
        return Self._open_with(dir, stat, False)

    @staticmethod
    def open_or_make[
        S: StatFn
    ](dir: String, mut stat: S) raises StateError -> Self:
        """`open`, having first made every folder of `dir`'s path that is not
        there: `dir` mode 0700, each one above it mode 0755, owned by the
        user the hook runs as and in its group. Each is made in the parent
        the walk checked, and what is made is held to the same rules as a
        folder that was there; nothing is made in a parent the checks
        refuse. Raises as `open`; `StateError.io` naming the folder that
        cannot be made."""
        return Self._open_with(dir, stat, True)

    @staticmethod
    def _open_with[
        S: StatFn
    ](dir: String, mut stat: S, make: Bool) raises StateError -> Self:
        var fd = _open_checked(dir, stat, make)
        # The folder first: a holder of it (the updater, another step) is
        # refused before anything is made in it.
        var held = _flock(fd, True)
        if held < 0:
            _ = _close(fd)
            raise StateError.lock(dir, _os_error(Int(held)))
        var path = _join(dir, LOCK_FILE)
        var lock = Int32(-1)
        try:
            lock = _open_regular(fd, LOCK_FILE, _OPEN_CREATE, path)
        except why:
            # Released explicitly, as `__deinit__` releases it: a copy of the
            # descriptor in a child forked meanwhile would keep the lock
            # after the close.
            _ = _flock(fd, False)
            _ = _close(fd)
            raise why^
        var locked = _flock(lock, True)
        if locked < 0:
            _ = _flock(fd, False)
            _ = _close(lock)
            _ = _close(fd)
            raise StateError.lock(path, _os_error(Int(locked)))
        return Self(dir, fd, lock)

    def dir_fd(self) -> Int32:
        """The state folder as it was opened and checked, for a hook's own
        files in it: what is made, read, renamed or removed relative to this
        descriptor is in that folder, whatever its path names now. It is
        borrowed: valid while this lives, and never closed by the caller.
        Mojo ends a value at its last use, so a caller keeps this alive past
        the descriptor's last use (`_ = held^` after it)."""
        return self._fd

    def record_path(self) -> String:
        """The record's path."""
        return _join(self._dir, RECORD_FILE)

    def load(self) raises StateError -> Optional[Self.D]:
        """The record, `None` if there is none. Raises `StateError.newer` for
        a newer schema, `StateError.corrupt` for anything that is not a
        record of this one, `StateError.io` if the file cannot be read."""
        return _load_in[Self.D](self._fd, self.record_path())

    def save(self, record: Self.D) raises StateError:
        """Makes `record` the record: written, synced, renamed over the old
        one, the folder synced. Refuses to replace a record `load` refuses."""
        self.write_temp(record)
        self.commit()

    def write_temp(self, record: Self.D) raises StateError:
        """The first half of a save: `record` written to the temporary file
        and synced. A test stops here, as a crash does; the record is still
        the old one. Like the whole save, it refuses when the record that is
        there cannot be loaded."""
        _ = self.load()
        var temp = _join(self._dir, TEMP_FILE)
        var body = List[UInt8]()
        try:
            _write_pretty(record.to_json(), 0, body)
        except why:
            raise StateError.io(temp, OsError.own(String(why)))
        body.append(0x0A)
        var fd = _open_regular(self._fd, TEMP_FILE, _OPEN_TRUNCATE, temp)
        var written = _write_all(fd, Span(body))
        if written == 0:
            written = _sync_all(fd)
        _ = _close(fd)
        if written < 0:
            raise StateError.io(temp, _os_error(Int(written)))

    def commit(self) raises StateError:
        """The second half of a save: the temporary file renamed over the
        record, the folder synced."""
        _ = self.load()
        var moved = _renameat(self._fd, TEMP_FILE, RECORD_FILE, False)
        if moved < 0:
            raise StateError.io(self.record_path(), _os_error(Int(moved)))
        var synced = _fsync(self._fd)
        if synced < 0:
            raise StateError.io(self._dir, _os_error(Int(synced)))

    def set_aside(self, name: String) raises StateError -> String:
        """Moves the record to `name` in the state folder, never over a file
        that is there, and syncs the folder: the step then finds no record,
        and the one it moved is kept for a person to read. Refuses to move a
        record `load` refuses, as a save does. Returns the path the record
        now has.

        Raises what `load` says of the record that is there, or
        `StateError.io`: there is no record, `name` is not a plain file name
        other than the record's, the temporary file's and the lock's, or a
        file of that name is there already."""
        _ = self.load()
        var target = _join(self._dir, name)
        var plain = (
            name != ""
            and name != "."
            and name != ".."
            and name.find("/") < 0
            and name != RECORD_FILE
            and name != TEMP_FILE
            and name != LOCK_FILE
        )
        if not plain:
            raise StateError.io(
                target, OsError.own("not a plain file name of its own")
            )
        var moved = _renameat(self._fd, RECORD_FILE, name, True)
        if moved < 0:
            raise StateError.io(target, _os_error(Int(moved)))
        var synced = _fsync(self._fd)
        if synced < 0:
            raise StateError.io(self._dir, _os_error(Int(synced)))
        return target^

    def delete(self) raises StateError:
        """Deletes the record, and a temporary file a killed save left, and
        syncs the folder. Does nothing to a folder with no record. Refuses
        to delete a record `load` refuses, as a save does."""
        _ = self.load()
        # The temporary file first: a delete killed between the two leaves
        # the record, which the next step deletes again.
        for name in [String(TEMP_FILE), String(RECORD_FILE)]:
            var gone = _unlinkat(self._fd, name)
            if gone < 0 and -Int(gone) != _enoent():
                raise StateError.io(
                    _join(self._dir, name), _os_error(Int(gone))
                )
        var synced = _fsync(self._fd)
        if synced < 0:
            raise StateError.io(self._dir, _os_error(Int(synced)))


def peek[
    D: Document, S: StatFn
](dir: String, mut stat: S) raises StateError -> Optional[D]:
    """The record in `dir` as it is now, `None` if there is none, read
    without the lock and without creating or changing anything: the folder
    is opened and held to the rules as `Held.open` does, and the record read
    as `Held.load` does. A save replaces the record by a rename, so what is
    read is a whole record, the one before a save that runs meanwhile or the
    one after it. It tells a step that will not run what the record says it
    has done.

    Raises what `Held.open` says of the folder (except `StateError.lock`: no
    lock is taken) and what `Held.load` says of the record."""
    var fd = _open_checked(dir, stat, False)
    var found = Optional[D]()
    try:
        found = _load_in[D](fd, _join(dir, RECORD_FILE))
    except why:
        _ = _close(fd)
        raise why^
    _ = _close(fd)
    return found^
