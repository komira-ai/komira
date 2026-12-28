# komira.dev for machines: what AI assistants and coding agents read

Status: the files are built (`//python/docs/tasks:llms`, `//docs/llm_answers:check`, the tool
`//tools/build/llms:tool`); they are published with the site, whose build lands with the site
design, docs/design/komira_dev.md (komira-ai/komira#2543). The steps that need the
owner's accounts are [held](#the-steps-held-for-the-owner). This document refines that design's
section "For machines" and uses its names.

## The goal

People ask an AI assistant how to do a data task. The goal is that the answer points at komira's
tested examples, and that the komira code in the answer runs. komira's examples are already
written for this: each task of [the catalogue](../tasks/README.md) has one complete program that
the build runs and whose output it holds byte for byte. This design is about getting those programs
in front of three readers:

- **answer engines** that search the web while answering (ChatGPT search, Perplexity, Gemini,
  Claude with web search);
- **coding agents** that fetch a page or call a documentation tool (Claude Code, Cursor, Codex,
  Copilot);
- **models answering from memory**, which know only what was published before their training data
  was cut.

## What is known to work

Sources were read on the day this was written; each claim below is marked **measured** (the source
counts something and says how) or **claimed** (a vendor's or an expert's statement, or a
measurement whose method is not published). The sources are named without their dates; each
link carries it.

| Claim | Kind | Source |
|---|---|---|
| The llms.txt format is a Markdown file at the site's root: an H1 with the name (the one required part), a `>` summary, then H2 sections that are lists of `[name](url): notes`. A page's Markdown copy sits at the page's URL with `.md` added, or `index.md` (or `index.html.md`) for a URL that ends in `/`. The current text has no `Optional` section and does not define llms-full.txt. | spec | [llmstxt.org](https://llmstxt.org/) |
| Of about 38,000 sites with an llms.txt, over one month, 97% saw no request for it at all; 19.5% of the requests that did come were from AI bots. | measured (by one vendor, over its own customers' logs) | [Ahrefs](https://ahrefs.com/blog/llmstxt-study/) |
| One site's logs over two weeks: 147,180 requests from 18 AI crawler families, 723 robots.txt fetches, no llms.txt fetch from an AI crawler. | measured (one site) | [saaslinks](https://saaslinks.net/blog/llms-txt-server-log-study) |
| Over 39 sites, user agents naming AI fetchers asked for llms.txt 100 times; in the subset whose bots were verified, none of those requests was from GPTBot, OAI-SearchBot, ClaudeBot or Claude-User. | measured | [Arrivl](https://arrivl.ai/blog/does-anything-fetch-your-llms-txt) |
| Google's search relations team says llms.txt cannot be used to tell sites apart, and may help an automated system that is already on the site. | claimed | [Search Engine Journal](https://www.searchenginejournal.com/googles-mueller-says-llms-txt-cant-help-llms-differentiate-sites/579304/) |
| The crawlers of OpenAI, Anthropic and Perplexity fetch JavaScript files but do not run them; Google's and Apple's do. | measured (Vercel's network logs) | [Vercel](https://vercel.com/blog/the-rise-of-the-ai-crawler) |
| Of seven coding agents whose request headers were recorded, three (Claude Code, Cursor, OpenCode) ask for Markdown with `Accept: text/markdown`; the others do not. One page served as Markdown was about 380 times smaller than its HTML. | measured (headers of one request per agent; one page) | [Checkly](https://www.checklyhq.com/blog/state-of-ai-agent-content-negotation/) |
| Converting HTML to Markdown at the edge cut one page's tokens by 80%. | claimed (one example, no method) | [Cloudflare](https://blog.cloudflare.com/markdown-for-agents/) |
| Google's AI features need no special markup or AI-specific file; normal indexing applies. | spec (vendor documentation) | [Google Search Central](https://developers.google.com/search/docs/appearance/ai-features) |
| Pages that added schema.org JSON-LD gained no significant share of citations in Google's AI Mode or ChatGPT against matched pages that did not, and lost a little in AI Overviews. The pages studied were already cited 100 times or more. | measured (one vendor, observational, matched controls) | [Ahrefs](https://ahrefs.com/blog/schema-ai-citations/) |
| Google stopped showing HowTo rich results and limited FAQ rich results to government and health sites. | spec | [Google Search Central blog](https://developers.google.com/search/blog) |
| OAI-SearchBot is the crawler whose access decides whether a site can appear in ChatGPT search; GPTBot (training) is separate. | spec | [OpenAI's crawlers](https://developers.openai.com/api/docs/bots.md) |
| On a benchmark of simulated generative-engine answers, adding quotations, statistics and cited sources to a page raised its share of the answer by up to 40%; keyword stuffing did not. | measured (simulated engine; not tested against retrieval) | [Aggarwal et al., KDD](https://arxiv.org/abs/2311.09735) |
| Models used an API update they had not been trained on in 74.64% of answers, and that code ran in 42.55% of those; with the documentation in the prompt, 92.87% and 66.36%. Mostly small open models. | measured | [arXiv 2604.09515](https://arxiv.org/abs/2604.09515) |
| Code-generating models named packages that do not exist about 19.7% of the time; of 500 prompts that produced a made-up name, each asked ten times, 43% of the names came back in all ten runs and 39% in none. | measured (576,000 samples from 16 models) | [Spracklen et al., USENIX Security](https://arxiv.org/abs/2406.10279) |
| Context7 indexes a public repository's English docs (Markdown, MDX, reStructuredText, HTML) once its library is submitted, and reads a `context7.json` at the repository's root that names the folders to index and rules for agents; agents query it through its MCP server's `resolve-library-id` and `query-docs` tools. | spec (vendor documentation) | [Context7](https://context7.com/docs/adding-libraries) |
| An MCP server runs as a subprocess over stdin and stdout, or answers JSON-RPC over HTTP POST (Streamable HTTP). A static host can do neither. | spec | [Model Context Protocol](https://modelcontextprotocol.io/), the specification's Transports section |

What this says, and what it does not:

- **Nothing shows llms.txt making an assistant cite a site.** It is cheap, and an agent already on
  the site can use it, so komira.dev publishes it; it is not a lever and the site does not say it
  is.
- **The plain page is what every reader gets.** The best-supported step is a page whose text,
  code and output are in its HTML without JavaScript, at a stable URL in the sitemap.
- **A Markdown copy at a visible URL reaches the agents that do not negotiate**, and costs a
  fraction of the HTML's tokens.
- **Structured data is not shown to help**, and the rich results it once fed are gone.
- **Models do not know a new library**, and even with the documentation in front of them much of
  their code does not run. So the measure is not only "is komira named" but "does its code run".
- **Answers vary from run to run**, so one answer per question measures little.

No study was found of how answer engines cite developer documentation in particular, nor one that
compares answers with search on and off. Both are what komira's own record measures.

## The machine-readable site

`./buck2 build //python/docs/tasks:llms` writes a directory of files at their paths from the
site's root. The site's build copies it into the site. Every file comes from the same sources as
the HTML pages: the catalogue and each task's `page.md`, `example.py` and `expected_output.txt`.

| Path | What it is |
|---|---|
| `/llms.txt` | the head ([python/docs/tasks/llms_head.md](../../python/docs/tasks/llms_head.md): what komira is, the install line and its platforms, the start links), then `## Tasks`, one item per task page in rank order (its question, the link to its Markdown copy, its one-line answer, and for a partial task that part of it works), then `## Not yet`, each task with no Python page, tagged specified and linking its first issue when it has one |
| `/llms-full.txt` | the head, then every task page in rank order: its question, its URL, its program and its exact output, its notes |
| `/tasks/<slug>/index.md` | the Markdown copy of the task page `/tasks/<slug>/` |
| `/tasks/<slug>/<file>` | each file of the task's directory its page links (`example.py`, `expected_output.txt`), byte for byte |
| `/sitemap.xml` | the home, install, catalogue and reference pages, and every task page |
| `/robots.txt` | every crawler allowed, and the sitemap |

- **One canonical URL per task: `/tasks/<slug>/`.** A slug never changes, and the rank is not in
  it. Links between pages, and the sitemap, use that URL. Each HTML page names itself with
  `<link rel="canonical">` and its copy with `<link rel="alternate" type="text/markdown"
  href="index.md">` (the site's generator writes the head).
- **The copy is the page.** It is `page.md` with each fence whose info string says `ignore (...)`
  given the visible line "Not run by komira's tests: ...", and each link to another task page made
  its canonical URL. A page links its files
  ([docs/tasks/README.md](../tasks/README.md#a-page-that-links-its-files)), so each such link is
  made the file's URL, `/tasks/<slug>/<file>`, and the file itself is put in a fence after the block
  that links it, so the copy holds the program and its output. The tool refuses anything else it would have to guess about: another HTML comment, a
  reference definition, a relative link that is neither a task page at its rank nor a file of the
  page's own directory.
- **The copies sit at `index.md`**, which the llms.txt format allows for a URL that ends in `/`, and
  which the site design already names.
- **No content negotiation.** A static host serves a file for a path and cannot answer
  `Accept: text/markdown` with another body. The copy's own URL reaches every agent, including the
  three that negotiate.
- **No page needs JavaScript.** The site design's pages read in full without the browser script;
  the script only filters, searches and copies.
- **robots.txt allows every crawler**, the training ones included: a model that has read the
  examples is one more reader that knows komira.
- **What llms.txt says is tested.** "Each task page below opens with a complete program that
  komira's tests run, and the exact output they hold it to" is a fact of the build: the target's
  inputs are the pages check and the aggregate of every example's run (`:pages`, `:examples`), so
  the files are not written unless both passed. A fragment a page marks not tested is labelled so
  in the copy, and the head says so. The gap
  tasks are listed as not in komira yet, so an assistant reading the file is told what not to
  answer with komira.

## The pages, led by examples

The task pages are already what the goal asks for: each is titled with the question
("How do I read a CSV file?"), opens with a one-line answer, then the whole program and the exact
output it prints, then notes and related tasks; the pages check holds the program and the output
to the tested files. What this design adds and does not add:

- **The variants are in the one tested program.** An `example.py` shows the task through the
  pandas-shaped frame and the polars-shaped `komira.pl`, one labelled part after another, and the
  whole file is what the build runs. Cutting it into separate fragments would show code that no
  test runs alone.
- **The SQL surface is not part of this design**: it belongs to the separate SQL process design.
- **The files follow the task pages.** llms.txt, llms-full.txt and the copies are made from the
  task pages as they are, so they hold SQL exactly when a page does; a SQL-free llms-full.txt needs
  SQL-free task pages, which are the task pages' own change.
- **No JSON-LD.** The one controlled measurement found no gain and the HowTo and FAQ results are
  retired. When a measurement shows a gain for a kind of markup, it can be added from the same
  sources.

## Agents that use tools

- **No MCP server of komira's own.** The site is static files on a static host, which can host
  neither transport, and a server users install would be a second program to release and test
  besides the package, for a reader that Context7 already serves.
- **Context7 is the documented equivalent.** It is an MCP server that coding agents install once
  and that answers "how do I X with library Y" from the library's docs. Its index of komira is built
  from this repository, as [context7.json](../../context7.json) at the root says: the folders
  `docs/tasks` and `python/docs` (the task pages, which hold the programs and outputs, and the
  DataFrame pages), and three rules for agents, each a fact the build holds: use the task pages'
  programs, do not write komira code for a task with no Python page, and the install line. Listing komira needs a
  submission by the repository's owner (held step 1).
- **A skill** for agents that install one: [skills/komira/skill.md](../../skills/komira/skill.md),
  written by hand, says what komira is, how a task runs in Python, and links the programs of the
  task pages by their URLs in the repository. buildrules' docs tools make from it the bundle an agent
  installs (`SKILL.md` and its tarball), which the skill's site carries under `skills/`; nothing
  publishes it yet. Every link of the text is checked to name a file of a tested task example,
  whose run must pass first; the check sits in python/docs/tasks, beside those runs, because only
  the Python surface may depend on them (`//:python_closure`).
- **The generated reference** joins the agents' sources when the site's build writes it: the
  site's llms.txt links it, and context7.json gains its folder if it is committed as Markdown.
- **Readers that need no listing.** Services that serve any public GitHub repository or llms.txt
  to agents over MCP (GitMCP, DeepWiki) read the same files. They are vendor services, named here
  and not tested by komira, and the site makes no claim about them.

## Measuring it

[docs/llm_answers/](../llm_answers/README.md) holds the record:

- **The questions.** Twenty, fixed, each a task with a tested program: chosen as the first twenty
  of the catalogue in rank order with a Python page. Each is asked in two wordings, `open` (as people ask
  it, "How do I read a CSV file in Python?", which measures whether komira is named) and `named`
  ("... with the komira Python package?", which measures whether the code the assistant gives
  runs). One wording would measure one of the two.
- **The assistants**: ChatGPT, Claude, Gemini and Perplexity, with web search on, and off where the
  product allows it. Each prompt is asked three times in new conversations, since the same prompt
  gives different answers.
- **The record** is one tab-separated row per answer: the question and wording, the assistant and
  model, search, the run, whether komira is named, whether the site is linked, and what the answer's
  komira program did when run against the released package (it ran and did the task, printed
  something else, or failed with which error). `//docs/llm_answers:check` refuses a row that breaks
  the format and writes the summary: per round, per assistant, model, search and wording, the
  answers, how many name komira, link the site, hold komira code, and hold code that runs.
- **When**: once before launch, then in the first week of each month. Each round is a file
  `rounds/<YYYY-MM-DD>.tsv`, committed, so the record is the history.
- **Who**: the owner, since a round uses accounts with each assistant and possibly paid API calls
  (held step 2). Nothing in the build or in CI asks an assistant anything.

## Built by

| Target | What it does |
|---|---|
| `//tools/build/llms:tool` | the Zig tool: `site-text` writes the files above ([site_text.zig](../../tools/build/llms/site_text.zig)), `answers-check` checks the record ([answers.zig](../../tools/build/llms/answers.zig)); built behind its unit tests, `:llms_unit` |
| `//python/docs/tasks:llms` | `site-text` over [the catalogue](../tasks/catalogue.json) and the Python task pages, after `:pages` and `:examples` |
| `//python/docs/tasks:skill_examples_link_existing_tested_files` | every link of the skill's text names a file of a task example whose run passed, and each example it lists is linked ([tools/build/skill_links](../../tools/build/skill_links/README.md)) |
| `//skills/komira:docs` | the skill's site, with the bundle of `:docs_skill` under `skills/` |
| `//docs/llm_answers:check` | `answers-check` over the questions and every round |

The rules of `//python/docs/tasks:llms` and `//docs/llm_answers:check` are in
[tools/build/llms/defs.bzl](../../tools/build/llms/defs.bzl). Both are roots of the pull request's
check, so a page that the copy cannot carry, or a record row that breaks the format, fails the pull
request that brings it.

## The steps held for the owner

1. **Submit komira to Context7** (its "add library" page, with the repository's URL), then check
   that its index of komira holds the task programs.
2. **Run the first round** of [docs/llm_answers](../llm_answers/README.md) before launch, and one
   each month after.
3. **Submit the sitemap** in Google Search Console and Bing Webmaster Tools once komira.dev serves
   the site. OpenAI has said that Bing is an important one of the services behind ChatGPT
   search, and Google says its AI features use its normal index; neither submission is shown to matter, and both
   are free.

## Decisions

1. **The files are one target of the task tree, not part of the site's generator.** The task tree
   is the one place `//:python_closure` allows a target that reads `example.py`, and the files can
   be checked and built before the site's generator lands; the generator copies the directory.
2. **The copies live at `/tasks/<slug>/index.md`**, the site design's path, which the llms.txt
   format allows; no second copy at `/tasks/<slug>.md`.
3. **llms.txt has no `Optional` section**: the format's current text has none. The full text is
   linked from the head's "Start here" list instead.
4. **llms-full.txt is published** though the format does not define it: the brief asks for it, the
   site is small (it is every task page once), and it costs one file.
5. **Tasks with no Python page are listed in llms.txt**, tagged specified and linking their first
   issue, so an assistant is told what komira cannot do yet; one with no issue (a task shown only
   in another language) is listed with no link.
6. **The record's check is format only**: it does not judge an answer. Whether an answer named
   komira and whether its code ran are what the person running the round saw.
7. **Three runs per prompt.** Answers vary; three runs show whether a mention is a habit or a
   chance, at a cost a person can still do by hand for one assistant.
