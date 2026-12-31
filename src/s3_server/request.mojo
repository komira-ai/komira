# =============================================================================
# request.mojo -- what a request names: its bucket, its key, its query
# =============================================================================
#
# ADDRESSING. A request names its bucket one of two ways. Path style:
# `/<bucket>/<key>`, the path percent-decoded, the bucket its first segment
# and the key everything after the first `/` that follows it. Virtual host:
# the Host header (its port dropped, a trailing `.` dropped, lower case) is
# `<bucket>.<domain>` for a domain of the configuration, and the whole
# decoded path after its first `/` is the key. A host under no configured
# domain is path style. `/` alone names no bucket (ListBuckets); a bucket
# other than the configured one is NoSuchBucket.
#
# DECODING. `%XX` is decoded in the path and in each query name and value;
# `+` is a plus sign, as AWS's signers send a space as `%20`. Decoded text
# that is not UTF-8, or a `%` not followed by two hex digits, is 400
# InvalidURI.
#
# KEYS. A key becomes an objectstore `Path`, which has no empty, `.` or `..`
# segment and no leading `/`. A key `Path` would hold as another one (it
# would collapse `a//b` to `a/b`) is refused with 400 InvalidArgument, so no
# request reaches an object other than the one it names. A key longer than
# 1024 bytes is KeyTooLongError, and one with a character XML 1.0 cannot
# carry (a control character other than tab, line feed and carriage return,
# U+FFFE or U+FFFF) is InvalidArgument, as a listing could not name it.
# =============================================================================

from objectstore.path import Path

from .s3_error import S3Error

comptime MAX_KEY_BYTES = 1024
"""The longest key, in bytes, S3 accepts."""

comptime _INVALID_URI = "Couldn't parse the specified URI."


def decimal(b: Span[UInt8, _], max_digits: Int) -> Int:
    """The number `b` spells in 1 to `max_digits` decimal digits and nothing
    else, or -1."""
    if len(b) == 0 or len(b) > max_digits:
        return -1
    var n = 0
    for i in range(len(b)):
        if b[i] < UInt8(ord("0")) or b[i] > UInt8(ord("9")):
            return -1
        n = n * 10 + Int(b[i]) - ord("0")
    return n


def _hex_value(b: UInt8) -> Int:
    if b >= UInt8(ord("0")) and b <= UInt8(ord("9")):
        return Int(b) - ord("0")
    if b >= UInt8(ord("a")) and b <= UInt8(ord("f")):
        return Int(b) - ord("a") + 10
    if b >= UInt8(ord("A")) and b <= UInt8(ord("F")):
        return Int(b) - ord("A") + 10
    return -1


def percent_decode(text: String) raises S3Error -> String:
    """`text` with each `%XX` decoded (module header: DECODING)."""
    var b = text.as_bytes()
    var out = List[UInt8](capacity=len(b))
    var i = 0
    while i < len(b):
        if b[i] != UInt8(ord("%")):
            out.append(b[i])
            i += 1
            continue
        if i + 2 >= len(b):
            raise S3Error(String("InvalidURI"), String(_INVALID_URI))
        var hi = _hex_value(b[i + 1])
        var lo = _hex_value(b[i + 2])
        if hi < 0 or lo < 0:
            raise S3Error(String("InvalidURI"), String(_INVALID_URI))
        out.append(UInt8(hi * 16 + lo))
        i += 3
    try:
        return String(StringSlice(from_utf8=Span(out)))
    except:
        raise S3Error(String("InvalidURI"), String(_INVALID_URI))


struct S3Query(Copyable, Movable):
    """A request's query, each name and value decoded, in the order sent. A
    name without `=` has the value ""."""

    var names: List[String]
    var values: List[String]

    def __init__(out self, query_string: String) raises S3Error:
        self.names = List[String]()
        self.values = List[String]()
        if query_string.byte_length() == 0:
            return
        for piece in query_string.split("&"):
            var pair = String(piece)
            if pair.byte_length() == 0:
                continue
            var eq = pair.find("=").or_else(-1)
            if eq < 0:
                self.names.append(percent_decode(pair))
                self.values.append(String(""))
            else:
                self.names.append(percent_decode(String(pair[byte=0:eq])))
                self.values.append(percent_decode(String(pair[byte = eq + 1 :])))

    def get(self, name: String) -> Optional[String]:
        """The value of the first `name`, or none."""
        for i in range(len(self.names)):
            if self.names[i] == name:
                return Optional[String](self.values[i])
        return Optional[String]()

    def has(self, name: String) -> Bool:
        return Bool(self.get(name))

    def value_or(self, name: String, default: String) -> String:
        var v = self.get(name)
        if v:
            return v.value()
        return default


comptime TARGET_ROOT: UInt8 = 0
"""The request names no bucket: `/` (ListBuckets)."""
comptime TARGET_BUCKET: UInt8 = 1
"""The request names the bucket and no key."""
comptime TARGET_OBJECT: UInt8 = 2
"""The request names a key of the bucket."""


@fieldwise_init
struct S3Target(Copyable, Movable):
    """What a request is addressed to: `kind` (TARGET_*), the bucket it
    names (empty for the root) and its key, decoded (empty unless an
    object)."""

    var kind: UInt8
    var bucket: String
    var key: String


def _host_bucket(host: String, domains: List[String]) -> Optional[String]:
    """The bucket label of `host` under the longest domain of `domains` it
    is in, or none (module header: ADDRESSING)."""
    var h = host.lower()
    if h.startswith("["):
        return Optional[String]()
    var colon = h.rfind(":").or_else(-1)
    if colon >= 0:
        var h_cut = String(h[byte=0:colon])
        h = h_cut^
    if h.endswith("."):
        var h_cut = String(h[byte = 0 : h.byte_length() - 1])
        h = h_cut^
    var best = -1
    for i in range(len(domains)):
        var suffix = String(".") + domains[i]
        if h.endswith(suffix) and h.byte_length() > suffix.byte_length():
            if best < 0 or domains[i].byte_length() > domains[best].byte_length():
                best = i
    if best < 0:
        return Optional[String]()
    var label_end = h.byte_length() - domains[best].byte_length() - 1
    return Optional[String](String(h[byte=0:label_end]))


def resolve_target(path: String, host: String, domains: List[String]) raises S3Error -> S3Target:
    """The target of a request whose raw path is `path` and whose Host header
    is `host` (module header: ADDRESSING)."""
    var decoded = percent_decode(path)
    if not decoded.startswith("/"):
        raise S3Error(String("InvalidURI"), String(_INVALID_URI))
    var rest = String(decoded[byte=1:])
    var hosted = _host_bucket(host, domains)
    if hosted:
        var kind = TARGET_OBJECT if rest.byte_length() > 0 else TARGET_BUCKET
        return S3Target(kind, hosted.value(), rest^)
    if rest.byte_length() == 0:
        return S3Target(TARGET_ROOT, String(""), String(""))
    var slash = rest.find("/").or_else(-1)
    if slash < 0:
        return S3Target(TARGET_BUCKET, rest^, String(""))
    var key = String(rest[byte = slash + 1 :])
    var kind = TARGET_OBJECT if key.byte_length() > 0 else TARGET_BUCKET
    return S3Target(kind, String(rest[byte=0:slash]), key^)


def xml_forbidden(key: String) -> Bool:
    """True when `key` holds a character XML 1.0 cannot carry (module
    header: KEYS)."""
    var b = key.as_bytes()
    for i in range(len(b)):
        var c = b[i]
        if c < UInt8(0x20) and c != UInt8(0x09) and c != UInt8(0x0A) and c != UInt8(0x0D):
            return True
        # A String is UTF-8: an EF byte begins a three-byte character.
        if (
            c == UInt8(0xEF)
            and b[i + 1] == UInt8(0xBF)
            and (b[i + 2] == UInt8(0xBE) or b[i + 2] == UInt8(0xBF))
        ):
            return True
    return False


def key_path(key: String) raises S3Error -> Path:
    """The store path of object key `key` (module header: KEYS)."""
    if key.byte_length() > MAX_KEY_BYTES:
        raise S3Error(String("KeyTooLongError"), String("Your key is too long"))
    if xml_forbidden(key):
        raise S3Error.invalid_argument(String("The key holds a character an XML 1.0 document cannot carry."))
    var path: Path
    try:
        path = Path.parse(key)
    except:
        raise _unheld()
    if path.raw() != key or path.is_root():
        raise _unheld()
    return path^


def prefix_path(prefix: String) raises S3Error -> Path:
    """The store path of a listing's `prefix`, which may be empty (module
    header: KEYS)."""
    if prefix.byte_length() == 0:
        return Path(String(""))
    return key_path(prefix)


def _unheld() -> S3Error:
    return S3Error.invalid_argument(
        String("The key cannot be held by this server's store: it has an empty, '.' or '..' segment, or a leading '/'.")
    )
