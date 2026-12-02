# =============================================================================
# object -- FileIndexObject, the stored file index: a header, then a document.
# =============================================================================
#
# The bytes of a stored file index:
#
#   "KGFI"                   four bytes, the magic
#   0x01                     the format version
#   varint                   the header's length in bytes
#   header                   a protobuf message:
#                              1 blob_digest, 2 indexer_id,
#                              3 indexer_version, 4 language_config_digest
#                                (the key, key.mojo)
#                              5 indexer_set_digest (32 bytes)
#                              and any other field, kept as the bytes it
#                              arrived as and written after field 5
#   document                 the rest: one SCIP Document (kg_scip)
#
# The document is held in the canonical order (canonical.mojo): a new object
# sorts it, and so does a decode, so `encode` writes the same bytes for the
# same index on any host. A later version of this format adds header fields;
# a reader keeps the ones it does not know and writes them back, so the
# version byte stays 1.

from protobuf import PB_WIRE_LEN, pb_read_varint, pb_write_bytes_field, pb_write_varint
from kg_scip import ScipDocument, keep_raw, next_field, read_string

from .canonical import canonicalize_document
from .digest import FILE_INDEX_MALFORMED, Sha256Digest, file_index_malformed
from .key import FileIndexKey

comptime FILE_INDEX_FORMAT_VERSION: Int = 1
"""The version byte this package writes and reads."""

comptime _MAGIC = "KGFI"


struct FileIndexObject(Copyable, Movable):
    """One file's index, as a store holds it.

    Fields:
        key: What the index depends on.
        indexer_set_digest: The digest of the indexer set the index was made
            with (`indexer_set_digest`).
        document: The index, in the canonical order.
        header_unknown_fields: Header fields this package does not know, as
            they arrived.
    """

    var key: FileIndexKey
    var indexer_set_digest: Sha256Digest
    var document: ScipDocument
    var header_unknown_fields: List[UInt8]

    def __init__(
        out self,
        var key: FileIndexKey,
        var indexer_set_digest: Sha256Digest,
        document: ScipDocument,
    ):
        """The object for `key`, holding `document` in the canonical order."""
        self.key = key^
        self.indexer_set_digest = indexer_set_digest^
        self.document = canonicalize_document(document)
        self.header_unknown_fields = List[UInt8]()

    def encode(self) -> List[UInt8]:
        """The object's bytes (see the module header)."""
        var header = List[UInt8]()
        self.key.write_fields(header)
        var set_digest = self.indexer_set_digest.bytes()
        pb_write_bytes_field(header, 5, Span(set_digest))
        for i in range(len(self.header_unknown_fields)):
            header.append(self.header_unknown_fields[i])
        var out = List[UInt8]()
        var magic = _MAGIC.as_bytes()
        for i in range(len(magic)):
            out.append(magic[i])
        out.append(UInt8(FILE_INDEX_FORMAT_VERSION))
        pb_write_varint(out, UInt64(len(header)))
        for i in range(len(header)):
            out.append(header[i])
        var doc = self.document.encode()
        for i in range(len(doc)):
            out.append(doc[i])
        return out^

    def digest(self) -> Sha256Digest:
        """The SHA-256 of the object's bytes."""
        var bytes = self.encode()
        return Sha256Digest.of(Span(bytes))

    @staticmethod
    def decode(b: Span[UInt8, _]) raises -> FileIndexObject:
        """The object whose bytes are `b`.

        Raises:
            An Error beginning `FILE_INDEX_MALFORMED` when `b` is not one: a
            wrong magic or version, a header that is cut off, a header field
            that is missing or malformed, a digest that is not 32 bytes, an
            empty indexer id or version, or a document that does not decode
            (the document's own `ScipError.MALFORMED` text follows the token).
        """
        var magic = _MAGIC.as_bytes()
        if len(b) < len(magic) + 1:
            raise file_index_malformed("an object of " + String(len(b)) + " bytes is shorter than its magic and version")
        for i in range(len(magic)):
            if b[i] != magic[i]:
                raise file_index_malformed("the object does not begin with `KGFI`")
        var version = Int(b[len(magic)])
        if version != FILE_INDEX_FORMAT_VERSION:
            raise file_index_malformed(
                "format version "
                + String(version)
                + " is not one this build reads ("
                + String(FILE_INDEX_FORMAT_VERSION)
                + ")"
            )
        var hstart: Int
        var length: UInt64
        try:
            var v = pb_read_varint(b, len(magic) + 1)
            length = v.value
            hstart = v.new_pos
        except e:
            raise file_index_malformed("the header length: " + String(e))
        if length > UInt64(len(b) - hstart):
            raise file_index_malformed(
                "a header of " + String(length) + " bytes runs past the end of the object"
            )
        return _decode_parts(b, hstart, hstart + Int(length))


def _check_digest(raw: List[UInt8], number: Int) raises:
    if len(raw) != 32:
        raise file_index_malformed(
            "file index header field " + String(number) + " is a digest of " + String(len(raw)) + " bytes, not 32"
        )


def _decode_parts(b: Span[UInt8, _], hstart: Int, hend: Int) raises -> FileIndexObject:
    comptime M = "file index header"
    var h = b[hstart:hend]
    var blob = List[UInt8]()
    var config = List[UInt8]()
    var set_digest = List[UInt8]()
    var indexer_id = String()
    var indexer_version = String()
    var seen = List[Bool](length=6, fill=False)
    var unknown = List[UInt8]()
    var document = ScipDocument()
    try:
        var pos = 0
        while pos < len(h):
            var f = next_field(h, pos, M)
            pos = f.end
            if f.number == 1 or f.number == 4 or f.number == 5:
                if f.wire_type != PB_WIRE_LEN:
                    raise file_index_malformed(M + " field " + String(f.number) + " is not a LEN field")
                var raw = List[UInt8]()
                for i in range(f.start, f.end):
                    raw.append(h[i])
                if f.number == 1:
                    blob = raw^
                elif f.number == 4:
                    config = raw^
                else:
                    set_digest = raw^
                seen[f.number] = True
            elif f.number == 2:
                indexer_id = read_string(h, f, M)
                seen[2] = True
            elif f.number == 3:
                indexer_version = read_string(h, f, M)
                seen[3] = True
            else:
                keep_raw(h, f, unknown)
        document = ScipDocument.decode(b[hend:])
    except e:
        var text = String(e)
        if text.startswith(FILE_INDEX_MALFORMED):
            raise e^
        raise file_index_malformed(text)
    for n in range(1, 6):
        if not seen[n]:
            raise file_index_malformed(M + " has no field " + String(n))
    _check_digest(blob, 1)
    _check_digest(config, 4)
    _check_digest(set_digest, 5)
    var key = FileIndexKey(
        Sha256Digest(Span(blob)),
        indexer_id^,
        indexer_version^,
        Sha256Digest(Span(config)),
    )
    var obj = FileIndexObject(key^, Sha256Digest(Span(set_digest)), document)
    obj.header_unknown_fields = unknown^
    return obj^
