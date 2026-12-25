# =============================================================================
# test_service_method_symbols.mojo -- services, methods and `extend` blocks.
# =============================================================================
#
#   symbols    a service is a type of kind Interface and each method a
#              method of kind Method under it, with its leading comment.
#   ranges     a method's enclosing range runs from `rpc` to its `;`, or to
#              the `}` of its option block across lines.
#   types      a method's request and response are occurrences of the
#              messages they name, streaming or not, by short or full name;
#              a message named `stream` is a request type when nothing
#              follows the word. Methods hold no relationships.
#   extend     an `extend` block's extendee is a type name and its fields
#              are fields of the block's scope (the package, or the message
#              the block is in); the extendee of a file not given is
#              unresolved, and its import missing.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from kg_scip import SCIP_ROLE_DEFINITION, ScipDocument, ScipOccurrence, ScipSymbolInformation
from scip_proto import (
    PROTO_UNRESOLVED_NOT_FOUND,
    ProtoIndex,
    ProtoSource,
    index_proto_files,
)

comptime _API = """syntax = "proto3";
package acme.api.v1;
import "google/protobuf/descriptor.proto";

message GetRequest { string id = 1; }
message GetResponse { string body = 1; }

// The store.
service Store {
  option (acme.api.v1.scope) = "store";
  // Reads one.
  rpc Get(GetRequest) returns (GetResponse);
  rpc Watch(stream GetRequest) returns (stream .acme.api.v1.GetResponse) {
    option idempotency_level = NO_SIDE_EFFECTS;
  }
  rpc Ping(stream) returns (GetResponse) {}
  ;
}

message stream { }

extend google.protobuf.MethodOptions { ;
  string scope = 50001;
}

message Holder {
  extend GetRequest { GetResponse extra = 100; }
}
"""


def _sym(path: String) -> String:
    return "scip-proto . . . " + path


def _span(text: String, line: Int, needle: String) raises -> List[Int32]:
    var lines = text.split("\n")
    var col = String(lines[line]).find(needle).or_else(-1)
    assert_true(col >= 0, "no " + needle + " on line " + String(line))
    return [Int32(line), Int32(col), Int32(col + needle.byte_length())]


def _index() raises -> ProtoIndex:
    var sources: List[ProtoSource] = [ProtoSource("acme/api/v1/api.proto", _API)]
    return index_proto_files(sources)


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


def test_services_and_methods_are_symbols() raises:
    var idx = _index()
    ref doc = idx.documents[0]
    var want: List[Tuple[String, Int32]] = [
        (_sym("acme/api/v1/GetRequest#"), Int32(28)),
        (_sym("acme/api/v1/GetRequest#id."), Int32(15)),
        (_sym("acme/api/v1/GetResponse#"), Int32(28)),
        (_sym("acme/api/v1/GetResponse#body."), Int32(15)),
        (_sym("acme/api/v1/Store#"), Int32(21)),
        (_sym("acme/api/v1/Store#Get()."), Int32(26)),
        (_sym("acme/api/v1/Store#Watch()."), Int32(26)),
        (_sym("acme/api/v1/Store#Ping()."), Int32(26)),
        (_sym("acme/api/v1/stream#"), Int32(28)),
        (_sym("acme/api/v1/scope."), Int32(15)),
        (_sym("acme/api/v1/Holder#"), Int32(28)),
        (_sym("acme/api/v1/Holder#extra."), Int32(15)),
    ]
    assert_equal(len(doc.symbols), len(want))
    for i in range(len(want)):
        assert_equal(doc.symbols[i].symbol, want[i][0])
        assert_equal(doc.symbols[i].kind, want[i][1])
    var store = _info(doc, _sym("acme/api/v1/Store#"))
    assert_equal(store.display_name, "Store")
    assert_equal(store.documentation, ["The store."])
    var get = _info(doc, _sym("acme/api/v1/Store#Get()."))
    assert_equal(get.display_name, "Get")
    assert_equal(get.documentation, ["Reads one."])
    assert_equal(len(get.relationships), 0)


def test_method_ranges() raises:
    var idx = _index()
    ref doc = idx.documents[0]
    var get = _def(doc, _sym("acme/api/v1/Store#Get()."))
    assert_equal(get.range, _span(_API, 11, "Get"))
    assert_equal(get.enclosing_range, _span(_API, 11, "rpc Get(GetRequest) returns (GetResponse);"))
    var watch = _def(doc, _sym("acme/api/v1/Store#Watch()."))
    assert_equal(watch.enclosing_range, [Int32(12), 2, 14, 3])
    var ping = _def(doc, _sym("acme/api/v1/Store#Ping()."))
    assert_equal(ping.enclosing_range, _span(_API, 15, "rpc Ping(stream) returns (GetResponse) {}"))
    var store = _def(doc, _sym("acme/api/v1/Store#"))
    assert_equal(store.enclosing_range, [Int32(8), 0, 17, 1])


def test_request_and_response_types_resolve() raises:
    var idx = _index()
    ref doc = idx.documents[0]
    _assert_ranges(
        _refs(doc, _sym("acme/api/v1/GetRequest#")),
        [_span(_API, 11, "GetRequest"), _span(_API, 12, "GetRequest"), _span(_API, 26, "GetRequest")],
    )
    _assert_ranges(
        _refs(doc, _sym("acme/api/v1/GetResponse#")),
        [
            _span(_API, 11, "GetResponse"),
            _span(_API, 12, ".acme.api.v1.GetResponse"),
            _span(_API, 15, "GetResponse"),
            _span(_API, 26, "GetResponse"),
        ],
    )
    _assert_ranges(_refs(doc, _sym("acme/api/v1/stream#")), [_span(_API, 15, "stream")])


def test_extend_blocks() raises:
    var idx = _index()
    ref doc = idx.documents[0]
    assert_equal(len(idx.unresolved), 1)
    assert_equal(idx.unresolved[0].name, "google.protobuf.MethodOptions")
    assert_equal(idx.unresolved[0].range, _span(_API, 21, "google.protobuf.MethodOptions"))
    assert_equal(idx.unresolved[0].reason, PROTO_UNRESOLVED_NOT_FOUND)
    assert_equal(len(idx.missing_imports), 1)
    assert_equal(idx.missing_imports[0].import_path, "google/protobuf/descriptor.proto")
    var scope = _def(doc, _sym("acme/api/v1/scope."))
    assert_equal(scope.range, _span(_API, 22, "scope"))
    var extra = _info(doc, _sym("acme/api/v1/Holder#extra."))
    assert_equal(len(extra.relationships), 1)
    assert_equal(extra.relationships[0].symbol, _sym("acme/api/v1/GetResponse#"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
