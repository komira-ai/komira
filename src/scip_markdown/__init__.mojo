# =============================================================================
# scip_markdown -- a syntactic indexer for Markdown documents: headings,
#   links, fenced code blocks, code spans, `governs:` front matter, and the
#   code symbols the document mentions.
# =============================================================================
#
#   index     index_markdown and MarkdownIndex: one document's headings (with
#             GitHub's anchors, as SCIP definitions), link targets, fenced
#             code blocks with their language, code spans, `governs:`
#             entries, and its `mentions` edges (as SCIP references) and
#             unresolved mentions.
#   mentions  MentionTable, the code symbols a mention can match: by its
#             package-qualified name first, then by name only inside the
#             packages the document governs.
#   blocks    the lines, front matter, fenced blocks, comment blocks and
#             headings of a text.
#   inline    the code spans and link targets of a line.
#
# It reads text, not a rendered document: its precision is
# SCIP_MARKDOWN_PRECISION_SYNTACTIC.
# =============================================================================

from .index import (
    MENTION_GOVERNS,
    MENTION_QUALIFIED,
    SCIP_MARKDOWN_LANGUAGE,
    SCIP_MARKDOWN_PRECISION_SYNTACTIC,
    SCIP_MARKDOWN_SCHEME,
    MarkdownCodeBlock,
    MarkdownCodeSpan,
    MarkdownHeading,
    MarkdownIndex,
    MarkdownLink,
    MarkdownMention,
    MarkdownUnresolved,
    index_markdown,
)
from .mentions import MentionTable
