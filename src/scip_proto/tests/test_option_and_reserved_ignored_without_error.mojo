# =============================================================================
# test_option_and_reserved_ignored_without_error.mojo -- what is read past.
# =============================================================================
#
#   same symbols   a file with options in every place they go (file,
#                  message, field, oneof, enum, enum value, service, method;
#                  plain, custom `(name)`, dotted and aggregate `{...}`,
#                  `[...]` and `<...>` values; strings with escapes in either
#                  quote; numbers in every spelling), reserved ranges and
#                  names, extension ranges with declarations, aliased and
#                  negative enum values and empty statements indexes to the
#                  same symbols and the same resolved types as the file
#                  without them, and none of their names is reported
#                  unresolved.
#   statements     `syntax` and `edition` statements are read past, and a
#                  file of editions indexes like any other.
# =============================================================================

from std.testing import TestSuite, assert_equal

from scip_proto import ProtoIndex, ProtoSource, index_proto_files

comptime _WITH = """syntax = "proto3";
package opt.v1;
option java_package = "com.example.opt";
option (my.file_opt) = { name: "x\\"y" list: [1, -2.5e-3, 0x1F, .5, inf] nested { a: 'q\\'s' } angle < b: 2 > };
option go_package = "example.com/opt;opt";
;

message M {
  option (my.msg_opt).sub = true;
  reserved 2, 15, 9 to 11, 40 to max;
  reserved "foo", "bar";
  extensions 100 to 199 [declaration = { number: 100, full_name: ".opt.v1.x", type: "int32" }];
  int32 a = 1 [deprecated = true, (my.field_opt) = { a: [1, 2] }];
  E e = 3 [json_name = "eee"];
  oneof o {
    option (my.oneof_opt) = 1;
    string s = 4;
    ;
  }
  ;
}

enum E {
  option allow_alias = true;
  reserved 5, 7 to 9;
  reserved "OLD";
  ;
  E_ZERO = 0 [(my.value_opt) = "z"];
  E_ALIAS = 0;
  E_NEG = -1;
}

service S {
  option deprecated = true;
  rpc R(M) returns (M) { option deprecated = true; ; }
}
"""

comptime _WITHOUT = """syntax = "proto3";
package opt.v1;

message M {
  int32 a = 1;
  E e = 3;
  oneof o {
    string s = 4;
  }
}

enum E {
  E_ZERO = 0;
  E_ALIAS = 0;
  E_NEG = -1;
}

service S {
  rpc R(M) returns (M);
}
"""


def _index(path: String, text: String) raises -> ProtoIndex:
    var sources: List[ProtoSource] = [ProtoSource(path, text)]
    return index_proto_files(sources)


def _reference_symbols(idx: ProtoIndex) -> List[String]:
    var out = List[String]()
    ref doc = idx.documents[0]
    for i in range(len(doc.occurrences)):
        if doc.occurrences[i].symbol_roles == 0:
            out.append(doc.occurrences[i].symbol)
    return out^


def test_options_and_reserved_leave_the_symbols_as_they_are() raises:
    var with_opts = _index("opt.proto", _WITH)
    var without = _index("opt.proto", _WITHOUT)
    ref a = with_opts.documents[0]
    ref b = without.documents[0]
    assert_equal(len(a.symbols), 10)
    assert_equal(len(a.symbols), len(b.symbols))
    for i in range(len(a.symbols)):
        assert_equal(a.symbols[i].symbol, b.symbols[i].symbol)
        assert_equal(a.symbols[i].kind, b.symbols[i].kind)
        assert_equal(a.symbols[i].display_name, b.symbols[i].display_name)
        assert_equal(len(a.symbols[i].relationships), len(b.symbols[i].relationships))
    assert_equal(_reference_symbols(with_opts), _reference_symbols(without))
    assert_equal(len(_reference_symbols(with_opts)), 3)
    assert_equal(len(with_opts.unresolved), 0)
    assert_equal(len(with_opts.missing_imports), 0)


def test_an_editions_file_indexes() raises:
    var text = """edition = "2023";
package ed;
option features.field_presence = IMPLICIT;
message E { int32 a = 1 [features.field_presence = EXPLICIT]; E self = 2; }
"""
    var idx = _index("ed.proto", text)
    ref doc = idx.documents[0]
    assert_equal(len(doc.symbols), 3)
    assert_equal(doc.symbols[0].symbol, "scip-proto . . . ed/E#")
    assert_equal(doc.symbols[2].symbol, "scip-proto . . . ed/E#self.")
    assert_equal(len(idx.unresolved), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
