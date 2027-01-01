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

from .credentials import Credential, ambient
from ._lib import working_directory


struct Files(Copyable, Movable, Writable):
    """A source of Parquet files at one location: a file, a directory's files
    or a glob, local or a URL, and the credential that reads it. It does no
    I/O: the files are read when it is bound and by each query. It writes its
    location, never its credential."""

    var _location: String
    var _bytes: List[UInt8]
    var _credential: Credential

    def __init__(
        out self,
        *,
        var _location: String,
        var _credential: Credential = ambient(),
        _endpoint: String = "",
        _region: String = "",
        _addressing: Int = 0,
    ) raises KomiraError:
        var bytes: List[UInt8]
        try:
            bytes = _encode(_location, _credential.name(), _endpoint, _region, _addressing)
        except e:
            raise KomiraError(Stage.SETUP, String("the source could not be encoded: ") + String(e), code=String(ARGUMENT_INVALID))
        self._location = _location^
        self._bytes = bytes^
        self._credential = _credential^

    def location(self) -> String:
        """The location as the library will read it: a local path made absolute
        when `files` was called, or a URL as written with its scheme in lower
        case."""
        return self._location.copy()

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self._location)

    def _wire(self) -> List[UInt8]:
        """The source as `komira.plan.v1.WireBoundSource` bytes (`_encode`):
        what a frame over a `files` value binds on its session: the location,
        the credential's name and the store's settings, never a secret."""
        return self._bytes.copy()

    def _is_url(self) -> Bool:
        return _scheme_length(self._location) > 0


def _encode(location: String, credential: String, endpoint: String, region: String, addressing: Int) raises -> List[UInt8]:
    """`location` as `komira.plan.v1.WireBoundSource` bytes: the `files` arm,
    with the location, the credential's name (`ambient` for the process's own
    identity) and the store's settings, the bytes the Python package sends for
    the same source."""
    var access = WireSourceAccess(credential.copy(), endpoint.copy(), region.copy(), AddressingStyleWire(addressing), String(""))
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


def _setting(what: String, value: Optional[String]) raises KomiraError -> String:
    """An optional text setting: "" for none, else a non-empty value with no
    NUL byte."""
    if not value:
        return String("")
    if value.value() == "":
        raise KomiraError(Stage.SETUP, what + "= is empty", code=String(ARGUMENT_INVALID))
    if value.value().find("\0").or_else(-1) >= 0:
        raise KomiraError(Stage.SETUP, what + "= holds a NUL byte", code=String(ARGUMENT_INVALID))
    return value.value().copy()


def _is_object_store(scheme: String) -> Bool:
    """Whether `scheme` (in lower case) is an object store's the library reads
    Parquet objects of: `s3`, `gs` and `az`, and their other spellings."""
    return (
        scheme == "s3" or scheme == "s3a" or scheme == "gs" or scheme == "gcs"
        or scheme == "az" or scheme == "abfs" or scheme == "abfss"
    )


def _fits(scheme: String, label: String) -> Bool:
    """Whether a credential of the kind `label` reads `scheme` locations; a
    scheme of no store listed here is left to the library."""
    if scheme == "s3" or scheme == "s3a":
        return label == "AwsKeys" or label == "AwsProfile"
    if scheme == "gs" or scheme == "gcs":
        return label == "GcpToken"
    if scheme == "az" or scheme == "abfs" or scheme == "abfss":
        return label == "AzureKey" or label == "AzureSas"
    return True


def files(
    location: String,
    *,
    credential: Optional[Credential] = None,
    endpoint: Optional[String] = None,
    region: Optional[String] = None,
    url_style: Optional[String] = None,
) raises KomiraError -> Files:
    """A source naming the Parquet files at `location`: a file, a directory or
    a glob. A local path is made absolute now, against the working directory,
    after a leading `~` is expanded; a URL (`<scheme>://...`) is kept as
    written, with its scheme in lower case. `~` and a leading `~/` are the
    home directory (HOME); `~name` is not expanded. An empty location, one
    that holds a NUL byte, and a `~` path with no HOME are refused
    (ARGUMENT_INVALID).

    `credential` reads the files: `aws_keys` (or `aws_profile`, which the
    library refuses when the source is bound) for `s3://` and `s3a://`,
    `gcp_token` for `gs://` and `gcs://`, `azure_key` or `azure_sas` for
    `az://`, `abfs://` and `abfss://`, `anonymous()` for an unsigned read, and
    `ambient()`, the default, for the process's own identity. `endpoint` is the
    store's address when it is not the provider's, `region` the S3 region
    requests are signed for, and `url_style` is `"vhost"` or `"path"`. A local
    path takes no credential but `ambient()` and none of the three settings,
    and a credential of another store than the URL's, an empty or NUL-holding
    setting and another `url_style` are refused (ARGUMENT_INVALID); no message
    quotes a credential. The library refuses a scheme it does not read, or an
    S3 source with no region, when the source is bound."""
    if location == "":
        raise KomiraError(Stage.SETUP, "location is empty", code=String(ARGUMENT_INVALID))
    if location.find("\0").or_else(-1) >= 0:
        raise KomiraError(Stage.SETUP, "location holds a NUL byte", code=String(ARGUMENT_INVALID))
    var endpoint_text = _setting("endpoint", endpoint)
    var region_text = _setting("region", region)
    var style_text = _setting("url_style", url_style)
    var addressing = 0
    if style_text == "vhost":
        addressing = 1
    elif style_text == "path":
        addressing = 2
    elif style_text != "":
        raise KomiraError(Stage.SETUP, "url_style= must be 'vhost' or 'path', not '" + style_text + "'", code=String(ARGUMENT_INVALID))
    var cred = credential.value().copy() if credential else ambient()
    var scheme = _scheme_length(location)
    if scheme != 0:
        var scheme_name = String(location[byte = : scheme - 3]).lower()
        if not (cred._is_built_in()) and not _fits(scheme_name, cred._label):
            raise KomiraError(
                Stage.SETUP,
                "credential= is " + cred._label + ", which does not read " + scheme_name + ":// locations",
                code=String(ARGUMENT_INVALID),
            )
        return Files(
            _location=String(location[byte = : scheme]).lower() + String(location[byte = scheme :]),
            _credential=cred^,
            _endpoint=endpoint_text,
            _region=region_text,
            _addressing=addressing,
        )
    if not cred._is_ambient():
        raise KomiraError(
            Stage.SETUP,
            "a local path is read under the process's own identity: credential= takes only ambient(), not " + cred._label,
            code=String(ARGUMENT_INVALID),
        )
    if endpoint_text != "" or region_text != "" or style_text != "":
        raise KomiraError(Stage.SETUP, "a local path takes no endpoint=, region= or url_style=", code=String(ARGUMENT_INVALID))
    var path = location.copy()
    if location == "~" or location.startswith("~/"):
        var home = getenv("HOME", "")
        if home == "":
            raise KomiraError(Stage.SETUP, "HOME is not set, so " + location + " cannot be expanded", code=String(ARGUMENT_INVALID))
        path = home + String(location[byte=1:])
    if path.startswith("/"):
        return Files(_location=_absolute(path, String("/")))
    return Files(_location=_absolute(path, working_directory()))
