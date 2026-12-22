# =============================================================================
# hostkeeper_hook/conformance/sandbox.mojo -- the directories one run of the
# harness works in, comparisons of their contents, and the names of the
# kill-point protocol between the harness and a hook.
# =============================================================================
#
# Port of `sandbox.rs` and of the constants of `gate.rs` of the Rust crate
# `hostkeeper-hook`.
#
#   * `Entry` is what a path holds (a directory, a file's bytes, a link's
#     target); `Tree` is a directory's contents by path relative to it, kept
#     in the order Rust's `BTreeMap<PathBuf, _>` iterates (by path component).
#     `snapshot` reads one, `changes` says what differs between two.
#   * `Sandbox` is the six directories of one run: `artifact/` (the staged
#     release, read-only to the hook), `previous/` (the release an update
#     replaces), `record/` (the hook's own record, the only place it writes
#     besides the world), `world/` (the fake service's world), `outside/`
#     (everything else a hook has no business in) and `control/` (the
#     harness's own files).
#   * The kill points: the harness gives a hook the directory of a count file
#     (`GATE_DIR_VAR`) and the number of the point to stop at (`KILL_AT_VAR`);
#     a hook counts each point by one byte in `COUNT_FILE` and, at the target,
#     announces `PARKED` and waits to be killed.
# =============================================================================

from std.os import listdir, makedirs, stat
from std.os.path import isdir

from hostkeeper_hook._ffi import _readlink

comptime GATE_DIR_VAR = "UPDATE_HOOK_GATE_DIR"
"""Names the directory of the count file."""
comptime KILL_AT_VAR = "UPDATE_HOOK_KILL_AT"
"""Names the point to stop at (counted from 1; `0` or absent: none)."""
comptime PARKED = "update-hook-gate: parked at the kill point"
"""The line a parked step writes to standard error."""
comptime COUNT_FILE = "gate-count"
"""The count file in the gate directory: one byte per point reached."""


@fieldwise_init
struct EntryKind(Equatable, ImplicitlyCopyable, Writable):
    """What kind of thing a path holds."""

    var _value: Int

    comptime DIR = EntryKind(0)
    """A directory (its contents are entries of their own)."""
    comptime FILE = EntryKind(1)
    """A file, with its bytes."""
    comptime LINK = EntryKind(2)
    """A symbolic link, not followed, with its target."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("Dir")
        elif self._value == 1:
            writer.write("File")
        else:
            writer.write("Link")


struct Entry(Copyable, Equatable, Movable, Writable):
    """What a path holds, for comparing two moments."""

    var kind: EntryKind
    """Which kind of entry."""
    var bytes: List[UInt8]
    """A file's bytes; empty for the other kinds."""
    var target: String
    """A link's target; empty for the other kinds."""

    def __init__(out self, kind: EntryKind, var bytes: List[UInt8], var target: String):
        self.kind = kind
        self.bytes = bytes^
        self.target = target^

    @staticmethod
    def dir() -> Entry:
        """A directory."""
        return Entry(EntryKind.DIR, List[UInt8](), String())

    @staticmethod
    def file(var bytes: List[UInt8]) -> Entry:
        """A file holding `bytes`."""
        return Entry(EntryKind.FILE, bytes^, String())

    @staticmethod
    def file_text(text: String) -> Entry:
        """A file holding the bytes of `text`."""
        var bytes = List[UInt8]()
        for b in text.as_bytes():
            bytes.append(b)
        return Entry(EntryKind.FILE, bytes^, String())

    @staticmethod
    def link(var target: String) -> Entry:
        """A link to `target`."""
        return Entry(EntryKind.LINK, List[UInt8](), target^)

    def __eq__(self, other: Self) -> Bool:
        return (
            self.kind == other.kind
            and self.bytes == other.bytes
            and self.target == other.target
        )

    def write_to(self, mut writer: Some[Writer]):
        if self.kind == EntryKind.DIR:
            writer.write("Dir")
        elif self.kind == EntryKind.FILE:
            writer.write("File(", len(self.bytes), " bytes)")
        else:
            writer.write("Link(", self.target, ")")


def _bytes_cmp(a: String, b: String) -> Int:
    """-1, 0 or 1 as `a` sorts before, with or after `b` byte by byte."""
    var x = a.as_bytes()
    var y = b.as_bytes()
    var n = min(len(x), len(y))
    for i in range(n):
        if x[i] < y[i]:
            return -1
        if x[i] > y[i]:
            return 1
    if len(x) < len(y):
        return -1
    if len(x) > len(y):
        return 1
    return 0


def _components(path: String) -> List[String]:
    """The parts of `path` between slashes, none of them empty."""
    var out = List[String]()
    for piece in path.split("/"):
        var part = String(piece)
        if part != "":
            out.append(part^)
    return out^


def _path_cmp(a: String, b: String) -> Int:
    """-1, 0 or 1 as `a` sorts before, with or after `b` as Rust's `Path`
    orders: part by part, a path before the paths under it (`a/b` sorts
    before `a.b`)."""
    var left = _components(a)
    var right = _components(b)
    var n = min(len(left), len(right))
    for i in range(n):
        var c = _bytes_cmp(left[i], right[i])
        if c != 0:
            return c
    if len(left) < len(right):
        return -1
    if len(left) > len(right):
        return 1
    return 0


def _is_under(path: String, dir: String) -> Bool:
    """Whether `path` is `dir` or lies below it (whole parts: `records` is not
    under `record`)."""
    var left = _components(path)
    var right = _components(dir)
    if len(left) < len(right):
        return False
    for i in range(len(right)):
        if left[i] != right[i]:
            return False
    return True


struct Tree(Copyable, Movable):
    """A directory's contents by path relative to it, in path order. Each
    path also keeps the permission bits it had (`0` for a link, whose own mode
    means nothing), which `_changed_with_modes` compares and `changes`
    does not."""

    var paths: List[String]
    """The paths, in order."""
    var entries: List[Entry]
    """The entry of each path."""
    var modes: List[Int]
    """The permission bits of each path."""

    def __init__(out self):
        self.paths = List[String]()
        self.entries = List[Entry]()
        self.modes = List[Int]()

    def find(self, path: String) -> Int:
        """The index of `path`, or -1."""
        for i in range(len(self.paths)):
            if self.paths[i] == path:
                return i
        return -1

    def contains(self, path: String) -> Bool:
        """Whether `path` is in the tree."""
        return self.find(path) >= 0

    def get(self, path: String) -> Optional[Entry]:
        """The entry at `path`, if any."""
        var at = self.find(path)
        if at < 0:
            return None
        return Optional[Entry](self.entries[at].copy())

    def insert(mut self, path: String, var entry: Entry, mode: Int = 0):
        """Puts `entry` at `path`, in its place in the order; an entry that
        is there is replaced."""
        var at = self.find(path)
        if at >= 0:
            self.entries[at] = entry^
            self.modes[at] = mode
            return
        var place = len(self.paths)
        for i in range(len(self.paths)):
            if _path_cmp(path, self.paths[i]) < 0:
                place = i
                break
        self.paths.insert(place, path)
        self.entries.insert(place, entry^)
        self.modes.insert(place, mode)

    def remove(mut self, path: String) -> Bool:
        """Takes `path` out; whether it was there."""
        var at = self.find(path)
        if at < 0:
            return False
        _ = self.paths.pop(at)
        _ = self.entries.pop(at)
        _ = self.modes.pop(at)
        return True

    def __len__(self) -> Int:
        return len(self.paths)


def _read_bytes(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _walk(base: String, below: String, mut tree: Tree) raises:
    """Adds everything under the directory `base/below` to `tree`, by paths
    relative to `base`."""
    var dir = base
    if below != "":
        dir = base + "/" + below
    var names = listdir(dir)
    for i in range(len(names)):
        var name = String(names[i])
        var full = dir + "/" + name
        var relative = name
        if below != "":
            relative = below + "/" + name
        var target = String()
        if _readlink(full, target) >= 0:
            # Only a link can be read as one.
            tree.insert(relative, Entry.link(target^), 0)
            continue
        var mode = Int(stat(full).st_mode) & 0o7777
        if isdir(full):
            tree.insert(relative, Entry.dir(), mode)
            _walk(base, relative, tree)
        else:
            tree.insert(relative, Entry.file(_read_bytes(full)), mode)


def snapshot(root: String) raises -> Tree:
    """Reads the whole tree under `root`. Links are recorded, not followed.
    Raises when `root` cannot be read."""
    var tree = Tree()
    _walk(root, "", tree)
    return tree^


def _differs(before: Tree, i: Int, after: Tree, j: Int, modes: Bool) -> Bool:
    if not (before.entries[i] == after.entries[j]):
        return True
    return modes and before.modes[i] != after.modes[j]


def _changed(before: Tree, after: Tree, modes: Bool) -> List[String]:
    var out = List[String]()
    for i in range(len(before.paths)):
        var j = after.find(before.paths[i])
        if j < 0:
            out.append("removed " + before.paths[i])
        elif _differs(before, i, after, j, modes):
            out.append("changed " + before.paths[i])
    for j in range(len(after.paths)):
        if not before.contains(after.paths[j]):
            out.append("added " + after.paths[j])
    return out^


def changes(before: Tree, after: Tree) -> List[String]:
    """The paths added, removed or changed between two snapshots, one line
    each (`removed p`, `changed p`, then `added p`), by what each path holds."""
    return _changed(before, after, False)


def _changed_with_modes(before: Tree, after: Tree) -> List[String]:
    """`changes`, but a change of permission bits alone is a change too."""
    return _changed(before, after, True)


comptime _SANDBOX_DIRS: List[String] = [
    "artifact",
    "control",
    "outside",
    "previous",
    "record",
    "world",
]


struct Sandbox(Copyable, Movable):
    """The six directories of one run (see the header)."""

    var _root: String

    def __init__(out self, var root: String):
        """A sandbox at `root`, whose directories may not be there yet; see
        `create`."""
        self._root = root^

    @staticmethod
    def create(var root: String) raises -> Sandbox:
        """Makes the directories under `root` (which may be new)."""
        var dirs = materialize[_SANDBOX_DIRS]()
        for i in range(len(dirs)):
            makedirs(root + "/" + dirs[i], exist_ok=True)
        return Sandbox(root^)

    def root(self) -> String:
        """The directory of the sandbox."""
        return self._root

    def artifact(self) -> String:
        """The staged release. Read-only to the hook."""
        return self._root + "/artifact"

    def record(self) -> String:
        """The hook's record directory (its `state_dir`)."""
        return self._root + "/record"

    def previous(self) -> String:
        """The previous release, staged by the harness for an update; unused
        on a first install."""
        return self._root + "/previous"

    def world(self) -> String:
        """The fake service's world, which the hook changes through the
        fake."""
        return self._root + "/world"

    def outside(self) -> String:
        """Everything else a hook has no business in."""
        return self._root + "/outside"

    def control(self) -> String:
        """The harness's own files: the params files and the kill-point
        count."""
        return self._root + "/control"

    def guarded(self) raises -> Tree:
        """What no step may change: everything but the record, the world and
        the harness's own kill-point count. So the staged and the previous
        release, `outside/`, the params file and the files of the sandbox
        root, each with its mode."""
        var everything = snapshot(self._root)
        var out = Tree()
        for i in range(len(everything.paths)):
            var path = everything.paths[i]
            if _is_under(path, "record") or _is_under(path, "world"):
                continue
            if path == "control/" + COUNT_FILE:
                continue
            out.insert(path, everything.entries[i].copy(), everything.modes[i])
        return out^
