# =============================================================================
# test_import_resolution_across_files.mojo -- type names across imports.
# =============================================================================
#
#   resolved     a type in another file is an occurrence of the symbol that
#                file defines (the same string in both documents): through a
#                direct import, through an `import public` of an imported
#                file, by full name (`.a.B`), by a name relative to the
#                package (`a.B` from inside `a.x`), and past a first part
#                that is a field.
#   unresolved   each with its file, range, name and reason: a type no file
#                given defines (not found), one defined only in a file the
#                name's file does not see, because nothing imports it or only
#                a non-public import of an import does (not imported), a
#                name that is a field (not a type), and a name whose first
#                part is a nested message that does not hold the rest
#                (protoc does not look further out: not found).
#   imports      an import of a path not given is a missing import, with
#                its range and path (escapes in the string decoded); the
#                files are still indexed; the order the files are given in
#                does not change what resolves; an edition 2024 `import
#                option` makes no type visible.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from kg_scip import SCIP_ROLE_DEFINITION, ScipDocument
from scip_proto import (
    PROTO_UNRESOLVED_NOT_A_TYPE,
    PROTO_UNRESOLVED_NOT_FOUND,
    PROTO_UNRESOLVED_NOT_IMPORTED,
    ProtoIndex,
    ProtoSource,
    index_proto_files,
)

comptime _COMMON = """syntax = "proto3";
package acme.common;
message Money { int64 cents = 1; }
enum Currency { CURRENCY_UNSPECIFIED = 0; }
"""

comptime _REEXPORT = """syntax = "proto3";
package acme.reexport;
import public "a/common.proto";
"""

comptime _HIDDEN = """syntax = "proto3";
package acme.hidden;
message Secret { string s = 1; }
"""

comptime _DEEP = """syntax = "proto3";
package acme.deep;
import "a/hidden.proto";
message Deep { acme.hidden.Secret s = 1; }
"""

comptime _ORDER = """syntax = "proto3";
package acme.order;
import "a/reexport.proto";
import "google/protobuf/timestamp.proto";
import weak "a/deep.proto";

message Order {
  acme.common.Money total = 1;
  .acme.common.Currency currency = 2;
  common.Money tip = 3;
  google.protobuf.Timestamp at = 4;
  acme.hidden.Secret secret = 5;
  Order.total bad = 6;
  Nope nope = 7;
  acme.deep.Deep deep = 8;
  .acme.hidden.Secret secret2 = 9;
  total bad2 = 10;
}

message Pass {
  int32 common = 1;
  common.Money m = 2;
}

message Shadow {
  message acme {}
  acme.common.Money lost = 1;
}
"""


def _sym(path: String) -> String:
    return "scip-proto . . . " + path


def _span(text: String, line: Int, needle: String) raises -> List[Int32]:
    var lines = text.split("\n")
    var col = String(lines[line]).find(needle).or_else(-1)
    assert_true(col >= 0, "no " + needle + " on line " + String(line))
    return [Int32(line), Int32(col), Int32(col + needle.byte_length())]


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


def _sources(reverse: Bool) -> List[ProtoSource]:
    var s: List[ProtoSource] = [
        ProtoSource("a/common.proto", _COMMON),
        ProtoSource("a/reexport.proto", _REEXPORT),
        ProtoSource("a/hidden.proto", _HIDDEN),
        ProtoSource("a/deep.proto", _DEEP),
        ProtoSource("b/order.proto", _ORDER),
    ]
    if reverse:
        s.reverse()
    return s^


def _doc(idx: ProtoIndex, path: String) raises -> ScipDocument:
    for i in range(len(idx.documents)):
        if idx.documents[i].relative_path == path:
            return idx.documents[i].copy()
    raise Error("no document " + path)


def test_types_resolve_through_imports() raises:
    var idx = index_proto_files(_sources(False))
    assert_equal(len(idx.documents), 5)
    var order = _doc(idx, "b/order.proto")
    _assert_ranges(
        _refs(order, _sym("acme/common/Money#")),
        [_span(_ORDER, 7, "acme.common.Money"), _span(_ORDER, 9, "common.Money"), _span(_ORDER, 21, "common.Money")],
    )
    _assert_ranges(_refs(order, _sym("acme/common/Currency#")), [_span(_ORDER, 8, ".acme.common.Currency")])
    _assert_ranges(_refs(order, _sym("acme/deep/Deep#")), [_span(_ORDER, 14, "acme.deep.Deep")])
    var deep = _doc(idx, "a/deep.proto")
    _assert_ranges(_refs(deep, _sym("acme/hidden/Secret#")), [_span(_DEEP, 3, "acme.hidden.Secret")])
    # The symbol a reference names is the one its file defines.
    var hidden = _doc(idx, "a/hidden.proto")
    assert_equal(hidden.occurrences[0].symbol, _sym("acme/hidden/Secret#"))
    assert_equal(hidden.occurrences[0].symbol_roles, SCIP_ROLE_DEFINITION)


def test_unresolved_names_say_why() raises:
    var idx = index_proto_files(_sources(False))
    var want: List[Tuple[Int, String, Int]] = [
        (10, String("google.protobuf.Timestamp"), PROTO_UNRESOLVED_NOT_FOUND),
        (11, String("acme.hidden.Secret"), PROTO_UNRESOLVED_NOT_IMPORTED),
        (12, String("Order.total"), PROTO_UNRESOLVED_NOT_A_TYPE),
        (13, String("Nope"), PROTO_UNRESOLVED_NOT_FOUND),
        (15, String(".acme.hidden.Secret"), PROTO_UNRESOLVED_NOT_IMPORTED),
        (16, String("total"), PROTO_UNRESOLVED_NOT_A_TYPE),
        (26, String("acme.common.Money"), PROTO_UNRESOLVED_NOT_FOUND),
    ]
    assert_equal(len(idx.unresolved), len(want))
    for i in range(len(want)):
        ref u = idx.unresolved[i]
        assert_equal(u.path, "b/order.proto")
        assert_equal(u.name, want[i][1])
        assert_equal(u.range, _span(_ORDER, want[i][0], want[i][1]))
        assert_equal(u.reason, want[i][2])
    # An unresolved name is no occurrence.
    var order = _doc(idx, "b/order.proto")
    for i in range(len(order.occurrences)):
        assert_true(order.occurrences[i].symbol.byte_length() > 0)


def test_a_missing_import_is_listed_and_the_rest_indexed() raises:
    var idx = index_proto_files(_sources(False))
    assert_equal(len(idx.missing_imports), 1)
    ref m = idx.missing_imports[0]
    assert_equal(m.path, "b/order.proto")
    assert_equal(m.import_path, "google/protobuf/timestamp.proto")
    assert_equal(m.range, _span(_ORDER, 3, '"google/protobuf/timestamp.proto"'))
    var escaped: List[ProtoSource] = [ProtoSource("e.proto", 'import "we\\"ird\\\\.proto";\nimport \'keep\\n.proto\';\n')]
    var e = index_proto_files(escaped)
    assert_equal(len(e.missing_imports), 2)
    assert_equal(e.missing_imports[0].import_path, 'we"ird\\.proto')
    assert_equal(e.missing_imports[1].import_path, "keep\\n.proto")


def test_the_order_of_the_files_changes_nothing() raises:
    var a = index_proto_files(_sources(False))
    var b = index_proto_files(_sources(True))
    assert_equal(len(a.documents), len(b.documents))
    for i in range(len(a.documents)):
        var j = len(b.documents) - 1 - i
        assert_equal(a.documents[i].encode(), b.documents[j].encode())
    assert_equal(len(a.unresolved), len(b.unresolved))
    for i in range(len(a.unresolved)):
        assert_equal(a.unresolved[i].name, b.unresolved[i].name)
        assert_equal(a.unresolved[i].reason, b.unresolved[i].reason)


def test_a_file_without_imports_sees_only_itself() raises:
    var sources: List[ProtoSource] = [
        ProtoSource("x.proto", "package x;\nmessage X {}\n"),
        ProtoSource("y.proto", "package y;\nmessage Y { x.X a = 1; X b = 2; }\n"),
    ]
    var idx = index_proto_files(sources)
    assert_equal(len(idx.unresolved), 2)
    assert_equal(idx.unresolved[0].reason, PROTO_UNRESOLVED_NOT_IMPORTED)
    assert_equal(idx.unresolved[1].reason, PROTO_UNRESOLVED_NOT_FOUND)


def test_an_option_import_makes_no_type_visible() raises:
    var sources: List[ProtoSource] = [
        ProtoSource("opts.proto", "package opts;\nmessage Flag {}\n"),
        ProtoSource("u.proto", 'edition = "2024";\npackage u;\nimport option "opts.proto";\nmessage U { opts.Flag f = 1; }\n'),
    ]
    var idx = index_proto_files(sources)
    assert_equal(len(idx.missing_imports), 0)
    assert_equal(len(idx.unresolved), 1)
    assert_equal(idx.unresolved[0].name, "opts.Flag")
    assert_equal(idx.unresolved[0].reason, PROTO_UNRESOLVED_NOT_IMPORTED)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
