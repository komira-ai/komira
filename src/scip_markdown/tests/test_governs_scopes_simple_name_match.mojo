# =============================================================================
# test_governs_scopes_simple_name_match.mojo -- the `governs:` front matter
#   decides which packages a simple name is matched in.
# =============================================================================
#
#   governs_scopes_simple_name_match  a document that governs `kg_scip` and
#       `protobuf` matches `encode` in both, in the order the table received
#       the symbols, and matches `ScipDocument.encode` (a partly qualified
#       name) only where the path ends that way; every overload of a name is
#       matched.
#   governs_entry_forms  a label (with or without a cell), a label with no
#       target name, a bare package name, quoted entries, the inline, block
#       and scalar forms: each names its package; a file path, a name that is
#       not an identifier, a URL and an empty label name none; a package
#       named twice is in the scope once.
#   package_name_span_is_no_mention  a span that is exactly a package of the
#       table and matches no symbol of a governed package names the package:
#       neither a mention nor unresolved; a governed package's symbol of that
#       name is still matched.
# =============================================================================

from std.testing import TestSuite, assert_equal

from scip_markdown import MENTION_GOVERNS, MentionTable, index_markdown

comptime _DOC_ENCODE: String = "scip-mojo . . . kg_scip/document/ScipDocument#encode()."
comptime _DOC_ENCODE_1: String = "scip-mojo . . . kg_scip/document/ScipDocument#encode(+1)."
comptime _PB_ENCODE: String = "scip-mojo . . . protobuf/wire/encode()."
comptime _OTHER_ENCODE: String = "scip-mojo . . . json/encode()."


def _table() raises -> MentionTable:
    var t = MentionTable()
    t.add(_DOC_ENCODE)
    t.add(_PB_ENCODE)
    t.add(_OTHER_ENCODE)
    t.add(_DOC_ENCODE_1)
    return t^


def _symbols(text: String) raises -> List[String]:
    var ix = index_markdown("d.md", text, _table())
    var out = List[String]()
    for i in range(len(ix.mentions)):
        assert_equal(ix.mentions[i].rule, MENTION_GOVERNS)
        out.append(ix.mentions[i].symbol)
    return out^


def test_governs_scopes_simple_name_match() raises:
    var both = String("---\ngoverns:\n  - kg_scip\n  - protobuf\n---\nCall `encode`.\n")
    assert_equal(_symbols(both), [_DOC_ENCODE, _PB_ENCODE, _DOC_ENCODE_1])
    var ix = index_markdown("d.md", both, _table())
    assert_equal(ix.mentions[0].range, [Int32(5), 6, 12])
    assert_equal(ix.mentions[2].range, [Int32(5), 6, 12])
    # One reference occurrence per match.
    assert_equal(len(ix.document.occurrences), 3)
    assert_equal(ix.document.occurrences[1].symbol, _PB_ENCODE)
    assert_equal(ix.document.occurrences[2].range, [Int32(5), 6, 12])
    # A partly qualified name: the path must end with every part.
    var dotted = String("---\ngoverns: [kg_scip, protobuf]\n---\n`ScipDocument.encode()`\n")
    assert_equal(_symbols(dotted), [_DOC_ENCODE, _DOC_ENCODE_1])
    var wire = String("---\ngoverns: [kg_scip, protobuf]\n---\n`wire.encode`\n")
    assert_equal(_symbols(wire), [_PB_ENCODE])
    # A name longer than every path matches nothing.
    var long = index_markdown("d.md", "---\ngoverns: [protobuf]\n---\n`a.b.wire.encode`\n", _table())
    assert_equal(len(long.mentions), 0)
    assert_equal(long.unresolved[0].name, "a.b.wire.encode")
    # Governing only json: neither kg_scip's nor protobuf's encode.
    assert_equal(_symbols("---\ngoverns: json\n---\n`encode`\n"), [_OTHER_ENCODE])


def test_governs_entry_forms() raises:
    var text = String(
        "---\n"
        + "title: Forms\n"
        + "governs:\n"
        + "  - //src/kg_scip:kg_scip\n"
        + "\n"
        + "  - 'komira//src/protobuf:protobuf'\n"
        + '  - "json"\n'
        + "  - //src/arrow\n"
        + "  - src/fs/README.md\n"
        + "  - https://example.com/docs/kg_scip\n"
        + "  - //src/x:not-an-identifier\n"
        + "  - //src/y:\n"
        + "  -\n"
        + "  - kg_scip\n"
        + "owner: someone\n"
        + "governs: [, search ,'sql']\n"
        + "---\n"
    )
    var ix = index_markdown("d.md", text, MentionTable())
    assert_equal(
        ix.governs,
        [
            String("//src/kg_scip:kg_scip"),
            "komira//src/protobuf:protobuf",
            "json",
            "//src/arrow",
            "src/fs/README.md",
            "https://example.com/docs/kg_scip",
            "//src/x:not-an-identifier",
            "//src/y:",
            "kg_scip",
            "search",
            "sql",
        ],
    )
    assert_equal(
        ix.scope,
        [String("kg_scip"), "protobuf", "json", "arrow", "search", "sql"],
    )
    var scalar = index_markdown("d.md", "---\ngoverns: 'kg_scip'\n---\n", MentionTable())
    assert_equal(scalar.governs, [String("kg_scip")])
    assert_equal(scalar.scope, [String("kg_scip")])


def test_package_name_span_is_no_mention() raises:
    var ix = index_markdown("d.md", "---\ngoverns: [kg_scip]\n---\n`kg_scip` and `protobuf` and `nopkg`\n", _table())
    assert_equal(len(ix.code_spans), 3)
    assert_equal(len(ix.mentions), 0)
    assert_equal(len(ix.unresolved), 1)
    assert_equal(ix.unresolved[0].name, "nopkg")
    var t = MentionTable()
    t.add("scip-mojo . . . agg/agg().")
    var same = index_markdown("d.md", "---\ngoverns: [agg]\n---\n`agg()` and `agg`\n", t)
    assert_equal(len(same.mentions), 2)
    assert_equal(same.mentions[0].symbol, "scip-mojo . . . agg/agg().")
    assert_equal(same.mentions[1].symbol, "scip-mojo . . . agg/agg().")
    var elsewhere = index_markdown("d.md", "`agg()`\n", t)
    assert_equal(len(elsewhere.mentions), 0)
    assert_equal(len(elsewhere.unresolved), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
