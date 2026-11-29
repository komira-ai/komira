# komira.dev: install first, then the common tasks in SQL, Python, TypeScript and Mojo

Status: design, not built. This document is the site design. It takes the reader-first shape of the
open site designs, komira-ai/komira#2352 and komira-ai/komira#2285, and replaces both: it uses the
names of section 1 of [task examples in SQL, Python, TypeScript and Mojo](task_examples_languages.md)
(the examples design) and the owner's launch rule. It writes no code. The facts about main are taken
just after komira-ai/komira#2526 merged, the last change on main when this text was last changed,
and each one names the command or file that shows it.

## The launch rule

The owner's rule for the first publish of komira.dev:

- The site launches with four tabs on each task page: **Python**, **SQL**, **TypeScript** and
  **Mojo** (the untyped Mojo SDK, the package `komira`, which calls the shared library as Python and
  TypeScript do).
- **Mojo direct** (the package `komira_direct`, form `mojo_plan`) joins later. The first publish does
  not wait for it.
- Every task a language can express is written and tested in that language. A task a language
  cannot express has no tab in it, and that is not a gap.
- The examples work on macOS too.
- One framework checks the pages and runs the examples: the examples framework of
  komira-ai/komira#2468 (open) and the trees, profiles and runners of the examples design.

[The first publish](#the-first-publish) turns this into a list of what must exist, and
[What blocks the first publish today](#what-blocks-the-first-publish-today) measures that list on
main.

## What problem this solves

Someone who wants to read a CSV file, group it and write Parquet does not start from a package
reference. They type the question into a search box or ask an assistant, copy the first answer that
runs, and come back only when it fails. komira has no page that answers such a question in the
language they use. The user docs today are [install.md](../install.md) (one tested Python program),
the [Python task pages](../tasks/README.md) (tested pages that only GitHub shows) and the design
docs. Nothing tells an assistant what komira can do or how to call it.

komira.dev is built around four things, in this order:

1. **Getting started.** An install line for the reader's language and package manager, then a first
   query and what it really prints.
2. **The common tasks, ranked.** The catalogue of `docs/tasks/catalogue.json`, most asked first,
   filtered by category and status.
3. **One page per task, with a tab per language.** The question as the title, the tested program of
   each language and what it prints, notes, related tasks, and "Copy page as Markdown".
4. **Readable by machines.** Every page is also plain Markdown at a stable URL, and `llms.txt`
   lists them all.

## What a reader sees

### The home page

Install first, then the first query, then the tasks, then why (rule B24 of
[AGENTS.md](../../AGENTS.md): install, then demo, then why). Without a script, every tab's content
is shown one after another.

```text
+--------------------------------------------------------------------------------------+
| komira      Install  Common tasks  Guides  Releases  GitHub        [Copy page as MD] |
+--------------------------------------------------------------------------------------+
|  SQL and DataFrames over your files. No server.                                      |
|                                                                                      |
|  [Python] [SQL] [TypeScript] [Mojo]                                                  |
|    Python: [pip] [uv] [poetry] [pdm] [pixi] [conda] [notebook]                       |
|  +--------------------------------------------------------------------------------+  |
|  | $ pip install komira                                                    [copy] |  |
|  +--------------------------------------------------------------------------------+  |
|  Linux x86_64 or macOS on Apple silicon                                              |
|                                                                                      |
|  First query: How do I read a CSV file?                                              |
|  +--------------------------------------------------------------------------------+  |
|  | the chosen tab's example, byte for byte from its tree                          |  |
|  +--------------------------------------------------------------------------------+  |
|  | what it prints, byte for byte from its expected_output.txt                     |  |
|  +--------------------------------------------------------------------------------+  |
|  Tested on komira <version of that tab's package>, Linux and macOS                   |
|                                                                                      |
|  Common tasks                                                [all tasks ->]          |
|  ... the most asked, each card: question, status, the tabs it has                    |
|                                                                                      |
|  Why komira   (three claims, each with a measured run and its method)                |
|  For AI assistants   llms.txt  llms-full.txt  every page as .md                      |
+--------------------------------------------------------------------------------------+
```

- **The first query is a task, not a program of its own.** `site/home.md` names one slug. The
  generator shows that task's example in each tab, and refuses a slug that is not `works` in every
  form of the launch set (below). So the home page shows four tested programs and adds none.
- **The language tabs and the package-manager tabs are two rows.** The language row is the same as
  on a task page. The package-manager row belongs to the chosen language. The reader's choice of
  both is kept in browser storage and in the URL (`?lang=typescript&pm=npm`), so a link can name it.
  It applies to every page; a page with no tab for that language (a task with no SQL tab) shows the
  first tab it has.

### The install tabs

The rows of one file, `site/install.tsv`. Its status column is about the install, not about tasks:

| Language | Package manager | Line | Install status |
|---|---|---|---|
| Python | pip | `pip install komira` (in a venv, as [install.md](../install.md) shows) | tested: `//python:wheel_install_test` |
| Python | uv, poetry, pdm, pixi, notebook | `uv add komira`, `poetry add komira`, `pdm add komira`, `pixi add --pypi komira`, `%pip install komira` | untested |
| Python | conda | `pip install komira` inside a conda environment; there is no conda-forge package | untested |
| TypeScript | npm | `npm install <name> apache-arrow`, Node 22.18 or later | tested: `//node:install_test` |
| TypeScript | pnpm, yarn, bun | the same packages | untested |
| Mojo | mopm | the lines the `komira` install test of the Mojo SDK design runs (komira-ai/komira#2496, slice 1) | tested: that install test |
| SQL | none of its own | the SQL page's steps: Python's or TypeScript's install, then the shared run lines (section 4 of the examples design) | as Python's and TypeScript's |

- **tested** means a named target installs with that tool and runs a program. The row names it, and
  the generator refuses a `tested` row whose target does not exist. An `untested` row shows its line
  with the words "not tested by komira yet".
- `<name>` is the npm name the owner rules on (decision D1 of
  [typescript_package.md](typescript_package.md)); `@komira-ai/komira` is a placeholder until then.
- **Node 22.18 or later.** The package accepts Node 22.12 (`engines` in `node/package.json`), but
  Node runs a `.ts` file as written, with no flag, only from 22.18 (the examples design, "What exists
  today"). The TypeScript tab says so, as the TypeScript page of the examples design does.
- **Platforms.** The wheel, the npm packages and the mopm packages are built for linux-x86_64 and
  macos-arm64 only (`pypi.yml` has
  those two chains; `release/npm_names.txt` names a linux-x64 and a darwin-arm64 package; mopm
  packages are built for linux-64 and osx-arm64, [releases.md](../releases.md)). Linux arm64 is a
  line on the install page, not a task with no tab.

### The catalogue: `/tasks/`

```text
+--------------------------------------------------------------------------------------+
| Common tasks                                         [ filter: group by          ]   |
| Category: [all] Read  Transform  Aggregate  Clean  Join  Write  Databases  ...       |
| Status:   [works] [partial] [specified]      Language: [any] Python SQL TS Mojo      |
+--------------------------------------------------------------------------------------+
|  1  How do I read a CSV file?                          Read      works   Py SQL TS Mo |
|  4  How do I group by a column and sum another column? Aggregate works   Py SQL TS Mo |
| 22  How do I read a JSON file and write the records to a database?                   |
|                                                        Databases partial Py     TS Mo |
| ..  a gap task                                         ...       specified            |
+--------------------------------------------------------------------------------------+
```

The rows are the catalogue's entries in rank order. The category chips are the distinct values of
the entries' `category`, and the text box matches the questions. The language column shows the tabs
each task has, from its `forms` record. Rank 22 has no SQL tab: it stores rows in a database with
SQLite, and a `.sql` file runs only SQL. The filters are a few lines of script over the list; without
a script the page shows the whole list grouped by category.

The stored status words are the catalogue's: `works`, `partial` and `gap`. A gap is shown as
**specified** (B24): its page has no code, says what komira lacks and links the issues of the entry.

### A task page: `/tasks/<slug>/`

```text
+--------------------------------------------------------------------------------------+
| Common tasks > Join                                            [Copy page as MD]     |
| # How do I join where a value falls between two bounds?                              |
| [Python] [SQL] [TypeScript] [Mojo]                                                   |
| One-line answer, from the chosen tab's page.md                                       |
| +----------------------------------------------------------------------------------+ |
| | example.<ext> of that form, byte for byte                                        | |
| +----------------------------------------------------------------------------------+ |
| Output                                                                               |
| +----------------------------------------------------------------------------------+ |
| | expected_output.txt of that form, byte for byte                                  | |
| +----------------------------------------------------------------------------------+ |
| Tested on komira <version>, Linux x86_64 and macOS arm64                             |
| Notes, from that page.md                                                             |
| Related: links of that page.md, to the same form's pages                             |
+--------------------------------------------------------------------------------------+
```

Each tab is one form's `page.md`, drawn as it is. The H1 is the catalogue's question, which every
form's page holds as its title. A `partial` tab says, in its page, which part works. A SQL tab ends
with the shared run steps and the two run files the SQL page includes (section 4 of the examples
design).

## Where the pages come from

The site reads what the examples design and its checker already hold. It adds no file to a task
folder and no key to the catalogue.

| What | Where | Holds |
|---|---|---|
| The catalogue | `docs/tasks/catalogue.json` | the rank, slug, category, question, status and `issues` of each task, and, from slice 1 of the examples design, its `forms` record |
| The Python tree | `python/docs/tasks/<rank>-<slug>/` | `example.py`, `expected_output.txt`, `page.md`, and probe pairs |
| The SQL tree | `python/docs/sql_tasks/<rank>-<slug>/` | `example.sql`, `expected_output.txt`, `page.md` |
| The TypeScript tree | `node/docs/tasks/<rank>-<slug>/` | `example.ts`, `expected_output.txt`, `page.md` |
| The Mojo tree | `src/komira/docs/tasks/<rank>-<slug>/` | `example.mojo`, `expected_output.txt`, `page.md` |
| The Mojo direct tree, later | `src/komira_direct/docs/tasks/<rank>-<slug>/` | the same three files |
| Each tree's report | the output of the tree's `:pages` target | a line per folder, a line per entry with its form statuses, a count line per form |

What this means, against the names of komira-ai/komira#2352:

- The catalogue is `catalogue.json`, not a `docs/tasks/tasks.tsv`. A slug and a rank come from it;
  a folder's name is `<rank>-<slug>` with no padding (`4-group-by-column-and-sum`).
- A page is `page.md` in a form's tree, not `README.md` under `docs/tasks/`. Its title and include
  markers follow the page rules of the checker.
- An output is `expected_output.txt`, compared byte for byte with no filters. `<version>` and `<cwd>`
  are the quickstart's alone.
- **A tab is a form's record, not a file beside `example.py`.** A tab is drawn for every form of the
  launch set whose record is `works` or `partial`. A `no-tab` record draws no tab. A `not-shown`
  record draws its reason, as section 1 of the examples design says, but only in a dry run: a deploy
  refuses `apply` while any form of the launch set has one ([What a deploy does](#what-a-deploy-does)).
  So a task is added in every launch form that can express it before the next deploy; the batches
  of slice 4 add a task's forms together.
- **Status comes from the catalogue, held by the checker**, not from which files a folder has. The
  checker holds the entry's `status` equal to the best of its forms, and each tree's folders equal
  to its form's records (section 6 of the examples design).
- **The URL** is `/tasks/<slug>/`. It carries no rank, and a slug never changes, so re-ranking or
  rewording a task never breaks a link. If a slug must ever change, that pull request adds the first
  redirect, served as a real 301.

### The launch set and the order of the tabs

`site/tabs.txt` lists the forms the site draws, one profile name per line, in tab order:

```text
python
sql
typescript
mojo
```

- **The order** is the owner's, in the words of the launch rule: Python first, then SQL, TypeScript
  and Mojo. Section 2 of the examples design leaves the order to the site.
- **The launch set is this list.** The gate of the first publish counts exactly these forms
  ([The first publish](#the-first-publish)). A form not in it is drawn nowhere and holds no
  publish.
- **Mojo direct joins with one line.** When slice 6 of the examples design lands the `mojo_plan`
  tree, a later pull request adds `mojo_plan` to `site/tabs.txt`. From that deploy its tab is drawn
  and its records count. That pull request is the owner's to approve, as every deploy is.
- The generator refuses a name in `site/tabs.txt` that is not a profile of the checker with a tree.

## Built by the generator

`./buck2 build //site:dist` writes the whole site as a directory. The generator,
`//tools/build/site:generate`, is a Zig program with one Zig test target per scenario (rule B7). It
reads Markdown with the reader the README examples tool uses
([tools/build/markdown](../../tools/build/markdown/BUCK)) and adds an HTML writer for a small subset:
headings, paragraphs, lists, tables, code blocks, code spans, emphasis and links. A page that uses
anything else, raw HTML included, is refused with its file and line, so the HTML and the Markdown
twin cannot say different things.

| Input | Becomes |
|---|---|
| `site/home.md`, `site/install.tsv`, `site/tabs.txt` | the home page, the install tabs and the language tabs |
| `docs/tasks/catalogue.json` and each tree of `site/tabs.txt` with its `:pages` report | `/tasks/`, one page per task with a tab per form, and the task part of `llms.txt` |
| [python/docs/](../../python/docs/dataframe/overview.md) | `/guides/python/...`, unchanged in content |
| [python/CHANGELOG.md](../../python/CHANGELOG.md) | `/releases/` |

**The generator checks no page itself.** Each tree's `:pages` target is the one check of its pages,
the one framework of the launch rule, and `//site:dist` depends on every one of them. A page that
fails its tree's check fails the site's build. The generator reads the pages only as a checked tree
holds them.

Every page, the home page and the catalogue included, is written as `index.html` and `index.md` in
its directory. The script a reader's browser runs (the two rows of tabs, the remembered choice, the
catalogue filters, Copy page as Markdown) is TypeScript with no runtime dependency, compiled by the
existing `tsc_build` rule with the DOM library, and tested on the pinned Node at the 99% floor (T1).

All of these are declared inputs of `//site:dist`, so `pr / check` builds it whenever a change
reaches one. This adds no job (B9) and no preview deploy.

### What the generator refuses

Each refusal is a Zig test with a negative case (T15). The rules of a page and of a tree are the
checker's and are not repeated here.

- a task whose tabs differ from what its catalogue records give, for the forms of `site/tabs.txt`;
- a name in `site/tabs.txt` that is not a profile with a tree;
- a `site/home.md` first-query slug that is not `works` in every form of `site/tabs.txt`;
- a `tested` install row whose target does not exist;
- a page whose Markdown twin and HTML differ in any code block, by even one byte;
- a page using Markdown outside the subset.

## For machines: Markdown, `llms.txt`, stable URLs

- **Every page has a Markdown twin**, `index.md` beside its `index.html`, made from the same source.
  Tabs become headed sections one level below the section that holds them (`### Python`, `### SQL`),
  so the twin holds every variant. The HTML head names it with
  `<link rel="alternate" type="text/markdown">`. **Copy page as Markdown** copies the twin; without a
  script it is a link to it.
- **`/llms.txt`** follows the llmstxt.org layout: an H1 `komira`, a one-paragraph summary with the
  install lines, a line telling assistants to check each registry for the current version, then
  `Install`, `Common tasks` (one line per task in rank order: the question, the tabs it has, the
  link to its `index.md`), `Guides` and `Optional`. A `partial` task is marked "(partial)" and a
  gap "(specified)", so an assistant does not recommend what does not run. **`/llms-full.txt`** is
  every task page's Markdown in rank order.
- **`sitemap.xml`** lists every page, and **`robots.txt`** admits every crawler.
- **Whether this works is measured, not assumed.** A fixed set of task questions, asked of the main
  assistants after each deploy, records whether komira is named and whether its code runs. It is run
  by hand, not by the build.

## Proof on macOS

"The examples work on macOS too" holds in two places, for every form of the launch set.

**Before a deploy, every example has passed on macOS arm64 at the commit the deploy builds.** Each
form's runs on the farm's Macs:

| Form | Its macOS run | Where it runs |
|---|---|---|
| Python | `//python/docs/tasks:examples_macos_arm64`, one run of every example (exists); a twin per example and probe is proposed in komira-ai/komira#2533 | release-macos.yml after merge (exists); the macOS part of `pr / check` for the examples a change reaches (#2533, open) |
| SQL | the Python and the Node SQL runs on macOS, "with its package's other macOS tests" (section 4 of the examples design, "After merge") | beside the Python and the TypeScript macOS runs |
| TypeScript | `//node/docs/tasks:examples_macos_arm64` (proposed in section 4 of the examples design) | npm.yml's job `build-macos-arm64`, which runs `//node:install_test_macos_arm64` today |
| Mojo | each `example.mojo` against the installed osx-arm64 `.conda` | the release's README e2e, with the output compare of slice 5 of the examples design |

**At a deploy, every example runs again on what a reader installs, on both platforms** (next
section). A pass on main is not enough: the released package is what the page names.

## Publishing

The site is static files: no server code and no database. It is served from an object-store bucket
behind a CDN. Which provider is the owner's choice. The repository holds no account, bucket, role or
endpoint (S1); only the deploy environment does.

### What a deploy does

`.github/workflows/site.yml` runs only on `workflow_dispatch`, with these inputs: the commit to build
the pages from; the released version of each package of the launch set (the PyPI wheel `komira`, the
npm package, the mopm package `komira`); and `apply`, default `false`.

1. **Download** each named version from its registry and check it against the hash the registry
   lists: PyPI's SHA-256, npm's `integrity`, the conda package's SHA-256.
2. **Run** every example of every form in `site/tabs.txt` on those packages, with each form's own
   runner, on linux-x86_64 and on the farm's Macs for macos-arm64. Each run is one named target.
3. **Report**: each tree's `:pages` report at that commit, and each example that failed on either
   platform.
4. **Without `apply`**, print the report and the files it would add, change and remove, then stop.
5. **With `apply`**, the run waits in the environment `site`, whose required reviewer is the owner,
   and uploads with short-lived credentials from the workflow's identity token. `apply` is refused,
   naming the reason, while the report holds any `not-shown` record of a form in `site/tabs.txt` or
   any example that failed. So the site never shows a tab its reader cannot run.

Every step is one named command or target (B4), on a hosted runner that reaches the farm as
`pypi.yml` does, with actions pinned by SHA and `permissions: {}` at the top (B10). The site does
not publish itself from main (B12 is for packages): every deploy waits for the owner (S3).

### The steps held for the owner

Each touches a registry, DNS or a deploy, so each is the owner's own. None runs by default.

| Step | What | Needed for |
|---|---|---|
| Domain | the komira.dev domain, its DNS and certificate | the first publish |
| Hosting | the bucket, the CDN and the deploy role the workflow's identity may assume | the first publish |
| Environment | the GitHub environment `site`, deployable from main only, with the owner as required reviewer | the first publish |
| npm | the ruling on the npm name (D1) and on when publishing starts (D4), the npm scope and trusted publishers, the environment `npm`, then the reviewed change of `release/npm_publish.txt` to `publish: on` ([ci.md](../ci.md#npmyml-publishing-the-npm-packages)) | the TypeScript tab, and the SQL tab's TypeScript lines |
| mopm names | claiming `komira` and `komira_error` on the registry, as for every Mojo package ([ci.md](../ci.md#before-the-first-release)) | the Mojo tab |
| Each deploy | approving `apply` in the environment `site` | every publish |

PyPI needs no new step: `pypi.yml` publishes the wheels from main through the environments
`testpypi` and `pypi` ([ci.md](../ci.md#pypiyml-publishing-the-python-package)).

The `komira.dev` row of [tests/public_boundary_hosts.tsv](../../tests/public_boundary_hosts.tsv)
lands with the first URL in the repository that names the host: the public-boundary check refuses a
URL host it does not list, and a row no URL uses. This document writes the host with no scheme.

## The first publish

**What it needs.** All of these, each measured on main by the command it names:

1. **The framework.** komira-ai/komira#2468 merged, and slice 1 of the examples design: the profiles,
   `--profile`, the `forms` record of every non-gap entry and the catalogue rules.
2. **The four trees and their runners.** The Python tree (exists), the TypeScript tree and runner
   (slice 1), the SQL tree and its two runs (slice 2), the Mojo tree and `mojo_task_examples`
   (slice 5), each with its `refuses_*` targets.
3. **Every task each launch form can express, written and tested.** The `:pages` reports at the
   deploy's commit hold no `not-shown` record for `python`, `sql`, `typescript` or `mojo`. A `no-tab`
   record is allowed: SQL has three today (ranks 22, 89 and 90).
4. **The packages published.** The Python wheel on PyPI, the npm package on npm, the `komira` Mojo
   package on mopm's prod registry, each for linux-x86_64 and macos-arm64.
5. **Proof on macOS**: every example's macOS run green at the deploy's commit, and the deploy's run
   on the released packages green on both platforms.
6. **The site**: the generator and `//site:dist`, `site/home.md`, `site/install.tsv`,
   `site/tabs.txt`, `site.yml`, and the host row.
7. **The owner's steps** of the table above, then the owner's approval of `apply`.

**What it does not wait for.** Mojo direct: `komira_direct`, the Mojo SDK design's slices that build
it, the engine packages it links, slice 6 of the examples design and the `mojo_plan` profile row.
Also: a generated API reference, versions of the site per release, search beyond the catalogue's
filter, and the install rows marked untested.

## What blocks the first publish today

Measured on main just after komira-ai/komira#2526 merged. "Owner" marks a step only the owner can take.

| # | What blocks it | How it was measured | What lifts it |
|---|---|---|---|
| 1 | The framework is not on main: komira-ai/komira#2468 is open, and its last `check` run was cancelled | `gh pr view 2468 -R komira-ai/komira --json state,statusCheckRollup` | #2468 green and merged |
| 2 | No profiles and no `forms` record: the checker knows only the Python tree, and `task_page.zig` includes only `.py` and `.txt` files | `grep -c '"forms"' docs/tasks/catalogue.json` prints 0; `git grep -n profile -- tools/build/readme_examples` prints nothing; `tools/build/readme_examples/task_page.zig:44-47` | slice 1 of the examples design; no open pull request carries it |
| 3 | No TypeScript tree or runner: no `node/docs/`, no `node/task_examples.bzl`, and `node_act` has no `run-task-example` verb | `ls node/docs node/task_examples.bzl` fails; the verbs at `tools/build/node_tools/node_act.zig:846-861` | slice 1 |
| 4 | No SQL tree or runs: no `python/docs/sql_tasks/`, no `run_sql.py`, no `run_sql.ts` | `ls python/docs/sql_tasks` fails; `git ls-files '*run_sql.py' '*run_sql.ts'` prints nothing | slice 2 |
| 5 | The SQL examples, none written: ranks 22, 89 and 90 have no SQL tab; ranks 31 and 93 wait on credentials (row 8); the ranks the search prints as `sql-only`, less those five, are SQL as they stand; every other rank Python shows has its SQL still to write, rank 60 among them | the search of the examples design's "What each form can show", run from `python/docs/tasks`, which prints the `sql-only`, `no-sql`, `cloud` and `sqlite3` ranks | slice 2, then the batches of slice 4 |
| 6 | The TypeScript examples: none written | no `node/docs/tasks/` | the batches of slice 4 |
| 7 | The Mojo examples: none written | no `src/komira/` | slice 5 |
| 8 | Ranks 31 and 93 read cloud storage with a credential, which komira's SQL cannot name, the TypeScript package does not pass on, and Mojo's `files` does not name yet | `grep -n -i credential node/src/*.ts` finds only a comment at `node/src/errors.ts:79-81`; the examples design, "The gate" | credentials in SQL and in the TypeScript package; the Mojo SDK design's slice 4 |
| 9 | Ranks 22, 89 and 90 store rows in SQLite: TypeScript has `node:sqlite` but no example; Mojo has no SQLite library a user can install | `release/UNPUBLISHED.md:102` (`db_sqlite`, native dependency pending) | the TypeScript examples; `db_sqlite` published |
| 10 | The Mojo SDK is not on main: its design is open, and `src/komira` and `src/komira_error` do not exist | `gh pr view 2496 -R komira-ai/komira --json state` prints OPEN; `ls src/komira src/komira_error` fails | komira-ai/komira#2496 merged, then its slice 1 |
| 11 | mopm cannot pack or publish a shared library, so `komira` cannot carry `libkomira`; no mopm issue or pull request tracks it | the refusal of "a [native.&lt;id&gt;] that is not a static archive in link mode" in mopm's `docs/configuration.md` at the pinned 0.0.138 and the latest 0.0.149; `gh issue list -R komira-ai/mopm` and `gh pr list -R komira-ai/mopm` | a mopm release that packs `kind = "shared"`, then the pin bumped (slice 1 of the Mojo SDK design) |
| 12 | `arrow` is not a published package and `arrow_ipc` imports it | `release/UNPUBLISHED.md:52-53`; no `arrow` line in `release/readme_e2e/packages.bzl` | slice 1 of the Mojo SDK design |
| 13 | Owner: the names `komira` and `komira_error` are not claimed | `grep -n '^komira' release/prod_claimed_names.txt` prints nothing | the owner's claim |
| 14 | No `komira` install test | no `komira` target in `release/readme_e2e/verify/BUCK` | slice 1 of the Mojo SDK design |
| 15 | Owner: the npm package is not published: `private: true` at version 0.0.0, the gate `publish: off`, and the rulings D1 (the name) and D4 (when) open | `node/package.json`; `release/npm_publish.txt`; [typescript_package.md](typescript_package.md) | the owner's rulings and npm steps, then `publish: on` |
| 16 | The Python examples' macOS run holds no pull request: `:examples_macos_arm64` runs only after merge, in release-macos.yml, and reports | `python/docs/tasks/BUCK:144-162`; the EXCLUDED row at `tools/build/ci/rules.bzl:101` | komira-ai/komira#2533 (open, its `check` red) |
| 17 | The wheel builds are red on main. pypi.yml's push runs failed at each of the last five main commits; at the commit of komira-ai/komira#2526 the Linux wheel fails the gated test `test_run_sql_window_frames.mojo` of `src/sdk_exec`, and the macOS wheel fails `test_cov_dispatch_loops.mojo` of `src/http_server`; at the four commits before, the macOS wheel failed `test_run_sql_make_date.mojo` (exit 132). npm.yml fails at the same commits | `gh run list -R komira-ai/komira --workflow pypi.yml` and `--workflow npm.yml`, and `gh run view --log-failed` of the newest run | komira-ai/komira#2540 (window frames; merged after this measurement, and its runs had not finished when this text was written); komira-ai/komira#2535 (make_date on macOS, open); the `http_server` failure on macOS has no pull request yet |
| 18 | No macOS run of SQL, TypeScript or Mojo examples: none of the three trees exists, and section 8 of the examples design does not list their macOS runs as a step of any slice (section 4 names them, after merge) | rows 3, 4 and 7; section 4's "After merge" row | the macOS runs of section 4, built with slices 1, 2 and 5 |
| 19 | No site: no `site/`, no `tools/build/site/`, no `site.yml`, no host row | `ls site tools/build/site .github/workflows/site.yml` fails; `grep -n komira.dev tests/public_boundary_hosts.tsv` prints nothing | the generator, the workflow and the host row (this document) |
| 20 | Owner: the domain, DNS, certificate, bucket, CDN, deploy role and environment `site` | no workflow or file names them, as S1 requires; their state is outside the repository and was not checked | the owner's setup |

What already holds: the Python tree has a folder for every `works` and `partial` entry, with its
probes (`ls -d python/docs/tasks/*/`, `ls python/docs/tasks/*/probe_*.py`, against a count of
`status` in `catalogue.json`), every one run from the built wheel in `pr / check`; `pypi.yml` publishes a linux-x86_64 and a macos-arm64 wheel from main, and its
last scheduled run, on the commit of komira-ai/komira#2522, promoted both to PyPI (`gh run list --workflow pypi.yml`);
release.yml's push run at the commit of komira-ai/komira#2524 succeeded and none of its recent
push runs failed (`gh run list --workflow release.yml`), so the Mojo libraries publish from main.

## What changes in this repository

| Path | What |
|---|---|
| `site/` | new: `home.md`, `install.tsv`, `tabs.txt`, the browser script, `BUCK` with `//site:dist` |
| `tools/build/site/` | new: the generator and its Zig tests |
| `.github/workflows/site.yml` | new: the dispatch-only deploy |
| [tests/public_boundary_hosts.tsv](../../tests/public_boundary_hosts.tsv) | a `komira.dev` row, with the first URL that names the host |
| the four trees | nothing new for the site: they are the examples design's |

## What of komira-ai/komira#2285 still applies

#2285 was organised by SDK language and reference. Its author's comment on it says #2352 replaces it.
Measured against this design:

- **Kept**: examples are files that pages include by name, never code pasted into a page; a tab for
  a package that is not published says so, for a form that joins after the launch (the first
  publish waits for every launch package); the generator is Zig over the Markdown reader; a deploy
  waits for the owner from a dry run; no preview deploys.
- **Replaced** by the examples design: `site/examples/<name>/` with one file per language, the
  canonical table every language must print, and the "not yet in TypeScript" marker that names a
  symbol. Each form keeps its own tree and output, and the reason a form does not show a task is a
  catalogue record.
- **Left out of the first publish**: the generated reference (one model, three extractors), the
  versioned paths `/v/0.1.<n>/` and `/next/`, the browser search index, and the mopm docs under
  `/mopm/`. Each is its own design once the task pages are up.

## Decisions

1. **This document replaces komira-ai/komira#2352 and #2285 rather than editing them.** It is at the
   path #2352 uses, `docs/design/komira_dev.md`; the two pull requests can be closed once it lands.
2. **The first query on the home page is a task, named in `site/home.md`**, not the Python
   quickstart. A task has a tested program in all four forms, so the home page shows four tested
   programs and adds no file to test.
3. **The launch set is a file, `site/tabs.txt`, and the gate counts exactly its forms.** Mojo direct
   joins with one line, in a pull request of its own, so the first publish does not wait for it and
   its later tab is held to the same rule.
4. **Tabs in the order Python, SQL, TypeScript, Mojo**, as the owner's launch rule names them.
   Section 2 of the examples design proposed SQL first and left the order to the site.
5. **The first publish needs every launch package published.** A tab whose package is not published
   would show "not published yet" on every page; that is a tab a reader cannot run.
6. **A deploy that finds a failed example or a `not-shown` record refuses `apply`.** #2352 left a
   failing task out and listed it. Under the launch rule a task left out of a form is not yet, and
   the site does not publish while any is left.
7. **The deploy runs every example on the released packages on linux-x86_64 and macos-arm64.** The
   page says "tested on Linux and macOS", and that is checked on what the reader installs.
8. **The generator checks no page itself.** The trees' `:pages` targets are the one check, so the
   site cannot hold a page to other rules than the checker does.
9. **The site shows the gap entries as "specified"**, with no code and the entry's issues (B24). The
   stored word stays `gap`.
