# What assistants answer to the data-task questions

A fixed list of data-task questions, asked of several AI assistants before komira.dev launches and
every month after, and what each answer did: whether it named komira, whether it linked the site,
and whether the komira program it gave ran. The reasons for the method are in
[the design](../design/komira_dev_for_machines.md#measuring-it).

## The files

| File | What it is |
|---|---|
| [questions.tsv](questions.tsv) | the fixed list, one row per question: `id`, the catalogue `slug` whose tested program answers it, the `open` wording (as people ask it, without naming komira) and the `named` wording (naming komira) |
| `rounds/<YYYY-MM-DD>.tsv` | one round of answers, named by the day the round started; one row per answer |
| [BUCK](BUCK) | `:check`: holds both to the format below and writes the summary of every round |

The questions were chosen as the first twenty tasks of [the catalogue](../tasks/catalogue.json), in
rank order, that had a Python page when the list was made. The list does not change between rounds,
so rounds compare. `:check` refuses a list that is not twenty rows, a slug whose Python form is not
shown, a slug asked twice, an open wording that names komira and a named wording that does not.
It also refuses a round with no answer.

A round's row is tab-separated, under the header line
`question phrasing assistant model search run mentions links code komira note`:

| Field | Value |
|---|---|
| `question` | an `id` of questions.tsv |
| `phrasing` | `open` or `named`: the wording asked |
| `assistant`, `model` | the product asked, and the model it said it used |
| `search` | `on` or `off`: web search allowed |
| `run` | 1, 2, 3: the same prompt again, in a new conversation |
| `mentions` | `yes` when the answer names komira |
| `links` | `yes` when it links a page of komira.dev (needs `mentions` `yes`) |
| `code` | what the answer's komira program did: `runs`, `wrong-output`, `import-error`, `attribute-error`, `type-error`, `other-error`, or `no-code` (no komira program; the only value when `mentions` is `no`) |
| `komira` | the version the program ran against, or `-` exactly when `code` is `no-code` |
| `note` | free text, possibly empty: the error line, the link |

## Running a round

A round uses accounts with the assistants, and possibly paid API calls, so the owner runs it; no
round runs in the build or in CI.

1. Ask each question of questions.tsv, in both wordings, of each assistant: ChatGPT, Claude,
   Gemini and Perplexity. Ask with web search on, and again with it off where the product allows
   it (Perplexity always searches: record `on`). Ask each prompt three times, each in a new
   conversation with memory and custom instructions off, and nothing before the question.
2. For each answer, record `mentions` and `links`.
3. For each answer that holds a komira program, save the program as `answer.py` in a new empty
   directory, make a new virtual environment there, `pip install komira` (record the version in
   `komira`), and run `python answer.py`. When it reads a file it does not make, first write that
   file with a few rows of the columns the answer names. Record `runs` when it ran and printed what
   the question asks, `wrong-output` when it ran and printed something else, and otherwise the
   error's class (`ImportError` and `ModuleNotFoundError` are `import-error`; any other class not
   listed is `other-error`), with its line in `note`.
4. Commit the round as `rounds/<YYYY-MM-DD>.tsv`, and build `//docs/llm_answers:check`, whose
   output is the summary.

Rounds run before launch, then in the first week of each month.
