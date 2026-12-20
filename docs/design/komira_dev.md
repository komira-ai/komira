# komira.dev: the Python SDK's site, with its examples, a performance comparison and a generated reference

Status: design. This document is the site design. It replaces the open site designs
komira-ai/komira#2352 and komira-ai/komira#2285, and it uses the names of section 1 of
[task examples in SQL, Python, TypeScript and Mojo](task_examples_languages.md) (the examples
design). Facts about main name the command or file that shows them.

**Where the site lives.** The site's source, its build and its deploy are not in this repository:
they are checked in to a private repository of the project, and nothing is published until the owner
has reviewed the site. This document fixes, for komira, the launch rule, the tabs and what each page
shows, and it names the inputs komira gives the site's build: the catalogue, the task trees, every
example's run on Linux and on macOS, and the package's docstrings. It names no target, workflow or
file of the site's own build.

## The launch rule

The owner's rule for komira.dev:

- **Python only at launch.** The site launches with the Python SDK alone, once every example of
  `python/docs/tasks/` passes on Linux and on macOS. It has a landing page, an install page, an
  examples page, one page per `works` or `partial` task, the gap tasks listed as catalogue gaps, a
  performance comparison, and the API reference generated from the package's docstrings.
- **Then the other SDKs, in this order, each after the launch**: TypeScript; then the untyped Mojo
  SDK (`komira`) and the typed one, Mojo direct (`komira_direct`). They are not launch tabs. Each
  joins when its tree of the examples design has its examples, and the launch waits for none of
  them.
- **A page shows only examples that passed on Linux and on macOS.**
- **One framework** checks the pages and runs the examples: the examples framework of
  komira-ai/komira#2468 and the task tree's own checks (`//python/docs/tasks:pages` and the wheel
  tests of each example).
- **The reference is generated** by the language's own documentation tool, never written by hand.
  For Python that is Sphinx autodoc, the tool pandas, polars, NumPy and pyarrow use. Later languages
  use theirs: TypeDoc for TypeScript, `mojo doc` for Mojo.
- **No Windows.** The site lists Linux x86_64 and macOS arm64 only, with CPython 3.11 to 3.14. It
  says that Intel Macs are not supported, and it has no Windows or WSL2 row and no claim about
  Windows.
- **Hosting is GitHub Pages**, deployed from komira's main, with no cloud spend.

## The structure

The structure follows the owner's research on SDK and data-tool sites (its section on komira.dev)
and his draft of the site: install first, then "See it work", then the examples. Where this design
departs from the research, the departure is in [Departures](#departures-from-the-research).

### Navigation

Five items and a search box, on every page:

```text
komira    Install   Examples   Performance   Reference   GitHub        [ Search  Ctrl K ]
```

The examples and the reference are separate items, as the research advises (pandas and DuckDB
split them). The search box finds examples by their question and reference entries by their name.
The release notes, from [python/CHANGELOG.md](../../python/CHANGELOG.md), are linked from the
install page and the footer.

### The landing page: `/`

```text
+--------------------------------------------------------------------------------------+
|  DataFrames over your files, from Python. No server.                                 |
|                                                                                      |
|  +-- Install ---------------------------------------------------------------------+  |
|  | $ pip install komira                                                  [copy]   |  |
|  | Linux x86_64 and macOS on Apple silicon, CPython 3.11 to 3.14                  |  |
|  +--------------------------------------------------------------------------------+  |
|  [Get started]  [Browse examples]                                                    |
|                                                                                      |
|  See it work: group by a column and sum another                                      |
|  [pandas] [polars]                                                                   |
|  +--------------------------------------------------------------------------------+  |
|  | the chosen tab's program, the whole file                              [copy]   |  |
|  +--------------------------------------------------------------------------------+  |
|  | what it prints, the whole file                                                 |  |
|  +--------------------------------------------------------------------------------+  |
|  Run on Linux x86_64 and macOS arm64 by the build of this page.                      |
|                                                                                      |
|  Performance: pandas, polars and komira on the same tasks       [the method ->]      |
|  a text table of the last recorded run                                               |
|                                                                                      |
|  What do you want to do?                                                             |
|  the most asked examples, in rank order, each a link to its page [all examples ->]   |
|                                                                                      |
|  $ pip install komira                                                       [copy]   |
+--------------------------------------------------------------------------------------+
```

- **The install box is Python only**: `pip install komira` inside it, with the platforms under it.
  It has no tab for another language and no "coming soon".
- **The hero** is one sentence, the install box, and two buttons: "Get started" goes to the install
  page and "Browse examples" to the examples page.
- **"See it work"** is one task written two ways, each a tab: the pandas-shaped `komira` API and
  the polars-shaped `komira.pl`. Each tab is a whole program with its exact output, from one folder
  per syntax (`pandas`, `polars`) kept with the site's source, each folder holding `example.py` and
  `expected_output.txt` as a task folder does. The two are run like task examples, on Linux and on
  macOS, and their runs are inputs of the site's build. The generator refuses the folders unless
  both exist. The tab chosen is kept in the URL and in browser storage; without a script, the two
  programs are shown one after another.
- **"Performance"** shows the comparison table of [the performance page](#the-performance-page-performance)
  and links to it.
- **"What do you want to do?"** lists the first examples of the catalogue, most asked first.
- **The closing line** repeats the install command.

### The install page: `/install/`

Install first, then a verify step that is a real run:

1. Make a virtual environment and install: `python3 -m venv .venv`, `. .venv/bin/activate`,
   `pip install komira`.
2. Save the pandas program of "See it work" as `example.py`.
3. Run `python example.py`. It prints exactly the output shown below it, the file the build held
   it to.

After the steps comes a table of what the package needs: the two platforms, CPython 3.11 to 3.14,
glibc 2.35 and AVX2 on Linux, and macOS 11 or newer on Apple silicon. It also says that Intel Macs
are not supported. The page links [install.md](../install.md), which stays the authority for the
install, and the release notes.

### The examples page: `/examples/`

```text
+--------------------------------------------------------------------------------------+
| Examples                                         [ Search examples: group by     ]   |
| Category: [all] Read  Transform  Aggregate  Clean  Join  Write  Databases  ...       |
+--------------------------------------------------------------------------------------+
|  4  How do I group by a column and sum another column?          Aggregate   works    |
|     +------------------------------------------------------------------------+       |
|     | the first lines of example.py                                          |       |
|     | the first lines of what it prints                                      |       |
|     +------------------------------------------------------------------------+       |
|     [open the example ->]                                                            |
| 22  How do I read a JSON file and write the records to a database? Databases partial |
|     ... its preview ...                                                              |
| ..  a gap task                                                  ...         gap      |
+--------------------------------------------------------------------------------------+
```

- **Every entry of `docs/tasks/catalogue.json`, in rank order.** A `works` or `partial` entry shows
  a **preview**: the first lines of its `example.py` and of its `expected_output.txt`, cut at a line
  boundary and marked as cut, with no copy button (a cut block is not a whole file). The preview
  links to the example's page.
- A gap entry is listed as a plain catalogue gap, tagged "specified" (B24: a feature that is not
  built). It has no page of code; its row links the entry's issues.
- **Search** filters the entries by the words of the question and of the example's code, as the
  reader types. The category chips filter by category. Without a script, the page shows every
  entry and its preview.
- **The URL** of an example is `/examples/<slug>/`. It holds no rank, and a slug never changes, so
  re-ranking or rewording a task never breaks a link.

### An example's page: `/examples/<slug>/`

```text
+--------------------------------------------------------------------------------------+
| Examples > Aggregate                                                                 |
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
| Uses: read_csv  DataFrame.groupby  DataFrame.materialize (links into the reference)  |
| The rest of page.md: notes, what does not work yet (partial), related examples       |
+--------------------------------------------------------------------------------------+
```

- **The page is `page.md` of the task's folder, drawn as it is**: its title is the catalogue's
  question, its first paragraph the answer, its includes of `example.py` and `expected_output.txt`
  the code and the output (the page rules of `tools/build/readme_examples/task_page.zig` hold them
  equal byte for byte), and its sections the notes and related examples.
- **A copy button only on a whole file.** `example.py` is a complete program that makes its own
  input, so its block has one. A fence a page marks `<!-- not-tested: ... -->` is a fragment and has
  none (Google's code sample guide, cited by the research).
- **"Uses"** links each reference entry the example calls (below).
- A breadcrumb, and a table of contents when the page has more than one section.

### The performance page: `/performance/`

pandas, polars and komira on the same tasks, as the research allows a performance section: only with
reproducible numbers, a text table, the hardware, the versions, the date, the method and a command to
run it again.

- **The tasks** are common examples a reader has just seen: read a CSV file, filter rows, group by and
  sum, join two tables on a key, and write Parquet. Each is written three times, in pandas, in
  polars and in komira, over the same input.
- **The input is made by the benchmark**: a deterministic generator writes it at a stated size, so
  nothing is downloaded and every run reads the same bytes.
- **The benchmark is a program, not a test**, kept with the site's source and run on request,
  never in a pull request's check (B9). It installs a built komira wheel and pinned pandas and
  polars into one empty environment, checks that the three answers of each task are equal, and
  then times each task a fixed number of times. It writes `results.tsv`: one row per task and
  library, with the median and the spread of the times, and a header that records the run's CPU
  model, core count, memory, operating system, CPython and each library's version, the input size
  and the date.
- **The page shows a recorded run**, `results.tsv`, as a text table, with the header's hardware and
  versions, the method above, the program's source, and the command that runs it again. The file is
  a measurement record kept with the site's source, not a build output: a build never writes it,
  and a change that records a new run says where it ran.
- **An answer that differs fails the run** and writes no results: a speed is shown only for tasks
  whose three answers are the same.
- **No claim beyond the table.** The page says "faster" only where the table shows it, names the
  tasks where komira is slower as plainly as those where it is faster, and calls pandas and polars
  by their names; both are open source.
- **Until a run is committed, the page and the landing section say so** and show no numbers. The
  generator refuses a `results.tsv` whose header lacks any of the fields above.

### The reference: `/reference/`

Sphinx autodoc's HTML of the package, generated from its docstrings when the site is built; it is never
checked in:

- **What it documents: exactly `komira.__all__`.** One page lists every public name, and each class
  has its members. A name outside `__all__` is not public and is not shown.
- **A missing docstring fails the build.** The site's docstring check reads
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
and every example in rank order with its status and the link to its `index.md`. `sitemap.xml` lists
every page.

[komira.dev for machines](komira_dev_for_machines.md) refines this section: the files, how they are
built from the task pages, and what is known to make assistants and coding agents read them.

## What the site's build takes from komira

The site's build lives with its source, outside this repository. What it takes from komira, and the
rule each input holds it to:

| Input from komira | What it gives |
|---|---|
| `docs/tasks/catalogue.json` | the catalogue, each task's rank, slug, category, question, status, issues and per-form records |
| `python/docs/tasks/` | each task's `page.md`, `example.py` and `expected_output.txt` |
| `//python/docs/tasks:pages` | the pages check of the framework: the site does not build if a page breaks a page rule |
| `//python/docs/tasks:examples` and the per-Python aggregates | every example's run on Linux x86_64, on each of CPython 3.11 to 3.14 |
| `//python/docs/tasks:examples_macos_arm64` and the per-Python aggregates | every example's run on macOS arm64 |
| the package `python/komira/` and its docstrings | the reference, generated by Sphinx autodoc when the site is built; it is not checked in |

- **The example runs are inputs of the site's build.** Each example's run is a build action whose
  output exists only when the program printed exactly its `expected_output.txt`
  (`wheel_install_test`, `python/install_test.bzl`). The site's build depends on the runs of every
  example, Linux and macOS, so the site cannot be built unless every example passed on both
  platforms, which is the launch rule's condition, and "Run on Linux x86_64 and macOS arm64" on a
  page is a fact of the build, not a claim. A failing example fails the site's build.
- **A tab only for an example that passed.** A language has a tab on a task exactly when its catalogue
  record for the task is `works` or `partial` and its example's runs are inputs that passed. A task
  a language does not show has no tab in it and no "not yet" tag.
- **The reference is generated at build time** from `komira.__all__` and its docstrings. A missing
  docstring, or one whose markup Sphinx refuses, fails the site's build.
- **The generator** reads Markdown in the subset of the README examples tool's reader
  ([tools/build/markdown](../../tools/build/markdown/BUCK)) and writes HTML for it (headings,
  paragraphs, lists, tables, code blocks, code spans, emphasis and links). It refuses anything
  outside the subset, raw HTML included, with the file and line.
- **The browser script** has no runtime dependency. It switches the "See it work" tabs, filters and
  searches the examples page, searches the examples' questions and the reference's names, and
  copies a block. Without it, every page still reads in full.
- **komira's pull-request check** runs each komira input on its own (the pages check and the Linux runs;
  the macOS runs are after the merge). Nothing in this repository builds or deploys the site.

### What the generator refuses

Each refusal is a Zig test with a negative case (T15):

- a task folder with no catalogue entry, or a `works` or `partial` entry with no folder;
- a "See it work" folder that is missing, or that lacks its `example.py` or `expected_output.txt`;
- a `results.tsv` whose header lacks a field the performance page names, or whose rows are not one
  per task and library;
- a page using Markdown outside the subset;
- a page whose `index.md` and `index.html` differ in any code block;
- a `names.tsv` line that is not a qualified name, a tab and a relative URL.

## Hosting and deploy

The site is static files on GitHub Pages: no server, no database, no cloud account. Its deploy
workflow lives with the site's source, and it is held: nothing is published until the owner has
reviewed the site and taken the steps below.

The deploy, once he turns it on:

- **When it runs.** After each `pypi.yml` run on main whose promotion to PyPI succeeded, on the
  commit that run built, and by `workflow_dispatch` for a commit of main. So the site shows the
  examples of the commit whose wheel `pip install komira` gives. An example that uses a feature on
  main that PyPI does not have yet waits for the next promotion.
- **What it does.** It builds the site on the farm, which builds every example's Linux
  and macOS run of that commit, and uploads the directory as the Pages artifact. The `deploy` job
  publishes it in the environment `github-pages`. Every step is one named command or target (B4), on
  a hosted runner, with every action pinned by commit SHA and `permissions: {}` at the top (B10); the
  deploy job alone gets `pages: write` and `id-token: write`.
- **The first publish** is the first deploy whose build passed, so it comes once every example
  passes on Linux and on macOS, as the launch rule says.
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
3. example-page reach: views per visitor, the entry point, and the share of visits that reach an
   example;
4. copies per code block against views, beside the failures reported per example;
5. searches with no result, or followed by leaving, and the top queries that name a task with no
   page.

GitHub Pages keeps no logs and runs no code, so each measure needs an analytics service whose page
script the site loads. Choosing one is the owner's (it decides what readers' data leaves the page,
and no address of one may be committed, S1). The launch build sends nothing. The browser script
keeps its copy, search, tab and filter handlers in one place, so a later change can add the events
without moving them.

## The first publish

**What it needs**, each a step of the build pull request or of the owner:

1. The site's build, with its source: the generator, the reference and its docstring check, the
   two "See it work" programs, the performance benchmark and its first recorded run, the browser
   script and the deploy workflow.
2. Every example of `python/docs/tasks/` passing on Linux and macOS at a commit PyPI promoted.
3. The owner's review of the site, and his steps above.

**What it does not wait for**: TypeScript, Mojo and Mojo direct; the framework's `[fill]` for
package READMEs; a site per release; analytics.

## How the other languages join

After the launch, TypeScript first, then the untyped Mojo SDK and Mojo direct, each by its slice of
the examples design, as a tab on the same example pages:

- A tab is drawn for a form whose catalogue record (`forms`, from slice 1 of the examples design) is
  `works` or `partial` and whose example passed. A task the form does not show has no tab in it and
  no "not yet" tag.
- The language switch is one choice for the whole site, kept in the URL and in browser storage.
- The install box gains that language's install line when its package is published.
- Its reference is generated by its own tool: TypeDoc for TypeScript, `mojo doc` for Mojo. It sits
  under `/reference/<language>/`, and the Python reference stays at `/reference/`.
- Its examples' Linux and macOS runs become inputs of the site's build, as Python's are.
- SQL is left out of the site until the separate SQL process exists; its surface is that process's
  design.

## Departures from the research

- **"See it work" has two syntax tabs, pandas and polars, of one SDK**, where the research shows
  Python and SQL tabs. SQL is left out of the site until the separate SQL process exists, and each
  tab is a whole tested program.
- **The install box has no language tabs.** The research reserves a place for TypeScript and Mojo
  tabs on the hero code window; the owner's rule keeps the install box Python only until a later
  language joins.
- **No "SQL equivalent" section on an example's page**, for the same reason.
- **No "proof" section** (stars, downloads, users). The research says to show only what is real, and
  nothing is measured yet.
- **No blog in the navigation**, since none exists; the release notes are linked from the install
  page and the footer, and Performance takes the navigation slot.
- **The measures are defined, not collected** at launch: collecting them needs an analytics service
  that only the owner can choose.
- **The install block's verify step is the pandas program of "See it work"**, not a separate five-line
  script. A separate script would be one more file to test.

## Decisions

1. **This document replaces komira-ai/komira#2352 and #2285.** It is at the path #2352 uses; the
   two pull requests can be closed once it lands.
2. **The site builds only when every example passed on Linux and macOS**, because the runs are
   inputs of its build. So the launch rule's condition is the build's, and the first publish is the
   first deploy that builds.
3. **The deploy follows PyPI's promotion**, so a page never shows an example that the wheel
   `pip install komira` gives cannot run.
4. **The site's source, build and deploy live outside this repository**, checked in to a private
   repository of the project and not published until the owner has reviewed the site, as he ruled.
   This repository keeps what the site reads from komira, and the rule for the launch and the tabs.
5. **"See it work" is two programs of its own**, one folder per syntax, run like the
   task examples. Splitting one task's `example.py` into tabs would need markers in a task file and a
   rule for which output lines belong to which part.
6. **The examples live at `/examples/<slug>/`**, the name the owner's rule uses. Nothing is published
   yet, so no URL changes.
7. **The performance numbers are a recorded run, not a build output.** A timing measured in a build
   action would change with the worker that ran it; the recorded `results.tsv` is a measurement
   record of the machine it ran on, and the program checks the three answers are equal before it
   times them.
8. **"Uses" links only what it can name exactly**: `komira.<name>`, and a method that exactly one
   public class has.
9. **No analytics at launch.** The measures need a service the owner chooses.
