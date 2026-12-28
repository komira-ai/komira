# =============================================================================
# test_mention_wrong_package_not_matched.mojo -- a simple name never matches
#   a symbol of a package the document does not govern.
# =============================================================================
#
# The table holds symbols of three packages: `kg_scip` and `protobuf` both
# define an `encode`, and only `scip_mojo` defines `index_mojo_source`.
#
#   mention_wrong_package_not_matched  a document that governs `kg_scip`
#       mentions `encode` and `index_mojo_source`: `encode` matches the
#       `kg_scip` method alone, never the `protobuf` function of that name,
#       and `index_mojo_source` matches nothing and is unresolved, with no
#       reference in the SCIP document.
#   simple_name_without_governs_matches_nothing  a document with no front
#       matter (or front matter with no `governs:`) matches no simple name,
#       however many packages define it.
#   qualified_name_matches_outside_governs  `scip_mojo.index_mojo_source(...)`
#       and `protobuf.encode` match their package's symbol by the qualified
#       rule, whatever the document governs.
#   qualified_name_in_wrong_package_is_unresolved  `protobuf.ScipDocument`
#       names a package that has no such symbol: it is unresolved, and the
#       `ScipDocument` of the governed `kg_scip` is not tried; `wire.encode`,
#       whose first part is a package with no `encode`, is unresolved although
#       the governed `kg_scip` has a `wire/encode` the governs step would
#       match.
# =============================================================================

from std.testing import TestSuite, assert_equal

from kg_scip import SCIP_ROLE_DEFINITION
from scip_markdown import MENTION_GOVERNS, MENTION_QUALIFIED, MentionTable, index_markdown

comptime _DOC: String = "scip-mojo . . . kg_scip/document/ScipDocument#"
comptime _DOC_ENCODE: String = "scip-mojo . . . kg_scip/document/ScipDocument#encode()."
comptime _PB_ENCODE: String = "scip-mojo . . . protobuf/wire/encode()."
comptime _INDEX: String = "scip-mojo . . . scip_mojo/index/index_mojo_source()."


def _table() raises -> MentionTable:
    var t = MentionTable()
    t.add(_DOC)
    t.add(_DOC_ENCODE)
    t.add(_PB_ENCODE)
    t.add(_INDEX)
    return t^


def test_mention_wrong_package_not_matched() raises:
    var text = String(
        "---\n"
        + "governs: [//src/kg_scip:kg_scip]\n"
        + "---\n"
        + "# Doc\n"
        + "Use `index_mojo_source` and `encode`.\n"
    )
    var ix = index_markdown("docs/a.md", text, _table())
    assert_equal(ix.scope, [String("kg_scip")])
    assert_equal(len(ix.mentions), 1)
    assert_equal(ix.mentions[0].name, "encode")
    assert_equal(ix.mentions[0].symbol, _DOC_ENCODE)
    assert_equal(ix.mentions[0].rule, MENTION_GOVERNS)
    assert_equal(ix.mentions[0].range, [Int32(4), 29, 35])
    assert_equal(len(ix.unresolved), 1)
    assert_equal(ix.unresolved[0].name, "index_mojo_source")
    assert_equal(ix.unresolved[0].range, [Int32(4), 5, 22])
    # The SCIP document: the heading's definition, then the one reference.
    ref occ = ix.document.occurrences
    assert_equal(len(occ), 2)
    assert_equal(occ[0].symbol_roles, SCIP_ROLE_DEFINITION)
    assert_equal(occ[1].symbol, _DOC_ENCODE)
    assert_equal(occ[1].symbol_roles, 0)
    assert_equal(occ[1].range, [Int32(4), 29, 35])


def test_simple_name_without_governs_matches_nothing() raises:
    var bare = index_markdown("a.md", "`encode` and `ScipDocument`\n", _table())
    assert_equal(len(bare.mentions), 0)
    assert_equal(len(bare.unresolved), 2)
    assert_equal(bare.unresolved[0].name, "encode")
    assert_equal(bare.unresolved[1].name, "ScipDocument")
    var other_keys = index_markdown("a.md", "---\ntitle: A\n---\n`encode`\n", _table())
    assert_equal(len(other_keys.governs), 0)
    assert_equal(len(other_keys.mentions), 0)
    assert_equal(other_keys.unresolved[0].range, [Int32(3), 1, 7])


def test_qualified_name_matches_outside_governs() raises:
    var text = String(
        "---\n"
        + "governs: [kg_scip]\n"
        + "---\n"
        + "`scip_mojo.index_mojo_source(path, module, text)` then `protobuf.encode`\n"
    )
    var ix = index_markdown("a.md", text, _table())
    assert_equal(len(ix.mentions), 2)
    assert_equal(ix.mentions[0].name, "scip_mojo.index_mojo_source")
    assert_equal(ix.mentions[0].symbol, _INDEX)
    assert_equal(ix.mentions[0].rule, MENTION_QUALIFIED)
    assert_equal(ix.mentions[1].name, "protobuf.encode")
    assert_equal(ix.mentions[1].symbol, _PB_ENCODE)
    assert_equal(ix.mentions[1].rule, MENTION_QUALIFIED)
    assert_equal(len(ix.unresolved), 0)
    # The full module path qualifies too.
    var full = index_markdown("a.md", "`kg_scip.document.ScipDocument.encode`\n", _table())
    assert_equal(len(full.mentions), 1)
    assert_equal(full.mentions[0].symbol, _DOC_ENCODE)


def test_qualified_name_in_wrong_package_is_unresolved() raises:
    var text = String("---\ngoverns: [kg_scip]\n---\n`protobuf.ScipDocument` and `ScipDocument`\n")
    var ix = index_markdown("a.md", text, _table())
    assert_equal(len(ix.unresolved), 1)
    assert_equal(ix.unresolved[0].name, "protobuf.ScipDocument")
    assert_equal(len(ix.mentions), 1)
    assert_equal(ix.mentions[0].name, "ScipDocument")
    assert_equal(ix.mentions[0].symbol, _DOC)
    assert_equal(ix.mentions[0].rule, MENTION_GOVERNS)
    var t = MentionTable()
    t.add("scip-mojo . . . wire/other().")
    t.add("scip-mojo . . . kg_scip/wire/encode().")
    var no_fallback = index_markdown("a.md", "---\ngoverns: [kg_scip]\n---\n`wire.encode`\n", t)
    assert_equal(len(no_fallback.mentions), 0)
    assert_equal(len(no_fallback.unresolved), 1)
    assert_equal(no_fallback.unresolved[0].name, "wire.encode")
    assert_equal(len(no_fallback.document.occurrences), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
