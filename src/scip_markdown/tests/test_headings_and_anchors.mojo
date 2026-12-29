# =============================================================================
# test_headings_and_anchors.mojo -- ATX headings, GitHub's anchors, and the
#   SCIP definition each heading gets.
# =============================================================================
#
#   heading_forms  levels one to six, up to three spaces before the `#`, a
#       closing run of `#` after a space (dropped) and one with no space
#       before it (kept), a heading that is only `#` runs; not headings:
#       seven `#`, `#` with no space after it, four spaces or a tab before
#       it.
#   anchors_are_githubs  code span backticks and link targets dropped,
#       punctuation dropped, ASCII lower-cased, letters above ASCII kept as
#       they are and the punctuation and symbol blocks above ASCII (a
#       four-byte emoji too) dropped, a repeat
#       anchor taking `-1` then `-2`; a heading whose anchor is empty has no
#       symbol.
#   heading_definitions  each heading with an anchor is a definition of
#       `scip-markdown . . . <path>/<anchor>.`, its display name the text,
#       its enclosing range its section (to the line before the next heading
#       of its level or above, or the end of the text) and its enclosing
#       symbol the heading whose section it is in (past a heading with no
#       anchor), or the document's namespace.
#   headings_outside_text_are_not_read  a `#` line in front matter, in an
#       HTML comment block (closed or not) is no heading.
# =============================================================================

from std.testing import TestSuite, assert_equal

from kg_scip import SCIP_ROLE_DEFINITION, format_symbol_id, parse_symbol_id
from scip_markdown import SCIP_MARKDOWN_SCHEME, MarkdownIndex, MentionTable, index_markdown


def _ix(text: String) raises -> MarkdownIndex:
    return index_markdown("docs/h.md", text, MentionTable())


def _anchors(ix: MarkdownIndex) -> List[String]:
    var out = List[String]()
    for i in range(len(ix.headings)):
        out.append(ix.headings[i].anchor)
    return out^


def test_heading_forms() raises:
    var text = String(
        "# One\n"
        + "  ## Two ##\n"
        + "### C#\n"
        + "#### Four #\t \n"
        + "   ##### Five\n"
        + "###### Six\n"
        + "####### Seven\n"
        + "#NoSpace\n"
        + "    # Indented\n"
        + "## ###\n"
        + "#\n"
        + "#\tTab\n"
        + "\t# Tabbed\n"
    )
    var ix = _ix(text)
    assert_equal(len(ix.headings), 9)
    var levels = List[Int]()
    var texts = List[String]()
    for i in range(len(ix.headings)):
        levels.append(ix.headings[i].level)
        texts.append(ix.headings[i].text)
    assert_equal(levels, [1, 2, 3, 4, 5, 6, 2, 1, 1])
    assert_equal(texts, [String("One"), "Two", "C#", "Four", "Five", "Six", "", "", "Tab"])
    assert_equal(ix.headings[0].range, [Int32(0), 2, 5])
    assert_equal(ix.headings[1].range, [Int32(1), 5, 8])
    assert_equal(ix.headings[2].range, [Int32(2), 4, 6])
    assert_equal(ix.headings[3].range, [Int32(3), 5, 9])
    assert_equal(ix.headings[4].range, [Int32(4), 9, 13])
    assert_equal(ix.headings[6].range, [Int32(9), 3, 3])
    assert_equal(ix.headings[8].range, [Int32(11), 2, 5])


def test_anchors_are_githubs() raises:
    var text = String(
        "# The `kg_scip` API, in [short](x.md)!\n"
        + "# Café Ünïcode — ok\n"
        + "# A\n"
        + "## A\n"
        + "### a\n"
        + "# ???\n"
        + "# `open [x](y\n"
        + "# [a] b](c\n"
        + "# x_y-z 9 ©\n"
        + "# Fun 😀 x\n"
    )
    var ix = _ix(text)
    assert_equal(
        _anchors(ix),
        [
            String("the-kg_scip-api-in-short"),
            "café-Ünïcode--ok",
            "a",
            "a-1",
            "a-2",
            "",
            "open-xy",
            "a-bc",
            "x_y-z-9-",
            "fun--x",
        ],
    )
    assert_equal(ix.headings[5].symbol, "")
    assert_equal(len(ix.document.symbols), 9)


def test_heading_definitions() raises:
    var text = String(
        "# Top\n"
        + "intro\n"
        + "## Sub one\n"
        + "### Deep\n"
        + "## Sub two\n"
        + "# ...\n"
        + "### Under empty\n"
        + "# Last\n"
        + "end\n"
    )
    var ix = _ix(text)
    var ns = format_symbol_id(parse_symbol_id("scip-markdown . . . docs/`h.md`/"))
    var top = SCIP_MARKDOWN_SCHEME + " . . . docs/`h.md`/top."
    var sub = SCIP_MARKDOWN_SCHEME + " . . . docs/`h.md`/sub-one."
    ref occ = ix.document.occurrences
    ref syms = ix.document.symbols
    assert_equal(len(occ), 6)
    assert_equal(occ[0].symbol, top)
    assert_equal(occ[0].symbol_roles, SCIP_ROLE_DEFINITION)
    assert_equal(occ[0].range, [Int32(0), 2, 5])
    assert_equal(occ[0].enclosing_range, [Int32(0), 0, 4, 10])
    assert_equal(occ[1].symbol, sub)
    assert_equal(occ[1].enclosing_range, [Int32(2), 0, 3, 8])
    assert_equal(occ[2].enclosing_range, [Int32(3), 0, 3, 8])
    assert_equal(occ[3].enclosing_range, [Int32(4), 0, 4, 10])
    # `### Under empty` is in the section of `# ...`, which has no anchor and
    # is in no heading's section: its enclosing symbol is the document's.
    assert_equal(occ[4].symbol, SCIP_MARKDOWN_SCHEME + " . . . docs/`h.md`/under-empty.")
    assert_equal(occ[4].enclosing_range, [Int32(6), 0, 6, 15])
    assert_equal(occ[5].enclosing_range, [Int32(7), 0, 8, 3])
    assert_equal(syms[0].symbol, top)
    assert_equal(syms[0].display_name, "Top")
    assert_equal(syms[0].enclosing_symbol, ns)
    assert_equal(syms[1].enclosing_symbol, top)
    assert_equal(syms[2].enclosing_symbol, sub)
    assert_equal(syms[3].enclosing_symbol, top)
    assert_equal(syms[4].enclosing_symbol, ns)
    assert_equal(syms[5].enclosing_symbol, ns)
    assert_equal(ix.headings[0].symbol, top)


def test_headings_outside_text_are_not_read() raises:
    var ix = _ix("---\n# yaml comment\n---\n<!--\n# hidden\n-->\n# Shown\n<!-- one line --> # x\n<!--\n# open\n")
    assert_equal(len(ix.headings), 1)
    assert_equal(ix.headings[0].text, "Shown")
    assert_equal(ix.headings[0].range[0], 6)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
