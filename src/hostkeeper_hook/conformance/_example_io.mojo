# =============================================================================
# hostkeeper_hook/conformance/_example_io.mojo -- what the example hook is
# made of besides its steps: how a run is stopped (`_Stop`), the kill-point
# gate (`_Gate`), the params file as text, and the small reads and writes of
# files. Private to the package, as `_example.mojo` is.
# =============================================================================

from std.os import remove, stat
from std.os.path import isdir, lexists

from hostkeeper_hook._ffi import (
    _close,
    _fchmod,
    _open_dir_path,
    _open_file_at,
    _os_error,
)
from hostkeeper_hook.conformance.sandbox import COUNT_FILE
from hostkeeper_hook.line import StepReport
from hostkeeper_hook.outcome import Outcome


# --- the kill points --------------------------------------------------------


struct _Stop(Copyable, Movable, Writable):
    """What stops a run of the example before it ends: a kill point it was
    told to stop at, the `signal` defect, or an error."""

    var parked: Bool
    var signalled: Bool
    var message: String

    def __init__(out self, parked: Bool, signalled: Bool, var message: String):
        self.parked = parked
        self.signalled = signalled
        self.message = message^

    @staticmethod
    def park() -> _Stop:
        return _Stop(True, False, String())

    @staticmethod
    def signal() -> _Stop:
        return _Stop(False, True, String())

    @staticmethod
    def io(var message: String) -> _Stop:
        return _Stop(False, False, message^)

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)


def _number(text: String) -> Int:
    """The number `text` spells (digits, after an optional `+`), `0` when it
    spells none (or more than eighteen digits)."""
    var bytes = text.as_bytes()
    var start = 0
    if len(bytes) > 0 and bytes[0] == UInt8(ord("+")):
        start = 1
    if len(bytes) == start or len(bytes) - start > 18:
        return 0
    var n = 0
    for i in range(start, len(bytes)):
        var b = bytes[i]
        if b < UInt8(ord("0")) or b > UInt8(ord("9")):
            return 0
        n = n * 10 + Int(b - UInt8(ord("0")))
    return n


def _read_text(path: String) -> Optional[String]:
    """What the file `path` holds, `None` when it cannot be read."""
    try:
        with open(path, "r") as f:
            return Optional[String](f.read())
    except:
        return None


def _write_file(path: String, text: String) raises _Stop:
    """Writes `text` to `path`, whose folder must be there: `open` does not
    refuse a path under a missing folder, so it is asked first."""
    if not isdir(_parent(path)):
        raise _Stop.io("no folder " + _parent(path))
    try:
        with open(path, "w") as f:
            f.write(text)
    except e:
        raise _Stop.io(String(e))


def _remove_file(path: String) raises _Stop:
    """Removes `path` if it is there."""
    if not lexists(path):
        return
    try:
        remove(path)
    except e:
        raise _Stop.io(String(e))


struct _Gate(Copyable, Movable):
    """The harness's instructions to the step it runs: the directory of the
    count file and the number of the point to stop at."""

    var dir: String
    var kill_at: Int

    def __init__(out self, var dir: String, kill_at: Int):
        self.dir = dir^
        self.kill_at = kill_at

    @staticmethod
    def parse(dir: Optional[String], kill_at: Optional[String]) -> Optional[_Gate]:
        """From the values of the two variables; `None` without a directory.
        A missing or unreadable number is `0`: count, never stop."""
        if not dir:
            return None
        var target = 0
        if kill_at:
            target = _number(kill_at.value())
        return Optional[_Gate](_Gate(dir.value(), target))

    def count(self) -> Int:
        """Counts one point and returns its number (the size of the count
        file after its own byte), `0` if the count cannot be kept (the harness
        then sees no points and refuses the hook)."""
        var path = self.dir + "/" + String(COUNT_FILE)
        if not isdir(self.dir):
            return 0
        try:
            with open(path, "a") as f:
                f.write(".")
            with open(path, "r") as f:
                return len(f.read_bytes())
        except:
            return 0

    def reach(self) -> Bool:
        """Counts a point and says whether it is the target. A count that
        could not be kept (`0`) is never the target, so a gate with no target
        never stops."""
        var reached = self.count()
        return reached != 0 and reached == self.kill_at


# --- the params file ---------------------------------------------------------


struct _ParamsText(Copyable, Movable):
    """The keys of a params file the harness wrote, with each value as text
    (a string unquoted, a number or boolean as written)."""

    var keys: List[String]
    var values: List[String]

    def __init__(out self):
        self.keys = List[String]()
        self.values = List[String]()

    def get(self, key: String) -> Optional[String]:
        for i in range(len(self.keys)):
            if self.keys[i] == key:
                return Optional[String](self.values[i])
        return None

    def has(self, key: String) -> Bool:
        for i in range(len(self.keys)):
            if self.keys[i] == key:
                return True
        return False

    def integer(self, key: String) -> Optional[Int]:
        var text = self.get(key)
        if not text:
            return None
        return Optional[Int](_number(text.value()))


def _quoted(bytes: List[UInt8], start: Int, mut out: List[UInt8]) -> Int:
    """Reads the quoted text at `start` (a `"` with escapes, or a `'`
    without) into `out`; returns the index after the closing quote."""
    var quote = bytes[start]
    var i = start + 1
    while i < len(bytes) and bytes[i] != quote:
        if quote == UInt8(ord('"')) and bytes[i] == UInt8(ord("\\")) and i + 1 < len(bytes):
            i += 1
            var c = bytes[i]
            if c == UInt8(ord("n")):
                out.append(UInt8(10))
            elif c == UInt8(ord("t")):
                out.append(UInt8(9))
            elif c == UInt8(ord("r")):
                out.append(UInt8(13))
            else:
                out.append(c)
        else:
            out.append(bytes[i])
        i += 1
    return i + 1


def _parse_params(text: String) -> _ParamsText:
    """The lines `key = value` of a params file (the form `Params.to_toml`
    writes: a bare or quoted key, a quoted string or a bare scalar). A line
    ends at a line feed, with a carriage return before it dropped (TOML's
    two newlines); a tab is part of the line, as TOML has it inside a
    literal string, where the standard library's `splitlines` before Mojo
    1.3 would end the line."""
    var out = _ParamsText()
    for raw in text.split("\n"):
        var line = String(raw.removesuffix("\r"))
        var bytes = List[UInt8]()
        for b in line.as_bytes():
            bytes.append(b)
        if len(bytes) == 0:
            continue
        var key = List[UInt8]()
        var i = 0
        if bytes[0] == UInt8(ord('"')) or bytes[0] == UInt8(ord("'")):
            i = _quoted(bytes, 0, key)
        else:
            while i < len(bytes) and bytes[i] != UInt8(ord(" ")) and bytes[i] != UInt8(ord("=")):
                key.append(bytes[i])
                i += 1
        while i < len(bytes) and (bytes[i] == UInt8(ord(" ")) or bytes[i] == UInt8(ord("="))):
            i += 1
        var value = List[UInt8]()
        if i < len(bytes) and (bytes[i] == UInt8(ord('"')) or bytes[i] == UInt8(ord("'"))):
            _ = _quoted(bytes, i, value)
        else:
            while i < len(bytes):
                value.append(bytes[i])
                i += 1
        out.keys.append(String(from_utf8_lossy=Span(key)))
        out.values.append(String(from_utf8_lossy=Span(value)))
    return out^


def _is_digest(text: String) -> Bool:
    """`sha256:` and 64 lowercase hex digits."""
    var bytes = text.as_bytes()
    if len(bytes) != 71 or not text.startswith("sha256:"):
        return False
    for i in range(7, 71):
        var c = bytes[i]
        var digit = c >= UInt8(ord("0")) and c <= UInt8(ord("9"))
        var lower = c >= UInt8(ord("a")) and c <= UInt8(ord("f"))
        if not (digit or lower):
            return False
    return True


# --- the hook ---------------------------------------------------------------


@fieldwise_init
struct _End(Copyable, Movable):
    """How a step ended and what it says."""

    var outcome: Outcome
    var report: StepReport


@fieldwise_init
struct _Decline(Copyable, Movable):
    """How a `rollback` declines: its end, its reason, its `reversible`, and
    what it takes away first (a directory and a name)."""

    var outcome: Outcome
    var reason: String
    var reversible: Bool
    var takes_dir: String
    var takes_name: String


def _parent(path: String) -> String:
    """`path` without its last part."""
    var at = path.rfind("/").or_else(-1)
    if at <= 0:
        return String()
    return String(path[byte=0:at])


def _file_name(path: String) -> String:
    """The last part of `path`."""
    var at = path.rfind("/").or_else(-1)
    return String(path[byte = at + 1 :])


def _chmod_flip(dir: String, name: String) raises _Stop:
    """Flips one permission bit (`0o010`) of the file `name` of the directory
    `dir` (or of `dir` itself for an empty `name`), the bytes left as they
    were."""
    var path = dir
    if name != "":
        path = dir + "/" + name
    var mode = 0
    try:
        mode = Int(stat(path).st_mode) & 0o7777
    except e:
        raise _Stop.io(String(e))
    var flipped = mode + 0o010
    if (mode // 8) % 2 == 1:
        flipped = mode - 0o010
    var fd: Int32
    if name == "":
        fd = _open_dir_path(path)
    else:
        var parent = _open_dir_path(dir)
        fd = _open_file_at(parent, name, Int32(0))
        _ = _close(parent)
    # A failed open is a negative `fd`, which `fchmod` refuses as well.
    var rc = _fchmod(fd, flipped)
    _ = _close(fd)
    if rc < 0:
        raise _Stop.io(String(_os_error(Int(rc))))
