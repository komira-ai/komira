# =============================================================================
# digest -- Sha256Digest, the 32-byte SHA-256 the key and the header hold.
# =============================================================================

from crypto import hex_lower, sha256

comptime FILE_INDEX_MALFORMED: String = "FileIndexError.MALFORMED"
"""The token every file index refusal begins with."""


def file_index_malformed(var what: String) -> Error:
    """An Error that reads `FileIndexError.MALFORMED: <what>`."""
    return Error(FILE_INDEX_MALFORMED + ": " + what^)


def _nibble(c: UInt8) -> Int:
    var i = Int(c)
    if i >= 0x30 and i <= 0x39:
        return i - 0x30
    if i >= 0x61 and i <= 0x66:
        return i - 0x61 + 10
    return -1


struct Sha256Digest(Copyable, Movable):
    """A SHA-256 digest: always 32 bytes."""

    var _bytes: List[UInt8]

    def __init__(out self, b: Span[UInt8, _]) raises:
        """The digest whose bytes are `b`.

        Raises:
            An Error beginning `FILE_INDEX_MALFORMED` unless `b` is 32 bytes.
        """
        if len(b) != 32:
            raise file_index_malformed("a SHA-256 digest is 32 bytes, not " + String(len(b)))
        self._bytes = List[UInt8](capacity=32)
        for i in range(32):
            self._bytes.append(b[i])

    @staticmethod
    def of(data: Span[UInt8, _]) -> Sha256Digest:
        """The SHA-256 digest of `data`."""
        var d = sha256(data)
        var raw = List[UInt8](capacity=32)
        for i in range(32):
            raw.append(d[i])
        return Sha256Digest(_trusted=raw^)

    def __init__(out self, *, var _trusted: List[UInt8]):
        """A digest from 32 bytes the caller has already checked."""
        self._bytes = _trusted^

    @staticmethod
    def from_hex(text: String) raises -> Sha256Digest:
        """The digest whose lowercase hex spelling is `text`.

        Raises:
            An Error beginning `FILE_INDEX_MALFORMED` unless `text` is 64
            lowercase hex digits.
        """
        var b = text.as_bytes()
        if len(b) != 64:
            raise file_index_malformed("a SHA-256 digest is 64 hex digits, not " + String(len(b)))
        var raw = List[UInt8](capacity=32)
        for i in range(32):
            var hi = _nibble(b[2 * i])
            var lo = _nibble(b[2 * i + 1])
            if hi < 0 or lo < 0:
                raise file_index_malformed("`" + text + "` is not lowercase hex")
            raw.append(UInt8(hi * 16 + lo))
        return Sha256Digest(_trusted=raw^)

    def hex(self) -> String:
        """The 64 lowercase hex digits."""
        return hex_lower(Span(self._bytes))

    def bytes(self) -> List[UInt8]:
        """The 32 bytes."""
        return self._bytes.copy()

    def __eq__(self, other: Sha256Digest) -> Bool:
        """Whether the two digests are the same bytes."""
        for i in range(32):
            if self._bytes[i] != other._bytes[i]:
                return False
        return True

    def __ne__(self, other: Sha256Digest) -> Bool:
        """Whether the two digests differ."""
        return not self == other
