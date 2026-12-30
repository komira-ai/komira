# =============================================================================
# objectstore/user_metadata.mojo — UserMetadata, ContentType and PutOptions
# =============================================================================
#
# The user metadata a write names (`PutOptions`, taken by `put_stream` and
# `create_upload`, refined_store.mojo) and `head` answers
# (`ObjectMeta.user_metadata`, types.mojo), and the content type a write
# names.
#
# Encapsulation discipline:
#   * ZERO UnsafePointer in any public surface.
#   * ZERO wildcard origins.
# =============================================================================

from objectstore.types import StoreError


# -----------------------------------------------------------------------------
# UserMetadata — the user metadata of an object (S3's x-amz-meta-*)
# -----------------------------------------------------------------------------
#
# A write names it in `PutOptions`; `head` answers it in
# `ObjectMeta.user_metadata`. S3 sends each entry as the header
# `x-amz-meta-<key>: <value>`, so a key or value S3 would refuse, or would
# hand back changed, is refused here, when it is set, before any store
# sees it: no store sends what S3 would refuse.
#
#   * A key is one or more header-name characters (RFC 9110 `tchar`:
#     letters, digits and ``!#$%&'*+-.^_`|~``). Header names are
#     case-insensitive, so the key is kept, sent and answered lower-case,
#     and two keys that differ only in case are one key.
#   * A value is printable US-ASCII (0x20 to 0x7E) and tab, neither
#     beginning nor ending with a space or a tab: S3 answers a value of
#     other bytes encoded (RFC 2047), and HTTP drops the space around a
#     header value, so neither would come back as it was written. A value
#     may be empty.
#   * The keys and values together are at most `USER_METADATA_MAX_BYTES`
#     bytes: S3's limit on user metadata, the sum of the bytes of each key
#     (without its `x-amz-meta-` prefix) and value.
#
# Each refusal raises `StoreError.malformed(...)` naming the key. A store's
# read takes an object's metadata as its answer holds it
# (`set_answered`): another writer may have stored what `set` refuses, and
# a read neither fails nor drops an entry for it.
# -----------------------------------------------------------------------------

comptime USER_METADATA_MAX_BYTES = 2048
"""S3's limit on the user metadata of an object: the bytes of every key and
value together."""


def _is_tchar(c: UInt8) -> Bool:
    """True iff `c` may be in an HTTP header name (RFC 9110 `tchar`)."""
    if (c >= 0x30 and c <= 0x39) or (c >= 0x41 and c <= 0x5A) or (c >= 0x61 and c <= 0x7A):
        return True
    var text = String("!#$%&'*+-.^_`|~")
    var marks = text.as_bytes()
    for i in range(len(marks)):
        if marks[i] == c:
            return True
    return False


def _hex_byte(c: UInt8) -> String:
    """`c` as `0x` and two hex digits."""
    var text = String("0123456789abcdef")
    var digits = text.as_bytes()
    var out = List[UInt8]()
    out.append(digits[Int(c >> 4)])
    out.append(digits[Int(c & 0x0F)])
    return String("0x") + String(unsafe_from_utf8=Span(out))


def _check_metadata_key(key: String) raises:
    """Refuse a key S3 cannot send as a header name (MALFORMED)."""
    var b = key.as_bytes()
    if len(b) == 0:
        raise StoreError.malformed(String("user metadata: a key is empty")).to_error()
    for i in range(len(b)):
        if not _is_tchar(b[i]):
            raise StoreError.malformed(
                String("user metadata key '") + key + "': the byte " + _hex_byte(b[i])
                + " at " + String(i) + " cannot be in a header name"
            ).to_error()


def _check_metadata_value(key: String, value: String) raises:
    """Refuse a value S3 would refuse or hand back changed (MALFORMED)."""
    _check_header_value(String("user metadata key '") + key + "'", value)


def _check_header_value(what: String, value: String) raises:
    """Refuse a header value S3 would refuse or hand back changed
    (MALFORMED, naming `what`)."""
    var b = value.as_bytes()
    for i in range(len(b)):
        var c = b[i]
        if c != 0x09 and (c < 0x20 or c > 0x7E):
            raise StoreError.malformed(
                what + ": the value has the byte "
                + _hex_byte(c) + " at " + String(i)
                + "; a value is printable US-ASCII and tab"
            ).to_error()
    var n = len(b)
    if n > 0:
        var first = b[0]
        var last = b[n - 1]
        if first == 0x20 or first == 0x09 or last == 0x20 or last == 0x09:
            raise StoreError.malformed(
                what + ": the value begins or ends with a space or a tab, which HTTP drops"
            ).to_error()


struct UserMetadata(Copyable, Movable, Deinitable, Sized):
    """The user metadata of an object: lower-case keys, each with a value, in
    key order. Empty when made. What `set` takes S3 takes (the block above
    says what it refuses); what a store's read answered (`set_answered`) is
    kept as it came.
    """

    var _keys: List[String]
    var _values: List[String]

    def __init__(out self):
        """No entry."""
        self._keys = List[String]()
        self._values = List[String]()

    def set(mut self, key: String, value: String) raises:
        """Set `key` (lower-cased) to `value`, in place of the value a key
        that differs from it only in case had.

        Raises: `MALFORMED` naming the key for a key S3 cannot send, a value
        it would refuse or hand back changed, or an entry that brings the
        whole past `USER_METADATA_MAX_BYTES`; the metadata is then left as
        it was.
        """
        _check_metadata_key(key)
        _check_metadata_value(key, value)
        var lower = key.lower()
        var at = self._find(lower)
        var size = self.byte_size() + lower.byte_length() + value.byte_length()
        if at >= 0:
            size -= lower.byte_length() + self._values[at].byte_length()
        if size > USER_METADATA_MAX_BYTES:
            raise StoreError.malformed(
                String("user metadata key '") + key + "': the keys and values would come to "
                + String(size) + " bytes, past S3's limit of "
                + String(USER_METADATA_MAX_BYTES)
            ).to_error()
        self.set_answered(lower, value)

    def set_answered(mut self, key: String, value: String):
        """Set `key` (lower-cased) to `value` as a store's answer holds them,
        refusing nothing: for a read of an object another writer may have
        given metadata `set` would refuse."""
        var lower = key.lower()
        var at = self._find(lower)
        if at >= 0:
            self._values[at] = value
            return
        var i = 0
        while i < len(self._keys) and self._keys[i] < lower:
            i += 1
        self._keys.insert(i, lower)
        self._values.insert(i, value)

    def _find(self, lower: String) -> Int:
        for i in range(len(self._keys)):
            if self._keys[i] == lower:
                return i
        return -1

    def get(self, key: String) -> Optional[String]:
        """The value of `key` (case ignored), or none."""
        var at = self._find(key.lower())
        if at < 0:
            return None
        return Optional[String](self._values[at])

    def __len__(self) -> Int:
        """How many keys there are."""
        return len(self._keys)

    def is_empty(self) -> Bool:
        """True iff there is no key."""
        return len(self._keys) == 0

    def key_at(self, i: Int) -> String:
        """The `i`-th key in key order, lower-case."""
        return self._keys[i]

    def value_at(self, i: Int) -> String:
        """The value of the `i`-th key."""
        return self._values[i]

    def byte_size(self) -> Int:
        """The bytes of every key and value together: S3's measure."""
        var n = 0
        for i in range(len(self._keys)):
            n += self._keys[i].byte_length() + self._values[i].byte_length()
        return n

    def __eq__(self, other: Self) -> Bool:
        """True iff both have the same keys with the same values."""
        if len(self._keys) != len(other._keys):
            return False
        for i in range(len(self._keys)):
            if self._keys[i] != other._keys[i] or self._values[i] != other._values[i]:
                return False
        return True

    def __ne__(self, other: Self) -> Bool:
        return not self == other


# -----------------------------------------------------------------------------
# ContentType — the media type a write names (S3's Content-Type)
# -----------------------------------------------------------------------------
#
# S3 sends it as the request's `Content-Type` header, so it is held to what a
# user metadata value is held to (`_check_metadata_value`), and it is not
# empty: none is no `ContentType` at all (`PutOptions.content_type` of none).
# Its text is not parsed as a media type: S3 keeps whatever a write names.
# -----------------------------------------------------------------------------


struct ContentType(Copyable, Movable, Deinitable, Equatable):
    """The content type a write names, as its `Content-Type` header carries
    it: printable US-ASCII and tab, not empty, neither beginning nor ending
    with a space or a tab."""

    var _text: String

    def __init__(out self, text: String) raises:
        """The content type `text`.

        Raises: `MALFORMED` for an empty text, a byte that is not printable
        US-ASCII or tab, or a space or tab at either end.
        """
        if text.byte_length() == 0:
            raise StoreError.malformed(String("content type: it is empty")).to_error()
        _check_header_value(String("content type"), text)
        self._text = text

    def text(self) -> String:
        """The content type as the header carries it."""
        return self._text

    def __eq__(self, other: Self) -> Bool:
        """True iff both are the same text."""
        return self._text == other._text

    def __ne__(self, other: Self) -> Bool:
        return not self == other


# -----------------------------------------------------------------------------
# PutOptions — what a write names beyond its key, body and precondition
# -----------------------------------------------------------------------------
#
# The shape of Rust object_store's `PutOptions` / `PutMultipartOptions`: a
# write takes its options as one value, defaulted, so a call that names none
# is the write it was. The put mode of the Rust struct is the
# `WritePrecondition` argument the write verbs already take, and of its
# `attributes` this carries the user metadata (`Attribute::Metadata`) and the
# content type (`Attribute::ContentType`).
# -----------------------------------------------------------------------------


struct PutOptions(Copyable, Movable, Deinitable):
    """The options of `put_stream` and `create_upload`: the user metadata the
    object is written with and the content type its write names (none of
    either by default).

    A store that cannot keep user metadata refuses a non-empty one with
    `StoreError.not_implemented(...)` before it writes anything; none drops
    it. The content type is sent by a store that sends one (S3's
    `Content-Type`, on the PutObject or the CreateMultipartUpload); a store
    that has no content type (the in-memory and local stores) takes it and
    keeps nothing, and no meta answers it.
    """

    var user_metadata: UserMetadata
    var content_type: Optional[ContentType]

    def __init__(out self):
        """No option: no user metadata, no content type."""
        self.user_metadata = UserMetadata()
        self.content_type = None

    def __init__(
        out self, *, var user_metadata: UserMetadata, var content_type: Optional[ContentType] = None
    ):
        """Write the object with `user_metadata`, naming `content_type`."""
        self.user_metadata = user_metadata^
        self.content_type = content_type^

    def __init__(out self, *, var content_type: ContentType):
        """Write the object with no user metadata, naming `content_type`."""
        self.user_metadata = UserMetadata()
        self.content_type = Optional[ContentType](content_type^)
