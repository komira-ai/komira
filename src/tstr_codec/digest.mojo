# =============================================================================
# tstr_codec/digest.mojo — `TreeDigest`, the SHA-256 that names a file's
# contents, a folder record, and (the root's) a tree.
# =============================================================================
#
# A digest is 32 bytes. Its text is 64 lowercase hex digits, the form of the
# object key `trees/<digest>` a stored record is named by; `from_hex` reads
# exactly that, as tierstore's does, and refuses anything else (upper case
# included) as `MALFORMED_DIGEST`, a refusal of this package's own.
# =============================================================================

from crypto import hex_lower_array_32, sha256

from tstr_codec.error import TstrError, TstrRefusal


comptime DIGEST_BYTES: Int = 32
"""The bytes of a digest: a SHA-256."""


struct TreeDigest(Equatable, ImplicitlyCopyable, Movable, Writable):
    """A SHA-256: of a file's contents, or of a folder record's bytes. It
    writes its 64 lowercase hex digits."""

    var _bytes: SIMD[DType.uint8, 32]

    def __init__(out self):
        """The all-zero digest: 32 zero bytes. It is the digest field of a
        child whose kind carries none (a symbolic link)."""
        self._bytes = SIMD[DType.uint8, 32](0)

    @staticmethod
    def of(data: Span[UInt8, _]) -> TreeDigest:
        """The SHA-256 of exactly `data`. A stored record's digest is this of
        the stored bytes; `FolderRecord.digest()` is this of `encode()`."""
        var raw = sha256(data)
        var out = TreeDigest()
        for i in range(DIGEST_BYTES):
            out._bytes[i] = raw[i]
        return out

    @staticmethod
    def from_hex(text: String) raises TstrError -> TreeDigest:
        """The digest spelled by `text`: exactly 64 lowercase hex digits.
        Anything else, an upper-case digit included, is refused
        `MALFORMED_DIGEST`."""
        var b = text.as_bytes()
        if len(b) != 2 * DIGEST_BYTES:
            raise TstrError(
                TstrRefusal.MALFORMED_DIGEST,
                "malformed digest: "
                + String(len(b))
                + " characters, wanted 64 lowercase hex digits",
            )
        var out = TreeDigest()
        for i in range(DIGEST_BYTES):
            var hi = _hex_value(b[2 * i])
            var lo = _hex_value(b[2 * i + 1])
            if hi < 0 or lo < 0:
                raise TstrError(
                    TstrRefusal.MALFORMED_DIGEST,
                    "malformed digest: a character that is not a lowercase"
                    + " hex digit at offset "
                    + String(2 * i if hi < 0 else 2 * i + 1),
                )
            out._bytes[i] = UInt8(hi * 16 + lo)
        return out

    @staticmethod
    def from_bytes(data: Span[UInt8, _]) -> Optional[TreeDigest]:
        """The digest whose 32 bytes are `data`, as a binary format stores
        one; none unless `data` is exactly 32 bytes."""
        if len(data) != DIGEST_BYTES:
            return None
        return TreeDigest._from_span(data, 0)

    @staticmethod
    def _from_span(data: Span[UInt8, _], start: Int) -> TreeDigest:
        """The 32 bytes at `data[start:]`; the caller has checked they are
        there."""
        var out = TreeDigest()
        for i in range(DIGEST_BYTES):
            out._bytes[i] = data[start + i]
        return out

    def byte(self, index: Int) -> UInt8:
        """Byte `index` (0 to 31) of the digest."""
        return self._bytes[index]

    def to_bytes(self) -> List[UInt8]:
        """The 32 bytes of the digest, in order."""
        var out = List[UInt8](capacity=DIGEST_BYTES)
        for i in range(DIGEST_BYTES):
            out.append(self._bytes[i])
        return out^

    def hex(self) -> String:
        """The 64 lowercase hex digits of the digest."""
        var raw = Array[UInt8, 32](fill=UInt8(0))
        for i in range(DIGEST_BYTES):
            raw[i] = self._bytes[i]
        return hex_lower_array_32(raw)

    def __eq__(self, other: Self) -> Bool:
        for i in range(DIGEST_BYTES):
            if self._bytes[i] != other._bytes[i]:
                return False
        return True

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.hex())


def _hex_value(c: UInt8) -> Int:
    """The value of the lowercase hex digit `c`, or -1."""
    var v = Int(c)
    if v >= 48 and v <= 57:
        return v - 48
    if v >= 97 and v <= 102:
        return v - 87
    return -1
