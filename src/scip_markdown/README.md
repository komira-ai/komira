# `scip_markdown`

## Responsibility

A syntactic indexer for Markdown documents: one document's headings, link
targets, fenced code blocks, code spans and `governs:` front matter, and the
code symbols its code spans mention. The headings and mentions are written as
a [SCIP](https://github.com/sourcegraph/scip) document of
[`kg_scip`](https://github.com/komira-ai/komira/blob/main/src/kg_scip/README.md);
the rest are plain fields. It reads text, not a rendered document, so its
output says so: every result carries the precision `syntactic`.

## API

Everything is exported from `scip_markdown`:

- `index_markdown(relative_path, text, symbols) raises -> MarkdownIndex`: the
  index of the Markdown `text` of the file at `relative_path`, its code spans
  matched against the `MentionTable` `symbols`. It raises only when
  `relative_path` is empty, begins or ends with `/` or holds `//`, with an
  error that begins `scip_markdown:`.
- `MentionTable`: the code symbols a mention can match. `add(symbol)` adds
  a SCIP symbol id; it raises when the id does not parse, and when its first
  descriptor is not a namespace (so it has no package).
- `MarkdownIndex`: `document` (the `ScipDocument`), `precision`
  (`SCIP_MARKDOWN_PRECISION_SYNTACTIC`, `"syntactic"`), `governs` (the
  front matter's entries, unquoted and trimmed), `scope` (the packages they
  name, each once),
  `headings`, `links`, `code_blocks`, `code_spans`, `mentions` and
  `unresolved`, each in text order.
- `MarkdownHeading` (`level`, `text`, `anchor`, `symbol`, `range`),
  `MarkdownLink` (`target`, `range`), `MarkdownCodeBlock` (`language`,
  `info`, `code`, `range`, `closed`), `MarkdownCodeSpan` (`text`, `range`),
  `MarkdownMention` (`name`, `symbol`, `rule`, `range`) and
  `MarkdownUnresolved` (`name`, `range`).
- `MENTION_QUALIFIED` (`qualified`) and `MENTION_GOVERNS` (`governs`), the
  rule a mention matched by.
- `SCIP_MARKDOWN_SCHEME` (`scip-markdown`), `SCIP_MARKDOWN_LANGUAGE`
  (`markdown`) and `SCIP_MARKDOWN_PRECISION_SYNTACTIC` (`syntactic`).

## Behaviour worth knowing

- **Mentions.** A code span is a mention when its text is a dotted name
  (identifiers joined by `.`), alone or followed by `(` or `[` and anything:
  `` `ScipDocument` ``, `` `kg_scip.ScipDocument.encode` ``,
  `` `index_markdown(relative_path, text, symbols)` ``. A symbol's package
  is its first descriptor (a namespace) and its path the names after it. A mention is matched in two steps, and the first that
  applies decides:
  1. **Qualified.** Two or more parts, the first a package of the table: it
     matches every symbol of that package whose path ends with the other
     parts. When none does, the mention is unresolved.
  2. **Governs.** Otherwise it matches every symbol of a package the document
     governs whose path ends with all of its parts.

  So a simple name never matches a symbol of a package the document does not
  govern, and a document that governs nothing matches simple names nowhere.
  Each match is one `MarkdownMention` and one reference occurrence in the
  SCIP document; a mention that matches nothing is one `MarkdownUnresolved`
  and no occurrence, except a one-part name that is the name of a package of
  the table (`` `kg_scip` ``), which names the package and is neither. A
  mention's matches are in the order the table received the symbols.
- **Governs.** The front matter is the lines between a first line `---` and
  the next `---`. Its `governs:` key is read inline (`governs: [a, b]`), as a
  scalar or as `- entry` lines; entries are unquoted and trimmed, empty ones
  are left out, and a second `governs:` key adds its entries. An entry names
  a package as a Buck label (the target's name: `//src/kg_scip:kg_scip`,
  `cell//src/kg_scip:kg_scip`; or with no target, the last part of the path:
  `//src/kg_scip`) or as a bare package name (`kg_scip`). Any other entry, a
  file path or a URL for one, scopes no package. A first line `---` that
  nothing closes is no front matter.
- **Headings.** ATX headings only (`#` to `######`, a line of only `#` an
  empty heading). A heading's anchor is GitHub's, with the slug of the
  repository's Markdown link check: code span backticks and link targets
  removed, ASCII lower-cased, letters, digits, `_`, `-` and spaces kept,
  spaces turned to `-`, a repeat taking `-1`, `-2`, ... As CommonMark reads
  them, and unlike that check, no heading is read in front matter, in an
  HTML comment block or after a tab.
  Each heading with a non-empty anchor is a definition of
  `scip-markdown . . . <path>/<anchor>.` (the path's `/`-separated names as
  namespaces); its enclosing range is its section, up to the next heading of
  its level or above, and its enclosing symbol the heading whose section it
  is in (the document's namespace at the top).
- **Code blocks.** A fence is three or more backticks or tildes, at any
  indent; it closes with a run of the same character at least as long with
  only spaces after it. The language is the first word of the info string.
  A block nothing closes runs to the end of the text and is not `closed`.
  Nothing inside a block is read as Markdown, and neither is anything in an
  HTML comment block (`<!--` to `-->`), such as a README's hidden setup.
- **Links.** Inline links and images (a badge, an image inside a link, gives
  both targets), autolinks (`<scheme:...>`) and reference definitions
  (`[label]: target`) give their target. A backtick in a target opens no
  code span; a code span in link text counts.
- **Positions** are SCIP's: a 0-based line and UTF-8 byte columns in it
  (`position_encoding` 1). A range on one line is `[line, start, end]`, a
  code block's `[start line, start column, end line, end column]`. A byte
  order mark counts three bytes of the first line; a `\r` before `\n` is not
  part of a line.
- No text makes the indexer fail.

## Examples

A document that governs one package: its simple-name mention matches there,
not in the other package that has the same name:

<!-- mojo-hidden
from std.testing import assert_equal
-->
```mojo
from scip_markdown import MENTION_GOVERNS, MENTION_QUALIFIED, MentionTable, index_markdown

var symbols = MentionTable()
symbols.add("scip-mojo . . . app/point/Point#norm().")
symbols.add("scip-mojo . . . geo/norm().")

var text = String(
    "---\n"
    + "governs: [//src/app:app]\n"
    + "---\n"
    + "# Points\n"
    + "`norm` scales; see `geo.norm` and `missing`.\n"
)
var ix = index_markdown("docs/points.md", text, symbols)
assert_equal(ix.scope, [String("app")])
assert_equal(len(ix.mentions), 2)
assert_equal(ix.mentions[0].symbol, "scip-mojo . . . app/point/Point#norm().")
assert_equal(ix.mentions[0].rule, MENTION_GOVERNS)
assert_equal(ix.mentions[0].range, [Int32(4), 1, 5])
assert_equal(ix.mentions[1].symbol, "scip-mojo . . . geo/norm().")
assert_equal(ix.mentions[1].rule, MENTION_QUALIFIED)
assert_equal(ix.unresolved[0].name, "missing")
assert_equal(ix.headings[0].anchor, "points")
assert_equal(ix.headings[0].symbol, "scip-markdown . . . docs/`points.md`/points.")
assert_equal(len(ix.document.occurrences), 3)
```

Fenced code blocks, links and code spans:

<!-- mojo-hidden
from std.testing import assert_equal, assert_true
-->
```mojo
from scip_markdown import (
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
    MentionTable,
    index_markdown,
)

var text = String(
    "## Run it\n"
    + "See [the guide](guide.md#run-it) and `x`.\n"
    + "```sh\n"
    + "./run --fast\n"
    + "```\n"
)
var ix: MarkdownIndex = index_markdown("README.md", text, MentionTable())
assert_equal(ix.precision, SCIP_MARKDOWN_PRECISION_SYNTACTIC)
assert_equal(ix.document.language, SCIP_MARKDOWN_LANGUAGE)
var heading: MarkdownHeading = ix.headings[0].copy()
assert_equal(heading.level, 2)
assert_true(heading.symbol.startswith(SCIP_MARKDOWN_SCHEME + " "))
var link: MarkdownLink = ix.links[0].copy()
assert_equal(link.target, "guide.md#run-it")
assert_equal(link.range, [Int32(1), 16, 31])
var block: MarkdownCodeBlock = ix.code_blocks[0].copy()
assert_equal(block.language, "sh")
assert_equal(block.code, "./run --fast\n")
assert_equal(block.range, [Int32(2), 0, 4, 3])
var span: MarkdownCodeSpan = ix.code_spans[0].copy()
assert_equal(span.text, "x")
var none: List[MarkdownMention] = ix.mentions.copy()
assert_equal(len(none), 0)
var unresolved: MarkdownUnresolved = ix.unresolved[0].copy()
assert_equal(unresolved.name, "x")
```

## Tests

`test_mention_wrong_package_not_matched`,
`test_governs_scopes_simple_name_match`,
`test_fenced_code_block_indexed_with_language` and
`test_no_edge_for_unindexed_symbol_goes_to_unresolved` hold the matching
rules and the code block fields; `test_headings_and_anchors`,
`test_links_and_code_spans` and `test_index_edges` the rest of the reading.
`komira_docs_sample` (`tests/standalone/`, a `mojo_test` of its own: it
imports `scip_mojo`, which is not a dependency of the package) indexes the
documents of a sample of komira's packages (the `_SAMPLE` list in `BUCK`) against the symbols scip_mojo indexes
from their sources: every `#anchor` link resolves to a heading the indexer
defines, and every mention a README makes stays in its package.

## Limits

- Syntactic: a mention is matched by name; nothing checks that the code means
  what the document says.
- Setext headings (text underlined with `===` or `---`), indented code
  blocks, and code spans or links split across lines are not read.
- Reference links (`[text][label]`) give no target where they are used; the
  definition gives it.
- Fenced code blocks are not searched for mentions.

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/scip_markdown`, version 0.1.0 (`mopm.toml`). The library is `src/scip_markdown/`, its tests are `tests/` (`tests/standalone/komira_docs_sample.mojo` is a `mojo_test` target of its own, run by the pull request check but not a test of the package). It depends on kg_scip, a sibling directory (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.kg_scip >=0.1,<0.2` as a dependency and holds none of that package's files: installing `scip_markdown` installs it with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/scip_markdown:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.scip_markdown-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:scip_markdown` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
