"""`files`: a source value naming Parquet files, and its WireBoundSource bytes."""

from std.os import getenv

from komira_error import ARGUMENT_INVALID, KomiraError, Stage
from plan_proto.bound_source import (
    AddressingStyleWire,
    WireBoundSource,
    WireFileSource,
    WireSourceAccess,
)
from proto_codec import encode_proto

from ._lib import working_directory


struct Files(Copyable, Movable, Writable):
    """A source of Parquet files at one location: a file, a directory's files
    or a glob, local or a URL. It does no I/O: the files are read when it is
    bound and by each query. It writes its location."""

    var _location: String
    var _bytes: List[UInt8]

    def __init__(out self, *, var _location: String) raises KomiraError:
        var bytes: List[UInt8]
        try:
            bytes = _encode(_location)
        except e:
            raise KomiraError(Stage.SETUP, String("the source could not be encoded: ") + String(e), code=String(ARGUMENT_INVALID))
        self._location = _location^
        self._bytes = bytes^

    def location(self) -> String:
        """The location as the library will read it: a local path made absolute
        when `files` was called, or a URL as written with its scheme in lower
        case."""
        return self._location.copy()

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self._location)

    def _wire(self) -> List[UInt8]:
        """The source as `komira.plan.v1.WireBoundSource` bytes (`_encode`):
        what a frame over a `files` value will send with its credential, once
        `scan_parquet` takes one."""
        return self._bytes.copy()


def _encode(location: String) raises -> List[UInt8]:
    """`location` as `komira.plan.v1.WireBoundSource` bytes: the `files` arm,
    with the location and the ambient credential (the process's own identity),
    the bytes the Python package sends for the same source."""
    var access = WireSourceAccess(String("ambient"), String(""), String(""), AddressingStyleWire(0), String(""))
    var source = WireFileSource(location.copy(), Optional[WireSourceAccess](access^), False)
    return encode_proto(WireBoundSource(1, Optional[WireFileSource](source^)))


def _scheme_length(location: String) -> Int:
    """The length of a leading URL scheme and its `://`
    (`[A-Za-z][A-Za-z0-9+.-]*://`), or 0 when the location has none."""
    var bytes = location.as_bytes()
    var n = len(bytes)
    if n == 0 or not _is_letter(bytes[0]):
        return 0
    var i = 1
    while i < n and _in_scheme(bytes[i]):
        i += 1
    if i + 3 <= n and bytes[i] == UInt8(ord(":")) and bytes[i + 1] == UInt8(ord("/")) and bytes[i + 2] == UInt8(ord("/")):
        return i + 3
    return 0


def _is_letter(b: UInt8) -> Bool:
    return (b >= UInt8(ord("a")) and b <= UInt8(ord("z"))) or (b >= UInt8(ord("A")) and b <= UInt8(ord("Z")))


def _in_scheme(b: UInt8) -> Bool:
    """Whether `b` may follow a scheme's first letter: a letter, a digit, `+`,
    `.` or `-`."""
    if _is_letter(b) or (b >= UInt8(ord("0")) and b <= UInt8(ord("9"))):
        return True
    return b == UInt8(ord("+")) or b == UInt8(ord(".")) or b == UInt8(ord("-"))


def _absolute(path: String, working_directory: String) -> String:
    """`path` made absolute against `working_directory` when it is relative,
    with its `.` and `..` segments and repeated slashes removed, as Python's
    os.path.abspath does. `..` above the root stays at the root."""
    var joined = path.copy() if path.startswith("/") else working_directory + "/" + path
    var parts = List[String]()
    for seg in joined.split("/"):
        if seg == "" or seg == ".":
            continue
        if seg == "..":
            if len(parts) != 0:
                _ = parts.pop()
            continue
        parts.append(String(seg))
    return "/" + "/".join(parts)


def files(location: String) raises KomiraError -> Files:
    """A source naming the Parquet files at `location`: a file, a directory or
    a glob. A local path is made absolute now, against the working directory,
    after a leading `~` is expanded; a URL (`<scheme>://...`) is kept as
    written, with its scheme in lower case. `~` and a leading `~/` are the
    home directory (HOME); `~name` is not expanded. An empty location, one
    that holds a NUL byte, and a `~` path with no HOME are refused
    (ARGUMENT_INVALID). The library refuses a
    scheme it does not read when the source is bound."""
    if location == "":
        raise KomiraError(Stage.SETUP, "location is empty", code=String(ARGUMENT_INVALID))
    if location.find("\0").or_else(-1) >= 0:
        raise KomiraError(Stage.SETUP, "location holds a NUL byte", code=String(ARGUMENT_INVALID))
    var scheme = _scheme_length(location)
    if scheme != 0:
        return Files(_location=String(location[byte = : scheme]).lower() + String(location[byte = scheme :]))
    var path = location.copy()
    if location == "~" or location.startswith("~/"):
        var home = getenv("HOME", "")
        if home == "":
            raise KomiraError(Stage.SETUP, "HOME is not set, so " + location + " cannot be expanded", code=String(ARGUMENT_INVALID))
        path = home + String(location[byte=1:])
    if path.startswith("/"):
        return Files(_location=_absolute(path, String("/")))
    return Files(_location=_absolute(path, working_directory()))
