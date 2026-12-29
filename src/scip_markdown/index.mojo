# =============================================================================
# index -- one Markdown document's headings, links, code and mentions.
# =============================================================================
#
# `index_markdown` reads the document's lines once (blocks.mojo): the front
# matter's `governs:` entries, the fenced code blocks, and in every other line
# that is Markdown text (not front matter, code or an HTML comment block) the
# ATX headings, the reference definitions, and the code spans and link
# targets (inline.mojo). Each code span that is a dotted name is matched
# against the caller's `MentionTable` (mentions.mojo).
#
# The SCIP document holds, in text order, a definition for each heading with
# an anchor (`scip-markdown . . . <path>/<anchor>.`, the path's `/`-separated
# names as namespaces) and a reference to each symbol a mention matched.
# Links, code blocks and code spans have no SCIP form; they are fields of the
# `MarkdownIndex`.
#
# Positions are SCIP's: a 0-based line and UTF-8 byte columns in it. A range
# on one line is `[line, start, end]`; one over several is `[start line,
# start column, end line, end column]`; the end is exclusive.
# =============================================================================

from std.collections import Dict

from kg_scip import (
    SCIP_ROLE_DEFINITION,
    SCIP_SUFFIX_NAMESPACE,
    SCIP_SUFFIX_TERM,
    ScipDescriptor,
    ScipDocument,
    ScipOccurrence,
    ScipSymbol,
    ScipSymbolInformation,
    format_symbol_id,
)

from .blocks import (
    LINE_TEXT,
    Fence,
    block_lines,
    front_matter_end,
    front_matter_governs,
    heading_level,
    indent_of,
    is_space,
    slug,
    split_lines,
)
from .inline import Piece, reference_definition, scan_inline
from .mentions import MentionTable, governed_package, mention_parts

comptime SCIP_MARKDOWN_SCHEME: String = "scip-markdown"
"""The scheme of every heading symbol this indexer writes."""
comptime SCIP_MARKDOWN_LANGUAGE: String = "markdown"
"""The `language` of every document this indexer writes."""
comptime SCIP_MARKDOWN_PRECISION_SYNTACTIC: String = "syntactic"
"""The precision of this indexer's output: read from the text, with no
renderer and no check of what a mention resolves to beyond its name."""
comptime MENTION_QUALIFIED: String = "qualified"
"""The rule of a mention matched by its package-qualified name."""
comptime MENTION_GOVERNS: String = "governs"
"""The rule of a mention matched by name inside a package the document
governs."""

# SCIP_POSITION_ENCODING UTF8CodeUnitOffsetFromLineStart.
comptime _UTF8_OFFSETS: Int32 = 1


@fieldwise_init
struct MarkdownHeading(Copyable, Movable):
    """An ATX heading.

    Fields:
        level: 1 to 6, the number of `#`.
        text: The heading's text as written, without the `#` runs.
        anchor: GitHub's anchor for it, unique in the document.
        symbol: Its symbol id; empty when the anchor is empty.
        range: The text's range.
    """

    var level: Int
    var text: String
    var anchor: String
    var symbol: String
    var range: List[Int32]


@fieldwise_init
struct MarkdownLink(Copyable, Movable):
    """The target of a link, an image, an autolink or a reference definition.

    Fields:
        target: The target as written (a URL, a path, `path#anchor` or
            `#anchor`), without `<>`.
        range: The target's range.
    """

    var target: String
    var range: List[Int32]


@fieldwise_init
struct MarkdownCodeBlock(Copyable, Movable):
    """A fenced code block.

    Fields:
        language: The first word of the info string; empty when it has none.
        info: The whole info string.
        code: The lines inside the fences, each ending in `\\n`, with up to
            the opening fence's indent removed from each.
        range: From the opening fence to the end of the closing one, or of
            the text when nothing closes it.
        closed: Whether a closing fence ends it.
    """

    var language: String
    var info: String
    var code: String
    var range: List[Int32]
    var closed: Bool


@fieldwise_init
struct MarkdownCodeSpan(Copyable, Movable):
    """An inline code span.

    Fields:
        text: Its text, less one space at each end when both are spaces.
        range: The range of `text`.
    """

    var text: String
    var range: List[Int32]


@fieldwise_init
struct MarkdownMention(Copyable, Movable):
    """A `mentions` edge: a code span that names a code symbol.

    Fields:
        name: The dotted name the span holds.
        symbol: The symbol id it matched.
        rule: `MENTION_QUALIFIED` or `MENTION_GOVERNS`.
        range: The span's text range.
    """

    var name: String
    var symbol: String
    var rule: String
    var range: List[Int32]


@fieldwise_init
struct MarkdownUnresolved(Copyable, Movable):
    """A code span that is a dotted name no symbol of the table matched.

    Fields:
        name: The dotted name.
        range: The span's text range.
    """

    var name: String
    var range: List[Int32]


struct MarkdownIndex(Copyable, Movable):
    """What the indexer wrote for one document.

    Fields:
        document: The SCIP document: heading definitions and mention
            references.
        precision: `SCIP_MARKDOWN_PRECISION_SYNTACTIC`.
        governs: The front matter's `governs:` entries, in order, unquoted
            and trimmed, empty ones left out.
        scope: The packages those entries name, in order, each once.
        headings: The headings, in order.
        links: The link targets, in order.
        code_blocks: The fenced code blocks, in order.
        code_spans: The code spans, in order.
        mentions: The `mentions` edges, in order.
        unresolved: The mentions that matched no symbol, in order.
    """

    var document: ScipDocument
    var precision: String
    var governs: List[String]
    var scope: List[String]
    var headings: List[MarkdownHeading]
    var links: List[MarkdownLink]
    var code_blocks: List[MarkdownCodeBlock]
    var code_spans: List[MarkdownCodeSpan]
    var mentions: List[MarkdownMention]
    var unresolved: List[MarkdownUnresolved]

    def __init__(out self, var document: ScipDocument):
        """An index of `document` with nothing found yet."""
        self.document = document^
        self.precision = SCIP_MARKDOWN_PRECISION_SYNTACTIC
        self.governs = List[String]()
        self.scope = List[String]()
        self.headings = List[MarkdownHeading]()
        self.links = List[MarkdownLink]()
        self.code_blocks = List[MarkdownCodeBlock]()
        self.code_spans = List[MarkdownCodeSpan]()
        self.mentions = List[MarkdownMention]()
        self.unresolved = List[MarkdownUnresolved]()


def _path_descriptors(relative_path: String) raises -> List[ScipDescriptor]:
    var out = List[ScipDescriptor]()
    var parts = relative_path.split("/")
    for i in range(len(parts)):
        var part = String(parts[i])
        if part.byte_length() == 0:
            raise Error(
                "scip_markdown: path `" + relative_path + "` is not a relative path of `/`-separated names"
            )
        out.append(ScipDescriptor(part^, SCIP_SUFFIX_NAMESPACE))
    return out^


def _code(lines: List[String], f: Fence) -> String:
    var last = f.close_line if f.close_line >= 0 else len(lines)
    var out = String()
    for i in range(f.open_line + 1, last):
        var cut = min(indent_of(lines[i]), f.indent)
        out += String(lines[i][byte = cut : lines[i].byte_length()]) + "\n"
    return out^


def _language(info: String) -> String:
    var b = info.as_bytes()
    var i = 0
    while i < len(b) and not is_space(b[i]):
        i += 1
    return String(info[byte=0:i])


def _range(line: Int, start: Int, end: Int) -> List[Int32]:
    return [Int32(line), Int32(start), Int32(end)]


def _anchor(mut seen: Dict[String, Int], text: String) raises -> String:
    """The anchor of a heading with `text`, `-<n>` after the `n`th repeat."""
    var s = slug(text)
    if s in seen:
        var n = seen[s]
        seen[s] = n + 1
        return s + "-" + String(n)
    seen[s] = 1
    return s


def index_markdown(relative_path: String, text: String, symbols: MentionTable) raises -> MarkdownIndex:
    """The index of the Markdown document `text`, the file at
    `relative_path`, with its code spans matched against `symbols`.

    Raises:
        An Error beginning `scip_markdown:` when `relative_path` is empty,
        begins or ends with `/`, or holds `//`. No text makes it fail.
    """
    var base = _path_descriptors(relative_path)
    var doc = ScipDocument(relative_path, SCIP_MARKDOWN_LANGUAGE)
    doc.position_encoding = _UTF8_OFFSETS
    var namespace = format_symbol_id(ScipSymbol(SCIP_MARKDOWN_SCHEME, "", "", base.copy()))
    var ix = MarkdownIndex(doc^)

    var lines = split_lines(text)
    var fm_end = front_matter_end(lines)
    ix.governs = front_matter_governs(lines, fm_end)
    for g in range(len(ix.governs)):
        var p = governed_package(ix.governs[g])
        if p.byte_length() > 0 and p not in ix.scope:
            ix.scope.append(p^)

    var fences = List[Fence]()
    var kinds = block_lines(lines, fm_end + 1, fences)
    for k in range(len(fences)):
        ref f = fences[k]
        var last = f.close_line if f.close_line >= 0 else len(lines) - 1
        ix.code_blocks.append(
            MarkdownCodeBlock(
                _language(f.info),
                f.info,
                _code(lines, f),
                [Int32(f.open_line), Int32(f.indent), Int32(last), Int32(lines[last].byte_length())],
                f.close_line >= 0,
            )
        )

    var seen = Dict[String, Int]()
    # Each heading's level and the index of its occurrence, for the sections.
    var heading_occurrence = List[Int]()
    for li in range(len(lines)):
        if kinds[li] != LINE_TEXT:
            continue
        ref line = lines[li]
        var hs = 0
        var he = 0
        var level = heading_level(line, hs, he)
        if level > 0:
            var htext = String(line[byte=hs:he])
            var anchor = _anchor(seen, htext)
            var symbol = String()
            if anchor.byte_length() > 0:
                var path = base.copy()
                path.append(ScipDescriptor(anchor, SCIP_SUFFIX_TERM))
                symbol = format_symbol_id(ScipSymbol(SCIP_MARKDOWN_SCHEME, "", "", path^))
                heading_occurrence.append(len(ix.document.occurrences))
                ix.document.occurrences.append(ScipOccurrence(_range(li, hs, he), symbol, SCIP_ROLE_DEFINITION))
                ix.document.symbols.append(ScipSymbolInformation(symbol, 0, htext))
            ix.headings.append(MarkdownHeading(level, htext, anchor, symbol, _range(li, hs, he)))
        var target = Piece(0, 0)
        if reference_definition(line, target):
            ix.links.append(MarkdownLink(String(line[byte = target.start : target.end]), _range(li, target.start, target.end)))
            continue
        var spans = List[Piece]()
        var links = List[Piece]()
        scan_inline(line, spans, links)
        for k in range(len(links)):
            ref t = links[k]
            ix.links.append(MarkdownLink(String(line[byte = t.start : t.end]), _range(li, t.start, t.end)))
        for k in range(len(spans)):
            ref s = spans[k]
            var span_text = String(line[byte = s.start : s.end])
            ix.code_spans.append(MarkdownCodeSpan(span_text, _range(li, s.start, s.end)))
            _mention(ix, symbols, span_text, _range(li, s.start, s.end))

    _sections(ix, heading_occurrence, lines, namespace)
    return ix^


def _mention(mut ix: MarkdownIndex, symbols: MentionTable, span_text: String, at: List[Int32]) raises:
    """Matches one code span (mentions.mojo): edges for what it names, or an
    unresolved entry when it names nothing."""
    var parts = mention_parts(span_text)
    if len(parts) == 0:
        return
    var name = String(".").join(parts)
    var matched: List[String]
    var rule: String
    if len(parts) >= 2 and symbols._is_package(parts[0]):
        var rest = List[String]()
        for k in range(1, len(parts)):
            rest.append(parts[k])
        matched = symbols._matches(rest, [parts[0]])
        rule = MENTION_QUALIFIED
    else:
        matched = symbols._matches(parts, ix.scope)
        rule = MENTION_GOVERNS
    if len(matched) == 0 and len(parts) == 1 and symbols._is_package(parts[0]):
        # The name of a package, not of a symbol.
        return
    if len(matched) == 0:
        ix.unresolved.append(MarkdownUnresolved(name, at.copy()))
        return
    for m in range(len(matched)):
        ix.mentions.append(MarkdownMention(name, matched[m], rule, at.copy()))
        ix.document.occurrences.append(ScipOccurrence(at.copy(), matched[m]))


def _sections(mut ix: MarkdownIndex, heading_occurrence: List[Int], lines: List[String], namespace: String):
    """Each heading definition's enclosing range is its section, up to the
    next heading of its level or above (or the end of the text), and its
    enclosing symbol the heading whose section it is in: the nearest heading
    above it of a lower level, or, when that one has no anchor, the heading
    whose section that one is in (the document's namespace at the top)."""
    var defined = List[Int]()
    for h in range(len(ix.headings)):
        if ix.headings[h].symbol.byte_length() > 0:
            defined.append(h)
    for k in range(len(defined)):
        var level = ix.headings[defined[k]].level
        var end_line = len(lines) - 1
        for j in range(defined[k] + 1, len(ix.headings)):
            if ix.headings[j].level <= level:
                end_line = Int(ix.headings[j].range[0]) - 1
                break
        var at = heading_occurrence[k]
        var line = ix.document.occurrences[at].range[0]
        ix.document.occurrences[at].enclosing_range = [line, 0, Int32(end_line), Int32(lines[end_line].byte_length())]
        # The heading whose section this one is in; past one with no anchor
        # to the section that one is in.
        var parent = namespace
        var want = level
        for j in range(defined[k] - 1, -1, -1):
            if ix.headings[j].level >= want:
                continue
            if ix.headings[j].symbol.byte_length() > 0:
                parent = ix.headings[j].symbol
                break
            want = ix.headings[j].level
        ix.document.symbols[k].enclosing_symbol = parent
