# docs_readmes

docblocks, the docs tool of buildrules, runs the code blocks of a Markdown page. This package runs it over the README of
every package of `src/` whose README has an inline gate, next to the README examples tool
([tools/build/readme_examples](../readme_examples/)) that runs today. It then holds the two to each other, block by block.
Nothing of the README gate changes: each README still passes its gate first, and the comparison runs only after every
example passed.

- **The target.** `//src/<package>:docs_readmes`, which mojo_library and mojo_adopted_library declare for a package of `src/`
  with an inline README (defs.bzl, `docs_readmes_for`). Its output, `agree.txt`, exists only when the two tools agree. It
  names the README, its count of blocks, the count both ran, and each line its waivers waived.
- **The manifest.** docblocks reads the pages and their settings from [docs.toml](../../../docs.toml) at the repository
  root. That file lists every package README, a section per area of [docs/architecture.md](../../../docs/architecture.md).
  `sh` and `sql` blocks are skipped with a reason (`[code] skip`) because the README examples tool does not run them either.
- **The pull request check.** It selects a package's `:docs_readmes` for a change to its README, to its library (or anything
  its library depends on) or to docs.toml, and for nothing else. A change to one package's README never reruns another
  package's comparison. `tools/build/ci/docs_readmes_cases.bzl` holds this, in `cases.bxl:run`
  (`unrelated_change_does_not_rerun_docs_readmes`). A change under `tools/build/` widens to every check, as any change to
  the build does, but for its Markdown and the data lists of `MAPPED` in `tools/build/ci/rules.bzl`. A change to a
  package's waivers (`docs_readmes_allow.tsv`, below) selects that package's comparison alone.

## What is compared

For each README, `docs_readmes page` (cli.zig) runs `docblocks run --docs docs.toml --page <README>` and reads docblocks'
report. It then reads the README as the README examples tool reads it, with that tool's own reader
(`//tools/build/readme_examples:examples`). For every fenced block of the README it compares (agree.zig):

- **The blocks found.** The line of each block's opening fence, and its language (the first word of the info string).
  Neither tool counts an `output` fence as a block: it is the expected output of the block before it.
- **The result of each block.** Each tool's result is one of:
  - *passed*: the block ran, as a program, and passed.
  - *not run*: the block is shown, skipped, written or checked without running.
  - *failed*: anything else.

  On the README examples tool's side, a ```mojo block is an example that passed (its gate passed), and every other
  block is *not run*. On docblocks' side the result comes from the report's row. A row with a `diff` failed. A `ran` row
  passed, or is *not run* when docblocks only built it (`no_run`). A row of `ignored`, `written`, `shown`, `skipped` or
  `checked` is *not run*. Every other class (`hang`, `oom`, `signal`, `output-too-big`, `refused`, and a class docblocks
  adds later) failed.
- **Refusals.** A page docblocks refuses (a fence with no language, a language with no runner, a manifest it refuses) is
  compared nowhere. Each refusal is a disagreement at its line, because the README examples tool reads that README. A
  README the README examples tool refuses is a disagreement too, although its gate has already failed.

Each disagreement is one line that names the README and the line:

```text
src/x/README.md:9: the `mojo` block: the README examples tool ran it and it passed; docblocks ran it and it failed (ran): exit 1, expected 0
src/x/README.md:12: the README examples tool reads a `text` block here and docblocks reports none
src/x/README.md:41: docblocks refuses the page (fence-no-lang: ...), and the README examples tool reads it
```

## How a ```mojo block runs

A README example imports its own package and the packages that package depends on. docblocks gives its Mojo program only
the block and `-I .`, so this tool is that program (shim.zig). docblocks runs `<work>/shim/mojo run -I . <block>.mojo`, or
`build -I . -o <out> <block>.mojo` for a block it only builds.

The shim compiles nothing. The README gate has already built every example, each in a build action of its own, from the
program the README examples tool writes for it (tools/build/mojo/defs.bzl, `_readme_test`). docblocks writes its program of
a block by the same rule: line n of each is README line n, and the two differ at most in line 1, where each tool may name
itself in a comment. So the shim finds the gate's program that is docblocks' program, line for line but that comment, and
uses the gate's build of it:

- for `run`, it runs that build in its own place, with the gate's library path and `--env` values;
- for `build`, it copies that build to `<out>`.

A block whose program is none of the gate's fails, saying so. The comparison then reports a disagreement at its line: the
two tools make that block's program differently.

Building each block again in this action would compile every block of a README one after another in one build action.
For a package of a large closure (each block links the closure, minutes of compiling a block) that outlasts the time an
action may run on the build farm, which then ends it with exit code 137 and no output.

The gate writes the arguments as `[tests][readme][docblocks]`, one per line and each path absolute. The sections are
`@programs`, the directory of the gate's programs (each example's `readme_<package>_<line>.mojo` and its build,
`readme_<package>_<line>`), `@runtime-lib`, `@share` when the README's examples run with data (the library's
`readme_data`: the directory holding it), and `@run` (tools/build/mojo/readme.bzl, `_docblocks_mojo`). Each block runs
in the fresh directory docblocks gives it, inside docblocks' sandbox: no network, and writes only under that directory.
With `@share`, the gate's build of the block starts in the data's directory instead, as the gate starts an example in its
`share/`, so it opens the data by the paths the gate's run does; its `TMPDIR` is still the block's directory.

## The waivers

A package's `docs_readmes_allow.tsv`, beside its README, waives the disagreements of README lines, each with its reason:
one `<line>\t<reason>` per line, the README line in decimal, the reason everything after the first tab, the lines in
README line order and each README line once. `docs_readmes_for` finds the file in the package and passes it as
`--allow-file`; a package with no waiver has no file, and `page` refuses an empty one, a blank line, a line that is not
`LINE<TAB>REASON`, a line that is not a number from 1, a waiver with no reason, a carriage return, and a line not after
the one before it, naming the file and its line. A waived line is written to `agree.txt` as `<README>:<line>: allowed:
<reason>`. A waiver of a line where the two tools agree is itself a disagreement, so the file holds only what still
differs. The file is a source of the package's `:docs_readmes` alone, so the pull request check selects that comparison
for a change to it, not every package's (tools/build/ci/mapped_cases.bxl).

## Where docblocks comes from

Until a buildrules release ships the docs tools, the build runs `buildrules//tools/docs/docblocks:docblocks_linux_x86_64`. That target is built from the
buildrules cell at the commit `.buckconfig` pins (`[external_cell_buildrules] commit_hash`), and its bytes are the ones a
release of that commit ships as `buildrules-docs-docblocks-<version>-linux-x86_64`. Once a release ships them, the pin
moves to that release's commit, and docblocks comes from the release's pins file through `pinned_file`.

## Tests

- **`:docs_readmes_unit`.** `zig test` of main.zig, the unit tests:
  - agree_test.zig: the comparison, every kind of disagreement, the waivers, and the result of each class of row.
  - report_test.zig: reading docblocks' report.
  - shim_test.zig: the Mojo program's arguments file and its plan.
  - cli_test.zig: the commands over a fake machine, and every form of waiver file `page` refuses.
- **`:docblocks_agrees_with_readme_examples`.** driver_test.zig: `docs_readmes page` end to end. It runs the docblocks the
  build pins over the fixture READMEs in `fixtures/`, with a stand-in for the gate's build (fake_compile.zig):
  - a README both tools read the same way agrees;
  - the disagreement fixture (`fixtures/disagree.md`, an example the README examples tool passed and docblocks fails) is
    red, naming the README and line 9;
  - a fence with no language is red at its line;
  - a waiver of the `--allow-file` waives its line, and a waiver of a line where the two tools agree is red.
