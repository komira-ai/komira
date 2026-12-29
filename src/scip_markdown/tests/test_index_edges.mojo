# =============================================================================
# test_index_edges.mojo -- the document's fields, the refusals, what the
#   table leaves out, and front matter at its edges.
# =============================================================================
#
#   document_fields  path, language, UTF-8 position encoding and the
#       syntactic precision; an empty text is an empty index; the document
#       encodes and decodes to the same bytes.
#   path_refused  an empty path, one beginning or ending with `/` and one
#       holding `//` are refused by name.
#   table_refusals_and_skips  an id that does not parse is refused with the
#       symbol id error; a global id whose first descriptor is not a
#       namespace is refused by name; a local symbol, a parameter, a type
#       parameter and a second add of one id are not added; an id that is
#       only a package's namespace adds the package.
#   front_matter_edges  a first line `---` nothing closes is no front
#       matter (its lines are text); front matter is read only from the first
#       line; front matter with no `governs:` governs nothing; an indented
#       `governs:` is not the key.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_raises

from kg_scip import SCIP_SYMBOL_ID, ScipDocument
from scip_markdown import (
    SCIP_MARKDOWN_LANGUAGE,
    SCIP_MARKDOWN_PRECISION_SYNTACTIC,
    SCIP_MARKDOWN_SCHEME,
    MentionTable,
    index_markdown,
)


def test_document_fields() raises:
    var empty = index_markdown("docs/e.md", "", MentionTable())
    assert_equal(empty.precision, SCIP_MARKDOWN_PRECISION_SYNTACTIC)
    assert_equal(empty.precision, "syntactic")
    assert_equal(SCIP_MARKDOWN_SCHEME, "scip-markdown")
    assert_equal(empty.document.relative_path, "docs/e.md")
    assert_equal(empty.document.language, SCIP_MARKDOWN_LANGUAGE)
    assert_equal(empty.document.language, "markdown")
    assert_equal(empty.document.position_encoding, 1)
    assert_equal(len(empty.document.occurrences), 0)
    assert_equal(len(empty.headings), 0)
    assert_equal(len(empty.links), 0)
    assert_equal(len(empty.code_blocks), 0)
    assert_equal(len(empty.code_spans), 0)
    assert_equal(len(empty.governs), 0)
    var t = MentionTable()
    t.add("scip-mojo . . . app/run().")
    var ix = index_markdown("e.md", "---\ngoverns: [app]\n---\n# Run\nCall `run`.\n", t)
    var bytes = ix.document.encode()
    var back = ScipDocument.decode(Span(bytes))
    assert_equal(back.encode(), bytes)
    assert_equal(len(back.occurrences), 2)
    assert_equal(back.occurrences[1].symbol, "scip-mojo . . . app/run().")


def test_path_refused() raises:
    with assert_raises(contains="scip_markdown: path `` is not a relative path of `/`-separated names"):
        _ = index_markdown("", "# x\n", MentionTable())
    with assert_raises(contains="scip_markdown: path `/a.md` is not a relative path"):
        _ = index_markdown("/a.md", "", MentionTable())
    with assert_raises(contains="scip_markdown: path `a/` is not a relative path"):
        _ = index_markdown("a/", "", MentionTable())
    with assert_raises(contains="scip_markdown: path `a//b.md` is not a relative path"):
        _ = index_markdown("a//b.md", "", MentionTable())


def test_table_refusals_and_skips() raises:
    var t = MentionTable()
    with assert_raises(contains=SCIP_SYMBOL_ID):
        t.add("not a symbol")
    with assert_raises(
        contains="scip_markdown: symbol `scip-mojo . . . Point#` has no package: its first descriptor is not a namespace"
    ):
        t.add("scip-mojo . . . Point#")
    t.add("local f$x")
    t.add("scip-mojo . . . app/f().(x)")
    t.add("scip-mojo . . . app/Box#[T]")
    t.add("scip-mojo . . . lib/")
    t.add("scip-mojo . . . app/x.")
    t.add("scip-mojo . . . app/x.")
    var text = String("---\ngoverns: [app]\n---\n`x` `T` `f` `lib` `app` `Point`\n")
    var ix = index_markdown("t.md", text, t)
    # `x` once; `T` and `f`'s `x` are not symbols of the table, `f` was never
    # added; `lib` and `app` are packages; `Point` was refused.
    assert_equal(len(ix.mentions), 1)
    assert_equal(ix.mentions[0].symbol, "scip-mojo . . . app/x.")
    assert_equal(len(ix.unresolved), 3)
    assert_equal(ix.unresolved[0].name, "T")
    assert_equal(ix.unresolved[1].name, "f")
    assert_equal(ix.unresolved[2].name, "Point")


def test_front_matter_edges() raises:
    var open = index_markdown("f.md", "---\ngoverns: [app]\n# Heading\n", MentionTable())
    assert_equal(len(open.governs), 0)
    assert_equal(len(open.headings), 1)
    assert_equal(open.headings[0].range[0], 2)
    var later = index_markdown("f.md", "\n---\ngoverns: [app]\n---\n", MentionTable())
    assert_equal(len(later.governs), 0)
    var indented = index_markdown("f.md", "---\n  governs: [app]\nx: 1\n---\n# H\n", MentionTable())
    assert_equal(len(indented.governs), 0)
    assert_equal(indented.headings[0].range[0], 4)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
