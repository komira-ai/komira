# =============================================================================
# test_message_field_and_enum_symbols.mojo -- the definitions of one file.
# =============================================================================
#
#   symbols     every message, nested message, field (plain, repeated, map,
#               oneof), enum and enum value is a symbol with its kind and
#               display name, in the order it starts, and nothing else is.
#   ranges      a definition's occurrence is its name; its enclosing range
#               runs from its first token (label, type or keyword) to its
#               `;` or `}`, across lines when it spans them.
#   types       a field's type is an occurrence of the definition it names,
#               resolved from the inside out (a nested enum shadows a
#               top-level one of the same name), and a type_definition
#               relationship of the field; a scalar is neither.
#   group       a proto2 group is the message it declares.
#   editions    edition 2024's `export` and `local` before a message or an
#               enum are read past, and a type of either name stays a type.
#   bom         a byte order mark at the start is no token and no column.
#   twice       a name a file defines twice has two definition occurrences
#               and one symbol information.
#   comments    a definition's documentation is the `//` lines just above
#               it; a comment after code, one a blank line or a block comment
#               separates, and an empty file are no one's.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from kg_scip import SCIP_ROLE_DEFINITION, ScipDocument, ScipOccurrence, ScipSymbolInformation
from scip_proto import (
    SCIP_PROTO_LANGUAGE,
    SCIP_PROTO_POSITION_ENCODING,
    ProtoIndex,
    ProtoSource,
    index_proto_files,
)

comptime _ITEM = """syntax = "proto3";
package shop.v1;

// An item for sale.
// Priced in cents.
message Item {
  string name = 1;
  Kind kind = 2;
  repeated Item.Part parts = 3;
  map<string, Kind> by_region = 4;
  oneof price {
    int64 cents = 5;
    Money money = 6;
  }
  message Part {
    Kind kind = 1;
  }
  // The kind of an item.
  enum Kind {
    KIND_UNSPECIFIED = 0;
    KIND_BOOK = 1;
  }
}

message Money { Kind kind = 1; }
enum Kind { KIND_NONE = 0; }
"""


def _index(path: String, text: String) raises -> ProtoIndex:
    var sources = List[ProtoSource]()
    sources.append(ProtoSource(path, text))
    return index_proto_files(sources)


def _sym(path: String) -> String:
    return "scip-proto . . . " + path


def _span(text: String, line: Int, needle: String) raises -> List[Int32]:
    """[line, col, col + len] of the first `needle` on `line` of `text`."""
    var lines = text.split("\n")
    var col = String(lines[line]).find(needle).or_else(-1)
    assert_true(col >= 0, "no " + needle + " on line " + String(line))
    return [Int32(line), Int32(col), Int32(col + needle.byte_length())]


def _def(doc: ScipDocument, symbol: String) raises -> ScipOccurrence:
    for i in range(len(doc.occurrences)):
        if doc.occurrences[i].symbol == symbol and doc.occurrences[i].symbol_roles == SCIP_ROLE_DEFINITION:
            return doc.occurrences[i].copy()
    raise Error("no definition of " + symbol)


def _refs(doc: ScipDocument, symbol: String) -> List[List[Int32]]:
    var out = List[List[Int32]]()
    for i in range(len(doc.occurrences)):
        if doc.occurrences[i].symbol == symbol and doc.occurrences[i].symbol_roles == 0:
            out.append(doc.occurrences[i].range.copy())
    return out^


def _assert_ranges(got: List[List[Int32]], want: List[List[Int32]]) raises:
    assert_equal(len(got), len(want))
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def _info(doc: ScipDocument, symbol: String) raises -> ScipSymbolInformation:
    for i in range(len(doc.symbols)):
        if doc.symbols[i].symbol == symbol:
            return doc.symbols[i].copy()
    raise Error("no symbol information for " + symbol)


def test_every_definition_is_a_symbol_in_order() raises:
    var idx = _index("shop/v1/item.proto", _ITEM)
    assert_equal(len(idx.documents), 1)
    ref doc = idx.documents[0]
    assert_equal(doc.relative_path, "shop/v1/item.proto")
    assert_equal(doc.language, SCIP_PROTO_LANGUAGE)
    assert_equal(doc.position_encoding, SCIP_PROTO_POSITION_ENCODING)
    var want: List[Tuple[String, Int32, String]] = [
        (_sym("shop/v1/Item#"), Int32(28), String("Item")),
        (_sym("shop/v1/Item#name."), Int32(15), String("name")),
        (_sym("shop/v1/Item#kind."), Int32(15), String("kind")),
        (_sym("shop/v1/Item#parts."), Int32(15), String("parts")),
        (_sym("shop/v1/Item#by_region."), Int32(15), String("by_region")),
        (_sym("shop/v1/Item#cents."), Int32(15), String("cents")),
        (_sym("shop/v1/Item#money."), Int32(15), String("money")),
        (_sym("shop/v1/Item#Part#"), Int32(28), String("Part")),
        (_sym("shop/v1/Item#Part#kind."), Int32(15), String("kind")),
        (_sym("shop/v1/Item#Kind#"), Int32(11), String("Kind")),
        (_sym("shop/v1/Item#Kind#KIND_UNSPECIFIED."), Int32(12), String("KIND_UNSPECIFIED")),
        (_sym("shop/v1/Item#Kind#KIND_BOOK."), Int32(12), String("KIND_BOOK")),
        (_sym("shop/v1/Money#"), Int32(28), String("Money")),
        (_sym("shop/v1/Money#kind."), Int32(15), String("kind")),
        (_sym("shop/v1/Kind#"), Int32(11), String("Kind")),
        (_sym("shop/v1/Kind#KIND_NONE."), Int32(12), String("KIND_NONE")),
    ]
    assert_equal(len(doc.symbols), len(want))
    for i in range(len(want)):
        assert_equal(doc.symbols[i].symbol, want[i][0])
        assert_equal(doc.symbols[i].kind, want[i][1])
        assert_equal(doc.symbols[i].display_name, want[i][2])
        # Each definition's occurrence comes first, in the same order.
        assert_equal(doc.occurrences[i].symbol, want[i][0])
        assert_equal(doc.occurrences[i].symbol_roles, SCIP_ROLE_DEFINITION)
    # Definitions, then the six resolved type names; `string` and `int64`
    # are scalars and occur nowhere.
    assert_equal(len(doc.occurrences), len(want) + 6)
    assert_equal(len(idx.unresolved), 0)
    assert_equal(len(idx.missing_imports), 0)


def test_definition_and_enclosing_ranges() raises:
    var idx = _index("shop/v1/item.proto", _ITEM)
    ref doc = idx.documents[0]
    var item = _def(doc, _sym("shop/v1/Item#"))
    assert_equal(item.range, _span(_ITEM, 5, "Item"))
    assert_equal(item.enclosing_range, [Int32(5), 0, 22, 1])
    var name = _def(doc, _sym("shop/v1/Item#name."))
    assert_equal(name.range, _span(_ITEM, 6, "name"))
    assert_equal(name.enclosing_range, _span(_ITEM, 6, "string name = 1;"))
    var parts = _def(doc, _sym("shop/v1/Item#parts."))
    assert_equal(parts.enclosing_range, _span(_ITEM, 8, "repeated Item.Part parts = 3;"))
    var by_region = _def(doc, _sym("shop/v1/Item#by_region."))
    assert_equal(by_region.range, _span(_ITEM, 9, "by_region"))
    assert_equal(by_region.enclosing_range, _span(_ITEM, 9, "map<string, Kind> by_region = 4;"))
    var cents = _def(doc, _sym("shop/v1/Item#cents."))
    assert_equal(cents.enclosing_range, _span(_ITEM, 11, "int64 cents = 5;"))
    var part = _def(doc, _sym("shop/v1/Item#Part#"))
    assert_equal(part.range, _span(_ITEM, 14, "Part"))
    assert_equal(part.enclosing_range, [Int32(14), 2, 16, 3])
    var kind = _def(doc, _sym("shop/v1/Item#Kind#"))
    assert_equal(kind.range, _span(_ITEM, 18, "Kind"))
    assert_equal(kind.enclosing_range, [Int32(18), 2, 21, 3])
    var book = _def(doc, _sym("shop/v1/Item#Kind#KIND_BOOK."))
    assert_equal(book.range, _span(_ITEM, 20, "KIND_BOOK"))
    assert_equal(book.enclosing_range, _span(_ITEM, 20, "KIND_BOOK = 1;"))
    var money = _def(doc, _sym("shop/v1/Money#"))
    assert_equal(money.enclosing_range, _span(_ITEM, 24, "message Money { Kind kind = 1; }"))
    var none = _def(doc, _sym("shop/v1/Kind#KIND_NONE."))
    assert_equal(none.enclosing_range, _span(_ITEM, 25, "KIND_NONE = 0;"))


def test_field_types_resolve_from_the_inside_out() raises:
    var idx = _index("shop/v1/item.proto", _ITEM)
    ref doc = idx.documents[0]
    # Inside Item, `Kind` is the nested enum, not the top-level one.
    var nested_kind = _refs(doc, _sym("shop/v1/Item#Kind#"))
    assert_equal(len(nested_kind), 3)
    assert_equal(nested_kind[0], _span(_ITEM, 7, "Kind"))
    assert_equal(nested_kind[1], _span(_ITEM, 9, "Kind"))
    assert_equal(nested_kind[2], _span(_ITEM, 15, "Kind"))
    # `Item.Part`: the first part is the enclosing message.
    _assert_ranges(_refs(doc, _sym("shop/v1/Item#Part#")), [_span(_ITEM, 8, "Item.Part")])
    _assert_ranges(_refs(doc, _sym("shop/v1/Money#")), [_span(_ITEM, 12, "Money")])
    # Outside Item, `Kind` is the top-level enum.
    _assert_ranges(_refs(doc, _sym("shop/v1/Kind#")), [_span(_ITEM, 24, "Kind")])

    var kind = _info(doc, _sym("shop/v1/Item#kind."))
    assert_equal(len(kind.relationships), 1)
    assert_equal(kind.relationships[0].symbol, _sym("shop/v1/Item#Kind#"))
    assert_true(kind.relationships[0].is_type_definition)
    assert_false(kind.relationships[0].is_reference)
    var by_region = _info(doc, _sym("shop/v1/Item#by_region."))
    assert_equal(len(by_region.relationships), 1)
    assert_equal(by_region.relationships[0].symbol, _sym("shop/v1/Item#Kind#"))
    assert_equal(len(_info(doc, _sym("shop/v1/Item#name.")).relationships), 0)
    assert_equal(len(_info(doc, _sym("shop/v1/Item#Kind#")).relationships), 0)


def test_a_map_naming_one_type_twice_relates_to_it_once() raises:
    var text = "package m;\nmessage V {}\nmessage W { map<V, V> both = 1; }\n"
    var idx = _index("m.proto", text)
    ref doc = idx.documents[0]
    assert_equal(len(_refs(doc, _sym("m/V#"))), 2)
    var both = _info(doc, _sym("m/W#both."))
    assert_equal(len(both.relationships), 1)
    assert_equal(both.relationships[0].symbol, _sym("m/V#"))


def test_a_proto2_group_is_the_message_it_declares() raises:
    var text = """syntax = "proto2";
package p2;
message Search {
  repeated group Result = 1 {
    required string url = 2;
  }
  optional Result best = 3;
  oneof pick {
    group Choice = 4 [deprecated = true] { optional int32 n = 5; }
  }
}
"""
    var idx = _index("p2/search.proto", text)
    ref doc = idx.documents[0]
    var want: List[String] = [
        _sym("p2/Search#"),
        _sym("p2/Search#Result#"),
        _sym("p2/Search#Result#url."),
        _sym("p2/Search#best."),
        _sym("p2/Search#Choice#"),
        _sym("p2/Search#Choice#n."),
    ]
    assert_equal(len(doc.symbols), len(want))
    for i in range(len(want)):
        assert_equal(doc.symbols[i].symbol, want[i])
    var result = _def(doc, _sym("p2/Search#Result#"))
    assert_equal(result.range, _span(text, 3, "Result"))
    assert_equal(result.enclosing_range, [Int32(3), 2, 5, 3])
    _assert_ranges(_refs(doc, _sym("p2/Search#Result#")), [_span(text, 6, "Result")])


def test_leading_comments_are_documentation() raises:
    var text = "// detached\n\n// attached\r\n//tight\nmessage A {} // trailing\n/* block */\nmessage B {}\n// one\n/* two */\nmessage C {}\nmessage D { // after code\n  int32 x = 1;\n}\n"
    var idx = _index("c.proto", text)
    ref doc = idx.documents[0]
    var a = _info(doc, _sym("A#"))
    assert_equal(a.documentation, ["attached\ntight"])
    assert_equal(len(_info(doc, _sym("B#")).documentation), 0)
    assert_equal(len(_info(doc, _sym("C#")).documentation), 0)
    assert_equal(len(_info(doc, _sym("D#x.")).documentation), 0)


def test_a_name_defined_twice_is_one_symbol() raises:
    var idx = _index("twice.proto", "message A {}\nmessage A { A a = 1; }\n")
    ref doc = idx.documents[0]
    assert_equal(len(doc.symbols), 2)
    assert_equal(doc.symbols[0].symbol, _sym("A#"))
    assert_equal(doc.symbols[1].symbol, _sym("A#a."))
    assert_equal(doc.occurrences[0].range, [Int32(0), 8, 9])
    assert_equal(doc.occurrences[1].range, [Int32(1), 8, 9])
    assert_equal(doc.occurrences[1].symbol, _sym("A#"))


def test_edition_2024_visibility_words_are_read_past() raises:
    var text = 'edition = "2024";\npackage v;\nexport message A {\n  local enum E { E_ZERO = 0; }\n  local enum = 1;\n  export x = 2;\n}\nlocal message local {}\nmessage export {}\n'
    var idx = _index("v.proto", text)
    ref doc = idx.documents[0]
    var want: List[String] = [
        _sym("v/A#"),
        _sym("v/A#E#"),
        _sym("v/A#E#E_ZERO."),
        _sym("v/A#enum."),
        _sym("v/A#x."),
        _sym("v/local#"),
        _sym("v/export#"),
    ]
    assert_equal(len(doc.symbols), len(want))
    for i in range(len(want)):
        assert_equal(doc.symbols[i].symbol, want[i])
    assert_equal(_def(doc, _sym("v/A#")).enclosing_range, [Int32(2), 7, 6, 1])
    # `local enum = 1;` is a field of type `local`; `export x` one of type `export`.
    _assert_ranges(_refs(doc, _sym("v/local#")), [_span(text, 4, "local")])
    _assert_ranges(_refs(doc, _sym("v/export#")), [_span(text, 5, "export")])


def test_a_byte_order_mark_is_not_text() raises:
    var bytes: List[UInt8] = [0xEF, 0xBB, 0xBF]
    bytes.extend(String("message B {}\n").as_bytes())
    var idx = _index("bom.proto", String(unsafe_from_utf8=Span(bytes)))
    ref doc = idx.documents[0]
    assert_equal(doc.symbols[0].symbol, _sym("B#"))
    assert_equal(doc.occurrences[0].range, [Int32(0), 8, 9])


def test_an_empty_file_is_an_empty_document() raises:
    var idx = _index("empty.proto", "")
    assert_equal(len(idx.documents), 1)
    assert_equal(idx.documents[0].relative_path, "empty.proto")
    assert_equal(len(idx.documents[0].occurrences), 0)
    assert_equal(len(idx.documents[0].symbols), 0)
    var only_comments = _index("c.proto", "// nothing\n/* here */\n")
    assert_equal(len(only_comments.documents[0].symbols), 0)


def test_no_package_puts_symbols_at_the_root() raises:
    var idx = _index("root.proto", "message R { R next = 1; }")
    ref doc = idx.documents[0]
    assert_equal(doc.symbols[0].symbol, "scip-proto . . . R#")
    _assert_ranges(_refs(doc, "scip-proto . . . R#"), [[Int32(0), 12, 13]])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
