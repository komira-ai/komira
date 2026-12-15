# Task examples in SQL, Python, TypeScript and Mojo

Status: design; slices 1 and 2 are built (section 8), slice 4 is landing in batches of tasks in rank
order (the catalogue's records say which tasks each form shows), and slices 3, 5 and 6 are not. The owner has answered every
question it put to him. This document adds SQL,
TypeScript and Mojo examples to the task pages of [docs/tasks/README.md](../tasks/README.md). It
uses the framework of [testing the code in our documents](documentation_tests.md): the same
markers, the same checker and the same kind of targets. Where that framework already has a rule,
this document applies the rule and does not make a new one. Counts are from main of this
repository at commit 4371842 (`git rev-parse --short origin/main` when this text was last
changed), and each count names how it was taken. *[est]* marks an estimate.

It is a separate document, not a section of `documentation_tests.md`. That document's decisions
are already taken, and a separate page leaves the accepted text alone. `documentation_tests.md`
lists TypeScript as held: it "needs a contract this doc does not write". This document is that
contract for task pages. Package READMEs and SDK pages in TypeScript are not covered. The Mojo SDK
itself is the subject of the Mojo SDK design (komira-ai/komira#2496, open); this
document uses what that design proposes and says where the two meet.

## The gate this design serves

The owner's gate for publishing komira.dev: "we need to have the examples working in all 3
languages: python, typescript, and mojo". He has also asked for the Mojo direct tab (the package
`komira_direct`) among them. On a task a language cannot express he ruled that the language has no
tab for it. He has since taken
back the wait for every language: komira.dev launches with the Python SDK's examples, and
TypeScript, then the untyped Mojo SDK (`komira`) and Mojo direct (`komira_direct`), join later as
tabs on the same pages. So the rule is:

- every task a language **can** express is written and tested in it, and works on macOS too;
- a task a language **cannot** express has **no tab** in that language, and that is not a gap;
- a language gets a tab on a task only when that language's example for it passed; a task it can
  express but does not show yet has no tab and no "not yet" tag on the site (its catalogue record
  stays `not-shown`, with its reason, for the checker and the report);
- the site's first publish waits for the Python tree alone; no other form holds it.

The site design, [komira_dev.md](komira_dev.md), carries the rule: what the first publish needs, how
the other languages join, and the publishing steps.

Which ranks have no tab, and which are not yet, is in [The gate](#the-gate).

## Words used here

- **Task**: one entry of `docs/tasks/catalogue.json`, a question such as "How do I read a CSV
  file?", with a rank and a short name (its *slug*, `read-csv-file`).
- **Form**: one way to write a task's program, a language and the part of komira it uses. There are
  five: `sql`, `python`, `typescript`, `mojo` ("Mojo": the untyped Mojo SDK, which calls the
  shared library as Python and TypeScript do) and `mojo_plan` ("Mojo direct": the typed
  Mojo SDK, the package `komira_direct`, that writes physical plans, section 7).
- **Shared library**: libkomira, the C interface every SDK calls. It has two ways in, SQL text and
  a logical plan; SQL is turned into a logical plan inside it.
- **Tree**: the folder that holds one form's examples, one sub-folder per task, named
  `<rank>-<slug>`. `python/docs/tasks/` is the Python tree.
- **Page**: the `page.md` in a task's folder: the question, the program, what it prints, and notes.
- **Tab**: on the site, one task has one page with a tab per form; clicking a tab shows that form's
  page.
- **Probe**: a program written the way a task would be done if komira could do it, with the one
  error line it fails with today. When it starts to work, its test fails, so the page is updated.
- **Profile**: the checker's settings for one form: its tree, its file names, its fence word.
- **Welded test**: a test built into a library's own build, so the library is not produced at all
  if the test fails.
- **Slice**: one step of the work, landed as one pull request or a few. Section 8 lists them in
  order.
- **Shown / not yet / no tab**: a task is shown in a form when that form's tree has its folder and
  the folder's program passes its test. A task the form can express but does not show yet is *not
  yet* (`not-shown` in the catalogue). A task the form cannot express at all has *no tab*
  (`no-tab`). Each of the last two carries its reason.

## The answer

1. **One tree per form, joined by slug.** A tree sits in the package whose runner runs its
   examples: Python in `python/docs/tasks/` (exists), TypeScript in `node/docs/tasks/`, Mojo in
   `src/komira/docs/tasks/` (the package the Mojo SDK design, komira-ai/komira#2496, proposes),
   Mojo direct in `src/komira_direct/docs/tasks/`, and SQL in
   `python/docs/sql_tasks/`, beside the Python lines that run it. Each task folder keeps exactly `example.<ext>`,
   `expected_output.txt` and `page.md`, as today. The site design,
   [komira_dev.md](komira_dev.md), uses these names.
2. **One page per form.** Each page shows its form's program and output through the include markers
   that exist, or, with no include marker, links them (docs/tasks/README.md). The site joins a task's pages into one page with a tab per form. A form that does not
   show a task says so in the catalogue, with a reason.
3. **One expected output per form.** Each tree keeps its own `expected_output.txt`, because each
   language prints in its own way.
4. **One test per example, in its own form, each with targets that must fail.** Python stays as it
   is. TypeScript gets a new verb of the Node tool: it installs the packed package the way the
   install test does, type-checks `example.ts`, runs it from an empty folder and compares what it
   prints with `expected_output.txt`. Mojo gets a rule that builds `example.mojo`, runs it and
   compares the output the same way. A `.sql` file has no program of its own: a few lines of the Python
   SDK and the same in TypeScript run its statements through `sql()`, the page shows those lines,
   and both runs compare what they print with the one `expected_output.txt`.
5. **The catalogue records each form.** A non-gap entry gains `forms`, with one status per form:
   `works`, `partial`, `not-shown` (not yet) with a reason, or `no-tab` (the form cannot express
   the task) with a reason. A new form is a new key.
6. **The checker gets a profile per form** in `tools/build/readme_examples`. Every rule that holds
   today stays and applies to each profile.
7. **Which API the TypeScript and Mojo examples use is decided elsewhere.** The layout, checker,
   runners and catalogue are the same whatever is decided.
8. **The first slice** makes rank 75 hold and test its Python and TypeScript examples, with SQL and
   Mojo recorded as not yet, and ranks 22, 89 and 90 as no tab in SQL, each with its reason.

## What exists today

| Fact (main) | Count, and how it was taken |
|---|---|
| Catalogue entries: `works` / `partial` / `gap` | 47 / 33 / 20, counted from `docs/tasks/catalogue.json` |
| Python task folders | 80, `ls -d python/docs/tasks/*/`: one per non-gap entry |
| Python examples that hold SQL text | 79 of the 80, `grep -l "sql(" python/docs/tasks/*/example.py`; rank 60's holds none |
| Python examples that call no frame API | 16, by a text search of `example.py` for `komira.read_`, `.pl.`, `df.`, pandas and polars (a search, not a run) |
| SQL, TypeScript or Mojo task folders | 0 |

- **The Python tree** is built ([docs/tasks/README.md](../tasks/README.md)).
  - `tasks-check` of `//tools/build/readme_examples:tool` holds the catalogue against the tree.
  - `//python/docs/tasks:<rank>-<slug>` runs each `example.py` from the built wheel. The wheel is
    installed in an empty environment, the program runs from an empty folder, and the output is
    compared byte for byte (`python/task_examples.bzl`, `python/tests/run_task_example.py`).
  - Four `refuses_*` targets prove that the runs can fail.
- **What `docs/tasks/README.md` says today, and what this design changes in it.** It says a
  TypeScript tree (under `node/`) or a Mojo tree (under `src/`) "joins the same tasks by slug, with
  no change to the catalogue or to another language's tree". This design changes the catalogue (a
  `forms` record per task, section 5) and the Python tree's check (a `--profile` flag, section 6).
  It also names the Mojo tree's path. Slice 1 rewrites those lines of the README to match.
- **The Python-only places in the checker.**
  - `tasks.zig`: `FILES` and the probe suffix `.py`. A file outside the list is refused with "a task
    directory holds only example.py, expected_output.txt, page.md and probe_&lt;name&gt;.py with
    probe_&lt;name&gt;.error.txt". The catalogue's `KEYS` refuses any key it does not list.
  - `task_page.zig`: `EXTENSIONS` (`.py` to `python`, `.txt` to `text`), `SHOWN`, and the rule
    that an unmarked `python` fence is refused, with the word `python` spelled out in the code.
  - `tasks-check` takes no language argument.
- **Python files outside `python/`.** The graph check `//:python_closure` allows Python only in its
  surface (`tests/python_closure_allowlist.bzl`: `python`, `tools/build/examples/python_binding`,
  `.github/workflows/pypi.yml`), plus a list of findings allowed today that may only shrink.
  - 10 `.py` files exist outside `python/` (`git ls-files '*.py' | grep -v '^python/'`): fixture
    generators, oracle helpers and one test peer. One is in the surface; the check passes on main,
    so the others are on that list.
  - A new `.py` file outside the surface is refused.
  - So is a new target outside it whose closure holds a `.py` source or a Python rule. A test that
    installs the wheel is such a target.
- **No command runs a `.sql` file.**
  - The Python package declares no command; `python/` has no `[project.scripts]` or entry point by
    a text search.
  - The Node package's `package.json` has no `bin`.
  - The only Mojo programs a package declares (`bins` in a `src/*/mopm.toml`) are a benchmark's.
  - A reader runs SQL only through an SDK's `sql()`, and the owner has ruled that it stays so: no
    new program runs a `.sql` file. The engine parses `COPY ... TO`
    (`src/sql/sql_parser.mojo`), and three Python examples use it to write files.
- **The one `files` source.** Python has `komira.files(location, ...)` (`python/komira/_sources.py`),
  which `Session.add_sql_binding` binds to a SQL name. It reads Parquet today. The Mojo SDK
  design proposes `files` for Mojo only as far as the shared library's binding call goes, so
  Parquet today.
  TypeScript has no `files` yet: it has `registerParquet`. Every form that runs SQL text can read a
  CSV or JSON file in the SQL itself, `read_csv('<file>')`, without `files`.
- **TypeScript.**
  - `//node:install_test` is `npm_install_test` (`tools/build/node/defs.bzl`), run by
    `node_act install-test` (`tools/build/node_tools/node_act.zig`). It copies the test files into
    an empty project and installs the packed package and the pinned tarballs of `apache-arrow` and
    its closure with `npm install --offline --ignore-scripts --engine-strict`. Then it runs
    `node --test` on Node 22, 24 and 26.
  - Its pass rule needs a registered `node:test` test in each file, so a plain program cannot run
    through it as it is.
  - Node runs a `.ts` file outside `node_modules` by stripping its types, with no flag, from Node
    22.18 ([typescript_package.md](typescript_package.md), "Tests in `.ts`"). The package accepts
    Node 22.12 and later (`engines` in `node/package.json`). So on Node 22.12 to 22.17,
    `node example.ts` needs `--experimental-strip-types`.
  - The public API is `Session`, `registerParquet`, `sql` and `Result`. `Result.toArrow()` gives an
    `apache-arrow` `Table`. `registerCsv` and `registerNdjson` check their arguments and then reject
    with `UnsupportedOperation`. A CSV file is read in the SQL text as `read_csv('<path>')`.
  - The package is `@komira-ai/komira` (D1 of [typescript_package.md](typescript_package.md),
    ruled), and `npm.yml` publishes it on every push to `main`: `release/npm_publish.txt` says
    `publish: on` (D4, ruled).
- **Mojo.**
  - README examples run as welded tests in each library's build. For a package of
    `release/readme_e2e/packages.bzl`, the release also runs them against the installed `.conda`
    ([readme_e2e](../../tools/build/readme_e2e/README.md)). That run judges an example by its exit
    status only; nothing compares what it prints.
  - `mojo_binary(expected_stdout = "...")` compares a program's output with a string, not a file.
  - The owner's model of the Mojo SDKs: the untyped Mojo SDK is the package `komira`, a thin package
    that calls the shared library through its C interface, as the Python and TypeScript packages
    do, so installing it compiles no engine. Writing physical plans is a separate, Mojo-only
    surface, the package `komira_direct` (the owner's name; the tab is "Mojo direct"), and it is
    the typed Mojo SDK; it is the one that links the engine's Mojo libraries. The untyped package is `komira`, which the owner has
    confirmed. The Mojo SDK design
    (komira-ai/komira#2496) works this out.
  - `sdk_exec` runs SQL over Parquet, CSV and local Iceberg (`run_sql`, `EngineContext`) inside the
    engine; `komira_direct` would rest on it.
  - `src/sdk/table_display.mojo` has
    `def format_table(batch: RecordBatch, max_rows: Int = 20) raises -> String`.
  - `sdk` and `sdk_exec` are unpublished because they depend on unpublished libraries, and so is
    the engine closure `sdk_exec` imports ([release/UNPUBLISHED.md](../../release/UNPUBLISHED.md)).
    `arrow` has no blocker there; it is not yet in `release/readme_e2e/packages.bzl`. `komira`
    depends on neither `sdk` nor `sdk_exec`; it calls the shared library.
  - **What must be published before the first Mojo example runs**, as the Mojo SDK design
    (komira-ai/komira#2496: its section 4 for the packages, section 2 for mopm, section 9 and slice 2a
    for the install test) lists it: four packages, `komira_error`,
    `arrow`, `arrow_ipc` and `komira`; `komira` carrying `libkomira` as a shared native, which
    mopm and buildrules support now, once the Linux library is one file; and the install test
    learning to install and find that shared library. No Mojo package a user can
    install runs a query until then.
  - How the shared library reaches a Mojo user, the boundary of its C calls, how errors and the
    Arrow C stream come back, and how `Result` prints, are the Mojo SDK design's to say. This
    document relies only on `komira` running SQL text through the shared library, as Python and
    TypeScript do.
  - The untyped Mojo package `komira` has no linux-arm64 build because the shared library it calls
    has none, as the Python wheel has none. `komira_direct` is not built for linux-arm64 either: no
    mopm package is built there, and its closure links `awslc`, which has no linux-arm64 build (the
    Mojo SDK design). This is a platform the site names on its install page, not a task with no
    tab.

## What each form can show

How many of the 80 tasks Python shows could each other form show, with what exists or is designed
today. A range is given where only a run of each example would give the exact number. Every number
here comes from one text search over the 80 Python examples, run from the repository's root:

```sh
cd python/docs/tasks && for f in */example.py; do r=${f%%-*}
  grep -q -E 'komira\.read_|\.pl\.|df\.|pandas|polars' "$f" || echo "$r sql-only"
  grep -q 'sql(' "$f" || echo "$r no-sql"
  grep -q -E 's3://|gs://|az://|credential' "$f" && echo "$r cloud"
  grep -q '^import sqlite3' "$f" && echo "$r sqlite3"
done | sort -n
```

Today it prints 16 `sql-only` lines (the examples that use no frame API), `60 no-sql`, `31 cloud`,
`93 cloud`, and `22`, `89` and `90 sqlite3`.

- **No SQL tab: 3.** Ranks 22, 89 and 90 store rows in a database with Python's `sqlite3`; a `.sql`
  file runs only SQL, and komira's SQL writes to no database.
- **Not yet in SQL, for a reason other than writing it: 2.** Ranks 31 and 93 read cloud storage with
  a credential, which komira's SQL cannot name yet.
- **Rank 60** ("convert column to numbers") has no SQL in its Python example, which uses the
  polars-shaped `cast(strict=False)`. That is not shown to be impossible in SQL, so it is counted
  with the tasks whose SQL is written first.
- **Showable as they stand: 11**, the 16 `sql-only` examples less the 5 above, all of which are
  among the 16.
- **SQL to be written first: 64**, the other 80 − 5 − 11.

The same 5 ranks are the ones the other languages need something for; [The gate](#the-gate) says,
per language, which have no tab and which are not yet.

| Form | Shown today | No tab, and not yet, with why |
|---|---|---|
| Python | 80 (47 `works`, 33 `partial`) | 0. The 33 `partial` ones do part of their task |
| SQL | 0 | no tab: 3 (22, 89, 90). Not yet: 2 (31, 93), and up to 64 to be written first *[est]* |
| TypeScript | 0 | no tab: none. Not yet: the same 5, and the same 64 to write *[est]*. The package passes credentials to the shared library's binding call (`Session.addSqlBinding` with `files`): rank 31 is shown, and rank 93 is to be written; 22, 89 and 90 with Node's own `node:sqlite` |
| Mojo | 0 | no tab: none. Not yet: the same 5 and 64 *[est]*. It hands a logical plan to the shared library, never SQL text, so it can express what logical plans express, and reads CSV and JSON through `scan_csv` and `scan_ndjson`. Ranks 31 and 93 come once `files` names a credential (the Mojo SDK design's slice 4); 22, 89 and 90 once a SQLite library is published for Mojo |
| Mojo direct | 0 | all 80 not yet, until `komira_direct` exists (the Mojo SDK design); its no-tab list is set then |

Rank 75 reads two CSV files. Its Mojo example reads them with `read_csv('<file>')` in the
SQL text, as its TypeScript example does, so it can be shown as soon as `komira` is published.

## 1. Where the examples live, and what they are called

The layout is one tree per form, joined by slug:

```text
docs/tasks/catalogue.json                    the one catalogue, as today
python/docs/tasks/<rank>-<slug>/             form python
    example.py    expected_output.txt  page.md  [probe_<name>.py    probe_<name>.error.txt]
node/docs/tasks/<rank>-<slug>/               form typescript
    example.ts    expected_output.txt  page.md  [probe_<name>.ts    probe_<name>.error.txt]
src/komira/docs/tasks/<rank>-<slug>/         form mojo (Mojo)
    example.mojo  expected_output.txt  page.md  [probe_<name>.mojo  probe_<name>.error.txt]
src/komira_direct/docs/tasks/<rank>-<slug>/ form mojo_plan (Mojo direct)
    example.mojo  expected_output.txt  page.md  [probe_<name>.mojo  probe_<name>.error.txt]
python/docs/sql_tasks/<rank>-<slug>/         form sql
    example.sql   expected_output.txt  page.md  [probe_<name>.sql   probe_<name>.error.txt]
```

Why this layout, and not the other two:

- **One folder per task holding every form's files** (komira-ai/komira#2352's layout) would put
  `example.py` under `docs/`. `//:python_closure` refuses a new `.py` file there, and refuses a
  target there that installs the wheel. It would also need new file names for a second Mojo form.
- **One page folder that includes examples from the form trees** would need a new include path form
  (`/` and `..` are refused today), and a checker reading several packages at once. The Python
  tree's files can be read only from inside `python/`.
- **One tree per form** is what `docs/tasks/README.md` and `documentation_tests.md` (piece 2)
  already say for languages, the way the AWS code examples are laid out
  ([documentation_tests.md](documentation_tests.md#what-we-take-from-whom)). Every folder keeps one
  example, so the folder rules of `tasks.zig` hold as they are, and each tree's tests live in the
  BUCK file of the package they install.

Where each tree sits:

- **The `mojo` tree** sits in the package its examples import, `komira` (`src/komira/`), the
  working name the Mojo SDK design (komira-ai/komira#2496) uses. If that name
  changes, the path follows it. If `//:src_layout` reads the nested package as one of its own, the
  slice that adds the tree adds its row to [docs/architecture.md](../architecture.md).
- **The `mojo_plan` tree** (Mojo direct, section 7) is `src/komira_direct/docs/tasks/`, in
  the package `komira_direct` that owns that surface (the Mojo SDK design), with its own tab.
- **The SQL tree** is `python/docs/sql_tasks/`, beside `run_sql.py`, the Python lines that run it.
  Its per-task runs install the wheel, which `//:python_closure` allows only under `python/`, and
  they are declared from a glob of the tree's own folders, which only the tree's own BUCK file can
  read. The Node run reads the same files from another package through a filegroup that holds no
  Python.

**What the site design takes from this layout**, against the names of the earlier site design
(komira-ai/komira#2352), so the two documents agree. [komira_dev.md](komira_dev.md) follows each
point. The site generator reads what the checker already holds:

- The catalogue is `docs/tasks/catalogue.json`, not a new `docs/tasks/tasks.tsv`.
- The pages come from the form trees, not from `docs/tasks/<rank>-<slug>/`.
- Folder names are `<rank>-<slug>` with no padding (`4-group-by-column-and-sum`), with the slug from
  the catalogue.
- The page is `page.md`, not `README.md`. Its title and include markers follow the page rules.
- The output is `expected_output.txt`, compared byte for byte. It is not `example.expected`, and it
  has no `<version>` or `<cwd>` filters. Those exist for the quickstart only.
- The stored status words are `works`, `partial` and `gap`, and each form has its own (section 5).
  The site may show a gap under another word. That is display, and the stored word stays.
- A tab is drawn for every form whose record is `works` or `partial`, whose example passed. A
  `not-shown` or `no-tab` form draws no tab and no "not yet" tag. The generator refuses a task
  whose tabs differ from what its catalogue records give, so a tab can be neither dropped nor added
  outside the catalogue.
- komira-ai/komira#2352's rule that a TypeScript tab waits for the npm row of its install table to
  leave "not yet" stays, for every form. A form's tab shows its example only once the package that
  runs it is published. Until then the form draws no tab. Its examples are still tested in every
  pull request, so they are right on the day the package ships.
- Each form's Linux and macOS runs of its examples are inputs of the site's build
  ([komira_dev.md](komira_dev.md)), so the site cannot be built unless every example it shows
  passed on both, where komira-ai/komira#2352 ran the programs again at deploy and left a failing
  task out.

## 2. The page

Each page shows one form. The page rules of `task_page.zig` apply as they are, with the file names
and fence word of the tree's profile (section 6):

````markdown
# How do I join where a value falls between two bounds?

One-line answer.

<!-- include example.ts -->
```typescript
...example.ts, byte for byte...
```

Output:

<!-- include expected_output.txt -->
```text
...expected_output.txt, byte for byte...
```

## Notes
...
````

- The first line is `# ` and the catalogue's question, the same on every form's page.
- Every page includes its own example (`example.sql`, `example.py`, `example.ts` or `example.mojo`)
  and `expected_output.txt`, or, with no include marker at all, links both. The fences are `sql`,
  `python`, `typescript` or `mojo`, then `text`.
- A fence that shows no file has `<!-- not-tested: <reason> -->` on the line before it. Today only
  `python` fences need an include or that marker. Under this design, every code word of every
  profile needs one, so a TypeScript page cannot slip in an unchecked Python or SQL fence. A `text`
  fence that directly follows code needs one too, as today.
- The SQL page shows the statements and their output, then the two run files through include
  markers, as section 4 says.
- The TypeScript page says it needs Node 22.18 or later, where Node runs a `.ts` file as written.
- The answer line, the notes and the related links are the page's own. They differ by form (`None`
  in Python, `null` in TypeScript). Related links point to the same tree (`../<folder>/page.md`).
- **A form that does not show a task** has no folder and no page in its tree. If it is not yet, its
  line is the catalogue's `not-shown` record (section 5): one reason, and the issues that would lift
  it; the site draws no tab for it. If the form cannot express the task, its record is
  `no-tab`, with the reason, and the site draws no tab for it either. Nothing is left out without saying so: the checker refuses a
  non-gap entry with no record for a form. A page in one tree says nothing about the other forms;
  the catalogue and the site, which joins the pages, hold that, and the site generator's refusal
  (section 1) keeps the two the same.
- **Tab order.** The order is the site's to set. This design proposed SQL first, since SQL is the
  one form every SDK runs as written. The site launches with Python alone
  ([komira_dev.md](komira_dev.md)), and each form's tab is added as the form joins.

The reason lives in the catalogue, not in a stub page. A stub folder in each tree for every task
the form does not show, holding a `page.md` of one marker line, would need a new marker word in a
public format, and about 240 stub folders *[est: 80 tasks × 3 forms beyond Python]* before the first
new example lands. A tree would also hold folders with no example, which the checker refuses today.

## 3. Expected output, and how each form prints a table

Each tree keeps its own `expected_output.txt`, and each form prints the way a reader of that
language would:

| Form | What it prints |
|---|---|
| SQL | what `run_sql.py` and `run_sql.ts` print, the same bytes from both: per statement, a line of column names, then a line per row, tab-separated, a null as `NULL` (section 4) |
| Python | as today: `to_pylist()` dict reprs (`{'id': 1, 'name': 'Ana'}`), `None`, `7.0`, dtype names (`int64 float64`). Each of the 7 lines of rank 1's `expected_output.txt` (read by hand) is Python `print` output of a dict, a list or dtype names |
| TypeScript | the values the example reads from the `Table`, with `console.log`. `Result` has no printer. Slice 1 fixed the form by running rank 75: a line of column names, then a line per row, tab-separated, each value written with `String(v)` and a null as `NULL` (an Int64 value is a `bigint`, which `String` writes without its `n`), the same lines the SQL form prints; [docs/tasks/README.md](../tasks/README.md#writing-an-example-whose-output-is-stable) holds it |
| Mojo, and Mojo direct | `print(result)`, as the Mojo SDK design (komira-ai/komira#2496) proposes: how each form's result prints is that design's (its section on `Result` for `komira`, its section 5 for `komira_direct`) |

The Mojo SDK design settles the Mojo printer: `print(result)` writes the table in the layout of
`format_table` (an ASCII box with a row of column names, a row of type labels such as `str` and
`i64`, and a footer line `N rows`), which `komira` carries as its own copy. The text is made when
the `Result` is built, by `collect`, so `print(result)` cannot fail. A Mojo direct example prints the same text as a Mojo example, as the Mojo SDK
design says in its sections 5 and 9, and its `expected_output.txt` holds that text. Slice 5 builds the one Mojo
runner, `mojo_task_examples`, for both Mojo forms; slice 6 adds the Mojo direct tree and its
examples to it, after `komira_direct` is published ([komira_direct.md](komira_direct.md), slice 5).

One output file that every form prints byte for byte is not part of this design. It would need a
printer on Python's and Node's `Result`, an API komira would invent, and every Python output would
change. If that is wanted later, it is proposed then, and no file moves.

## 4. What runs each example

The runner contract of `documentation_tests.md` (piece 3) and the exact compare (piece 4) apply to
every form:

- a fresh, empty, writable working folder;
- no network;
- stdout compared byte for byte with `expected_output.txt`, with no filters;
- a failure named `<tree>/<folder>/expected_output.txt:<line>` or `<tree>/<folder>/example.<ext>:<line>`.

| | Python (exists) | TypeScript | Mojo | SQL |
|---|---|---|---|---|
| Rule | `task_examples` in `python/task_examples.bzl` | `npm_task_examples` in `node/task_examples.bzl` | `mojo_task_examples` in `tools/build/mojo/task_examples.bzl` | `task_examples` in `python/task_examples.bzl`, running `run_sql.py`; and one Node target |
| One target per folder / per probe | `//python/docs/tasks:<rank>-<slug>` / `<rank>-<slug>__probe_<name>` | `//node/docs/tasks:<rank>-<slug>` / `__probe_<name>` | `//src/komira/docs/tasks:<rank>-<slug>` / `__probe_<name>` | `//python/docs/sql_tasks:<rank>-<slug>` / `__probe_<name>`; `//node/docs:sql_tasks` for all |
| The one target in the check's root files | `:examples` | `:examples` | `:examples` | `:examples` |
| What the user gets | the built wheel in an empty environment of the hermetic CPython 3.13 | the packed npm package and the pinned `apache-arrow` closure, installed offline into an empty project | pull request: the `komira` package and the shared library, both as the same pull request builds them; release: the installed `.conda` | the built wheel, and the packed npm package, each as for its own form |
| Before the run | none | `tsc --noEmit`, strict, over `example.ts` against the installed package's `.d.ts` | the compile, with the pinned Mojo | none |
| Platforms in the pull request's check | linux-x86_64, and macOS arm64 for the examples the change reaches (`:<rank>-<slug>_macos_arm64`, the macOS part of the check) | linux-x86_64, the pinned Node 24 | linux-x86_64 | linux-x86_64 |
| After merge | `:examples_macos_arm64`, the aggregate of the twins, reporting | built: `:install_from_registry_macos_arm64`, every example against the packages installed by name from a loopback registry, in npm.yml's macOS job beside `//node:install_test_macos_arm64`; the set with the macOS package is kept only when it passes | the release's README e2e machinery, against the staged set | with its package's other macOS tests |

**TypeScript.** `node_act` gets a verb `run-task-example`, written in Zig like the rest of the tool.
It does the install step of `install-test`: an empty project, the package tarball, the pinned
tarballs, and `npm install --offline --ignore-scripts --engine-strict`. Then it does three things:

1. It copies `example.ts` into the project, so that its import of the package by name resolves to
   the project's `node_modules`.
2. It type-checks the file with the TypeScript compiler of `//node/devtools:modules`. A type error is
   named `example.ts:<line>:<col>`. Node strips types without checking them, so without this step a
   page could show a program that runs but does not compile in a reader's editor.
3. It runs `node <project>/example.ts` with a new empty folder as the working folder and the
   environment `install-test` already cleans, and compares the output with `expected_output.txt`.

A thrown error is named `example.ts:<line>: threw <name>: <message>`, the line taken from the first
stack frame in the file. The examples run on one Node line, the pinned 24, as Python's run on one
CPython. The install test keeps covering Node 22, 24 and 26.

**Mojo.** This design owns the Mojo task runner, for both Mojo forms; the Mojo SDK design
(komira-ai/komira#2496) uses it. The README e2e checks only that a program exits cleanly, and task
pages need the printed table compared too. The compare is part of slice 5. So:

- In the pull request's check, `mojo_task_examples` builds each `example.mojo` against `komira` as
  the build holds it, with the shared library beside it, the same compile the welded tests of
  README examples use. A Mojo example compiles no engine: `komira` calls the shared library, so the
  compile is of the example and the thin package only. (A Mojo direct example links the
  engine's libraries and pays their compile.) It runs the program from
  an empty folder and compares the output with `expected_output.txt`. `mojo_binary`'s
  `expected_stdout` takes a string, and Starlark cannot read a file, so the compare is a step of the
  rule, which reads the file, as the Python and Node runners do.
- At release, the README e2e's phases `install`, `link`, `compile` and `run` build and run the same
  file against the installed `.conda` from the staged set, with this compare added as a phase. That
  is the run "as a user gets the libraries". A pull request cannot run it: staging a release set in
  a pull request is a release dry run, which rule B9 of [AGENTS.md](../../AGENTS.md) bars (a pull
  request runs only the build and the unit tests).
  Decision 4 of `documentation_tests.md` (a page that works on main and not on the published package
  says "needs the next release") covers the time between the two.
- A Mojo example prints with `print(result)`, as the Mojo SDK design's examples do. How `Result`
  prints, and what `print(result)` does when formatting fails, are that design's section on
  `Result`. An example's
  `expected_output.txt` holds only what a successful print writes. An example also makes its own
  input with `COPY ... TO`, as that design's README example does.

**SQL.** No program of its own runs a `.sql` file: the owner has ruled that the SDKs' `sql()` runs
it. So the SQL form is run by a few lines of an SDK, and the page shows those same lines. There are
two such files, each kept once for the whole SQL tree:

- `python/docs/sql_tasks/run_sql.py`, which the Python run executes exactly as written:

  ```python
  import komira

  with komira.Session() as s:
      for statement in filter(str.strip, open("example.sql").read().split(";\n")):
          table = s.sql(statement).to_arrow()
          print("\t".join(table.column_names))
          for row in table.to_pylist():
              print("\t".join("NULL" if v is None else str(v) for v in row.values()))
  ```

- `node/docs/run_sql.ts`, the same in TypeScript, which the Node run executes exactly as written:

  ```typescript
  import { readFileSync } from "node:fs";
  import { Session } from "@komira-ai/komira";

  const s = new Session();
  for (const statement of readFileSync("example.sql", "utf8").split(";\n").filter((q) => q.trim())) {
    const table = await (await s.sql(statement)).toArrow();
    const names = table.schema.fields.map((f) => f.name);
    console.log(names.join("\t"));
    for (const row of table) {
      console.log(names.map((n) => { const v: unknown = row[n]; return v == null ? "NULL" : String(v); }).join("\t"));
    }
  }
  s.close();
  ```

These are not a program komira ships: each is the SDK's own `sql()` called from the few lines the
page shows. Slice 2 fixes their exact text by running them. What they do is fixed here:

- **One statement at a time.** `sql()` takes one statement (Python's `Session.sql`, and Node's
  `sql`). The file is split at each `;` that ends a line, and each statement is passed without its
  `;`. So a SQL example ends each statement with `;` at the end of a line, never ends a line inside
  a statement with `;`, and ends with a line feed. The `sql` profile of the checker refuses an
  `example.sql` whose last line is not a `;`-ended line followed by a line feed. It also refuses,
  by name and line, a string literal that spans lines and a `/* ... */` comment (a SQL example has
  neither), and a `--` comment that ends a line with `;`, whether alone on its line or after code (`... -- note;`); those are the places a `;` at a line's end
  would not end a statement. And it refuses a `;` with anything after it on its line (a space, a
  comment, a second statement, a carriage return), which would leave a statement uncut. A `;` that ends a line in the middle of a statement's code cannot be
  told from a statement's end. Such a file splits a statement in two, and both runs fail with the
  engine's parse error, naming the file; it is the author's to avoid.
- **Column names are unique** in each result. Python's `to_pylist()` keeps one of two columns of
  the same name, and JavaScript keeps both, so the two runs would differ and the Node run fails.
- **Errors.** Neither file catches an error. The run that executes it catches the error and takes its
  message: Python's exception text, and the `message` of Node's `KomiraError`. Both are the
  engine's `<step>: <reason>`. That line is what a probe's `.error.txt` holds.
- **The Node file is ESM.** It uses top-level `await`, so the project `node_act` writes for it has
  `"type": "module"` in its `package.json`, and `tsc` checks it with `module` `nodenext`, as the
  package's own `tsconfig.json` does.
- **What is printed.** For each statement, a line of column names, then a line per row, values
  separated by a tab and a null written `NULL`. A `COPY ... TO` prints its answer the same way.
- **One expected file, held by both runs.** The Python run and the Node run each copy the task's
  `example.sql` into a fresh empty folder, run their file there, and compare what it prints with the
  task's one `expected_output.txt`. Both must match it byte for byte. For that, a SQL example selects
  only integers and strings, and casts any other value to text in the query (`CAST(x AS VARCHAR)`),
  so the engine writes it the same for both. Python writes `True` and `7.0` where JavaScript writes
  `true` and `7`; the Node run fails on any such difference, naming the line.
- **The runs.**
  - Python: `//python/docs/sql_tasks:<rank>-<slug>`, one per folder, from `task_examples` with
    `python/tests/run_task_example.py` in a SQL mode: it installs the wheel as for `example.py`,
    copies `example.sql`, and runs `run_sql.py`.
  - TypeScript: `//node/docs:sql_tasks`, one target over every folder, from the `run-task-example`
    verb of `node_act` in a SQL mode: it installs the npm package as for `example.ts`, type-checks
    `run_sql.ts`, then for each folder copies `example.sql` and runs it. A failure names the folder's
    `expected_output.txt:<line>`. It reads the SQL tree through a filegroup of its `.sql` and `.txt`
    files, which holds no `.py` file, so `//:python_closure` allows it.
- **What the page tells a reader.** The SQL page shows `example.sql` and its output, then these
  steps, the same on every SQL page:
  1. Save the statements above as `example.sql` in an empty folder.
  2. Python: `pip install komira`; save the lines below as `run_sql.py` in that folder; run
     `python run_sql.py` there.
  3. TypeScript, on Node 22.18 or later: in that folder run `npm init -y`, then
     `npm pkg set type=module` (the lines use top-level `await`, which needs an ES module), then
     `npm install @komira-ai/komira apache-arrow`; save the lines below as `run_sql.ts`; run
     `node run_sql.ts` there.

  The two sets of lines follow, each through the include marker that exists,
  `<!-- include run_sql.py -->` and `<!-- include run_sql.ts -->`, in a `python` and a `typescript`
  fence. The steps' text is spelled once, in the `sql` profile, and the checker holds every SQL
  page to it. The runs do the same: the Python run runs `python run_sql.py` in the folder, from the
  installed wheel; the Node run writes a `package.json` with `"type": "module"`, installs the same
  two packages, and runs `node run_sql.ts` in the folder. What differs from the reader's steps:
  - npm takes the packages from the pinned tarballs, offline, with `--ignore-scripts` and
    `--engine-strict`, instead of from the registry;
  - the run writes its `package.json` itself, with `"type": "module"` and the two packages as
    dependencies, where a reader's comes from `npm init -y` and `npm pkg set type=module` and holds
    npm's other default fields, which do not change how `node run_sql.ts` runs;
  - the run type-checks `run_sql.ts` with `tsc` first; a reader need not. The `sql` profile names
  these two shared files: its `:pages` target is given them as inputs, and an include of either
  name on a SQL page is held to that file byte for byte, as an include of a task's own file is.
  A file name still has no `/`, so no new marker or path form is needed, and every SQL page must
  show both. The reader copies what the test ran.
- **Where the two files live.** `run_sql.py` sits at the top of the SQL tree, beside the folders it
  runs, in the one place a file the wheel's test runs may be. `run_sql.ts` must be under `node/`,
  where the Node rules and the package are, so it is `node/docs/run_sql.ts`, beside the target
  `//node/docs:sql_tasks` that runs it.
- A SQL example makes its own input files with `COPY ... TO` over a query of literal rows. Where
  the engine cannot yet write the input a task needs, the SQL form is `not-shown` for that task,
  with that reason; it is `no-tab` only when SQL can never express the task. A task folder never holds a hidden input file.
- No libkomira call changes, and no SDK gains a method: the lines use `sql()` and the Arrow table
  each SDK already returns.

**Probes.** A probe is `probe_<name>.<ext>` with `probe_<name>.error.txt`, one line, in each form:

- **Python:** `<Type>: <message>` of the exception, as today.
- **TypeScript:** `<name>: <message>` of the error the import of the file rejects with. The runner
  imports the file inside a catch and writes that line, so nothing parses a stack trace. A probe is
  type-checked like an example, so a probe that does not compile fails as a type error, not as the
  line in its `.error.txt`. That rules out a probe that "fails" on a typo, a bad import path or a
  method that does not exist. The runner also refuses a probe whose error is a `SyntaxError` or a
  module that cannot be found, whatever its `.error.txt` says. So a TypeScript probe tries what the
  typed API accepts and the engine refuses: SQL, or a frame verb refused by name at run time.
- **Mojo:** a probe must compile. Its line is the message of the error `main` raises. A probe that
  does not compile is refused, naming its first `error:` line, so a Mojo probe too fails only at run
  time, for the reason it was written for.
- **SQL:** the engine's error message, `<step>: <reason>`, without the SDK's error type name, so the
  Python run and the Node run hold the probe to one line.

**Targets that must fail.** Each passes only when its run fails with the exact line. Each takes
fixture files from its package's `tests/fixtures/`, as Python's do:

| Form | Targets |
|---|---|
| Python (exist) | `refuses_wrong_expected_output`, `refuses_example_that_raises`, `refuses_probe_that_runs`, `refuses_probe_with_another_error` |
| TypeScript | `refuses_wrong_expected_output`, `refuses_example_that_throws`, `refuses_example_that_does_not_typecheck`, `refuses_probe_that_runs`, `refuses_probe_with_another_error`, `refuses_probe_with_syntax_error` |
| Mojo (each form) | `refuses_wrong_expected_output`, `refuses_example_that_raises`, `refuses_example_that_does_not_compile`, `refuses_probe_that_runs`, `refuses_probe_with_another_error`, `refuses_probe_that_does_not_compile` |
| SQL | `refuses_wrong_expected_output`, `refuses_example_that_fails`, `refuses_probe_that_runs`, `refuses_probe_with_another_error`, in `python/docs/sql_tasks`; `refuses_sql_output_that_differs` (a statement selecting a boolean, which Python and JavaScript print differently) and `refuses_sql_wrong_expected_output`, in `node/docs` |

Each tree's root files name its `:pages`, `:examples` and `:refuses_*` targets, or a target
that depends on the first two in their place, as `ci/roots/komira/python/docs/tasks:llms` does. Adding a task folder still adds no root file.

**The one `files` source.** The owner asked for one files source passed into every SDK. A task
example binds its input with `files` in every form whose SDK has it for the task's file kind:
Python's `komira.files` and Mojo's `files`. Both pass on the shared library's binding call, which
reads Parquet today; a kind it lacks is a gap in the shared library, not in one SDK. For any other kind, the example reads the file in the SQL text,
`read_csv('<file>')`, which needs no `files`; Python's older examples use `register_csv`. Each batch of slice 4 moves the examples it touches to `files` as each kind lands. TypeScript
has no `files` yet; its examples read files in the SQL text until it does.

## 5. The catalogue

`docs/tasks/catalogue.json` stays the one catalogue. A non-gap entry gains one key, `forms`:

```json
{
  "rank": 75,
  "slug": "join-value-falls-two-bounds",
  "category": "Join",
  "question": "How do I join where a value falls between two bounds?",
  "status": "works",
  "forms": {
    "sql": {"status": "not-shown", "reason": "no SQL example yet"},
    "python": {"status": "works"},
    "typescript": {"status": "works"},
    "mojo": {"status": "not-shown", "reason": "no Mojo library a user can install runs a query yet"}
  }
}
```

- `forms` has exactly the profile names as keys: `sql`, `python`, `typescript`, `mojo` and,
  once its profile row lands, `mojo_plan` (Mojo direct).
- **A new form is a new key.** It comes with its profile row, and with a record in every non-gap
  entry, in one commit. Mojo direct's key is `mojo_plan` (section 7). Its records start as
  `not-shown`, with the reason that the surface does not exist yet.
- Each value has a `status` of `works`, `partial`, `not-shown` (not yet) or `no-tab` (the form
  cannot express the task; the site draws no tab for it, and it is not a gap), and an optional
  `issues` list in
  today's `komira-ai/<repo>#<n>` form. A form's `issues` are those that block that form only: a
  missing verb in its SDK, or its package unpublished. The entry's own `issues` stay as today: the
  issues that block the task as komira does it, required for a gap and allowed for a partial entry.
  An issue may appear in both.
- A `not-shown` or `no-tab` value also has a `reason`: one line, not empty. A `no-tab` reason
  names what makes the task impossible in that form, never work not done; review holds that, since
  the checker cannot. A `no-tab` form has no folder in its tree, like `not-shown`.
- A gap entry has no `forms`. No form shows a gap.
- **What "works" means.** A form's `works` means its example does the whole task. `partial` means
  the example does part of it, and its page says which part. The entry's `status` is held equal to
  the best of its forms:
  - `works` when any form works;
  - `partial` when the best is partial;
  - an entry with no form `works` or `partial` is refused, because it is a gap.

  So `status` keeps today's meaning, "komira does the task". An entry can be `works` while Python
  is `partial`, for example when the SQL form does the whole task and the Python page shows a frame
  verb that is missing.
- **The gate as a report.** The output of each `:pages` target, today `<folder> <status>` per
  folder, gains a line per entry with its form statuses. It also gains a last line per form
  counting its `works`, `partial`, `not-shown` and `no-tab` entries. The site draws no tab for a
  form's `not-shown` entries (The gate). Those counts are the numbers of
  [What each form can show](#what-each-form-can-show), measured. It is a report, not a gate. It
  fails no pull request, and the site's deploy reads it.
- **Probes** follow the form. A probe in a tree is allowed when that form's status is `partial`, and
  refused when it is `works`. This replaces today's rule in `tasks.zig`, which reads the entry's
  status. Under the old rule, a Python `partial` page with probes would be refused as soon as a
  TypeScript `works` made the entry `works`.
- **Compatibility.** The catalogue is read only by this repository's checker and, once built, its
  site generator. It ships in no package. The slice that adds `forms` fills it for every non-gap
  entry in the same commit, and the checker requires it from that commit on. No reader ever sees a
  catalogue with only part of it filled. The change only adds (rule B8, formats change only by adding): no key is removed or
  re-meant, and the one new key is required only from the commit that fills it.

## 6. The checker

`tools/build/readme_examples` gets one table, `PROFILES`, in a new `profiles.zig`. The literals of
`tasks.zig` and `task_page.zig` move into it. One row per form:

| Profile | Tree | Example | Probe | Code fence word | Near misses refused |
|---|---|---|---|---|---|
| `sql` | `python/docs/sql_tasks` (from slice 2) | `example.sql` | `probe_<name>.sql` | `sql` | `SQL` |
| `python` | `python/docs/tasks` | `example.py` | `probe_<name>.py` | `python` | `py` |
| `typescript` | `node/docs/tasks` | `example.ts` | `probe_<name>.ts` | `typescript` | `ts` |
| `mojo` | none until the Mojo SDK design's slice 2a is done: `komira_error`, `arrow`, `arrow_ipc` and `komira` published, `komira` carrying the shared library, and the install test finding it (then `src/komira/docs/tasks`) | `example.mojo` | `probe_<name>.mojo` | `mojo` | `Mojo` |
| `mojo_plan` | added with Mojo direct (then `src/komira_direct/docs/tasks`) | `example.mojo` | `probe_<name>.mojo` | `mojo` | `Mojo` |

Every profile has `expected_output.txt` (`text`), `page.md` and `probe_<name>.error.txt`. The
`mojo_plan` row (Mojo direct) is the fifth row, with its own tree, the same file names and the same fence word. Two rows
may share a fence word; no two rows share a tree.

- **The new flag.** `tasks-check` takes `--profile <name>`, and it is required. Each tree's `:pages`
  target passes its own. Its `--display` goes: the profile's tree names the files, and a profile
  with no tree yet (`mojo` today) is a usage error, exit 2. `check` and `fill` take
  `--kind task --profile <name>`, so each tree's pages are held to its own fence word. `task_pages_check` and the helpers `task_dirs` and `task_probes` move to a
  shared `.bzl`, with the probe extension as an argument.
- **What stays strict, for every profile.**
  - Folder names are `<rank>-<slug>`, and the rank matches the entry.
  - A gap has no folder.
  - A folder holds exactly the three files and probe pairs, and nothing else. A `.py` in the Node
    tree is refused as an extra file, and so is an `example.ts` in the Python tree.
  - A probe's error file is one line ended by a line feed.
  - The page's title is the question.
  - The page includes the profile's example and `expected_output.txt`, each byte for byte.
  - A file name in an include has no `/`.
  - A shown file has no carriage return.
  - A `text` fence after code needs an include or `not-tested`.
- **New page rules, for every profile.** Each code word of every profile needs an include or
  `not-tested`; today only `python` does. The near-miss words of the table are refused by name,
  naming the word to use. Today no fence word is refused. No Python page has a `sql` fence today
  (`grep -l '^```sql' python/docs/tasks/*/page.md` finds none), so the rule changes no page.
- **New catalogue rules** (section 5), checked by every tree's run, because every run reads the
  whole catalogue:
  - the form of `forms`;
  - `status` equal to the best form status;
  - an entry with no form `works` or `partial` is refused; a `no-tab` form never counts toward the
    entry's best status.
- **New rules for a tree's own form.** Each tree's run checks its own profile's form:
  - every folder's entry has that form `works` or `partial`;
  - every entry with that form `works` or `partial` has a folder, and an entry with it `not-shown`
    or `no-tab` has none;
  - a probe needs that form `partial`.

  For a profile with no tree (Mojo today), every run refuses an entry that marks that form
  as shown. A row gets its tree in the same pull request that adds the tree's BUCK file. For a Mojo
  tree, that BUCK file's `:pages` names the Mojo library its examples import, and its analysis
  fails when that library is not a package of `release/readme_e2e/packages.bzl`, so no Mojo tab
  shows an example for a library a reader cannot install. Until a row names a tree, nothing reads
  a stray folder; the site draws tabs only from the trees the profile table names, so such a folder
  is never shown.
- **Why each tree runs its own check, not one check over all of them:** the Python tree's files
  cannot be read by a target outside `python/` (`//:python_closure`). Each run checks the whole
  catalogue and its own form, and no claim goes unchecked. A form is shown only when its tree's run
  has found the folder. The catalogue file and the checker tool are declared inputs of every tree's
  `:pages`, so a pull request that changes only the catalogue, or only
  `tools/build/readme_examples`, runs every tree's `:pages`.
- **Its tests.** The checker's unit tests (`tasks_test.zig`, `task_page_test.zig`) gain the cases in
  [What each check proves](#what-each-check-proves): one fixture per rule, each asserting the exact
  refusal text.

## 7. Decided elsewhere

- **Which API the TypeScript and Mojo examples use.** The TypeScript package today runs SQL; a
  DataFrame builder is "explicitly later" in [typescript_package.md](typescript_package.md). The
  untyped Mojo SDK hands the shared library a logical plan only; it makes no SQL call.
- **The Mojo surfaces.** The Mojo SDK design (komira-ai/komira#2496) works them out from the owner's
  model. Task pages show two, each with its own tab:
  - **Mojo**: the untyped Mojo SDK, the package `komira`, which calls the shared library. Its column
    names and types are checked when the plan is bound in the library, at run time. Form `mojo`,
    tree `src/komira/docs/tasks/`.
  - **Mojo direct**: the typed Mojo SDK, the package `komira_direct`, whose code writes physical
    plans. Its column names and types are checked when the user's program is compiled, against
    schemas declared as Mojo structs ([komira_direct.md](komira_direct.md)). It links the engine's
    Mojo libraries, so it needs them published. Form `mojo_plan`, tree
    `src/komira_direct/docs/tasks/`, with the same Mojo runner, once it exists.

  The owner ruled that `komira_direct` is the typed Mojo SDK and that there is no third one, so no
  other Mojo form is planned. The keys and trees above follow the Mojo SDK design and change with
  it.

| | SQL only | Frame APIs too |
|---|---|---|
| Layout, file names, page rules, checker, runners, catalogue keys | as above | as above |
| How many tasks each form shows | the ranges of [What each form can show](#what-each-form-can-show) | more, once a frame API exists |
| Probes | a probe can only try SQL. In TypeScript a call that does not exist is a type error; in Mojo it is a compile error. A missing column or type in untyped Mojo fails when the library binds the plan, at run time, which a probe can hold | a probe can try a frame verb that is refused by name at run time |

A Mojo profile's tree is set only when its library is published. A page shows only what a reader
can install and run. A Mojo example built against an unpublished `komira` in this repository
would pass the pull request's check and fail for every reader.

## 8. The slices, in order

1. **One task in Python and TypeScript, with SQL and Mojo recorded as not yet.** The task is rank
   75, `join-value-falls-two-bounds`. Its status is `works`. Its Python example is SQL only, over two
   small CSV files, and prints only integers and strings, with no probes. The slice holds:
   - `PROFILES` with `python` and `typescript`, and `sql` and `mojo` with no tree;
   - `--profile`;
   - the catalogue rules;
   - `forms` filled for all 80 non-gap entries:
     - Python copies today's `status`;
     - TypeScript is `not-shown`, "no TypeScript example yet", except rank 75;
     - SQL is `no-tab` for ranks 22, 89 and 90, with the reason of [The gate](#the-gate), and
       `not-shown`, "no SQL example yet", for the rest;
     - Mojo is `not-shown`, "no Mojo library a user can install runs a query yet";
   - `node_act run-task-example`, `node/task_examples.bzl` and the six TypeScript `refuses_*`
     targets with their fixtures;
   - `node/docs/tasks/75-join-value-falls-two-bounds/`. It runs the same two joins over the same
     two CSV files, but reads them with `read_csv('<file>')` in the SQL text where the Python
     example calls `register_csv`, since `registerCsv` is refused. Its page says so in its notes;
   - the form the TypeScript examples print rows in, chosen by running rank 75 and written into
     "Writing an example whose output is stable" of `docs/tasks/README.md`;
   - its root files;
   - `docs/tasks/README.md` brought up to date, including the lines on other trees quoted in
     [What exists today](#what-exists-today).

   If review asks for the checker change to land on its own first (rule P7 of AGENTS.md: one
   subject per pull request, refactors apart from behaviour changes), this is two pull requests: the profile and catalogue rules, then the
   runner and the task.
2. **The SQL tree and rank 75's SQL example**, paused until the separate SQL process exists, whose
   design then sets SQL's surface: the `sql` profile's tree `python/docs/sql_tasks/`,
   `run_sql.py` and `run_sql.ts`, the SQL modes of the Python runner and of `node_act`, their
   `refuses_*` targets, rank 75's `example.sql`, and rank 75's `sql` record set to `works`.
3. **The site design follows main.** [komira_dev.md](komira_dev.md) takes the names of section 1
   and the owner's launch rule (Python first), in place of komira-ai/komira#2352 and
   komira-ai/komira#2285. The design is a document only and can land beside slices 1 and 2; the
   Python site's build is its own pull request.
4. **SQL and TypeScript examples in batches**, for tasks the Python tree already shows. Each batch
   adds its folders, changes the records of the same entries, and moves the examples it touches to
   `files` where `files` reads their input. No batch touches the Python tree except for that move.
5. **The Mojo tree**, after the Mojo SDK design's slice 2a publishes its four packages: the `mojo`
   profile's tree, `mojo_task_examples` (the runner both Mojo forms use) and its six `refuses_*`
   targets, the compare phase in the release's
   README e2e, the byte-for-byte compare of each output with its `expected_output.txt`, and the
   Mojo examples of the tasks it can show, rank 75 among them.
6. **The Mojo direct tree** (`mojo_plan`), after `komira_direct` is published
   ([komira_direct.md](komira_direct.md), slice 5): its profile row, tree, records and examples, run by the runner of slice 5. Its examples link the engine's
   Mojo libraries, so each pays the engine's compile, which the `mojo` examples do not; that
   surface's design gives the cost ([komira_direct.md](komira_direct.md), section 5).

## What each check proves

Every row has a negative case that must go red and name the line or the entry.

| Check | Defect it catches | Negative case |
|---|---|---|
| Profile: files | an example of another form, or a stray file, in a tree | a `.py` in the Node tree; an `example.ts` with no `expected_output.txt` |
| Profile: fences | an unchecked program on a page | an unmarked `typescript` fence; an unmarked `python` fence on a TypeScript page; an unmarked `sql` fence on a Python page; a `ts` or `SQL` fence |
| Profile: include | a page that shows another program than the one that ran | one changed byte of `example.ts` in the page |
| SQL page's run lines | a page that shows other run lines or steps than the ones the tests ran | one changed byte of the `run_sql.py` fence on a SQL page; one changed byte of the steps on one SQL page; a SQL page without the `run_sql.ts` include; an `example.sql` that does not end with a `;` line and a line feed; an `example.sql` with a string literal over two lines, a `/* */` comment, or a `--` comment line ending in `;` |
| Catalogue: `forms` | a form left out without a word | a non-gap entry with no `mojo`; a `not-shown` with no reason; a key no profile names |
| Catalogue: status | an entry whose word disagrees with its forms | `status` `works` with every form `partial`; every form `not-shown` or `no-tab` on a non-gap entry |
| Tree against catalogue | a tab with no tested example, or a tested example the catalogue hides | `typescript` `works` with no folder, the catalogue the only file changed; a folder with `typescript` `not-shown`, or with `sql` `no-tab`; a `no-tab` with no reason; `mojo` shown while the profile has no tree |
| Probes per form | a probe rule that reads the wrong status | a Python `partial` folder with probes whose entry is `works` through TypeScript passes; a probe in a `works` form is refused |
| Mojo tree's library | a Mojo tab for a library a reader cannot install | a Mojo `:pages` naming a library that is not in `release/readme_e2e/packages.bzl` fails analysis |
| TypeScript run | changed output, a throw, a type error, a probe that passes, fails another way or fails on a syntax error | the six `refuses_*` targets |
| Mojo run | changed output, a raise, a compile error, a probe that passes, fails another way or does not compile | the six `refuses_*` targets, for each Mojo form |
| SQL run | changed output, a failing statement, a probe that passes or fails another way | the four `refuses_*` targets |
| SQL in two SDKs | a SQL example whose output depends on the SDK that ran it | `refuses_sql_output_that_differs` |

## The gate

The owner's rule (the start of this document), counted on main at commit 4371842 from
[What each form can show](#what-each-form-can-show):

| Language | No tab: the language cannot express the task | Not yet: written once something lands |
|---|---|---|
| SQL | 22, 89, 90: the task stores rows in a database, and the Python example does it with Python's own `sqlite3`; a `.sql` file runs only SQL, and komira's SQL writes to no database | 31, 93: they read cloud storage with a credential, which komira's SQL cannot name yet; and every task whose SQL is still to be written (up to 64, rank 60 among them) |
| Python | none | none: all 80 are shown |
| TypeScript | none | 22, 89, 90: Node has its own SQLite module, `node:sqlite`, as Python has `sqlite3`, so these can be written (whether it needs a flag on the pinned Node lines is not checked here); 93: its example is to be written, since the package passes credentials (`Session.addSqlBinding` with `files`, which rank 31 shows); and the examples still to be written |
| Mojo (`komira`) | none | 22, 89, 90: no SQLite library a Mojo user can install yet (`db_sqlite` is unpublished, its native dependency pending, [release/UNPUBLISHED.md](../../release/UNPUBLISHED.md)); 31, 93: `files` names no credential until the Mojo SDK design's slice 4; and the examples still to be written |
| Mojo direct (`komira_direct`) | not known until the surface exists: its no-tab list is what its first builder cannot express, set when its tree lands | every task, until `komira_direct` exists |

Rank 60 has no SQL in its Python example, but SQL is not shown to be unable to do it, so it is not
yet, not no tab. The exact counts of "not yet" exist only once the examples are written; the
`:pages` report gives them as each batch lands. Linux arm64 is a platform note, not a task with no
tab: neither `komira` nor `komira_direct` is built there.

**When the site can publish.** The site launches with the Python SDK: every `works` and `partial`
task of the Python tree, each example passing on Linux and on macOS. The macOS twins of
`//python/docs/tasks:examples` hold the second half. The rest of this table is the order in which
the other tabs join, not a wait: TypeScript joins with slice 1 and the batches of slice 4, the
untyped Mojo SDK with slice 5, once the Mojo SDK design's slice 2a publishes its packages, and Mojo
direct with slice 6, after `komira_direct` exists (the Mojo SDK design's slices 6 and 7, the 54 engine
libraries left and `sdk_exec` among them, then [komira_direct.md](komira_direct.md)'s slices 2 to 5,
the longest chain in either design). Each form has a tab on exactly the tasks whose
example in it passed; a task it does not show yet has no tab and no "not yet" tag.

**What that means for the order of the work.** Nothing here waits on the site, and the site waits
on nothing here. Slices 1 to 6 land as soon as they are ready and are tested in every pull request;
each form's tab joins the site in the first deploy after its tree lands.

## Questions for the owner

None. The owner has answered every question this document put to him: what runs a `.sql` file (no
program; the SDKs' `sql()`), what the gate means for a task a language cannot express (no tab, not
a gap), and whether the site waits for the other languages (it does not: the site launches with
the Python SDK, and TypeScript, the untyped Mojo SDK and Mojo direct join later as tabs).
