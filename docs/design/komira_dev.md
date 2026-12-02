# komira.dev: install first, then the common tasks

Status: design, not built. It supersedes the design in komira-ai/komira#2285, which was organised by
SDK language and reference; this one is organised by what a reader is trying to do.

## What problem does this solve?

Someone who wants to read a CSV file, group it and write Parquet does not start from a package
reference. They type the question into a search box or ask an assistant, copy the first answer that
runs, and come back only when it fails. komira has no page that answers such a question. The user
docs today are [install.md](../install.md) (one tested program), the
[DataFrame pages](../../python/docs/dataframe/overview.md) (snippets that no target in the
repository runs) and the design docs. Nothing tells an assistant what komira can do or how to call
it.

komira.dev is built around four things, in this order:

1. **Getting started.** An install command for the reader's package manager and a first query
   with what it really prints, before anything else.
2. **The common tasks, ranked.** A catalogue of the tasks people ask about most, most asked first,
   filtered by category and status.
3. **One page per task.** The question as the title, a tested program and its real output, related
   tasks, and "Copy page as Markdown".
4. **Readable by machines.** Every page is also plain Markdown at a stable URL, and `llms.txt`
   lists them all, so an assistant that fetches komira.dev can quote a whole, tested answer.

## What a reader sees

### The home page

Install first, then the first query, then the tasks, then why (B24). Without a script, every tab's
content is shown one after another.

```text
+--------------------------------------------------------------------------------------+
| komira      Install  Common tasks  Guides  Releases  GitHub        [Copy page as MD] |
+--------------------------------------------------------------------------------------+
|  SQL and DataFrames over your files. No server.                                      |
|  Read CSV, JSON Lines and Parquet in place, query with SQL or a pandas-shaped API,   |
|  and get Arrow back.                                                                 |
|                                                                                      |
|  [pip] [uv] [poetry] [pdm] [pixi] [conda] [notebook] | [npm: not yet] | [mopm: Mojo] |
|  +--------------------------------------------------------------------------------+  |
|  | $ pip install komira                                                    [copy] |  |
|  +--------------------------------------------------------------------------------+  |
|  Linux x86_64 (glibc 2.35+, AVX2) or macOS 11+ on Apple silicon; CPython 3.11-3.14  |
|                                                                                      |
|  First query                                                                         |
|  +--------------------------------------------------------------------------------+  |
|  | import komira                                                                  |  |
|  | ...  (the program first writes weather.parquet: six days in three cities)      |  |
|  | with komira.Session() as s:                                                    |  |
|  |     s.register_parquet("weather", "weather.parquet")                           |  |
|  |     table = s.sql("SELECT city, count(*) AS days, avg(temp) AS mean,"          |  |
|  |                   " max(temp) AS hottest FROM weather GROUP BY city"           |  |
|  |                   " ORDER BY city").to_arrow()                                 |  |
|  |     for row in table.to_pylist():                                              |  |
|  |         print(row)                                                             |  |
|  +--------------------------------------------------------------------------------+  |
|  {'city': 'Lima', 'days': 2, 'mean': 19.0, 'hottest': 20}                            |
|  {'city': 'Oslo', 'days': 3, 'mean': 3.0, 'hottest': 5}                              |
|  {'city': 'Pune', 'days': 1, 'mean': 31.0, 'hottest': 31}                            |
|  An excerpt of a program tested on komira 0.1.<n>.  [Show the whole program]         |
|                                                                                      |
|  Common tasks                                                [all tasks ->]          |
|  [Read a CSV file] [Select columns, filter rows] [Add a computed column]             |
|  [Group by and sum] [First rows, count, columns] [Find and fill missing values]      |
|  ... the twelve most asked, each card: question, three lines of code, status         |
|                                                                                      |
|  Why komira   (three claims, each with a measured run and its method)                |
|  For AI assistants   llms.txt  llms-full.txt  every page as .md                      |
+--------------------------------------------------------------------------------------+
```

The first query is an excerpt of [python/examples/quickstart.py](../../python/examples/quickstart.py),
and the three printed rows are lines of
[quickstart.expected](../../python/examples/quickstart.expected). A pull request that reaches the
Python package runs the program from the installed wheel (`//python:wheel_install_test` and its
per-Python siblings) and compares every line it prints with that file. "Show the whole program"
opens the full file and its full output; the program writes its own `weather.parquet`, so a reader
can paste it into an empty directory and run it. No number on the page is written by hand.

### The install tabs

One tab per package manager. The reader's choice is kept in browser storage and in the URL
(`?pm=uv`, so a link can name it) and applies to every install line on the site; a page that has
no tab for that choice (a Python task page for a reader who chose mopm) shows pip. Every variant is
in the HTML and in the page's Markdown, so a crawler sees all of them. The tabs are rows of one
file, `site/install.tsv`. Its status column is about the install, not about tasks:

| Tab | Command | Install status |
|---|---|---|
| pip | `pip install komira` (in a venv, as [install.md](../install.md) shows) | tested |
| uv | `uv add komira`; one-off: `uv run --with komira python script.py` | untested |
| poetry | `poetry add komira` | untested |
| pdm | `pdm add komira` | untested |
| pixi | `pixi add --pypi komira` | untested |
| conda | `conda create -n komira python=3.12`, `conda activate komira`, `pip install komira` | untested |
| notebook | `%pip install komira` | untested |
| npm | none: the package is not published | not yet |
| mopm | the sequence `prod-add` runs in [ci.md](../ci.md), for one `komira-ai/<library>` | tested, libraries only |

- **tested** means a named test installs with that tool and runs a program. pip's is
  `//python:wheel_install_test`; mopm's is the `prod-add` job of the release workflow. The row
  names its test, and the generator refuses a `tested` row whose Buck2 target or workflow job does
  not exist. An
  `untested` tab shows its command with the words "not tested by komira yet"; each gains a test of
  its own later, uv first.
- **conda** is pip inside a conda environment. There is no conda-forge package, so
  `conda install komira` is never shown.
- **npm** shows "not published yet" and no command until the TypeScript package is published
  ([typescript_package.md](typescript_package.md)); its name is not decided. Then the npm row's
  status changes and pnpm, yarn and bun rows join it.
- **mopm** is for Mojo. There is no package named `komira` on mopm: the libraries are published one
  by one as `komira-ai/<name>` (`json`, `uuid`, `compression`, ...). The tab shows the tested
  sequence, including setting the project's Mojo version in `mopm.toml`, and links to the list.

### The catalogue: `/tasks/`

```text
+--------------------------------------------------------------------------------------+
| Common tasks                                         [ filter: group by          ]   |
| Category: [all] Read  Transform  Aggregate  Clean  Join  Write  Databases  ...       |
| Status:   [works] [partial] [specified]                                              |
+--------------------------------------------------------------------------------------+
|  1  How do I read a CSV file?                                    Read       works    |
|  2  How do I select columns and filter rows?                     Read       works    |
|  4  How do I group by a column and sum another column?           Aggregate  works    |
| 11  How do I write a table to a CSV file?                        Write      partial  |
| 20  How do I load a database query result into a DataFrame?      Databases  specified|
| ...                                                                                  |
+--------------------------------------------------------------------------------------+
```

The list is [docs/tasks/catalogue.json](../tasks/catalogue.json), in its order: rank 1 is the
most asked. [docs/tasks/README.md](../tasks/README.md) says what an entry holds and where the
ranking comes from. The category chips are the catalogue's categories, and the text box matches the
questions. The filters are a few lines of script over the list; without a script the page shows
the whole list grouped by category. A catalogue entry whose status is `gap` is shown as
`specified`, the word B24 gives a feature not built yet; the catalogue keeps the word `gap`.

### A task page: `/tasks/<slug>/`

```text
+--------------------------------------------------------------------------------------+
| Common tasks > Aggregate                                       [Copy page as MD]     |
| # How do I group by a column and sum another column?                                 |
| Group by the column in SQL with GROUP BY and sum(), or call                          |
| df.groupby("region")["amount"].sum() on a pandas-shaped frame, or ...                |
|                                                                                      |
| [SQL] [Python] [TypeScript: not published yet] [Mojo: not yet]                       |
| [pip] [uv] ...   $ pip install komira                                                |
| +----------------------------------------------------------------------------------+ |
| | example.py: a whole program; it writes the orders.csv it reads                   | |
| +----------------------------------------------------------------------------------+ |
| Output                                                                               |
| +----------------------------------------------------------------------------------+ |
| | expected_output.txt: what the program printed, byte for byte                     | |
| +----------------------------------------------------------------------------------+ |
| Tested on komira 0.1.<n>                                                             |
| Notes: ...                                                                           |
| Related: several aggregates at once; count rows per group; value counts              |
+--------------------------------------------------------------------------------------+
```

The page of one form is that form's `page.md`, as the task tree holds it: the question as the H1,
a one-line answer, the program, its output, notes and related tasks. The site joins a task's forms
into one page with a tab per form; the install tabs under them are the ones of the form shown. A
`partial` page says on the page which part works. A `specified` task has no page in any tree, so
the site writes a short one from its catalogue entry: the question, the words "komira cannot do
this yet", and the issues the entry names (B24).

## Where a task lives

The tasks are built, and the site reads them as they are. A task is one entry of
[docs/tasks/catalogue.json](../tasks/catalogue.json) (`rank`, `slug`, `category`, `question`,
`status`, `issues`). Each form (a language, and the part of komira it uses) keeps its examples in a
tree of its own, one folder per task named `<rank>-<slug>`:

```text
docs/tasks/catalogue.json                     the one catalogue
python/docs/tasks/4-group-by-column-and-sum/  the Python form of rank 4
    page.md                                   the page; it includes the two files below
    example.py                                a whole program, run from the built wheel
    expected_output.txt                       what it prints, compared byte for byte
```

[docs/tasks/README.md](../tasks/README.md) gives the rules and the checks that hold them:
`//python/docs/tasks:pages` holds the catalogue to the tree and every page's includes to their
files, and `//python/docs/tasks:<rank>-<slug>` runs each program from the built wheel in an empty
directory. [task_examples_languages.md](task_examples_languages.md) adds the SQL, TypeScript and
Mojo forms the same way, each in its own tree with its own runner, and gives each non-gap entry a
`forms` record: `works`, `partial`, `not-shown` (not yet, with a reason) or `no-tab` (the form
cannot express the task). This design adds nothing to those files; it only reads them:

- **A tab per form**, for every form whose record is `works`, `partial` or `not-shown`; a
  `not-shown` tab shows its reason, and a `no-tab` form has no tab. A form's tab shows its example
  only once the package that runs it is published, which the install table records (the npm row
  for TypeScript, the mopm row for Mojo); until then it shows "not published yet". Its examples are
  tested in every pull request all the same.
- **The slug is fixed when a task is created.** The URL is `/tasks/<slug>/`, with no rank, so
  re-ranking a task, which renames its folders, does not move its page, and neither does rewording
  its question.

## Built by the generator

`./buck2 build //site:dist` writes the whole site as a directory. The generator,
`//tools/build/site:generate`, is a Zig program with one Zig test target per scenario (B7). It is
the site step of [documentation_tests.md](documentation_tests.md), from its second
tier. It reads Markdown with the shared module the task checker already uses
([tools/build/markdown](../../tools/build/markdown/BUCK)) and adds an HTML writer for a small subset:
headings, paragraphs, lists, tables, code blocks, code spans, emphasis and links. The `include` and
`not-tested` markers are read and left out of the HTML. A page that uses anything else, other raw
HTML included, is refused with its file and line, so the HTML and the Markdown twin cannot say
different things.

| Input | Becomes |
|---|---|
| `site/home.md`, `site/install.tsv` | the home page and the install tabs |
| [docs/tasks/catalogue.json](../tasks/catalogue.json) and the form trees | `/tasks/` (and its twin, the ranked list as a Markdown table), one page per task, and the task part of `llms.txt` |
| the result of each task's run | which tabs a page draws, and the "needs the next release" banner |
| [python/docs/dataframe/](../../python/docs/dataframe/overview.md) and [python/docs/pl/](../../python/docs/pl/frames.md) | `/guides/python/...`, unchanged in content |
| [python/CHANGELOG.md](../../python/CHANGELOG.md) | `/releases/` |

Every page, the home page and the catalogue included, is written as `index.html` and `index.md` in
its directory. The script a reader's browser runs (tabs, the remembered package manager, the
catalogue filters, Copy page as Markdown) is TypeScript with no runtime dependency, compiled by the
existing `tsc_build` rule from its own `tsconfig` with the DOM library, and tested on the pinned
Node at the 99% floor (T1).

All of these are declared inputs of `//site:dist`. Following decision 3 of
[documentation_tests.md](documentation_tests.md), a red task run fails the site build, which runs
after merge, and never holds a fix to the engine. The pull request's check builds the generator and
its tests, and adds no job (B9) and no preview deploy.

### What the generator refuses

Each refusal is a Zig test with a negative case (T15). What the task checker already holds (folder
names, the three files, includes equal to their files, a gap's issues) is not checked twice.

- a task whose tabs differ from what its `forms` record gives, so a tab can be neither dropped nor
  added outside the catalogue;
- a task with a red run: a page never shows output its program did not print;
- a `tested` install row whose Buck2 target or workflow job does not exist;
- a page whose Markdown twin and HTML differ in any code block, by even one byte;
- a page using Markdown outside the subset.

## For machines: Markdown, `llms.txt`, stable URLs

- **Every page has a Markdown twin**, `index.md` beside its `index.html`, generated from the same
  source. Tabs become headed sections one level below the section that holds them (`### SQL`,
  `### Python`; `### pip`, `### uv`), so the twin holds every variant. The HTML head names it with
  `<link rel="alternate" type="text/markdown">`. **Copy page as Markdown** copies the twin; without
  a script it is a link to it.
- **`/llms.txt`** follows the llmstxt.org layout: an H1 `komira`, a one-paragraph summary with the
  install line, a line telling assistants to check PyPI for the current version, then the sections
  `Install`, `Common tasks` (one line per task in rank order: the question, the answer, the link to
  its `index.md`), `Guides` and `Optional`. A `partial` task is marked "(partial)", a `specified`
  one "(specified)", and a page that needs the next release "(needs the next release)", so an
  assistant does not recommend what does not run. **`/llms-full.txt`** is every task page's
  Markdown in rank order.
- **The question is the title**, in the words people use, not komira's: "How do I read a JSON file
  into a table?".
- **Stable URLs.** `/tasks/<slug>/` carries no rank, and a slug never changes, so re-ranking or
  rewording a task never moves its page.
- **`sitemap.xml`** lists every page, and **`robots.txt`** admits every crawler.
- **Whether this works is measured, not assumed.** Little evidence shows that `llms.txt` changes
  what assistants recommend. A fixed set of task questions, asked of the main assistants after each
  site deploy, records whether komira is named and whether its code runs. It is run by hand, not by
  the build.

## Hosting and deploy

The site is static files on GitHub Pages: no server, no database, no cloud account, and nothing
for the repository to hold beyond the workflow (S1).

- **The launch is Python only.** The site first publishes once every example of
  `python/docs/tasks/` passes on Linux x86_64 (`//python/docs/tasks:examples`) and on macOS arm64
  (`//python/docs/tasks:examples_macos_arm64`). It does not wait for any other form. The other
  forms join after the launch, in this order: TypeScript, then the untyped Mojo SDK (`komira`), then
  the typed one, Mojo direct (`komira_direct`); SQL joins as a tab with its slice
  ([task_examples_languages.md](task_examples_languages.md#the-gate)). Until a form's package is
  published, its tab shows "not published yet", and its examples are tested in every pull request
  all the same.
- **What is deployed.** The deploy names a commit and each form's released package (the PyPI wheel
  `0.1.<n>`, and later the npm package and the Mojo packages). It downloads them, checks each
  against the SHA-256 its registry lists, and runs every task program on them. A program that
  passes at the commit and fails on the released package keeps its page, with the banner "needs
  the next release" (decision 4 of [documentation_tests.md](documentation_tests.md)); the dry run
  lists those pages. Every other page says "Tested on komira 0.1.<n>". There is one site, for one
  release; older versions and a site of `main` are left out until a reader needs them.
- **A deploy waits for the owner** (S3). `.github/workflows/site.yml` runs only on
  `workflow_dispatch`, with the inputs `commit`, the released versions and `apply` (default
  `false`). Without `apply` it builds `//site:dist` on the farm and prints whether the launch
  examples passed, the pages with the banner and the files it would add, change and remove, then
  stops. With `apply` it uploads the directory as the Pages artifact, and its `deploy` job publishes
  it in the environment `github-pages`, whose required reviewer is the owner. Every step is one
  named command or target (B4), on a hosted runner, with pinned actions and `permissions: {}` at the
  top; the deploy job alone gets `pages: write` and `id-token: write` (B10). Unlike the packages,
  the site does not publish itself from `main` (B12); deploying on each release would be the
  owner's ruling to make.
- **The first setup is the owner's alone**, since each step is a GitHub setting or DNS: turning
  Pages on with GitHub Actions as its source, restricting `github-pages` to `main` with the owner as
  reviewer, verifying `komira.dev` for the organisation, setting the DNS records Pages publishes,
  and setting the custom domain with HTTPS enforced. The site's artifact carries a `CNAME` file
  naming `komira.dev`. Until Pages is on, the dry run works and the deploy job fails, changing
  nothing.

## What changes in this repository

| Path | What |
|---|---|
| `site/` | new: `home.md`, `install.tsv`, the browser script, `BUCK` with `//site:dist` |
| `tools/build/site/` | new: the generator and its Zig tests |
| `.github/workflows/site.yml` | new: the dispatch-only deploy to GitHub Pages |
| [tests/public_boundary_hosts.tsv](../../tests/public_boundary_hosts.tsv) | a `komira.dev` row, landing with the first URL that names the host (the public-boundary check refuses a URL host not listed there, and a row no URL uses) |
| [docs/tasks/](../tasks/README.md) and the form trees | unchanged: the site reads them |
| [docs/install.md](../install.md) | unchanged: it stays the authority for the Python install, and the site links to it |

## What this design leaves out

The API references, which have their own generators and committed copies
([python/site/README.md](../../python/site/README.md)), and which the site links to; the look of
the site, which is a review of the built pages; search beyond the catalogue's filter; comparison
pages; translations; and a sandbox that runs a reader's code.

## Decisions

1. **The first query is an excerpt of the tested quickstart**, with its real printed rows. A
   shorter program written for the home page would be one more file to test, and the earlier draft
   of one had output worked out by hand.
2. **The site reads the task trees and the catalogue as they are.** Their layout, words and checks
   belong to [docs/tasks/README.md](../tasks/README.md) and
   [task_examples_languages.md](task_examples_languages.md); the generator adds only what a site
   needs, so there is one source for each fact.
3. **A gap is shown as `specified`, on a short page written from its catalogue entry, with no
   code.** An assistant is asked those questions anyway, and "komira cannot do this yet" is a true
   answer. Code from another library on komira's site would be code komira does not test.
4. **A page that runs at the commit and not on the released package is shown with "needs the next
   release"**, as decision 4 of [documentation_tests.md](documentation_tests.md) took it, rather
   than hidden.
5. **The launch is Python only**, as the owner ruled: every Python example green on Linux and on
   macOS arm64, and no other form holds it back.
6. **Hosting is GitHub Pages, and every deploy waits for the owner, starting from a dry run.**
   Pages needs no cloud account; a deploy still publishes, so it is the owner's step (S3).
