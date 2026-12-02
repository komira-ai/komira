# =============================================================================
# test_file_index_object.mojo -- the stored file index: a header, then one
#   SCIP document, in one canonical encoding.
# =============================================================================
#
#   two hosts   the object's bytes and digest equal the goldens an encoder and
#               a SHA-256 apart from this package give for it, so any host
#               that runs this test writes those bytes; and the same index
#               built with its occurrences, symbols and relationships listed
#               in another order encodes to the same bytes.
#   roundtrip   an object decodes to its key, indexer set digest and document,
#               and encodes again to the same bytes.
#   order       occurrences sort by range (a negative position first, a
#               shorter range before one it is a prefix of), then symbol, then
#               roles; symbols by id, then by their encoding; relationships by
#               symbol; duplicates are kept.
#   unknown     a header field this package does not know is kept and written
#               back.
#   refusals    a short object, a wrong magic or version, a header length cut
#               off or past the end, a missing, mistyped or malformed header
#               field, an empty indexer id and a malformed document are each
#               refused by name; every prefix of an object is refused or
#               decodes, never anything else.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from kg_fileindex import (
    FILE_INDEX_FORMAT_VERSION,
    FILE_INDEX_MALFORMED,
    FileIndexKey,
    FileIndexObject,
    IndexerRef,
    Sha256Digest,
    canonicalize_document,
    indexer_set_digest,
)
from kg_scip import (
    SCIP_ROLE_DEFINITION,
    SCIP_ROLE_READ_ACCESS,
    ScipDocument,
    ScipOccurrence,
    ScipRelationship,
    ScipSymbolInformation,
)
from protobuf import pb_write_bytes_field, pb_write_string_field, pb_write_varint, pb_write_varint_field

comptime _POINT = "scip-mojo . . . app/Point#"
comptime _SHAPE = "scip-mojo . . . app/Shape#"

comptime _OBJECT = (
    "4b47464901780a202c5f2daa2ded809526323d642330ad096e59d3fbaad1bbbfe2c8f93a1cfa0e1d12"
    "09736369702d6d6f6a6f1a05302e332e3022205892e590c3bfc9d5f92e07a16bc0a9c6943ebba5d21f"
    "5e2e56daf0158732bcf12a20a9c4f8cf396107792594dbddc451c0da1b59acc83a3bbce7b2e7f49813"
    "3ee85b0a0e6170702f706f696e742e6d6f6a6f12290a0300070c121a736369702d6d6f6a6f202e202e"
    "202e206170702f506f696e742318013a040000030112100a0302040912076c6f63616c203018081a4f"
    "0a1a736369702d6d6f6a6f202e202e202e206170702f506f696e74231a084120706f696e742e221e0a"
    "1a736369702d6d6f6a6f202e202e202e206170702f536861706523180128313205506f696e7422046d"
    "6f6a6f3001"
)
comptime _OBJECT_DIGEST = "d54024d098a81b4131d668def1d8aecc826c40981254faa5b2bedf0729398618"


def _bytes_of(s: String) -> List[UInt8]:
    var b = s.as_bytes()
    var out = List[UInt8]()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _digest_of(s: String) -> Sha256Digest:
    var b = _bytes_of(s)
    return Sha256Digest.of(Span(b))


def _digit(v: Int) -> String:
    return chr(v + 48) if v < 10 else chr(v + 87)


def _hex(b: List[UInt8]) -> String:
    var out = String()
    for i in range(len(b)):
        var v = Int(b[i])
        out += _digit(v >> 4)
        out += _digit(v & 15)
    return out^


def _key() raises -> FileIndexKey:
    return FileIndexKey(_digest_of("struct Point:\n"), "scip-mojo", "0.3.0", _digest_of("[mojo]\n"))


def _indexers() raises -> Sha256Digest:
    var set = List[IndexerRef]()
    set.append(IndexerRef("scip-python", "0.6.0"))
    set.append(IndexerRef("scip-mojo", "0.3.0"))
    return indexer_set_digest(set)


def _definition() -> ScipOccurrence:
    var o = ScipOccurrence([Int32(0), 7, 12], _POINT, SCIP_ROLE_DEFINITION)
    o.enclosing_range = [Int32(0), 0, 3, 1]
    return o^


def _point_info() -> ScipSymbolInformation:
    var s = ScipSymbolInformation(_POINT, 49, "Point")
    s.documentation.append("A point.")
    s.relationships.append(ScipRelationship(_SHAPE, is_implementation=True))
    return s^


def _document(flipped: Bool) -> ScipDocument:
    var d = ScipDocument("app/point.mojo", "mojo")
    d.position_encoding = 1
    var read = ScipOccurrence([Int32(2), 4, 9], "local 0", SCIP_ROLE_READ_ACCESS)
    if flipped:
        d.occurrences.append(read^)
        d.occurrences.append(_definition())
    else:
        d.occurrences.append(_definition())
        d.occurrences.append(read^)
    d.symbols.append(_point_info())
    return d^


def test_equal_bytes_on_two_hosts() raises:
    var first = FileIndexObject(_key(), _indexers(), _document(False))
    assert_equal(_hex(first.encode()), _OBJECT)
    assert_equal(first.digest().hex(), _OBJECT_DIGEST)
    # Built again from scratch, the occurrences listed the other way round.
    var second = FileIndexObject(_key(), _indexers(), _document(True))
    assert_equal(_hex(second.encode()), _OBJECT)
    assert_true(second.digest() == first.digest())


def test_a_file_index_round_trips() raises:
    var bytes = FileIndexObject(_key(), _indexers(), _document(True)).encode()
    var o = FileIndexObject.decode(Span(bytes))
    assert_equal(o.key.blob_digest.hex(), _key().blob_digest.hex())
    assert_equal(o.key.indexer_id, "scip-mojo")
    assert_equal(o.key.indexer_version, "0.3.0")
    assert_equal(o.key.language_config_digest.hex(), _key().language_config_digest.hex())
    assert_true(o.indexer_set_digest == _indexers())
    assert_equal(o.document.relative_path, "app/point.mojo")
    assert_equal(len(o.document.occurrences), 2)
    assert_equal(o.document.occurrences[0].symbol, _POINT)
    assert_equal(len(o.header_unknown_fields), 0)
    assert_equal(_hex(o.encode()), _hex(bytes))
    assert_equal(FILE_INDEX_FORMAT_VERSION, 1)


def _occ(var r: List[Int32], symbol: String, roles: Int32 = 0) -> ScipOccurrence:
    return ScipOccurrence(r^, symbol, roles)


def test_the_canonical_order() raises:
    var d = ScipDocument("f", "x")
    d.occurrences.append(_occ([Int32(2), 0, 1], "b"))
    d.occurrences.append(_occ([Int32(0), 5, 6], "z"))
    d.occurrences.append(_occ([Int32(0), 5, 6, 1], "a"))
    d.occurrences.append(_occ([Int32(-1), 0, 0], "q"))
    d.occurrences.append(_occ([Int32(0), 5, 6], "y", 1))
    d.occurrences.append(_occ([Int32(0), 5, 6], "y"))
    d.occurrences.append(_occ([Int32(0), 5, 6], "y"))
    var b = ScipSymbolInformation("b")
    b.relationships.append(ScipRelationship("c"))
    b.relationships.append(ScipRelationship("a", is_reference=True))
    b.relationships.append(ScipRelationship("a"))
    b.relationships.append(ScipRelationship("b"))
    d.symbols.append(b^)
    d.symbols.append(ScipSymbolInformation("a", 0, "z"))
    d.symbols.append(ScipSymbolInformation("a"))
    var c = canonicalize_document(d)
    var symbols = List[String]()
    var roles = List[Int32]()
    for i in range(len(c.occurrences)):
        symbols.append(c.occurrences[i].symbol)
        roles.append(c.occurrences[i].symbol_roles)
    assert_equal(symbols, ["q", "y", "y", "y", "z", "a", "b"])
    assert_equal(roles, [Int32(0), 0, 0, 1, 0, 0, 0])
    assert_equal(c.symbols[0].symbol, "a")
    assert_equal(c.symbols[0].display_name, "")
    assert_equal(c.symbols[1].symbol, "a")
    assert_equal(c.symbols[1].display_name, "z")
    assert_equal(c.symbols[2].symbol, "b")
    ref rels = c.symbols[2].relationships
    assert_equal(len(rels), 4)
    assert_equal(rels[0].symbol, "a")
    assert_true(not rels[0].is_reference)
    assert_equal(rels[1].symbol, "a")
    assert_true(rels[1].is_reference)
    assert_equal(rels[2].symbol, "b")
    assert_equal(rels[3].symbol, "c")
    # Sorting a sorted document changes nothing.
    var again = canonicalize_document(c)
    assert_equal(_hex(again.encode()), _hex(c.encode()))


def test_the_later_sort_keys_and_what_does_not_move() raises:
    var d = ScipDocument("f", "x")
    var wide = _occ([Int32(0), 0, 1], "s")
    wide.enclosing_range = [Int32(1)]
    var narrow = _occ([Int32(0), 0, 1], "s")
    narrow.enclosing_range = [Int32(-1)]
    d.occurrences.append(wide^)
    d.occurrences.append(narrow^)
    d.occurrences.append(_occ([Int32(0), 0, 1], "s", 0))
    d.occurrences.append(_occ([Int32(0), 0, 1], "s", -1))
    var s = ScipSymbolInformation("s")
    s.documentation = ["z", "a"]
    s.unknown_fields = [0x48, 0x01]
    d.symbols.append(s^)
    var c = canonicalize_document(d)
    # roles -1 before 0; then, at equal roles, no enclosing range before -1
    # before 1.
    assert_equal(c.occurrences[0].symbol_roles, -1)
    assert_equal(len(c.occurrences[1].enclosing_range), 0)
    assert_equal(c.occurrences[2].enclosing_range, [Int32(-1)])
    assert_equal(c.occurrences[3].enclosing_range, [Int32(1)])
    assert_equal(c.symbols[0].documentation, ["z", "a"])
    assert_equal(c.symbols[0].unknown_fields, [UInt8(0x48), 0x01])
    # The input is left as it was.
    assert_equal(d.occurrences[0].enclosing_range, [Int32(1)])
    assert_equal(d.occurrences[3].symbol_roles, -1)
    # An empty document, and one of each, are their own canonical form.
    assert_equal(len(canonicalize_document(ScipDocument()).encode()), 0)
    var one = ScipDocument("f", "x")
    one.occurrences.append(_occ([Int32(1)], "a"))
    assert_equal(_hex(canonicalize_document(one).encode()), _hex(one.encode()))


def test_a_symbol_id_holding_a_nul_sorts_by_its_bytes() raises:
    var d = ScipDocument("f", "x")
    d.symbols.append(ScipSymbolInformation("a\x00b"))
    d.symbols.append(ScipSymbolInformation("a"))
    d.symbols.append(ScipSymbolInformation("a\x00"))
    var c = canonicalize_document(d)
    assert_equal(c.symbols[0].symbol, "a")
    assert_equal(c.symbols[1].symbol, "a\x00")
    assert_equal(c.symbols[2].symbol, "a\x00b")


def _header(skip: Int, varint_field: Int = 0) -> List[UInt8]:
    """A header with every field but `skip`, field `varint_field` (1, 4 or 5)
    written as a varint instead of its digest."""
    var blob = _digest_of("struct Point:\n").bytes()
    var config = _digest_of("[mojo]\n").bytes()
    var out = List[UInt8]()
    for n in range(1, 6):
        if n == skip:
            continue
        if n == varint_field:
            pb_write_varint_field(out, n, 1)
        elif n == 1:
            pb_write_bytes_field(out, 1, Span(blob))
        elif n == 2:
            pb_write_string_field(out, 2, "scip-mojo")
        elif n == 3:
            pb_write_string_field(out, 3, "0.3.0")
        else:
            pb_write_bytes_field(out, n, Span(config))
    return out^


def _golden_header() raises -> List[UInt8]:
    """The header of the golden object, written field by field."""
    var out = _key().encode()
    var set_digest = _indexers().bytes()
    pb_write_bytes_field(out, 5, Span(set_digest))
    return out^


def _object(header: List[UInt8], document: List[UInt8], version: Int = 1) -> List[UInt8]:
    var out = _bytes_of("KGFI")
    out.append(UInt8(version))
    pb_write_varint(out, UInt64(len(header)))
    for i in range(len(header)):
        out.append(header[i])
    for i in range(len(document)):
        out.append(document[i])
    return out^


def _error(bytes: List[UInt8]) -> String:
    try:
        _ = FileIndexObject.decode(Span(bytes))
    except e:
        return String(e)
    return "accepted"


def test_a_header_field_it_does_not_know_is_kept() raises:
    var header = _header(0)
    pb_write_varint_field(header, 9, 300)
    var bytes = _object(header, List[UInt8]())
    var o = FileIndexObject.decode(Span(bytes))
    assert_equal(_hex(o.header_unknown_fields), "48ac02")
    assert_equal(_hex(o.encode()), _hex(bytes))


def test_a_decode_puts_the_document_in_the_canonical_order() raises:
    # Written by hand with the occurrences out of order, as no encode writes.
    var unsorted = _document(True).encode()
    var bytes = _object(_golden_header(), unsorted)
    var o = FileIndexObject.decode(Span(bytes))
    assert_equal(o.document.occurrences[0].symbol, _POINT)
    assert_equal(_hex(o.encode()), _OBJECT)


def test_a_header_field_between_known_ones_is_written_after_them() raises:
    var key = _key().encode()
    var set_digest = _indexers().bytes()
    var header = List[UInt8]()
    pb_write_varint_field(header, 9, 300)
    for i in range(len(key)):
        header.append(key[i])
    pb_write_bytes_field(header, 5, Span(set_digest))
    var o = FileIndexObject.decode(Span(_object(header, List[UInt8]())))
    assert_equal(_hex(o.header_unknown_fields), "48ac02")
    var expected = _golden_header()
    pb_write_varint_field(expected, 9, 300)
    assert_equal(_hex(o.encode()), _hex(_object(expected, List[UInt8]())))


def test_the_last_value_of_a_header_field_wins() raises:
    var header = _header(0)
    pb_write_string_field(header, 2, "scip-mojo-next")
    var o = FileIndexObject.decode(Span(_object(header, List[UInt8]())))
    assert_equal(o.key.indexer_id, "scip-mojo-next")


def test_the_object_refusals() raises:
    var empty = List[UInt8]()
    assert_equal(_error(_object(_header(0), empty)), "accepted")
    assert_equal(
        _error(_bytes_of("KGF")),
        "FileIndexError.MALFORMED: an object of 3 bytes is shorter than its magic and version",
    )
    var wrong = _object(_header(0), empty)
    wrong[3] = 0x58
    assert_equal(_error(wrong), "FileIndexError.MALFORMED: the object does not begin with `KGFI`")
    assert_equal(
        _error(_object(_header(0), empty, 2)),
        "FileIndexError.MALFORMED: format version 2 is not one this build reads (1)",
    )
    var no_length = _bytes_of("KGFI")
    no_length.append(1)
    assert_equal(
        _error(no_length),
        "FileIndexError.MALFORMED: the header length: ProtobufError.MALFORMED: varint runs past buffer end",
    )
    var past = _bytes_of("KGFI")
    past.append(1)
    past.append(5)
    past.append(0)
    assert_equal(_error(past), "FileIndexError.MALFORMED: a header of 5 bytes runs past the end of the object")
    for n in range(1, 6):
        assert_equal(
            _error(_object(_header(n), empty)),
            "FileIndexError.MALFORMED: file index header has no field " + String(n),
        )
    for n in [1, 4, 5]:
        assert_equal(
            _error(_object(_header(0, varint_field=n), empty)),
            "FileIndexError.MALFORMED: file index header field " + String(n) + " is not a LEN field",
        )
        var short_digest = _header(n)
        var raw31 = List[UInt8](length=31, fill=0)
        pb_write_bytes_field(short_digest, n, Span(raw31))
        assert_equal(
            _error(_object(short_digest, empty)),
            "FileIndexError.MALFORMED: file index header field " + String(n) + " is a digest of 31 bytes, not 32",
        )
    var bad_id = _header(2)
    var not_utf8: List[UInt8] = [0xFF]
    pb_write_bytes_field(bad_id, 2, Span(not_utf8))
    assert_equal(
        _error(_object(bad_id, empty)),
        "FileIndexError.MALFORMED: ScipError.MALFORMED: file index header field 2 is not well-formed UTF-8",
    )
    var empty_id = _header(2)
    pb_write_string_field(empty_id, 2, "")
    assert_equal(_error(_object(empty_id, empty)), "FileIndexError.MALFORMED: the indexer id is empty")
    var empty_version = _header(3)
    pb_write_string_field(empty_version, 3, "")
    assert_equal(_error(_object(empty_version, empty)), "FileIndexError.MALFORMED: the indexer version is empty")
    var zero_tag: List[UInt8] = [0x00]
    assert_equal(
        _error(_object(zero_tag, empty)),
        "FileIndexError.MALFORMED: ScipError.MALFORMED: file index header: field number 0 at byte 0 is not a"
        " field number",
    )
    var bad_doc: List[UInt8] = [0x12, 0x05]
    assert_equal(
        _error(_object(_header(0), bad_doc)),
        "FileIndexError.MALFORMED: ScipError.MALFORMED: Document field 2: a length of 5 runs past the end of its"
        " message",
    )


def test_every_prefix_is_refused_or_decodes() raises:
    var full = FileIndexObject(_key(), _indexers(), _document(False)).encode()
    for n in range(len(full)):
        var cut = List[UInt8](capacity=n)
        for i in range(n):
            cut.append(full[i])
        var e = _error(cut)
        if e != "accepted":
            assert_true(e.startswith(FILE_INDEX_MALFORMED + ": "), "a cut to " + String(n) + " bytes: " + e)
    var last = List[UInt8](capacity=len(full) - 1)
    for i in range(len(full) - 1):
        last.append(full[i])
    assert_true(_error(last).startswith("FileIndexError.MALFORMED: ScipError.MALFORMED: Document field 6"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
