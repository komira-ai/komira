# =============================================================================
# test_no_edge_for_unindexed_symbol_goes_to_unresolved.mojo -- a mention of a
#   symbol the table does not hold is no edge: it is listed as unresolved.
# =============================================================================
#
#   no_edge_for_unindexed_symbol_goes_to_unresolved  in a document that
#       governs `kg_scip`, a simple name no symbol has and a qualified name
#       its package lacks are unresolved, each with its name and range, and
#       the SCIP document holds no reference for them.
#   empty_table_resolves_nothing  with an empty table every dotted name is
#       unresolved, a qualified one too (no package is known).
#   only_dotted_names_are_mentions  a span that is a command, a path, a
#       sentence, a number or a name with a stray dot is a code span and no
#       mention; a name followed by a call or a parameter list is a mention
#       of the name.
# =============================================================================

from std.testing import TestSuite, assert_equal

from scip_markdown import MentionTable, index_markdown


def _table() raises -> MentionTable:
    var t = MentionTable()
    t.add("scip-mojo . . . kg_scip/document/ScipDocument#")
    return t^


def test_no_edge_for_unindexed_symbol_goes_to_unresolved() raises:
    var text = String("---\ngoverns: [kg_scip]\n---\n`ScipIndex` or `kg_scip.Missing.x`; `ScipDocument`\n")
    var ix = index_markdown("u.md", text, _table())
    assert_equal(len(ix.unresolved), 2)
    assert_equal(ix.unresolved[0].name, "ScipIndex")
    assert_equal(ix.unresolved[0].range, [Int32(3), 1, 10])
    assert_equal(ix.unresolved[1].name, "kg_scip.Missing.x")
    assert_equal(ix.unresolved[1].range, [Int32(3), 16, 33])
    assert_equal(len(ix.mentions), 1)
    assert_equal(len(ix.document.occurrences), 1)
    assert_equal(ix.document.occurrences[0].symbol, "scip-mojo . . . kg_scip/document/ScipDocument#")
    assert_equal(ix.document.occurrences[0].range, [Int32(3), 37, 49])


def test_empty_table_resolves_nothing() raises:
    var ix = index_markdown("u.md", "---\ngoverns: [kg_scip]\n---\n`kg_scip.ScipDocument` `ScipDocument`\n", MentionTable())
    assert_equal(len(ix.mentions), 0)
    assert_equal(len(ix.unresolved), 2)
    assert_equal(ix.unresolved[0].name, "kg_scip.ScipDocument")
    assert_equal(ix.unresolved[1].name, "ScipDocument")
    assert_equal(len(ix.document.occurrences), 0)


def test_only_dotted_names_are_mentions() raises:
    var text = String(
        "`./buck2 build` `src/a.mojo` `a b` `1x` `x.` `.x` `x..y` `-` `x y()`\n"
        + "`f(x) -> Int` `List[Int]` `a.b(c)` `_p9`\n"
    )
    var ix = index_markdown("u.md", text, MentionTable())
    assert_equal(len(ix.code_spans), 13)
    assert_equal(len(ix.unresolved), 4)
    assert_equal(ix.unresolved[0].name, "f")
    assert_equal(ix.unresolved[1].name, "List")
    assert_equal(ix.unresolved[2].name, "a.b")
    assert_equal(ix.unresolved[3].name, "_p9")
    assert_equal(ix.unresolved[3].range, [Int32(1), 36, 39])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
