# Common tasks

The data-analysis tasks people do most often, ranked, with what komira can do for each today and,
where it can, a complete example that runs in the pull request's check.

## The catalogue

[catalogue.json](catalogue.json) lists the top 100, one entry per task, in rank order. Each
language's examples join it by slug, and each entry that is not a `gap` says, per form, whether that
form shows the task. An entry has exactly these keys:

| Key | What it is |
|---|---|
| `rank` | 1 for the most common task; the entry at index i has rank i + 1 |
| `slug` | the task's name, lowercase letters, digits and single hyphens; unique, and the one key every language's examples use |
| `category` | Read, Transform, Aggregate, Clean, Join, Write, Time, Strings, Databases, Cloud storage, Nested/JSON, Reporting/export or Performance |
| `question` | "How do I ...?" |
| `status` | `works` (komira does the task), `partial` (komira does part of it, or one form of it, and the page says which) or `gap` (komira cannot do it yet) |
| `issues` | the komira issues that block the task, as `komira-ai/<repo>#<n>`; required for a `gap`, allowed for a `partial` |
| `forms` | for an entry that is not a `gap` (a `gap` has none): one record per form, below |

A form is one way to write a task's program: `sql`, `python`, `typescript` and `mojo` (the untyped
Mojo SDK), in that order, the order of the tabs. `forms` has exactly those keys, and each record
has:

| Key | What it is |
|---|---|
| `status` | `works` (the form's example does the whole task), `partial` (it does part of it, and its page says which), `not-shown` (the form can express the task and shows it not yet) or `no-tab` (the form cannot express the task, so the site draws no tab for it; that is not a gap) |
| `reason` | for `not-shown` and `no-tab` only, and required there: one line saying why. A `no-tab` reason names what makes the task impossible in that form, never work not done |
| `issues` | optional: the issues that block this form only, in the same `komira-ai/<repo>#<n>` form |

The entry's `status` is the best of its forms: `works` when any form works, else `partial`. An
entry none of whose forms is `works` or `partial` is a `gap`, and has no `forms`. A form is shown
only by a tested example: a form that has no tree yet (Mojo today) is `not-shown` or
`no-tab` in every entry, and a tree holds a directory for exactly the entries whose form is `works`
or `partial`. [docs/design/task_examples_languages.md](../design/task_examples_languages.md) is the
design.

The ranking, and the evidence of how often each task is asked, come from public sources: call counts
of pandas functions in Kaggle notebooks, the canonical Stack Overflow questions, and the guides of
DuckDB and Polars. Ranks past about 50 are less certain than those before.

## The examples, one tree per language

Each form keeps its examples under the package whose runner runs them, in one directory per task
named `<rank>-<slug>` after its catalogue entry. A task has a directory in a form's tree exactly
when its `forms` record for that form is `works` or `partial`; a `gap` has none anywhere.

| Form | Directories | What each holds |
|---|---|---|
| `sql` | [python/docs/sql_tasks/](../../python/docs/sql_tasks/) | `example.sql`, `expected_output.txt`, `page.md` |
| `python` | [python/docs/tasks/](../../python/docs/tasks/) | `example.py`, `expected_output.txt`, `page.md` |
| `typescript` | [node/docs/tasks/](../../node/docs/tasks/) | `example.ts`, `expected_output.txt`, `page.md` |
| `mojo` | none yet | |

Each form is one row of the checker's profile table, `PROFILES` in
`tools/build/readme_examples/profiles.zig`: its tree, its file names and its fence word. A new tree
is a profile row that names it, with its BUCK file, in one pull request.

In each tree (`<ext>` is the form's extension, `.sql`, `.py` or `.ts`):

- `example<ext>` is a complete program. It makes its own small input files in the directory it runs
  in, and uses no network.
- `expected_output.txt` is exactly what the example prints.
- `probe_<name><ext>` with `probe_<name>.error.txt` (optional, for a form that is `partial` only)
  is a probe: a program written the way the task would be done if komira could, and the one line it
  fails with today: `<Type>: <message>` of the exception in Python, `<name>: <message>` of the
  error in TypeScript, and the engine's message alone in SQL (no error type, so that the Python and
  the Node run hold the same line). A probe must fail with exactly that line. The day it runs to the end, its
  target goes red, and the page, the catalogue record and the probe change together. A page need
  not show a probe.
- `page.md` is the task's page in that form: its first line is `# ` and the question, then a
  one-line answer, the program, its output, notes, and the related tasks by rank.

### A page that links its files

A page is plain Markdown that docblocks, the docs tool of buildrules, reads: it links its program
and its expected output, and shows neither as a copy.

```markdown
The program is [example.py](example.py). komira's tests run it against the built wheel and hold
what it prints to [expected_output.txt](expected_output.txt), byte for byte.
```

The pages check holds such a page (one that holds no include marker and links a file of its
directory) to these rules (`tools/build/readme_examples/include.zig`):

- every file a page of its form shows is the target of a link: its example and
  `expected_output.txt` by their names, and a shared file of the tree (`run_sql.py` of the SQL tree)
  as `../<name>`. A link inside code or a code span is none;
- a fence of any form's code word (`sql`, `python`, `typescript` or `mojo`) says
  `ignore (<reason>)` after its word, as ```` ```python ignore (needs a Postgres server, which the
  check does not have) ````: no run backs a block of code on a page yet. docblocks reads the reason,
  and the site shows it as "Not run by komira's tests: <reason>.";
- a not-tested marker is refused (the fence says `ignore` instead), and so is a `text` fence directly
  after code, as below, since the run's output is the linked `expected_output.txt`.

Every page of `python/docs/tasks` has this form. The TypeScript pages are moving to it; the ones not moved yet
still show their files through include markers, as below (`git grep -l '<!-- include '
node/docs/tasks` lists them). A page with an include marker is held by the include rules alone.

### A page that shows its files through include markers

A page shows a file through an include marker, on the line directly before a fence, both at the
start of their lines:

````markdown
<!-- include example.py -->
```python
...example.py, byte for byte...
```
````

The fence's word is fixed by the file's extension (`.sql` is `sql`, `.py` is `python`, `.ts` is
`typescript`, `.txt` is `text`), and the marker names a file of the task directory by its file name. Every page includes
its form's example and `expected_output.txt`. A fence that shows no file says why on the line before
it, as `<!-- not-tested: <reason> -->`, and the page should say so in its prose too. A fence of any
form's code word (`sql`, `python`, `typescript` or `mojo`) needs an include or that marker, on every
page, so a TypeScript page cannot slip in an unchecked Python fence. So does a `text` fence that
directly follows code or an include with only blank lines between, so a page never shows output that
no run printed. The near misses of those words (`SQL`, `py`, `ts`, `Mojo`) are refused, naming the
word to use. A file is shown once, ends in a line feed, and holds no carriage return, byte order mark
or line ending in a space or a tab.

These are the rules of every document in komira that shows files, not of task pages alone: a
package README's examples are held by the same rules, from the same code, through the same commands
(`check` and `fill` of the README examples tool, one row each of the rule table in
`tools/build/readme_examples/include.zig`). What differs is only the row: a README names
`examples/<name>.mojo` (and `examples/<name>.expected_output.txt`) where a page names a file of its
own directory, and fences its examples in `mojo` where a page uses its form's word. The README side is
[Source-first READMEs](../../tools/build/mojo/README.md#source-first-readmes), and the design of both
is [docs/design/documentation_tests.md](../design/documentation_tests.md). The marker words are
spelled once, in `MARKERS` of `tools/build/readme_examples/markers.zig`.

**A stale page is mended by `fill`, as a README is.** (A page that links its files is never stale:
`fill` writes it as it is.) After editing an example or its
`expected_output.txt`, build the `:pages[fill]` of its tree (`//python/docs/sql_tasks:pages[fill]`,
`//python/docs/tasks:pages[fill]`, `//node/docs/tasks:pages[fill]`) and apply the patch it writes from the repository root with
`git apply`: it rewrites every stale include block of every page from its file and touches nothing
else, and it is empty when every page is fresh.

## The SQL tree

No program of its own runs a `.sql` file: an SDK's `sql()` does. Two short files, each kept once
for the whole tree, run a task's `example.sql` statement by statement and print every result, and
every SQL page shows both through include markers:
[python/docs/sql_tasks/run_sql.py](../../python/docs/sql_tasks/run_sql.py), with the Python
package, and [node/docs/run_sql.ts](../../node/docs/run_sql.ts), with the TypeScript one. A reader
copies what the tests ran.

- **One statement at a time.** Each file splits `example.sql` at every `;` that ends a line and
  hands each statement, without its `;`, to `sql()`. So an example ends every statement with `;` at
  the end of a line, and ends with a line feed. The `sql` profile refuses, by file and line, an
  `example.sql` (or a probe's `.sql`) whose last line is not a `;`-ended line followed by a line
  feed, a string literal or quoted name that runs over two lines, a `/* */` comment, a `--`
  comment that ends its line with `;`, and a `;` with anything after it on its line (a space, a
  comment, a second statement, a carriage return).
- **What is printed.** For each statement, a line of its column names, then a line per row, the
  values separated by a tab and a null written `NULL`. A `COPY ... TO` answers its `Count` the same
  way.
- **One expected output, held by both runs.** The Python run and the Node run each copy the task's
  `example.sql` into a new empty directory, run their file there, and compare what it prints with the
  one `expected_output.txt`. Python writes `True` and `7.0` where JavaScript writes `true` and `7`,
  so a SQL example selects only integers and strings, and casts any other value to text in the query
  (`CAST(x AS VARCHAR)`).
- **Inputs.** An example makes its input files itself, with `COPY (<query of literal rows>) TO
  '<file>'`, and reads them in the query (`read_csv('<file>')`). A task directory holds no input
  file.
- **The page** shows `example.sql` and its output, then the steps that run them, which are the same
  on every SQL page and spelled once, as the `sql` profile's `steps` in `profiles.zig` (every page
  holds them word for word), then `run_sql.py` and `run_sql.ts`.
- **A probe** is `probe_<name>.sql` with `probe_<name>.error.txt`, and the line is the engine's
  message alone, with no error type, so that both runs hold it.

## What the pull request's check holds

Each tree's BUCK file declares the same kinds of targets, all in the pull request's check:
`python/docs/sql_tasks/BUCK`, `python/docs/tasks/BUCK` and `node/docs/tasks/BUCK`.

- `:pages` holds the catalogue to the tree:
  - every entry has the keys above with their forms, every `gap` names its issues, every entry's
    `status` is the best of its forms, and no form without a tree is shown;
  - every directory is named after an entry that is not a `gap`: its slug finds the entry, its rank
    is the entry's, and the entry's record for the tree's form is `works` or `partial`;
  - every entry whose record for the tree's form is `works` or `partial` has a directory;
  - every directory holds the three files and nothing but probe pairs, a probe's error file is one
    line, and only a `partial` form has probes;
  - every page follows the rules above: it links its files, or follows the marker rules, each
    include equal to its file byte for byte.

  It is `tasks-check --profile <form>` of the Zig tool `//tools/build/readme_examples:tool`
  (`task_pages_check`, `tools/build/readme_examples/task_pages.bzl`), which reads the page through
  the shared Markdown module and holds it by the rules above. Every tree's `:pages` reads the whole
  catalogue, so a change to the catalogue alone is checked by each of them. A stale include is named
  as `page.md:<line>`, the first line of the fence that is not the file's, with the line of the file
  it should be and the `[fill]` that mends it. Building `:pages` also builds `:pages[check]`, the
  tool's `check --kind task --profile <form>` over every page: the freshness check a package
  README's `[tests][readme][check]` is. `:pages[fill]` is the patch above.

  Its output is a report: a line `<directory> <status>` per directory of the tree, a line
  `rank <n> <slug>: sql <status>, python <status>, typescript <status>, mojo <status>` per entry
  that is not a `gap`, and a last line per form counting its `works`, `partial`, `not-shown` and
  `no-tab` entries. It fails no pull request: the counts are what is left to write.
- `:<rank>-<slug>`, one per directory, runs the example as a user gets the package, from a new empty
  directory, and holds what it prints to `expected_output.txt` byte for byte. A difference is named
  as `expected_output.txt:<line>`, with both lines, and both texts in the log.
  - Python (`task_examples`, `python/task_examples.bzl`): the built wheel in an empty virtual
    environment of the hermetic CPython 3.13, with its pinned pyarrow and protobuf and nothing else,
    no network and no library path. An exception is named as `example.py:<line>`, with the
    traceback in the log.
  - SQL, in Python (`task_examples` with `--run-sql`): the same wheel and environment, with
    `run_sql.py` run from a new empty directory that holds a copy of `example.sql`. A statement that
    fails is named as `example.sql: failed: <message>`, the engine's message.
  - SQL, in TypeScript: one target for the whole tree, `//node/docs:sql_tasks` (`npm_sql_tasks`,
    `node/task_examples.bzl`), installs the npm package as below, type-checks `run_sql.ts`, then runs
    every directory's `example.sql` and probes through it, each from a new empty directory. It reads
    the tree through `//python/docs/sql_tasks:node_tree`, its `.sql` and `.txt` files alone. A
    failure names the directory's file under `python/docs/sql_tasks/`, as the Python run does.
  - TypeScript (`npm_task_examples`, `node/task_examples.bzl`; `node_act run-task-example`,
    `tools/build/node_tools`): the packed npm package, its platform package and the pinned
    `apache-arrow` closure installed with the pinned npm into an empty project, offline, with
    `--ignore-scripts` and `--engine-strict`, as `//node:install_test` installs them. Then
    `example.ts` is type-checked with the TypeScript compiler of `//node/devtools:modules`, strict,
    against the installed package's declarations: a type error is named as
    `example.ts:<line>:<col>`. Then the pinned Node.js 24 runs it, as written, from a new empty
    directory. An error it throws is named as `example.ts:<line>: threw <name>: <message>`, the
    line taken from the first stack frame in the file.
- `:<rank>-<slug>__probe_<name>`, one per probe, runs the probe the same way. It is red when the
  probe runs to the end, or fails with another line than its `.error.txt`. A TypeScript probe is
  type-checked first, and one that throws a `SyntaxError`, or imports a module that cannot be
  found, is refused whatever its `.error.txt` says: a probe fails for what komira cannot do yet.
- `:examples` builds every one of those runs. It is the package's one row for them in the check
  set's committed roots (its one file, `ci/roots/komira/<package>:examples`): each run is its
  dependency, declared from the directories, so a pull request that adds or removes a task
  directory changes no file outside the directory and adds no root file. A run that fails is still
  named by its own label, `//<package>:<rank>-<slug>`.
- `//python/docs/tasks:docs_check` is the docs check of the Python pages, buildrules'
  `docs_site` over [python/docs/tasks/docs.toml](../../python/docs/tasks/docs.toml), with the
  docblocks of the buildrules cell: `:docs_manifest` holds docs.toml to every page,
  `:docs_links` every link and anchor of the pages (a link to a file of a task directory, an
  example root, must name a file there), `:docs_blocks_<page>` reads each page's blocks with
  `docblocks run` (a fence that says `ignore (<reason>)` is not run; docs.toml skips the python
  fences of the pages that still include their files), and `:docs_examples` holds every file of
  every task directory to `:doc_examples_<rank>-<slug>`, whose marker is written only after that
  directory's runs above passed (`task_doc_examples`, `python/task_examples.bzl`): a file under a
  task directory that no such target lists fails with `example-untested`. `:llms` depends on it, so
  it is in the check whenever the pages are.
- `//node/docs/tasks:docs_check` is the same check of the TypeScript pages, over
  [node/docs/tasks/docs.toml](../../node/docs/tasks/docs.toml). There each task's and each probe's
  run is itself a `doc_examples` target of buildrules (`npm_task_examples`,
  `node/task_examples.bzl`): a task's lists its directory's `example.ts`, `expected_output.txt` and
  `page.md`, a probe's its two files, and its run is `run-task-example` over them, so an edit of one
  directory runs its examples alone. docs.toml skips the typescript fences of the pages that still
  include their files.
- `//python/docs/tasks:frames_only` reads the `example.py` of each directory its list names, one
  per line in sorted order, and runs none: it is red when one's code calls a method that reaches
  SQL (`sql`, `register`, `register_<anything>` or `add_sql_binding`), naming the line of the
  first such call (`python/tests/run_task_example.py`, `--frames-only`). It and its refusing
  targets below are roots of the check set of their own, one file each under
  `ci/roots/komira/python/docs/`.
- Targets that prove these runs can fail. Each passes only when its run fails with the exact line:
  - SQL, with fixtures from `python/tests/fixtures/` and `node/tests/fixtures/`:
    `//python/docs/sql_tasks:refuses_wrong_expected_output`, `:refuses_example_that_fails`,
    `:refuses_probe_that_runs` and `:refuses_probe_with_another_error`; and
    `//node/docs:refuses_sql_output_that_differs` (a statement that selects a boolean, which the
    two runs print differently) and `//node/docs:refuses_sql_wrong_expected_output`;
  - Python: `refuses_wrong_expected_output` (rank 1's example against an expected output that
    differs in one line), `refuses_example_that_raises`, `refuses_probe_that_runs` and
    `refuses_probe_with_another_error`; and, for `:frames_only` below,
    `refuses_example_that_calls_sql`, `refuses_example_that_is_not_python` and
    `refuses_example_that_registers_a_table`;
  - TypeScript, with fixtures from `node/tests/fixtures/`: `refuses_wrong_expected_output` (rank
    75's example against an expected output that differs in one line),
    `refuses_example_that_throws`, `refuses_example_that_does_not_typecheck`,
    `refuses_probe_that_runs`, `refuses_probe_with_another_error` and
    `refuses_probe_with_syntax_error`.

**Platforms.** The pull request's check runs every example on linux-x86_64, the TypeScript ones on
the pinned Node.js 24, and on macOS arm64 the Python examples the change reaches. Each Python
example and probe has a macOS twin, `//python/docs/tasks:<rank>-<slug>_macos_arm64` (and
`<rank>-<slug>__probe_<name>_macos_arm64`): the same run on the macOS arm64 wheel, in the pinned
macOS CPython 3.13, on the farm's Macs. The macOS part of the check
([docs/ci.md](../ci.md#the-macos-part-of-the-check)) builds the twin of each example and probe the
change reaches: a change to one task directory runs that directory's twins, a change to the
wheel's closure runs every twin, and a change that reaches no example runs none. Each Python target
reads its own task directory only (`<rank>-<slug>__files`), so a change to one directory reaches no
other. After merge, `release-macos.yml` builds every twin, as
`//python/docs/tasks:examples_macos_arm64`, in its step `build the macOS Python harness tests`. An
example that cannot run on macOS by design says so on its page; none does today. The SQL tree's
Python runs have twins too, `//python/docs/sql_tasks:<rank>-<slug>_macos_arm64`, which only
`release-macos.yml` builds, after merge, as `//python/docs/sql_tasks:examples_macos_arm64`. The
TypeScript examples, and the Node run of the SQL tree, have no macOS run yet.

The TypeScript examples also run against the package as anyone installs it:
`//node/docs/tasks:install_from_registry` serves the npm tarballs from a loopback registry, runs
`npm install @komira-ai/komira` in an empty folder, and runs every `example.ts` there, held to its
`expected_output.txt` byte for byte ([node/README.md](../../node/README.md#installing-it-as-anyone-does)).
The pull request's check builds it on linux-x86_64, with `refuses_registry_wrong_expected_output`,
`refuses_registry_without_peer` and `refuses_registry_without_platform_package`, which pass only
when the run fails with their exact line. On macOS arm64,
`//node/docs/tasks:install_from_registry_macos_arm64` is the same on the farm's Macs, in npm.yml's
macOS job after merge, never in a pull request; the set with the macOS package is kept, and so
published, only when it passed.

The other supported Pythons (python/pythons.bzl: CPython 3.11, 3.12 and 3.14) each have one run of
every example and probe: on linux-x86_64, `//python/docs/tasks:examples_py311`, `:examples_py312`
and `:examples_py314`, each a root of the check set of its own (one file under
`ci/roots/komira/python/docs/`), so the pull request's check runs them; on macOS
arm64, their twins `:examples_py311_macos_arm64` and so on, on the pinned macOS interpreter of that
minor, which `release-macos.yml` builds in the same step after merge. A run that fails names the
task or probe and its line.

## Writing an example whose output is stable

The comparison is byte for byte, and there is no word to skip or normalize a line. So an example
prints only what is the same on every run and every machine:

- no times, durations, dates of today, process ids, random values or sizes in memory;
- no paths, host names or addresses: name a file by the name the example gave it, never by where it
  ended up;
- nothing whose order is not promised: sort a query's rows with `ORDER BY` or `sort_values` before
  printing them, and print a set or a dictionary built from data in sorted order;
- floats with a fixed number of digits (`f"{x:.2f}"` in Python, `x.toFixed(2)` in TypeScript, or
  `round` in the query) unless the value is exact in binary, as 0.5 and 7.0 are;
- no versions: not komira's, not pyarrow's or apache-arrow's, not Python's or Node.js's.

Each form prints rows its own way, and every example of a form prints them the same way:

- **Python** prints what `to_pylist()` gives, a list of dicts (`{'id': 1, 'name': 'Ana'}`), with
  `None` for a null.
- **TypeScript** prints a result as a line of its column names, then a line per row, the values
  separated by a tab, with `console.log`. A value is written with `String(v)` and a null as `NULL`:
  `apache-arrow` gives a 64-bit integer as a `bigint`, which `String` writes without its `n`, and a
  string as it is. `String` writes `7.0` as `7` and `true` as `true`, where Python writes `7.0` and
  `True`, so a TypeScript output is its own file and never a copy of the Python one. Rank 75's
  example spells this out in a small `print` function,
  [example.ts](../../node/docs/tasks/75-join-value-falls-two-bounds/example.ts), which each
  TypeScript example copies as it is.
