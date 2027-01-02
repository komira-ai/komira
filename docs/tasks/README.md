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
only by a tested example: a tree holds a directory for exactly the entries whose form is `works`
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
| `mojo` | [src/komira/docs/tasks/](../../src/komira/docs/tasks/) | `example.mojo`, `expected_output.txt`, `page.md` |

Each form is one row of the checker's profile table, `PROFILES` in
`tools/build/readme_examples/profiles.zig`: its tree, its file names and its fence word. A new tree
is a profile row that names it, with its BUCK file, in one pull request.

In each tree (`<ext>` is the form's extension, `.sql`, `.py`, `.ts` or `.mojo`):

- `example<ext>` is a complete program. It makes its own small input files in the directory it runs
  in, and uses no network.
- `expected_output.txt` is exactly what the example prints.
- `probe_<name><ext>` with `probe_<name>.error.txt` (optional, for a form that is `partial` only)
  is a probe: a program written the way the task would be done if komira could, and the one line it
  fails with today: `<Type>: <message>` of the exception in Python, `<name>: <message>` of the
  error in TypeScript, the message of the error `main` raises in Mojo, and in SQL what
  `komira-sql` writes to stderr when it refuses the statement (the line `Error: <step>: <reason>`,
  then the line `  step <s>, code <c>, line <l>, column <n>` with the parts it has). A probe must
  fail with exactly that text. The day it runs to the end, its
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

Every page of the four trees has this form, a SQL page's opening paragraph in its own words
(the SQL tree, below). The pages check (`tasks-check` of the README examples
tool, `tools/build/readme_examples/task_page.zig`) holds it to these rules, each refusal named as
`page.md:<line>`, or `page.md` alone when it has no line:

- the first line is `# ` and the task's question;
- every file every page of its tree shows is the target of a link outside code and code spans: the
  example and `expected_output.txt` by their names. A page that leaves out one of the links is
  refused;
- a fence of any form's code word (`sql`, `python`, `typescript` or `mojo`) says
  `ignore (<reason>)` after its word, as ```` ```python ignore (needs a Postgres server, which the
  check does not have) ````: no run backs a block of code on a page. docblocks reads the reason,
  and the site shows it as "Not run by komira's tests: <reason>.". A page of one form cannot show
  another form's program unmarked;
- a near miss of a code word (`SQL`, `py`, `ts`, `Mojo`) is refused, naming the word to use;
- a `text` fence directly after code, with only blank lines between, is refused: the output is the
  linked `expected_output.txt`, so a page never shows output that no run printed;
- the SQL profile also holds the steps every SQL page shows, word for word, once (below).

Nothing is generated into a page, and nothing is compared with it: the page holds no copy of a
file, so an edit of an example or its `expected_output.txt` leaves every page as it is. The design
is [docs/design/documentation_tests.md](../design/documentation_tests.md); a package README is
written by hand and its examples are run by the inline README gate
([README examples](../../tools/build/mojo/README.md#readme-examples)).

## The SQL tree

The SQL tree is run by the SQL shell, `komira-sql` ([src/sql_shell](../../src/sql_shell/README.md#the-program)),
the program that runs SQL text: no SDK takes SQL text. Each example is the file that program
runs, `komira-sql -f example.sql`, which runs each statement in order and stops at the first
refusal with exit 1.

- **Statements.** `komira-sql` splits a file at each `;` outside quotes and comments. The `sql`
  profile keeps every example in the one shape its page shows: it refuses, by file and line, an
  `example.sql` (or a probe's `.sql`) whose last line is not a `;`-ended line followed by a line
  feed, a string literal or quoted name that runs over two lines, a `/* */` comment, a `--` comment
  that ends its line with `;`, and a `;` with anything after it on its line (a space, a comment, a
  second statement, a carriage return).
- **What is printed.** The program's default `--format table`: for each statement, the column names
  between `+---+` rules, a line per row (numbers right-aligned, other values left-aligned, a null
  written `NULL`), then `(<n> rows)`, or `(1 row)`. A `COPY ... TO` prints its answer, one column
  `Count`, the same way.
- **One expected output.** The run copies the task's `example.sql` into a new empty directory, runs
  `komira-sql --libkomira <libkomira> -f example.sql` there with an environment of only `TMPDIR`
  (a directory of its own), `LC_ALL=C` and `TZ=UTC0`, and holds what it prints to
  `expected_output.txt` byte for byte. The example must exit 0.
- **Inputs.** An example makes its input files itself, with `COPY (<query of literal rows>) TO
  '<file>'`, and reads them in the query (`read_csv('<file>')`). A task directory holds no input
  file.
- **The page** links `example.sql` and `expected_output.txt`, and says that `expected_output.txt`
  is what the SQL shell prints for the statements, and that komira's tests run them with it and hold
  its output to that file, byte for byte. Then it shows the steps every SQL page shows, word for
  word (`SQL_STEPS` in `profiles.zig`; the `sql` profile has no file shared by its pages):

  ```text
  To run the statements:

  1. Save [example.sql](example.sql) in an empty folder.
  2. In that folder, run `komira-sql -f example.sql`.
  ```

  The reader's command has no `--libkomira`: the test's built program is not installed where the
  loader finds libkomira, so the run names the library, and an installed `komira-sql` finds it by
  name.
- **A probe** is `probe_<name>.sql` with `probe_<name>.error.txt`: the text `komira-sql` writes to
  stderr when it refuses the statement, the whole of it (the line `Error: <step>: <reason>`, then
  the line `  step <s>, code <c>, line <l>, column <n>` with the parts it has). The program must
  exit 1.

## What the pull request's check holds

Each tree's BUCK file declares the same kinds of targets, all in the pull request's check:
`python/docs/tasks/BUCK`, `node/docs/tasks/BUCK`, `src/komira/docs/tasks/BUCK` and
`python/docs/sql_tasks/BUCK`.

- `:pages` holds the catalogue to the tree:
  - every entry has the keys above with their forms, every `gap` names its issues, every entry's
    `status` is the best of its forms;
  - every directory is named after an entry that is not a `gap`: its slug finds the entry, its rank
    is the entry's, and the entry's record for the tree's form is `works` or `partial`;
  - every entry whose record for the tree's form is `works` or `partial` has a directory;
  - every directory holds the three files and nothing but probe pairs, a probe's error file is one
    line (a SQL probe's is what `komira-sql` writes, up to two lines), and only a `partial` form has
    probes;
  - every page follows the rules above: it links its files and shows no copy of them.

  It is `tasks-check --profile <form>` of the Zig tool `//tools/build/readme_examples:tool`
  (`task_pages_check`, `tools/build/readme_examples/task_pages.bzl`), which reads the page through
  the shared Markdown module and holds it by the rules above. Every tree's `:pages` reads the whole
  catalogue, so a change to the catalogue alone is checked by each of them.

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
  - TypeScript (`npm_task_examples`, `node/task_examples.bzl`; `node_act run-task-example`,
    `tools/build/node_tools`): the packed npm package, its platform package and the pinned
    `apache-arrow` closure installed with the pinned npm into an empty project, offline, with
    `--ignore-scripts` and `--engine-strict`, as `//node:install_test` installs them. Then
    `example.ts` is type-checked with the TypeScript compiler of `//node/devtools:modules`, strict,
    against the installed package's declarations: a type error is named as
    `example.ts:<line>:<col>`. Then the pinned Node.js 24 runs it, as written, from a new empty
    directory. An error it throws is named as `example.ts:<line>: threw <name>: <message>`, the
    line taken from the first stack frame in the file.
  - Mojo (`mojo_task_examples`, `tools/build/mojo/task_examples.bzl`; `run-task-example` of the
    README examples tool): `example.mojo` compiled by the pinned Mojo compiler against `komira`,
    the untyped SDK of [src/komira](../../src/komira/), as the build holds the installed package
    (its library, built once its own tests passed, and the shared library libkomira beside it),
    with no other library of the repository on the include path. A compile error is named as the
    compiler's first `example.mojo:<line>:<col>: error:` line. Then the program runs through the
    gate of every welded test, from a new empty directory. An error `main` raises is named as
    `example.mojo: main raised "<message>"`: the runtime prints no line for it.
    A task that reads an object store names a store in the `stores` of `mojo_task_examples`
    (`src/komira/docs/tasks/BUCK`), since Mojo has no HTTP server with which the program could
    start a stand-in itself: `task_store` of `src/tests/e2e/komira_objectstore_e2e` serves the run's
    directory, `sales/` as an S3 bucket and `reports/` as an Azure Blob container, with the fakes of
    the object-store tests, which check every signature. Its files are read again at each request,
    so the program writes its own objects first. The run starts it before the program, gives the
    program its two endpoints, S3's then Azure's, as its arguments, and stops it after; a store that
    prints no endpoints is named as `example.mojo: the object store stand-in did not start:
    <reason>`. On macOS such a run is placed on a farm job that may bind sockets.
  - SQL (`sql_task_examples`, `src/sql_shell/task_examples.bzl`; `run-sql-task` of the README
    examples tool, `tools/build/readme_examples/sql_task.zig`): the built `komira-sql` and the
    libkomira the same build made, run as the SQL tree above says. A refusal is named as
    `expected_output.txt:<line>` for a difference of output, and as `example.sql: exited <code>:
    <the first line of its stderr>` for an example that fails.
- `:<rank>-<slug>__probe_<name>`, one per probe, runs the probe the same way. It is red when the
  probe runs to the end, or fails with another line than its `.error.txt`. A TypeScript probe is
  type-checked first, and one that throws a `SyntaxError`, or imports a module that cannot be
  found, is refused whatever its `.error.txt` says: a probe fails for what komira cannot do yet. A
  Mojo probe that does not compile is refused the same way.
  A SQL probe is run as `komira-sql` runs an example, and is red when the program exits 0, or exits
  another way than 1, or writes another text to stderr than its `.error.txt`.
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
  `docblocks run` (a fence that says `ignore (<reason>)` is not run), and `:docs_examples` holds every file of
  every task directory to `:doc_examples_<rank>-<slug>`, whose marker is written only after that
  directory's runs above passed (`task_doc_examples`, `python/task_examples.bzl`): a file under a
  task directory that no such target lists fails with `example-untested`. `:llms` depends on it, so
  it is in the check whenever the pages are.
- `//node/docs/tasks:docs_check` is the same check of the TypeScript pages, over
  [node/docs/tasks/docs.toml](../../node/docs/tasks/docs.toml). There each task's and each probe's
  run is itself a `doc_examples` target of buildrules (`npm_task_examples`,
  `node/task_examples.bzl`): a task's lists its directory's `example.ts`, `expected_output.txt` and
  `page.md`, a probe's its two files, and its run is `run-task-example` over them, so an edit of one
  directory runs its examples alone. Every page links its files, so docs.toml skips no fence.
- `//python/docs/tasks:frames_only` reads the `example.py` of each directory its list names, one
  per line in sorted order, and runs none: it is red when one's code calls a method that reaches
  SQL in an earlier release of the package (`sql`, `register`, `register_<anything>` or
  an SQL-binding method, which it has none of now), naming the line of the
  first such call (`python/tests/run_task_example.py`, `--frames-only`). It and its refusing
  targets below are roots of the check set of their own, one file each under
  `ci/roots/komira/python/docs/`.
- Targets that prove these runs can fail. Each passes only when its run fails with the exact line:
  - Python: `refuses_wrong_expected_output` (rank 1's example against an expected output that
    differs in one line), `refuses_example_that_raises`, `refuses_probe_that_runs` and
    `refuses_probe_with_another_error`; and, for `:frames_only` below,
    `refuses_example_that_calls_sql`, `refuses_example_that_is_not_python` and
    `refuses_example_that_registers_a_table`;
  - TypeScript, with fixtures from `node/tests/fixtures/`: `refuses_wrong_expected_output` (rank
    75's example against an expected output that differs in one line),
    `refuses_example_that_throws`, `refuses_example_that_does_not_typecheck`,
    `refuses_probe_that_runs`, `refuses_probe_with_another_error` and
    `refuses_probe_with_syntax_error`;
  - Mojo, with fixtures from `src/komira/docs/tasks/tests/fixtures/` laid out as a task directory:
    `passes_example_that_prints_its_expected_output` (the run passes), `refuses_wrong_expected_output`
    (the same program against an expected output that differs in one line),
    `refuses_example_that_raises`, `refuses_example_that_does_not_compile`,
    `refuses_example_whose_store_does_not_start` (the same program with a store that exits before
    it prints its endpoints), `refuses_probe_that_runs`, `refuses_probe_with_another_error` and
    `refuses_probe_that_does_not_compile`;
  - SQL, with fixtures from `src/sql_shell/tests/fixtures/`: `refuses_wrong_expected_output`
    (rank 75's example against an expected output that differs in one line),
    `refuses_example_that_fails`, `refuses_probe_that_runs` and `refuses_probe_with_another_error`.

**Platforms.** The pull request's check runs every example on linux-x86_64, the TypeScript ones on
the pinned Node.js 24. Each Python
example and probe has a macOS twin, `//python/docs/tasks:<rank>-<slug>_macos_arm64` (and
`<rank>-<slug>__probe_<name>_macos_arm64`): the same run on the macOS arm64 wheel, in the pinned
macOS CPython 3.13, on the farm's Macs. No pull request builds a twin: macOS is checked only after
the merge. Each Python target reads its own task directory only (`<rank>-<slug>__files`), so a
change to one directory reaches no other. After merge, `release-macos.yml` builds every twin, as
`//python/docs/tasks:examples_macos_arm64`, in its step `build the macOS Python harness tests`. An
example that cannot run on macOS by design says so on its page; none does today. Each Mojo
example and probe has a macOS twin the same way, `//src/komira/docs/tasks:<rank>-<slug>_macos_arm64`:
the example compiled against the komira package built for macOS arm64 and run on a farm Mac.
`release-macos.yml` builds them, as `//src/komira/docs/tasks:examples_macos_arm64`, with the twin of
`passes_example_that_prints_its_expected_output`, in the same step after merge. The
TypeScript and SQL examples have no macOS run yet.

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
- **Mojo** prints a collected result with `print(result)`: the table komira's frames write, between
  `+---+` rules, with a row of column names, a row of type names (`i64`, `f64`, `str`), a line per
  row (at most 20), numbers aligned right, a null written `NULL`, and a last line `<n> rows`.
  Rank 75's [expected_output.txt](../../src/komira/docs/tasks/75-join-value-falls-two-bounds/expected_output.txt)
  shows two such tables.
