# =============================================================================
# test_fenced_code_block_indexed_with_language.mojo -- every fenced code
#   block, with its language, info string, code and range.
# =============================================================================
#
#   fenced_code_block_indexed_with_language  a ```mojo block: language
#       `mojo`, its code, its range from the opening fence to the end of the
#       closing one; an info string of several words gives its first word;
#       a fence with no info string has an empty language.
#   fence_forms  a tilde fence, a longer fence that quotes a shorter one, an
#       indented fence (its indent removed from the code), a closing fence
#       longer than the opening one, and one with text after it (which does
#       not close).
#   unclosed_fence_runs_to_the_end  a block nothing closes holds the rest
#       of the text and is not closed.
#   not_a_fence  two backticks, and a backtick fence whose info string holds
#       a backtick, open no block: their lines are text.
#   nothing_inside_a_block_is_indexed  a heading, a code span, a link and a
#       `<!--` inside a block are code, not Markdown.
#   fence_in_comment_block_is_no_block  a fence inside an HTML comment block
#       opens no code block.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from scip_markdown import MarkdownIndex, MentionTable, index_markdown


def _ix(text: String) raises -> MarkdownIndex:
    return index_markdown("c.md", text, MentionTable())


def test_fenced_code_block_indexed_with_language() raises:
    var text = String(
        "# Example\n"
        + "```mojo\n"
        + "from scip_markdown import index_markdown\n"
        + "var x = 1\n"
        + "```\n"
        + "````text data tainted\n"
        + "```\n"
        + "````\n"
        + "```\n"
        + "plain\n"
        + "```\n"
    )
    var ix = _ix(text)
    assert_equal(len(ix.code_blocks), 3)
    ref mojo = ix.code_blocks[0]
    assert_equal(mojo.language, "mojo")
    assert_equal(mojo.info, "mojo")
    assert_equal(mojo.code, "from scip_markdown import index_markdown\nvar x = 1\n")
    assert_equal(mojo.range, [Int32(1), 0, 4, 3])
    assert_true(mojo.closed)
    ref tainted = ix.code_blocks[1]
    assert_equal(tainted.language, "text")
    assert_equal(tainted.info, "text data tainted")
    assert_equal(tainted.code, "```\n")
    assert_equal(tainted.range, [Int32(5), 0, 7, 4])
    ref plain = ix.code_blocks[2]
    assert_equal(plain.language, "")
    assert_equal(plain.info, "")
    assert_equal(plain.code, "plain\n")
    assert_equal(len(ix.headings), 1)


def test_fence_forms() raises:
    var text = String(
        "~~~ python  \n"
        + "```\n"
        + "~~~\n"
        + "- item\n"
        + "   ```sh\n"
        + "   ./run\n"
        + "  two\n"
        + "      four\n"
        + "   ````` \n"
        + "```zig\n"
        + "``` x\n"
        + "```\n"
    )
    var ix = _ix(text)
    assert_equal(len(ix.code_blocks), 3)
    assert_equal(ix.code_blocks[0].language, "python")
    assert_equal(ix.code_blocks[0].code, "```\n")
    assert_equal(ix.code_blocks[0].range, [Int32(0), 0, 2, 3])
    ref sh = ix.code_blocks[1]
    assert_equal(sh.language, "sh")
    assert_equal(sh.code, "./run\ntwo\n   four\n")
    assert_equal(sh.range, [Int32(4), 3, 8, 9])
    assert_true(sh.closed)
    ref zig = ix.code_blocks[2]
    assert_equal(zig.language, "zig")
    assert_equal(zig.code, "``` x\n")
    assert_equal(zig.range, [Int32(9), 0, 11, 3])


def test_unclosed_fence_runs_to_the_end() raises:
    var ix = _ix("text\n~~~~js\nlet a;\n~~~\n# not a heading\n")
    assert_equal(len(ix.code_blocks), 1)
    ref js = ix.code_blocks[0]
    assert_false(js.closed)
    assert_equal(js.language, "js")
    assert_equal(js.code, "let a;\n~~~\n# not a heading\n")
    assert_equal(js.range, [Int32(1), 0, 4, 15])
    assert_equal(len(ix.headings), 0)
    var bare = _ix("```")
    assert_equal(bare.code_blocks[0].code, "")
    assert_equal(bare.code_blocks[0].range, [Int32(0), 0, 0, 3])


def test_not_a_fence() raises:
    var ix = _ix("``\n# Title\n``` a`b\n`span`\n")
    assert_equal(len(ix.code_blocks), 0)
    assert_equal(len(ix.headings), 1)
    assert_equal(len(ix.code_spans), 1)
    assert_equal(ix.code_spans[0].text, "span")
    assert_equal(ix.code_spans[0].range, [Int32(3), 1, 5])


def test_nothing_inside_a_block_is_indexed() raises:
    var ix = _ix("```md\n# Heading\n`span` [l](t.md)\n<!--\n```\n`after`\n")
    assert_equal(len(ix.code_blocks), 1)
    assert_equal(len(ix.headings), 0)
    assert_equal(len(ix.links), 0)
    assert_equal(len(ix.code_spans), 1)
    assert_equal(ix.code_spans[0].text, "after")


def test_fence_in_comment_block_is_no_block() raises:
    var ix = _ix("<!-- mojo-hidden\n```mojo\nx\n```\n-->\n```mojo\ny\n```\n")
    assert_equal(len(ix.code_blocks), 1)
    assert_equal(ix.code_blocks[0].code, "y\n")
    assert_equal(ix.code_blocks[0].range[0], 5)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
