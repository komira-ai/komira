# komira.dev: the Python SDK's site, with the common tasks and a generated reference

Status: designed and built in part. The generator (`//tools/build/site:generate`), the generated
reference and its docstring check (`//python/docs/reference:html`, `:docstrings`), the browser script
(`//python/site/script:site_js`), `//python/site:dist` and `.github/workflows/site.yml` exist
([python/site/README.md](../../python/site/README.md)). The owner's steps below (Pages, the verified
domain, DNS) are not done, so nothing is deployed. This document is
the site design. It replaces the open site designs komira-ai/komira#2352 and komira-ai/komira#2285,
and it uses the names of section 1 of
[task examples in SQL, Python, TypeScript and Mojo](task_examples_languages.md) (the examples
design). Facts about main name the command or file that shows them.

## The launch rule

The owner's rule for the first publish of komira.dev:

- **Python first.** The site launches with the Python SDK alone: a home page, an install page, one
  page per `works` or `partial` task of `python/docs/tasks/`, the gap tasks listed as not yet, and
  the API reference generated from the package's docstrings.
- **The other SDKs join later, as tabs on the same pages**: TypeScript, then the untyped Mojo SDK
  (`komira`) and Mojo direct (`komira_direct`, the typed Mojo surface). Each joins when its tree of
  the examples design has its examples. The first publish waits for none of them.
- **A page shows only examples that passed on Linux and on macOS.**
- **One framework** checks the pages and runs the examples: the examples framework of
  komira-ai/komira#2468 and the task tree's own checks (`//python/docs/tasks:pages` and the wheel
  tests of each example).
- **The reference is generated** by the language's own documentation tool, never written by hand.
  For Python that is Sphinx autodoc, the tool pandas, polars, NumPy and pyarrow use. Later languages
  use theirs: TypeDoc for TypeScript, `mojo doc` for Mojo.
- **Linux x86_64 and macOS arm64 only.** The install page lists those two, with CPython 3.11 to
  3.14. It says that Intel Macs are not supported, and it has no Windows or WSL2 row and no claim
  about Windows.
- **Hosting is GitHub Pages**, deployed from komira's main, with no cloud spend.

## The structure

The structure follows the owner's research on SDK and data-tool sites (its section on komira.dev)
and his draft of the site: install first, then "See it work", then the ranked tasks. Where this
design departs from the research, the departure is in [Departures](#departures-from-the-research).

### Navigation

Five items and a search box, on every page:

```text
komira    Install   Tasks   Reference   Releases   GitHub          [ Search  Ctrl K ]
```

Tasks and the reference are separate items, as the research advises (pandas and DuckDB split them).
The search box finds tasks by their question and reference entries by their name.

### The home page: `/`

```text
+--------------------------------------------------------------------------------------+
|  SQL and DataFrames over your files, from Python. No server.                         |
|                                                                                      |
|  $ pip install komira                                                       [copy]   |
|  Linux x86_64 and macOS on Apple silicon, CPython 3.11 to 3.14                       |
|  [Get started]  [Browse tasks]                                                       |
|                                                                                      |
|  See it work                                                                         |
|  How do I group by a column and sum another column?                                  |
|  +--------------------------------------------------------------------------------+  |
|  | example.py of that task, the whole file                               [copy]   |  |
|  +--------------------------------------------------------------------------------+  |
|  | expected_output.txt of that task, the whole file                               |  |
|  +--------------------------------------------------------------------------------+  |
|  Run on Linux x86_64 and macOS arm64 by the build of this page.                      |
|                                                                                      |
|  What do you want to do?                                                             |
|  the most asked tasks, in rank order, each a link to its page    [all tasks ->]      |
|                                                                                      |
|  $ pip install komira                                                       [copy]   |
+--------------------------------------------------------------------------------------+
```

- **The hero** is one sentence, the install line with its platforms, and two buttons: "Get started"
  goes to the install page and "Browse tasks" to the catalogue.
- **"See it work"** is one task's example and its exact output. `python/site/home.md` names the task
  by slug. The generator refuses a slug whose entry is not `works`, so the home page shows a tested
  program and adds no file to test.
- **"What do you want to do?"** lists the first tasks of the catalogue, most asked first.
- **The closing line** repeats the install command.

### The install page: `/install/`

Install first, then a verify step that is a real run:

1. Make a virtual environment and install: `python3 -m venv .venv`, `. .venv/bin/activate`,
   `pip install komira`.
2. Save the "See it work" program as `example.py`.
3. Run `python example.py`. It prints exactly the output shown below it, the file the build held
   it to.

After the steps comes a table of what the package needs: the two platforms, CPython 3.11 to 3.14,
glibc 2.35 and AVX2 on Linux, and macOS 11 or newer on Apple silicon. It also says that Intel Macs
are not supported. The page links [install.md](../install.md), which stays the authority for the
install. The page's text is `python/site/install.md`.

### The catalogue: `/tasks/`

```text
+--------------------------------------------------------------------------------------+
| Common tasks                                         [ filter: group by          ]   |
| Category: [all] Read  Transform  Aggregate  Clean  Join  Write  Databases  ...       |
+--------------------------------------------------------------------------------------+
|  1  How do I read a CSV file?                                  Read        works     |
|  4  How do I group by a column and sum another column?         Aggregate   works     |
| 22  How do I read a JSON file and write the records to a database?                   |
|                                                                Databases   partial   |
| ..  a gap task                                                 ...         not yet   |
+--------------------------------------------------------------------------------------+
```

The rows are the entries of `docs/tasks/catalogue.json` in rank order. A `works` or `partial` row
links to its page. A gap row is tagged **not yet** and, since a gap is a feature that is not built
(B24), is marked "specified". It has no page of code; its row links the entry's issues. The filters
are a few lines of script over the list. Without a script, the page shows the whole list.

### A task page: `/tasks/<slug>/`

```text
+--------------------------------------------------------------------------------------+
| Tasks > Aggregate                                                                    |
| # How do I group by a column and sum another column?                                 |
| One-line answer, the first paragraph of page.md                                      |
| +----------------------------------------------------------------------------------+ |
| | example.py, the whole file                                              [copy]   | |
| +----------------------------------------------------------------------------------+ |
| Output                                                                               |
| +----------------------------------------------------------------------------------+ |
| | expected_output.txt, the whole file                                              | |
| +----------------------------------------------------------------------------------+ |
| Run on Linux x86_64 and macOS arm64 by the build of this page.                       |
| Uses: Session  Session.sql  Result.to_arrow     (links into the reference)           |
| The rest of page.md: notes, what does not work yet (partial), related tasks          |
+--------------------------------------------------------------------------------------+
```

- **The page is `page.md` of the task's folder, drawn as it is**: its title is the catalogue's
  question, its first paragraph the answer, its includes of `example.py` and `expected_output.txt`
  the code and the output (the page rules of `tools/build/readme_examples/task_page.zig` hold them
  equal byte for byte), and its sections the notes and related tasks.
- **A copy button only on a whole file.** `example.py` is a complete program that makes its own
  input, so its block has one. A fence a page marks `<!-- not-tested: ... -->` is a fragment and has
  none (Google's code sample guide, cited by the research).
- **"Uses"** links each reference entry the example calls (below).
- A breadcrumb, and a table of contents when the page has more than one section.
- The URL is `/tasks/<slug>/`. It holds no rank, and a slug never changes, so re-ranking or
  rewording a task never breaks a link.

### The reference: `/reference/`

Sphinx autodoc's HTML of the package, generated from its docstrings:

- **What it documents: exactly `komira.__all__`.** One page lists every public name, and each class
  has its members. A name outside `__all__` is not public and is not shown.
- **A missing docstring fails the build.** The check `//python/docs/reference:docstrings` reads
  `komira.__all__` from the built package and refuses each name, and each public method of a public
  class, that has no docstring, naming it.
- **Sphinx runs with `-W`**: a docstring whose markup Sphinx cannot read fails the build too.
- **The names list.** The reference build writes `names.tsv`: one line per documented object, its
  qualified name and its URL in the reference. The site generator reads it for the "Uses" links.
- **"Uses"** is every reference entry the example calls. It lists `komira.<name>` where the code
  names it. It also lists a method `<Class>.<method>` where the code calls `.<method>(` and exactly
  one public class has a method of that name. A method name that more than one class has is not
  linked; it is not guessed.

### For machines

Every page is also written as `index.md` beside its `index.html`, from the same source. The HTML
head names it with `<link rel="alternate" type="text/markdown">`. `llms.txt` lists the install line
and every task in rank order with its status and the link to its `index.md`. `sitemap.xml` lists
every page.

## Built by one target

`./buck2 build //python/site:dist` writes the whole site as a directory. Its inputs:

| Input | What it gives |
|---|---|
| `docs/tasks/catalogue.json` | the catalogue, each task's rank, slug, category, question, status and issues |
| `python/docs/tasks/` | each task's `page.md`, `example.py` and `expected_output.txt` |
| `//python/docs/tasks:pages` | the pages check of the framework: the site does not build if a page breaks a page rule |
| `//python/docs/tasks:examples` and the per-Python aggregates | every example's run on Linux x86_64, on each of CPython 3.11 to 3.14 |
| `//python/docs/tasks:examples_macos_arm64` and the per-Python aggregates, through a darwin-arm64 transition | every example's run on macOS arm64 |
| `//python/docs/reference:html`, `:names`, `:docstrings` | the reference, its names list and the docstring check |
| `python/site/home.md`, `python/site/install.md` | the home page's text and "See it work" slug, and the install page |
| `//python/site:search` | the browser script (search, the filters, copy buttons) |

- **Why the example runs are inputs.** Each example's run is a build action whose output exists only
  when the program printed exactly its `expected_output.txt` (`wheel_install_test`,
  `python/install_test.bzl`). `//python/site:dist` depends on the aggregates of every run, Linux and
  macOS. So the site cannot be built unless every example it shows passed on both platforms, and
  "Run on Linux x86_64 and macOS arm64" on a page is a fact of the build, not a claim. A failing
  example fails the site's build, and the site in place stays as it was.
- **Why it lives in `python/`.** The site reads `example.py` files and depends on the Python wheel's
  tests, and `//:python_closure` allows that only in the Python surface (`python/`). When TypeScript
  joins, the site's target moves, or the Python surface gains its row; that is that slice's ruling.
- **The generator** is `//tools/build/site:generate`, a Zig program with one Zig test target per
  scenario (B7). It reads Markdown with the reader the README examples tool uses
  ([tools/build/markdown](../../tools/build/markdown/BUCK)) and writes HTML for its subset (headings,
  paragraphs, lists, tables, code blocks, code spans, emphasis and links). It refuses anything
  outside the subset, raw HTML included, with the file and line.
- **The browser script** is TypeScript with no runtime dependency. It filters the catalogue, searches
  `search.json` (the tasks' questions and the reference's names, written by the generator), and
  copies a block. Without it, every page still reads in full.
- **The pull-request check** does not build `//python/site:dist`: it is excluded from the check set
  (`EXCLUDED` in `tools/build/ci/rules.bzl`) because it needs the macOS execution platform. Each of
  its inputs is checked on its own: the Linux example aggregates, the pages check, the reference and
  docstring check, the generator's tests and the script's tests. The full build, with the macOS runs,
  happens in `.github/workflows/site.yml` after merge. It runs no new job (B9) and deploys nothing in
  the pull request.

### What the generator refuses

Each refusal is a Zig test with a negative case (T15):

- a task folder with no catalogue entry, or a `works` or `partial` entry with no folder;
- a `home.md` "See it work" slug that names no `works` entry;
- a page using Markdown outside the subset;
- a page whose `index.md` and `index.html` differ in any code block;
- a `names.tsv` line that is not a qualified name, a tab and a relative URL.

## Hosting and deploy

The site is static files on GitHub Pages: no server, no database, no cloud account.

`.github/workflows/site.yml`:

- **When it runs.** After each `pypi.yml` run on main whose promotion to PyPI succeeded, on the
  commit that run built, and by `workflow_dispatch` for a commit of main. So the site shows the
  examples of the commit whose wheel `pip install komira` gives. An example that uses a feature on
  main that PyPI does not have yet waits for the next promotion.
- **What it does.** It builds `//python/site:dist` on the farm, which builds every example's Linux
  and macOS run of that commit, and uploads the directory as the Pages artifact. The `deploy` job
  publishes it in the environment `github-pages`. Every step is one named command or target (B4), on
  a hosted runner, with every action pinned by commit SHA and `permissions: {}` at the top (B10); the
  deploy job alone gets `pages: write` and `id-token: write`.
- **The custom domain.** The artifact holds `CNAME` with the one line `komira.dev`, which tells Pages
  the domain.

### The steps held for the owner

Each touches GitHub's settings or DNS, so each is the owner's own:

1. **Pages on.** In the repository's settings, Pages takes its source from GitHub Actions, and the
   environment `github-pages` deploys from main only.
2. **The domain verified.** In the organisation's Pages settings, add `komira.dev` as a verified
   domain. GitHub gives a TXT record to set (step 3).
3. **DNS at the registrar.** komira.dev's name servers are the registrar's (`dig +short komira.dev
   NS`), and its apex points at a parking address today (`dig +short komira.dev A`). The records to
   set are GitHub Pages' published ones, in the pull request that builds the site.
4. **The custom domain.** In the repository's Pages settings, set `komira.dev` and, once the
   certificate is issued, "Enforce HTTPS". Every `.dev` name is on the HSTS preload list, so the
   site is served over HTTPS only.

Until step 1, the deploy job fails and changes nothing. The `komira.dev` row of
[tests/public_boundary_hosts.tsv](../../tests/public_boundary_hosts.tsv) lands with the first URL
in the repository that names the host.

## The measures

The research names five measures for komira.dev:

1. how often `pip install komira` is copied, by where on the page;
2. the share of installers who run the "See it work" program, and the time from the first page view
   to that run;
3. task-page reach: views per visitor, the entry point, and the share of visits that reach a task;
4. copies per code block against views, beside the failures reported per example;
5. searches with no result, or followed by leaving, and the top queries that name a task with no
   page.

GitHub Pages keeps no logs and runs no code, so each measure needs an analytics service whose page
script the site loads. Choosing one is the owner's (it decides what readers' data leaves the page,
and no address of one may be committed, S1). The launch build sends nothing. The browser script
keeps its copy, search and filter handlers in one place, so a later change can add the events
without moving them.

## The first publish

**What it needs**, each a step of the build pull request or of the owner:

1. The site build: `//python/site:dist`, the generator, the reference and its docstring check, the
   browser script, `site.yml`.
2. Every example of `python/docs/tasks/` passing on Linux and macOS at a commit PyPI promoted.
3. The owner's steps above.

**What it does not wait for**: SQL, TypeScript, Mojo and Mojo direct tabs; the framework's
`[fill]` for package READMEs; a site per release; a benchmark section; analytics.

## How the other languages join

Each joins by its slice of the examples design, as a tab on the same task pages:

- A tab is drawn for a form whose catalogue record (`forms`, from slice 1 of the examples design) is
  `works` or `partial`. A `no-tab` record draws none.
- The language switch is one choice for the whole site, kept in the URL and in browser storage.
- Its reference is generated by its own tool: TypeDoc for TypeScript, `mojo doc` for Mojo. It sits
  under `/reference/<language>/`, and the Python reference stays at `/reference/`.
- Its examples' Linux and macOS runs become inputs of the site's build, as Python's are.
- SQL joins as a tab with slice 2 of the examples design (the SQL tree and its runs). Until then,
  the Python example of a task shows its SQL, since most of them hold SQL text.

## Departures from the research

- **No SQL tab on the hero or on a task page at launch.** The research shows the same query as
  Python and SQL. The owner's launch is the Python SDK alone, and a SQL tab needs the SQL tree the
  examples design has not built. The Python examples hold their SQL text, so a reader still sees it.
- **No "SQL equivalent" section on a task page** for the same reason. It comes as the SQL tab.
- **No performance section.** The research allows one only with reproducible numbers and a method;
  none is published yet.
- **No "proof" section** (stars, downloads, users). The research says to show only what is real, and
  nothing is measured yet.
- **No blog in the navigation**, since none exists. Releases takes its place, from
  [python/CHANGELOG.md](../../python/CHANGELOG.md).
- **The measures are defined, not collected** at launch: collecting them needs an analytics service
  that only the owner can choose.
- **The install block's verify step is the "See it work" program**, not a separate five-line
  script. A separate script would be one more file to test, and the task's program already is.

## Decisions

1. **This document replaces komira-ai/komira#2352 and #2285.** It is at the path #2352 uses; the
   two pull requests can be closed once it lands.
2. **The site builds only when every example passed on Linux and macOS**, because the runs are
   inputs of its build. Filtering out failed examples would need a second record of which passed;
   the build already is that record.
3. **The deploy follows PyPI's promotion**, so a page never shows an example that the wheel
   `pip install komira` gives cannot run.
4. **The site's target is in `python/`**, the one place `//:python_closure` allows a target that
   reads `example.py` and depends on the wheel's tests.
5. **"Uses" links only what it can name exactly**: `komira.<name>`, and a method that exactly one
   public class has.
6. **The verify step of the install page is the "See it work" program**, so the install page adds
   no program to test.
7. **No analytics at launch.** The measures need a service the owner chooses.
