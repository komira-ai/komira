# Testing the code in our documents

Status: accepted; the decisions at the end were taken on 2026-11-27 and revised since. How every
code block in our documentation is run or accounted for.
README and docs pages are hand-written; nothing is generated into source. Task pages link the files
their tests run, and a package README holds complete programs that the inline README gate runs.

## The answer

1. **Pages link their files; READMEs are hand-written programs.** A task page never shows a copy of
   its example: it links `example.py`, `example.ts` or `example.sql` and `expected_output.txt`, the
   files its tests run. A package README holds complete programs in ```mojo fences (```mojo module
   for a whole module), run by the inline README gate. No tool fills a fence from a file, and no
   check compares a page with a copy of a file.
2. **A small core:** the block reader, the example directory with probes, the runner contract and
   the exact output compare of task pages. Tabs, status words, the site, install managers and each
   language's wrapper stay with their owners.
3. **No third-party runner as the base.** None runs a Mojo example as a welded Buck2 test, and those
   that check "the page equals the file" are tied to their own site stack. We use
   [lychee](https://github.com/lycheeverse/lychee) for outside links (scheduled, not in the gate),
   the `llms.txt` page shape, and each language's own interpreter.
4. **Two tiers.** The first tier is what the examples gate needs and can be accepted alone. The
   second is bookkeeping that can follow, or not.

| Tier | Pieces |
|---|---|
| First | the block reader; the example directory with probes; the runner; the exact compare of task pages; the link rules of `tasks-check`. Languages: Mojo (READMEs), Python, SQL and TypeScript (task pages), Python (SDK pages) |
| Second | the ledger of unchecked blocks and its tree guard; `record` as a patch; reruns against the published packages; the site step (claim guard, banner, plain `.md` copy, `llms.txt`) |
| Held | install cases (`sh`), tutorial steps: each needs a contract this doc does not write (below); for task pages in SQL, TypeScript and Mojo, [task_examples_languages.md](task_examples_languages.md) writes one |

Without the second tier, a failing compare prints the whole actual stdout, and the author pastes it
into the expected file and reads the diff. Unrun blocks are not listed one by one; the reader
prints their count.

## What exists today

These mechanisms exist in this repository.

- **Inline Mojo README examples** ([README gate](../../tools/build/mojo/README.md#readme-examples)).
  The Zig tool `//tools/build/readme_examples:tool` (its `generate`) cuts each `mojo` fence, with the
  `<!-- mojo-hidden` comments above it, into a program; each runs as a welded test,
  `[tests][readme]`; `release-check` refuses a released README with no example;
  `release/readme_e2e` runs the README the staged set holds against the installed `.conda`
  ([scenarios](../../tools/build/readme_e2e/README.md)).
- **docblocks beside the README gate** ([tools/build/docs_readmes](../../tools/build/docs_readmes/README.md)).
  Each package of `src/` with a README has `:docs_readmes`, the sub-target
  `[tests][readme][docblocks]`. It runs buildrules' docblocks over the README, with the root
  [docs.toml](../../docs.toml) as its manifest, and runs each ```mojo block as the README gate's own
  build of that example, so it compiles nothing itself. It then holds the blocks docblocks finds,
  and the result of each, to what the README examples tool finds and did. A disagreement fails the
  target, naming the README and the line, unless the package's `docs_readmes_allow.tsv` waives it with
  a reason. The pull request's check runs README blocks through docblocks only.
- **Task pages that link their files** ([docs/tasks/README.md](../tasks/README.md)). A task
  directory of `python/docs/tasks`, `python/docs/sql_tasks` or `node/docs/tasks` holds the example
  file, `expected_output.txt`, `page.md` and optional probe pairs. `page.md` links the example and
  `expected_output.txt` and never shows a copy (a SQL page also shows the steps that run its file with `komira-sql`, word for word). A code fence on a task page says
  `ignore (<reason>)` after its word; the site text shows the reason as "Not run by komira's tests:
  <why>." A `text` fence right after code is refused: the page links `expected_output.txt` instead.
  `tasks-check` (`task_page.zig`, `profiles.zig`, `tasks.zig`) holds the catalogue to the directories
  and each page to those link rules, and `:pages` of each tree is that check. One test per
  directory and per probe runs the file: against the built wheel for Python, and with the SQL shell,
  `komira-sql -f example.sql`, for SQL (`sql_task_examples`, `src/sql_shell/task_examples.bzl`);
  four fixtures prove those runs can fail ([A page that links its files](../tasks/README.md#a-page-that-links-its-files)).
  `//python/docs/tasks:docs_check` runs buildrules' `docs_site` over every page with
  [python/docs/tasks/docs.toml](../../python/docs/tasks/docs.toml): docblocks reads each page's
  blocks, checks its links, and holds every file of every task directory to the doc_examples target
  whose marker is written after that directory's wheel tests passed (`example-untested` otherwise).
  An HTML comment on a task page is refused by the llms site text.
- **The Python quickstart pair**: `python/smoke/src/readme.zig` holds the quickstart blocks of
  [python/README.md](../../python/README.md) and [docs/install.md](../install.md) equal to
  `python/examples/quickstart.{py,expected}`.

What is missing: README examples cannot be copied and run when their imports are hidden, and the
README gate does not map a failure back to `README.md:<line>` (`program.mapReport` exists; only
`tools/build/readme_e2e/verify.zig` calls it). `doc_links` still reads Markdown through a second,
Mojo reader. Python SDK reference pages (`python/docs/`) run nothing. Unrun blocks are silent.
mopm.dev draws `<!-- ... -->` comments of a README as text *(not checked here)*.

## What we take from whom

| Project | What we take |
|---|---|
| Dart excerpter, kotlinx-knit, Azure SDK snippets, Qdrant | Their pages are filled from tested files. We take the tested file and refuse the fill: a page links it |

| rustdoc, mdBook | The model for Rust (our Rust fences in Markdown run nowhere and are ledger rows); mdBook's anchors are the region option weighed below |
| Go testable examples | Ordered check levels: compile, run, compare output |
| Documenter.jl | A failing example fails the docs build; a mode that rewrites the expected output |
| Zig `doctest`, Sphinx-Gallery | An expected failure that turns red when it starts to pass: our probe |
| Sybil | Find, run and judge are separate steps; finding zero examples is a failure |
| trycmd / snapbox, pytest-examples | Accepting new output is a patch a person reviews |
| AWS code examples | A directory per task, a tree per language |
| Instruqt, freeCodeCamp | A step check must fail on the start state before it may pass |
| LLVM lit | Named result classes; its automatic retry is what we refuse |
| polars, LanceDB, Bluehawk; Elasticsearch | The warning: the link between page and test must be enforced, and a harness tied to one markup dies with it |

Not taken: scrut, cram, prysk and byexample (licences, or a silent whole-file skip); the pytest
plugins (pytest in a Buck2 action, and their own reader); Doc Detective, Innovation Engine, Quarto,
Jupyter Book and Modo.

## Pages link their files

The decision: a page that shows a program does not hold a copy of it. Nothing is generated into
source, so no tool fills a fence and no check holds a fence equal to a file.

| Kind | Where the program lives | What the page holds | "Tested" means |
|---|---|---|---|
| Task pages | `example.py`, `example.ts` or `example.sql` and `expected_output.txt` of the task directory | links to those files | the file runs; stdout equals `expected_output.txt`; probes fail with their line |
| Mojo package README | the README itself | complete programs in ```mojo fences (```mojo module for a whole module) | each runs as a welded test of the library, `[tests][readme]`, and the README is read by docblocks, `[tests][readme][docblocks]` |
| Python SDK reference pages | `python/docs/<page>/<name>.py` | links | each file runs against the built wheel in an empty directory |
| Install and getting started (held) | one directory per manager | links | the command file runs as written, then the verify line, then the first script |
| Tutorial lessons, CLI docs (mopm; held) | one directory per step | links | a `seed` case must fail the step check, a `solution` case must pass |
| Runbooks, config, design docs | none | fences | only the reader is shared; their fences are ledger rows or each repository's own checks |

Why:

- **No generated copies in source.** A copy of a file in a page can drift from the file, and the
  only defences are a fill tool and a freshness check that read and rewrite Markdown. Linking has
  nothing to drift. The review of a diff shows one place per change.
- **One way to keep docs runnable.** A task page links the file a test runs. A README block is the
  program a gate runs. Each rule is checked by one reader, and the same two documents never hold
  one program twice.
- **Markup stays plain.** A page has no marker comments, so a renderer that draws HTML comments as
  text shows nothing extra on a task page, and the site text refuses any such comment there.

What a README looks like: the fence is the program. Setup that a reader does not need is hidden in
a `<!-- mojo-hidden` comment of the inline model, which the README gate reads. A README states a
complete program, with its imports and `def main()`, wherever the
author can; hidden lines are for setup that would only distract. A `mojo` fence's body runs inside
`def main()`, so an example that declares a `struct` or a function is a `mojo module` fence.

What stays inline: what is not a program, such as a one-line shell command a reader types
(`mopm add komira-ai/anomaly`), `text` sketches, and diagrams. Of the `sh` fences of package READMEs,
the `sh komira-link` block is held by `link-check`; the others are counted in the first tier and
become ledger rows in the second. A one-line command gains nothing from a file, and running it
would need the network.

## The pieces

### 1. Block reader

Exists: `tools/build/markdown/markdown.zig` reads fences, HTML comments and links with no I/O;
`examples.zig` refuses near misses of `mojo` and reports every refusal at once. New: `blocks --json`
(the same data for programs that are not Zig), near-miss refusals for every known word, an `sdk`
row, and a fence-word table per kind: `run` for `mojo` and `python`, `inline` for `sh` and `text`,
`ledger` for other known words, `ignored` for `mermaid` and fences with no word. `doc_links` moves
onto this reader, so one reader remains.

### 2. Example directory, with probes

Cases are found by file name, never by reading a file: Starlark can `glob` in analysis but cannot
read a file, so one test target per example file comes from the `glob`, with no dynamic action.
Each language's files live in its own tree (`.py` files only under `python/`, as
`//:python_closure` requires; a task's languages join by slug, as `docs/tasks/catalogue.json` does
today).

- A case is `<name>.<ext>`, judged by exit 0, or with an expected output beside it (a task page's
  example uses `expected_output.txt`) that its stdout must equal byte for byte. A README example
  asserts in its own code and has no expected-output file.
- A probe is `probe_<name>.<ext>` with `probe_<name>.error.txt`, one line: it must fail with that
  line. When the feature lands, the probe runs to the end and goes red, and the page must change.
- The example writes its own sample data into its working directory, so a page hides no input.
- A file in the directory with no role, or a file no page links, is refused.

### 3. Runner contract


| | |
|---|---|
| In | the example file (read-only), an environment, limits: a build phase (Mojo) and a run phase, each with a time limit, and a stdout size cap |
| Environment | Mojo: the library's `.mojoc` and its closure (welded), or the installed `.conda` prefix (e2e). Python: the hermetic CPython with the built wheel and its pinned libraries |
| Working directory | fresh, empty and writable |
| Out | exit, stdout, stderr, a one-line summary (Python: the last stderr line; Mojo: the first `error:` line), and a class: `ran`, `hang`, `output-too-big`, `signal`, `oom`, `refused`. A hang is a class, never exit 124, which already means "the compile watchdog killed the compiler" |
| Rules | no network; writes only inside the working directory; the runner judges nothing |


### 4. Exact output compare of task pages

Pass, or a diff naming `expected_output.txt:<line>` followed by the whole actual stdout. Exact, byte
for byte: no final newline is ignored (a missing or extra one is named, as a line `missing`), and
`\n` is the only line end. A case that exits non-zero is red whatever it printed. A probe passes
only with class `ran`, a non-zero exit, and a summary equal to its `.error.txt` line; a hang or a
signal is red. No `...` line, no regex. Three filters exist for the quickstart only (`<cwd>`,
`<version>`, `<abi_version>`); a new one needs a user and a fixture. Authors print floats at fixed
precision, sort rows, and print no times, paths or versions.

### 5. Link rules of task pages

`tasks-check` holds each page to these rules, in `task_page.zig`, `profiles.zig` and `tasks.zig`:

- `page.md` links the example file and `expected_output.txt` of its directory. A SQL page also shows
  the steps that run its statements with `komira-sql`, word for word.
- A page never shows a copy of a linked file.
- A code fence says `ignore (<reason>)` after its word when no run checks it, and the reason is
  shown on the site.
- A `text` fence right after code is refused; the page links `expected_output.txt`.
- The catalogue lists exactly the directories, and a file no page links is refused.

`:pages` of each tree runs this check. Nothing in it reads a file to fill a page, so there is no
patch to apply and no freshness to hold.

## How the tests run the files

- **Task pages.** One wheel test per directory runs the example against the built wheel and compares
  stdout with `expected_output.txt`; one per probe expects the failing line. They are tests of the
  pull request's check.
- **README examples, welded** ([README gate](../../tools/build/mojo/README.md#readme-examples)).
  `[tests][readme]` compiles each fence's program against `:lib` and runs it; the library exists
  only if every one passed. A failure names a generated file today.
- **Both platforms.** On linux-x86_64 in the pull request's check; on darwin-arm64 for the libraries
  of the macOS set, in `release-macos.yml` after the merge, as the README gate builds them.
- **Against the installed package.** `release/readme_e2e` reads the README the staged set holds and
  runs each fence as a whole program (the `mojo module` path) against the installed `.conda`, with
  nothing from the source tree.
- **The zero-examples guard.** `release-check` refuses a released README with no example. A
  `readme = False` library has neither README nor guard.

## Second tier


- **Ledger of unchecked blocks.** `ledger.tsv` per docset: doc, language, sha256 of the block body,
  reason. A known-language fence that is neither run nor checked needs a row; editing the
  block makes the row stale, which fails the build. A `max = N` line stops growth. A **tree guard**,
  like `//:readme_e2e_complete`, gives every Markdown file with a known-language fence a docset or a
  ledger row.
- **`record`.** Runs a case three times on each platform and refuses any difference; its output is a
  patch touching only expected files.
- **Published reruns.** The same cases against the package on its registry after publish. A pass on
  the build and a fail on the published package shows "needs the next release".
- **Site step.** Reads the run results as Buck2 inputs, checks a page's status word (a `gap` needs a
  failing probe), and emits the HTML, a plain `.md` copy and `llms.txt` from the same bytes.

## A worked task page (exists)

`python/docs/tasks/22-read-json-file-write-records-database/` holds `example.py`,
`expected_output.txt`, `page.md` and a probe, `probe_native_insert.py`, which writes the rows with
one komira `INSERT ... SELECT` and must fail with the one line of `probe_native_insert.error.txt`.
The page links the two files; its Postgres variant is a fence that says
`ignore (needs a Postgres server, which the check does not have)`. If the output changes, the wheel
test names `expected_output.txt:<line>`; when komira gains `INSERT`, the probe goes red and the
page and the catalogue status change together.

## What each check proves

Every row has a negative case that must go red and name the line.

| Check | Tier | Defect it catches | Negative case |
|---|---|---|---|
| Reader refusals | 1 | `Mojo`, `py`, an unclosed fence | one fixture per rule, asserting the exact text |
| Count guard | 1 | a reader or a list that finds nothing and passes | a README with no example fails `release-check` |
| Case run and line map | 1 | API drift, a removed symbol | a wrong call fails and names `<file>:<line>` |
| Hermetic run | 1 | an example that works only on the author's disk or network | a read outside the directory fails; a socket fails (Linux) |
| Classes | 1 | a hang or crash counted as a pass | an endless loop is `hang`; a self-kill is `signal` |
| Exact compare | 1 | a changed number, column, error text or row order | one byte differs (exists: `refuses_wrong_expected_output` for a task) |
| Link rules | 1 | a page that shows a copy of its file, or links none; a fence no run checks that does not say so | a page with a copy, a missing link, or a bare code fence fails `tasks-check` naming the line |
| Probe | 1 | a `gap` page after the feature landed | a probe that runs, or fails with another line (exist) |
| Ledger and tree guard | 2 | a skip that grows unseen; an unregistered doc | a stale, duplicate or missing row; an unregistered file |
| Record | 2 | output with times or paths | a case printing the time is refused |
| Published rerun | 2 | docs ahead of the release | the `readme_e2e` scenarios stay |
| Site step | 2 | a red or untested page published | a tree with one red case fails the site build |

None of this proves the prose true or a recorded output right. Engine results are held by the
[conformance tests](../../src/tests/conformance/komira_sql_conformance/README.md) against DuckDB;
the human check is the review of the diff.

## What is not built

- No third-party runner, markup language or notebook format; no wildcard or regex match, no retry,
  no skip word; no fill, no include marker and no generated copy of a file in a page.
- No state shared between examples, no merged compile, no live services in cases.
- No view or tab engine and no status words in the core; no committed run results or host names.

Not checked: whether uv, poetry, pdm, pixi and conda can be pointed at a loopback index; a
network-off platform on the farm; whether buildrules can pin a Zig tool for our other repos.

## Decisions taken

Taken on 2026-11-27, and revised since.

1. **Do pages hold copies of the files their tests run?** No. A task page links its example and
   `expected_output.txt`; a README is a hand-written complete program run by the inline gate and
   docblocks. Nothing is generated into source.
2. **Whole file or a named region in the fence?** Neither applies to task pages, which link the
   whole file. A README fence is the program that runs; a region shows code that did not run as
   shown.
3. **What does a failing example block?** README and SDK-page examples are welded: they block the
   library and the release. Task cases are tests in the pull request's check; the recommendation
   is that they block only the site build after merge, so a docs mistake never holds a fix.
4. **A page that works on main and not on the published wheel: banner or hide?** This needs the
   published rerun (second tier). Recommendation: show it with "needs the next release", written by
   the build from the two results; it clears itself on release.
5. **Does a page carry marker comments?** No. A task page has no HTML comment, and the site text
   refuses one. `<!-- mojo-hidden` stays readable in published README versions and is the only
   comment the inline model uses.
6. **Offer the core outside komira?** Recommendation: no. It lives here; buildrules pins the built
   binary for our other repositories; it becomes a project of its own only when an outside user asks.
