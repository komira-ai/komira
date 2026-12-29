# =============================================================================
# test_links_and_code_spans.mojo -- the link targets and code spans of a line.
# =============================================================================
#
#   link_forms  an inline link, an image, a link with a title in double
#       quotes, single quotes or parentheses, a target in `<...>` with a
#       space, a target with balanced parentheses and an escaped one, an
#       empty target, a badge (an image inside a link: both targets), an
#       autolink, a reference definition (bare and in `<...>`) and a link
#       whose text holds an escaped `]`, each with its range.
#   not_links  `[text]` alone, `[text] (x)`, an unclosed `[`, an unclosed
#       `(`, a title never closed, text after a title, an unclosed `<`
#       target, `<` that is no autolink (a scheme too short or not starting
#       with a letter, a space, no `>`), a reference definition with no
#       target, an empty label or an unclosed `<`, an escaped `[`, and a link
#       inside a code span are no links.
#   code_span_forms  a span in link text, a double-backtick span holding a
#       backtick (one space stripped at each end), an all-space span, a
#       span with a space at one end only, a run nothing closes, escaped
#       backticks, a backtick in a link's target, and an inline HTML comment
#       (closed or running to the end of the line) hiding a span.
#   line_endings_and_byte_order_mark  CRLF lines give the positions LF lines
#       do; a byte order mark counts three bytes of the first line's columns
#       and hides neither front matter nor a heading; a two-byte character
#       counts two columns.
# =============================================================================

from std.testing import TestSuite, assert_equal

from scip_markdown import MarkdownIndex, MentionTable, index_markdown


def _ix(text: String) raises -> MarkdownIndex:
    return index_markdown("l.md", text, MentionTable())


def _targets(ix: MarkdownIndex) -> List[String]:
    var out = List[String]()
    for i in range(len(ix.links)):
        out.append(ix.links[i].target)
    return out^


def _spans(ix: MarkdownIndex) -> List[String]:
    var out = List[String]()
    for i in range(len(ix.code_spans)):
        out.append(ix.code_spans[i].text)
    return out^


def test_link_forms() raises:
    var text = String(
        "See [a](x.md#y) and ![img](p.png).\n"
        + '[t](a "T") [u](b \'U\') [v](c (V)) [w]( <d e> )\n'
        + "[p](f(1)) [q](g\\)h) [e]()\n"
        + "[![CI](badge.svg)](ci.md) <https://example.com/a?b=1>\n"
        + "[ref]: refs.md#top \"T\"\n"
        + "   [r2]: <spaced target>\n"
        + "[a\\]b](z)\n"
    )
    var ix = _ix(text)
    assert_equal(
        _targets(ix),
        [
            String("x.md#y"),
            "p.png",
            "a",
            "b",
            "c",
            "d e",
            "f(1)",
            "g\\)h",
            "",
            "ci.md",
            "badge.svg",
            "https://example.com/a?b=1",
            "refs.md#top",
            "spaced target",
            "z",
        ],
    )
    assert_equal(ix.links[0].range, [Int32(0), 8, 14])
    assert_equal(ix.links[1].range, [Int32(0), 27, 32])
    assert_equal(ix.links[5].range, [Int32(1), 39, 42])
    assert_equal(ix.links[8].range, [Int32(2), 24, 24])
    assert_equal(ix.links[9].range, [Int32(3), 19, 24])
    assert_equal(ix.links[10].range, [Int32(3), 7, 16])
    assert_equal(ix.links[11].range, [Int32(3), 27, 52])
    assert_equal(ix.links[12].range, [Int32(4), 7, 18])
    assert_equal(ix.links[13].range, [Int32(5), 10, 23])
    assert_equal(ix.links[14].range, [Int32(6), 7, 8])


def test_not_links() raises:
    var text = String(
        "[text] and [text] (x) and [open\n"
        + "[a](b and [c](d \"t and [e](f \"t\" g) [h](<i)\n"
        + "<no autolink> <a:b> <ab:c d> <1x:y> <xy:z\n"
        + "[k]:\n"
        + "[]: x\n"
        + "\\[l](m) `[n](o)`\n"
        + "[x](y \"never\n"
        + "[r]: <unclosed\n"
    )
    var ix = _ix(text)
    assert_equal(len(ix.links), 0)
    assert_equal(_spans(ix), [String("[n](o)")])


def test_code_span_forms() raises:
    var text = String(
        "[`kg_scip`](../kg_scip/) ``a`b`` ``  `` ` a` \\`x\\` `never\n"
        + "[l](a`b) `c` <!-- `hidden` --> `d` <!-- `rest`\n"
    )
    var ix = _ix(text)
    assert_equal(_spans(ix), [String("kg_scip"), "a`b", "  ", " a", "c", "d"])
    assert_equal(ix.code_spans[0].range, [Int32(0), 2, 9])
    assert_equal(ix.code_spans[1].range, [Int32(0), 27, 30])
    assert_equal(ix.code_spans[4].range, [Int32(1), 10, 11])
    assert_equal(_targets(ix), [String("../kg_scip/"), "a`b"])


def test_line_endings_and_byte_order_mark() raises:
    var lf = _ix("# T\n`x` [a](b)\n")
    var crlf = _ix("# T\r\n`x` [a](b)\r\n")
    assert_equal(crlf.headings[0].range, lf.headings[0].range)
    assert_equal(crlf.code_spans[0].range, lf.code_spans[0].range)
    assert_equal(crlf.links[0].range, lf.links[0].range)
    var bom = _ix(chr(0xFEFF) + "# T `x`\n")
    assert_equal(bom.headings[0].text, "T `x`")
    assert_equal(bom.headings[0].range, [Int32(0), 5, 10])
    assert_equal(bom.code_spans[0].range, [Int32(0), 8, 9])
    var fm = _ix(chr(0xFEFF) + "---\ngoverns: [kg_scip]\n---\n")
    assert_equal(fm.scope, [String("kg_scip")])
    var bare = _ix(chr(0xFEFF))
    assert_equal(len(bare.headings), 0)
    # Columns are UTF-8 bytes: `é` is two.
    var wide = _ix("é `x` [l](t.md)\n")
    assert_equal(wide.code_spans[0].range, [Int32(0), 4, 5])
    assert_equal(wide.links[0].range, [Int32(0), 11, 15])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
