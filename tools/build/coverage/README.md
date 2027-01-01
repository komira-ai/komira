# covcheck: coverage numbers, the check run and the build gate

`covcheck` reads coverage reports (kcov's Cobertura XML first, lcov
tracefiles too, and the branch records of `branch/`), maps every file in them to a file of the repository and its
package, and measures each package's line and branch coverage of its whole
source. It holds the numbers to the policy (a 99% target, which fails only
the metrics a package holds once it reached it, and no surviving mutant
among the mutation results it is given: no build action gives it any today) and lists every exemption for a
reviewer's approval (it does not check approval itself), and writes:

- `covcheck report`: a Markdown summary, the request bodies of a GitHub check
  run (annotations included) and a JSON result, for a change;
- `covcheck gate`: one package's numbers and findings, for the build gate
  ([The build gate](#the-build-gate));
- `covcheck linked`: per package, the lines that tests loading a shared
  library run in the libraries compiled into it, for information
  ([The linked census](#the-linked-census)).

The first two run the same computation (`covcheck/analyze.mojo`),
so the check run and the build gate cannot disagree on the same reports; a
welded test holds the gate's JSON entry for a package equal to the
report's. The check run reads the same reports, a library's `coverage_tests`
runs included ([The coverage workflow](#the-coverage-workflow), step 4).

| target | what it is |
|---|---|
| `:covcheck` | the library (`covcheck/*.mojo`), its tests welded |
| `:covcheck_bin` | the command line (`main.mojo`, dispatching to `covcheck/cli.mojo`) |
| `:cov_gate` | the directory every mojo_library's coverage gate runs from: `cov_gate`, `covcheck_bin` ([The build gate](#the-build-gate)); the hold a gate reads is its package's own `coverage_held` ([The 99% threshold and holds](#the-99-threshold-and-holds)) |
| `:census_render`, `:census_files`, `census.bzl` (and `census.sh`, run by hand) | the census: `census.sh` measures every library by hand (it is not a target), the Zig tool `census_render` renders the census doc, the Zig tool that assembles every package's `coverage_census.tsv` and `coverage_held` for it (refusing a package the census measured at the target that does not hold it) and splits a census back into the packages, adding the holds, and the rule of the root's `:coverage_census`, which builds the doc ([The census](#the-census)) |
| `policy.bzl` | the gate's mode and target, and the ledger of libraries that cannot have a gate of their own |
| `linked.bxl`, `linked_runs.bzl`, `linked_packages.args` | the builds of the linked census and the records it reads ([The linked census](#the-linked-census)) |
| `no_gate.bxl` | the check that holds that ledger equal to the libraries the gate depends on |
| `:no_gate_check` (`no_gate_check.zig`) | the same verdict as `no_gate.bxl`, read from a buildrules query of the graph; the pull request's check runs both and compares them (`tools/build/side_by_side/README.md`) |
| `:branch_gate_rows` (`BUCK`, `defs.bzl`) | the check that every row of `COVERAGE_BRANCH_GATE` (`policy.bzl`) names a Mojo library and is spelled exactly as that library's label (`komira//src/<p>:<p>`, the string `mojo_library` looks itself up by): a row naming none, or spelled another way, is read by nothing, so it fails this target's build |
| `mutate/` | the mutation tool: `:mutate` (the library, its tests welded), `:mutate_bin`, `:mut_dir` (what every library's `[mutation]` runs from) ([Mutation score](#mutation-score)) |

## What line coverage means here

The denominator is each measured package's full source. A line counts when
the compiler emitted code for it in some test binary (its report record),
and every executable line of a source file that no test binary compiled
counts too, uncovered (see "Files no test compiled"), so a file nobody
tests cannot leave a package reading 100%.

What is still missing: inside a file some test compiled, a function no test
reaches emits no lines at all (Mojo compiles a function only when something
the test reaches calls it, a generic once per instantiation), so it is
absent from the report rather than uncovered. covcheck lists the functions
none of whose lines has a record (see "Functions with no recorded line"),
which holds those and some a test does call, and counts none of them yet,
so these numbers are upper bounds.

## Command line

```text
covcheck report --repo-files F --diff F --head-sha SHA --source-root DIR
                (--cobertura [PKGDIR=]F | --lcov [PKGDIR=]F)... [--branch-lcov [PKGDIR=]F]...
                [--mutants [PKGDIR=]F]...
                [--strip-prefix P]... [--held PKGDIR=F]... [--mode census|neutral|enforce]
                --target-bp N [--include-tests] [--info-package DIR]... [--program-targets F]
                [--name N] [--max-annotations N] --summary-out F --checkrun-dir D --result-out F
                [--annotations-out F]

covcheck gate   --package DIR --repo-files F --source-root DIR
                [--cobertura [PKGDIR=]F | --lcov [PKGDIR=]F]... [--branch-lcov [PKGDIR=]F]...
                [--mutants [PKGDIR=]F]...
                [--strip-prefix P]... [--held F] --mode census|neutral|enforce
                --target-bp N [--include-tests] [--test-source P]... [--info-package DIR]...
                [--program-targets F] --result-out F --summary-out F

covcheck linked --runs F --repo-files F --source-root DIR --summary-out F --result-out F

covcheck program-query --repo-files F --packages F --out F
```

Every input is a flag; nothing is read from the environment.

| flag | meaning |
|---|---|
| `--repo-files F` | the output of `git ls-files -z` (NUL-terminated paths): the repository's files |
| `--source-root DIR` | the checkout; the sources of measured files are read from it for exemption markers, and the files no test compiled for their executable lines |
| `--cobertura [PKGDIR=]F`, `--lcov [PKGDIR=]F` | a report, repeatable (one per test binary), all of one format: the two formats identify a line's branches differently, so mixing them is bad usage. `PKGDIR` is the package the report's relative paths may be relative to; a file name holding `=` is given as `=F`. `report` needs at least one; `gate` takes none for a library with no test, whose package is then `NotMeasured` |
| `--branch-lcov [PKGDIR=]F` | a branch record file (`branch/README.md`, cov_branch_classify: one per test binary), repeatable, read with either line format: branches only, never lines (see Reading the reports). It is no line report: `report` still needs a `--cobertura` or `--lcov` |
| `--mutants [PKGDIR=]F` | a mutation-testing result, repeatable (format below) |
| `--strip-prefix P` | repeatable; a report path starting with `P` loses it (the longest matching prefix wins) |
| `--held [PKGDIR=]F` | a package's held marker (`coverage_held`, [The 99% threshold and holds](#the-99-threshold-and-holds)): `report` takes one per package, `PKGDIR` naming it (bad usage without it); `gate` takes one, its `--package`'s (a `PKGDIR` naming another is bad usage). A package given none holds nothing; a marker given twice for one package, or one naming a directory with no BUCK file, is an error (exit 1) |
| `--mode` | `census`, `neutral` (the default of `report`) or `enforce`; `gate` requires it |
| `--target-bp N` | the target, basis points 0 to 10000 (required; policy.bzl's `COVERAGE_TARGET_BP`, 9900) |
| `--include-tests` | count test sources (left out by default) |
| `--test-source P` | `gate`: repeatable; the repository path of a test source of `--package` outside its `tests/` (a welded test elsewhere), left out like those; a path that is not a file of `--repo-files` or not in `--package` is an error (exit 1) |
| `--info-package DIR` | repeatable; `DIR` (a trailing `/` dropped; an absolute path, `.` or one holding `//` is bad usage) and every package under it, at a path-segment boundary, are test-only: see Test-only packages |
| `--program-targets F` | buck2's JSON (`uquery ... --output-attribute '^(main|srcs)$'`) of the program targets a test target of their own package depends on; each target's entry point (its `main`, else its one source, when it is a file of the target's own cell) is a program some test runs (see Program sources); `{}`: none is; absent while a manifest of the run declares a program, or a file that is not that JSON object (an empty one included): an input error (exit 1) |
| `--runs F` | `linked`: the runs, one record per line ([The linked census](#the-linked-census)) |
| `--packages F` | `program-query`: the measured packages, one repository directory per line (an empty line for the root package) |
| `--out F` | `program-query`: where the query is written; an empty file when no package of `--packages` has a `mopm.toml` |
| `--diff F` | the output of `git diff --no-color --no-ext-diff --src-prefix=a/ --dst-prefix=b/ --unified=0 -M <merge-base> <head>` (the explicit prefixes override a `diff.noprefix` setting) |
| `--head-sha SHA` | the commit the check run is for: 40 lowercase hex digits |
| `--name N` | the check run's name; default `coverage` |
| `--max-annotations N` | `report`: at most `N` annotations go into the check run (1 or more; default 1000); see Annotations |
| `--annotations-out F` | `report`: every annotation, uncapped, as a JSON array of GitHub annotation objects (for upload as a build artifact) |
| `--package DIR` | the package `gate` measures: a directory holding a BUCK file |
| `--summary-out F` | the Markdown summary |
| `--checkrun-dir D` | the check-run request bodies (created if absent; must be empty) |
| `--result-out F` | the JSON result |

### Exit codes

`report` exits 0 whenever it wrote its outputs, whatever they conclude: in
enforce mode a failing package fails the check run through its
`conclusion: "failure"`, never through the exit code. `gate` exits 3 when
its conclusion is `failure` (in enforce mode a finding; in every mode a
`Regression`, a held metric below the target or not measured), so the build
fails.

| code | meaning |
|---|---|
| 0 | the outputs were written, whatever they conclude (`report` never carries the conclusion in its exit code) |
| 1 | an input is malformed (each reader names the file and line, or the byte's line), branch record files disagree on a location's decisions, a file has branch data from both a line report and a branch record file, a report path is unmapped, a source cannot be read, `--checkrun-dir` is not empty, `--package` holds no BUCK file, or an output cannot be written |
| 2 | bad usage: no or unknown command, an unknown flag, a flag without its value or given twice, a required flag missing, no report (`report`), both `--cobertura` and `--lcov` reports, a malformed `--mode`, `--target-bp` or `--head-sha`, a `--max-annotations` that is not a number of 1 or more |
| 3 | `gate` only: `--mode enforce` and the package has at least one finding, or a `Regression` in any mode (a held metric below the target or not measured) |

## Reading the reports

**Cobertura** (`covcheck/cobertura.mojo`) accepts
kcov's shape: an `<?xml ...?>` declaration, a `<!DOCTYPE coverage SYSTEM ...>`,
tab indentation, `<coverage>` / `<sources>` / `<packages>` / `<package>` /
`<classes>` / `<class filename=...>` / `<lines>` / `<line number= hits=>`.
Attributes come in any order with `"` or `'` quotes, `<line>` may be
self-closing or closed by `</line>`, and `&amp; &lt; &gt; &quot; &apos;` are
decoded in attribute values. Only `filename`, `number`, `hits`, `branch` and
`condition-coverage` carry data: every `*-rate`, `*-covered`, `*-valid`,
`complexity`, `timestamp` and `version` attribute is ignored (kcov writes
`branch-rate="1.0"` with no branch data, and that is no branch coverage).
A line `branch="true"` with `condition-coverage="NN% (k/n)"` has `n` branches,
`k` taken. `<source>` elements are ignored: they are the absolute paths of
the sandbox the tests ran in, so a class's `filename` is mapped as written.
The `<lines>` of a `<method>` repeat the class's and are not read. Refused,
naming the line: non-blank text outside the root element (a UTF-8 byte order
mark included), a tag never closed, a mismatched end tag, an unquoted or
valueless attribute, an attribute given twice in one tag, an unknown entity
(numeric character references included), CDATA or any other `<!` markup, a
DOCTYPE with an internal subset, a root that is not `<coverage>`, a second
root, a `<class>` inside a `<class>`, a `<class>` with no `filename`, a
`<line>` with no `number` or `hits`, a value that is not a decimal number, a
`<line>` number of 0 or above 10^9, a `branch` value other than
`true`/`false`, a branch line without a well-formed `condition-coverage`, or
one claiming more than 4096 branches.

**lcov** (`covcheck/lcov.mojo`) reads `TN`, `SF`, `FN`,
`FNDA`, `FNF`, `FNH`, lcov 2.2's `FNL:<index>,<line>[,<end line>]` and
`FNA:<index>,<count>,<name>`, `DA:<line>,<hits>[,<checksum>]`,
`BRDA:<line>,[e]<block>,<branch>,<taken|->`, `BRF`, `BRH`, `LF`, `LH` and
`end_of_record`. Counts come from `DA` and `BRDA` only; the summary and
function records are checked to be numbers and otherwise ignored. `-` means
the branch's block never ran: the branch counts, not taken. lcov 2's `e`
before a block marks an exception branch, counted as a branch of its own. A
branch id may hold commas (lcov 2 writes an expression). Refused, naming
`<file>:<line>`: a carriage return, a line that is not a record, an unknown
record type, a malformed number, a line number of 0 or above 10^9, a `DA`
with fewer than 2 or more than 3 fields, a `BRDA` with fewer than 4 fields or
an empty branch id, a data record outside `SF` .. `end_of_record`, an `SF`
or `TN` inside a record, an `SF` naming no file, an `end_of_record` outside a
record, and a last record without `end_of_record`.

A path named in several records or reports (one report per test binary) is
merged by summing hits per line (and per branch), so a line any test reached
is covered. Cobertura gives no branch identity, so two reports' `k of n` on
one line merge as the first `k` of `n` taken in each.

**Branch record files** (`--branch-lcov`, `covcheck/branch_lcov.mojo`) are
what `cov_branch_classify` writes per test (`branch/README.md`,
"cov_branch_classify"): `SF:<path>`, then
`BRDA:<line>,<col>:<kind>:<n>/<N>,<arm>,<taken|->` lines, then
`end_of_record`; an empty file is a test that ran none of the library's
code. `<kind>` is `br`, `select`, `switch` or `rhs`; `<N>` is how many
decisions of that kind one copy of the code holds at that line and column
and `<n>` which one; arms are numbered from 0. Only these three records
are read: a `DA` (line data comes from the line reports alone), `LF`,
`BRF`, `FN`, `TN` or any other is refused, naming `<file>:<line>`, as is a
blank line, a carriage return, a record outside `SF` .. `end_of_record`, an
`SF` naming no file or a file named twice, a `BRDA` without exactly four
fields, a block that is not `<col>:<kind>:<n>/<N>`, another kind, a line or
column of 0, `<n>` not below `<N>`, a malformed arm or count, the same arm
twice, and a last record without `end_of_record`; at each `end_of_record`,
a decision whose arms are not 0 to k-1 (two for `br`, `select` and `rhs`,
two or more for `switch`) and a location missing one of its `N` decisions.
A branch is identified by `<line>,<col>:<kind>:<n>/<N>,<arm>` (numbers
without leading zeros), and an arm's counts are summed across files by that
id; `-` (the decision's code never ran) is counted and not taken, so it
adds nothing: `-` and `n` give `n`, two `-` an arm not taken. One test's
classifier cannot see another's copies of the code, so where two files give
one location (line, column, kind) a different `N`, the files whose copy
holds the most decisions are the location's set and are summed as above, and
the records of the other files at that location are dropped, never added: the
figure under-reports rather than guess which arm of the larger copy a smaller
copy's arm is. One decision given a different number of arms is refused,
naming the file, the line and both files: its records cannot be summed by
id. (Two copies holding the same
number of decisions but different ones cannot be told apart here; see
`branch/README.md`, "Known shapes".) The branches join the file of the same
repository path from the line reports; a file whose line report gives
branch data too (Cobertura `condition-coverage`, lcov `BRDA`) is refused:
one source of branch data per file. A file only branch record files name
(no line record) is counted as a file no test compiled (its lines from its
source, `UnmeasuredFile`), with its branches.

## From a report path to a repository file

Each path (`covcheck/paths.mojo`), in this order:

1. The longest `--strip-prefix` it starts with (at a `/` boundary) is removed.
2. A Buck2 output path, holding a segment `__<name>__` followed by a segment of
   16 or more hex digits (`buck-out/v2/art/komira/src/m/__m__/fedcba9876543210/src/m/x.mojo`),
   becomes what follows the hex segment (`src/m/x.mojo`).
3. A relative path that is a repository file is that file.
4. With `PKGDIR=`, a relative path that is not a repository file is tried as
   `PKGDIR/path` (kcov writes a test's own sources package-relative:
   `tests/test_decide.mojo`). If that is a repository file, it is that file.
   If it is a generated source the build wrote (step 4b), it is outside.
4b. With or without `PKGDIR=`, a path that is not a repository file and is a
   **generated source the build wrote** is outside the repository: it is under
   `<package>/generated/<name>/` with a file name after it, `<package>` a
   directory holding a BUCK file (the top directory included) and `<name>` not
   empty
   (`src/plan_proto/generated/plan_proto/plan.mojo`). That is where a generated
   library's sources are written by the build, never a file of the checkout
   (`GENERATED_DIR` and `generated_target` in `tools/build/gen/defs.bzl`), and
   generated code is not measured (`docs/design/generated_sources.md`,
   "Coverage"): its line records, branch records and mutants are dropped and
   counted with the other files outside the repository. A misspelt
   `generated`, a file directly in `generated/`, or a `generated/` of a
   directory with no BUCK file stays unmapped.
4c. Otherwise, with `PKGDIR=`, the path is unmapped when
   `PKGDIR/<first segment>` is a repository directory, or when it has no `/`
   (a source directly in the package) and `PKGDIR` is a repository directory.
5. What is left: an absolute path is outside the repository; a relative path
   whose first segment is a top-level directory of the repository
   (`src/...`) is **unmapped**, an error (exit 1) naming every such path; any
   other relative path (`oss/modular/mojo/stdlib/...`, the Mojo standard
   library) is outside. Outside files are ignored and counted in the summary.
6. One exception to unmapped: a welded test's generated main (the layout
   probe a `mojo_aws_client` or `mojo_gcp_client` generates) is named by its
   output path in the package (`src/m/gen/<name>/_layout_probe.mojo`), which
   the gate stages and the checkout lacks. In a test's own report
   (`.../cov/tests/<stem>.xml`, or `.../cov/branch/<stem>.info`), a path
   named `<stem>.mojo`, in a package, whose directory is none of the
   repository's, is that test: counted as a test source and left out (with
   `--include-tests` too: it has no source). Any other unmapped path stays
   an error.

**Generated sources.** A `.mojo` file whose first line is the generator
header is left out of coverage: after an optional UTF-8 byte order mark, the
line starts with exactly `# @generated` (a hash, one space, the token),
followed by the end of the line or a space or tab. Such a file is neither
measured nor counted as a file no test compiled (`UnmeasuredFile`), and it is
in no floor or hold. A test that reaches it changes nothing: its line records,
its branch records and its mutants are dropped. Nothing else marks a file: not
the token elsewhere on line 1 (`# not @generated`, `#@generated`), not blanks
before the hash, not a docstring that opens line 1 with the token, not the
token on a later line or in a docstring or string literal, and an empty file
is not generated. A CR before the first line feed (a CRLF file) is no part of
the match (`covcheck/generated.mojo`, tests `tests/test_generated_marker.mojo`).

The exclusion is visible. The summary's "Set aside" list names the files
(the first ten, then how many more), and the result JSON holds
`generated_files` and `generated_paths`. The census writes each package's
generated paths into its committed `coverage_census.tsv`, one
`generated<TAB><path>` line after the rows (`census.md`), so a hand-written
file that gains the header shows as a diff of that file when the census is
refreshed. A generated source that is not a committed file (a build output)
is not staged for the gate at all (below), and a report record of one (a
`mojo_package`'s reports name its generated library at
`<package>/generated/<name>/`) is outside the repository (step 4b above).

A file's package is the nearest directory above it holding a `BUCK` file
(`src/m/x/y.mojo` is in `src/m`); `(root)` when only the top directory holds
one; an error when none does. Files under `tests/` directly inside a package
(`src/m/tests/...`) are test sources: left out of the numbers, the changed-line
coverage and the annotations, and counted in the summary, unless
`--include-tests`. Only that directory is, and for `gate` each
`--test-source` (the build gate names every test the library welds, so a
test elsewhere in its package is left out too): any other test file or test
helper in the package (`src/m/testing.mojo`, `src/m/x/tests/t.mojo`) is
source, measured and held to the target like any other file.

## Files no test compiled

A package is measured when a report names one of its files, with or
without a record for it (a test source left out does not count), and the
package `gate` checks always is. Every `.mojo` file of a measured package
in `--repo-files` (its package is the nearest directory with a BUCK file)
that no report gives a line or branch record, and that is not a left-out
test source, is read from `--source-root` and counted: each of its
executable lines is a line found with 0 hits. A file a report names with
no record (an lcov `SF:` followed straight by `end_of_record`, a Cobertura
class with no line) is counted this way too: it measured nothing.
Exemption markers apply to those lines as to any other. Such a file with a
line left counted is an `UnmeasuredFile` finding (its path, `line` 0, and
`count`, the lines it counts) and, in a touched package, annotated `File
not compiled into any test`, one annotation per run of consecutive
executable lines not exempted (an exempted line ends a run). A file with
no line left counted (an `__init__.mojo` of re-exports, a file whose every
executable line is exempted) raises no `UnmeasuredFile` and is not in
`unmeasured_files`; its markers are listed like any other.

The executable lines are a heuristic over a lexed source
(`covcheck/lexer.mojo`): no test binary holds any code of such a file,
so nothing the compiler wrote can say which lines would have code. A line
is executable unless it is:

- blank (spaces, tabs, form feeds);
- a comment only (its first non-blank byte outside a string is `#`);
- inside, or made only of, string literals: a docstring, a line of a
  triple-quoted string spanning lines, the line that closes one, or a line
  holding nothing but a string (`"..."`, `r"""..."""`);
- part of an import statement: a line whose first word is `import` or
  `from` followed by a space or tab, and the lines after it while its
  parentheses are open (`from x import (` .. `)`) or a line ends with a
  backslash. A `;` outside every string ends the statement, so
  `import os; os.abort()` is executable (and `import a; import b` is not).

A UTF-8 byte-order mark at the start of the file and a carriage return at
the end of a line (CRLF) are not part of the line.

Everything else counts, declarations included (`def`, `struct`,
`comptime`, a decorator, a lone `)`), except a trait's header and its
requirements, which emit no code: a requirement is a `def` inside a
`trait` block whose body is only `...` (after an optional docstring), or a
`def` line ending in `: ...`, and its decorators, signature lines and `...`
line are not executable. A trait method with a default body counts. A
`trait` block runs from its header (with the lines its open brackets
carry) to the next line holding code at the header's indent or less. So a
file of traits only, such as a package's interface declarations, has no
executable line.

Except in a **declaration-only** file (`declaration_only` in
`covcheck/decls.mojo`, whose declaration reader is the one authority on
which declarations are functions and which are requirements, with a body of
`...` alone): one in which that reader finds no function, every declaration
it finds is a requirement inside a trait's block, and every other statement
outside the
imports is, at the top level, a `trait` header or a `comptime`
declaration, and in a trait's block a `comptime` declaration, a decorator
or `...`. Such a file, if it has no exemption marker and no branch record,
counts no line and is not counted as a file; it raises
`DeclarationOnlyFile`, information in every package (`info_findings`, its
`count` the lines it would have counted), never a failure. The test is
conservative: a free function, a struct, a default method body with code
(even `pass`), a statement, a `;` outside an import, a tab in the
indentation, a statement still open at the end of the file, a file the
lexer ends inside a string, a carriage return not followed by a line feed
all keep the file counted. It assumes (and does not check) that a
`comptime` initialiser and a requirement's default-argument expressions
are computed at compile time and emit no code to run. A known limit: the
lexer reads a backslash before a quote as an escape in a raw string too, so
contrived text that puts it out of step with the compiler and back in step
before the end of the file can hide a line of code from the heuristic and
from this test alike.

## Program sources

A package's `mopm.toml` names the programs it ships in `[targets]`: `bins = [{ name = "x", path = "bins/x.mojo" }]`, or the same entries as `[[targets.bins]]` tables; `path` is relative to the manifest's directory. A program's `main` is reachable only through the built program, which the census cannot instrument, so each named file is program source (covcheck/programs.mojo): it is counted in no line or branch number and is no `UnmeasuredFile` (any line record, branch record or mutant of it is dropped, as for a generated source, and the program wins over a generated marker; `Analysis.program_paths` lists them), and it is an `UnrunProgram` finding when no test target of its package depends on the built program. Its package is measured even when the program's records were its only ones, so its other sources are still counted.

The evidence is the build graph's, given as data: `--program-targets F` is buck2's JSON for the program targets (a `mojo_binary_rule`, or a `mojo_unit_rule` of kind `bin`) that a `mojo_test_rule` or `mojo_test_run_rule` target of the same package depends on, with their `main` and `srcs`. `covcheck program-query` writes the query for the measured packages (one selection per package that has a `mopm.toml`, so a test of another package is no evidence; no query when none has one), and `.github/ci/coverage_measure.sh` runs it with `buck2 uquery` and passes the answer. covcheck takes each target's entry point, its `main`, else its one source, and only when it is a file of the target's own cell: a target with several sources and no `main` is evidence for none of them, a source a program target merely lists is no evidence for it, and neither is a file of another cell whose path reads the same. A run whose manifests declare a program and that is given no `--program-targets` (or an empty file, what a failed query leaves) is an input error, so a query that was not run or failed never reads as "no program runs". The gate of a `mojo_library` (tools/build/mojo/coverage.bzl) passes no `--program-targets`: no `mojo_library` package declares `bins` today, and the packages that ship programs are built with buildrules' `mojo_package`, whose numbers come from this report, so a `bins` entry of a `mojo_library` is an input error at its gate until the gate is given the query.

A `.mojo` file under `bins/` that no manifest names stays ordinary source, and a package with no `mopm.toml` has no program. A manifest is read only for a package in the run: one a report path the census counts is in (not a test source, not generated), the gated package, or one given a hold. It is read strictly (covcheck/manifest.mojo reads the statements, every value to its real end, strings, multi-line strings, arrays and inline tables included): an unclosed string or value, a `]` or `}` that does not close the bracket or brace that opened last, text after a value, a table name that is not a dotted list of bare keys (a quoted one included), `bins` as a single inline table or a `[targets.bins]` table, given twice or in both shapes, an entry without a quoted `name` or `path`, a `path` that is not a relative `.mojo` path, two entries naming one file or sharing a name, an entry naming a file that is not in the repository, a file of another package (a directory with its own BUCK file) or a test source of the package: each is an error (exit 1) naming the manifest and line, never a silent exclusion. The floor does not change: this says what it measures. The design is in [docs/design/coverage_program_sources.md](https://github.com/komira-ai/komira/blob/main/docs/design/coverage_program_sources.md).

The manifest's statements, the programs a package declares, the query and its answer, the findings, and the analysis's use of them:

```mojo
from std.testing import assert_equal
from covcheck.analyze import FORMAT_LCOV, Input, Options, Sources, analyze
from covcheck.held import Held
from covcheck.manifest import STMT_KEYVAL, STMT_TABLE, toml_statements
from covcheck.paths import repo_files_of
from covcheck.programs import parse_bins, parse_program_targets, program_query, program_sources, unrun_findings

var manifest = String("[targets]\nbins = [{ name = \"x\", path = \"bins/x.mojo\" }]\n")
# The statements: the `[targets]` header, then `bins` with its value and line.
var stmts = toml_statements(manifest, "src/p/mopm.toml")
assert_equal(stmts[0].kind, STMT_TABLE)
assert_equal(stmts[1].kind, STMT_KEYVAL)
assert_equal(stmts[1].name, "bins")
assert_equal(stmts[1].line, 2)
# The entries as written, then as programs of the package src/p.
var bins = parse_bins(manifest, "src/p/mopm.toml")
assert_equal(bins[0].name, "x")
assert_equal(bins[0].path, "bins/x.mojo")
assert_equal(bins[0].line, 2)
var files = List[String]()
files.append("src/p/BUCK")
files.append("src/p/a.mojo")
files.append("src/p/bins/x.mojo")
files.append("src/p/mopm.toml")
var repo = repo_files_of(files)
var manifests = Dict[String, String]()
manifests[String("src/p/mopm.toml")] = manifest
var packages = List[String]()
packages.append(String("src/p"))
var programs = program_sources(repo, manifests, packages)
assert_equal(programs[0].package, "src/p")
assert_equal(programs[0].path, "src/p/bins/x.mojo")
assert_equal(programs[0].manifest, "src/p/mopm.toml")
# The census's query for src/p, and its answer: a test of src/p depends on the program's target.
assert_equal(program_query(repo, packages).endswith("intersect //src/p:)"), True)
var runs = parse_program_targets("{\"komira//src/p:x\": {\"main\": null, \"srcs\": [\"komira//src/p/bins/x.mojo\"]}}", "t.json")
assert_equal(String("src/p/bins/x.mojo") in runs, True)
assert_equal(len(unrun_findings(programs, runs)), 0)
var unrun = unrun_findings(programs, Dict[String, Bool]())
assert_equal(unrun[0].kind, "UnrunProgram")
# The analysis: `Options.program_runs` is the answer; the program leaves the numbers.
var sources = Sources(String(""))
sources.texts[String("src/p/a.mojo")] = String("def f() -> Int:\n    return 1\n")
sources.texts[String("src/p/bins/x.mojo")] = String("def main():\n    pass\n")
sources.texts[String("src/p/mopm.toml")] = manifest
var reports = List[Input]()
reports.append(Input(String(FORMAT_LCOV), String(""), String("t.info"), String("SF:src/p/a.mojo\nDA:1,1\nDA:2,1\nend_of_record\n")))
var opts = Options()
opts.program_runs = runs.copy()
var a = analyze(reports, List[Input](), repo, Held(), sources, opts)
assert_equal(a.program_paths[0], "src/p/bins/x.mojo")
assert_equal(a.packages[a.package_index(String("src/p"))].line_found, 2)
```

## Functions with no recorded line

Report only: these lists change no number and raise no finding.

A report holds the lines the compiler emitted code for in a test binary:
kcov lists exactly the DWARF line rows of the measured sources. A function
no test reaches has no row, so in a file some test compiled it is not
uncovered but absent. For each kept file with a line record, covcheck reads
the functions the source declares (`covcheck/decls.mojo`) and lists every
function none of whose lines has a record in any report: package, path,
`def` line, name, `class`, and `lines`, its executable lines (the heuristic
above) that carry no exemption marker with a reason. A function whose every
line is so marked is not listed. A file with branch records and no line
record lists none.

No record is not the same as no test calling it. Each function has a class,
and the result JSON splits them:

| class | when | JSON | trust |
|---|---|---|---|
| `plain` | neither below | `unrecorded_functions` | evidence no test reaches it; the class a census counts |
| `always_inline` | a decorator line right above it starts with `@always_inline` | `unrecorded_functions_unreliable` | none: the body is inlined into its callers and what is left may be attributed to the caller's lines or folded away |
| `comptime_if` | its own lines (a nested function's left out: a closure is a function of its own) hold a `comptime if`, `comptime elif` or `comptime else` line, or a `@parameter` over a statement (not over a nested `def`, which is a closure), with the plain `elif` / `else` blocks that continue the chain at the same indent: the lines of those arms are its `arms` | `unrecorded_functions_unreliable` | none: a body folded to a constant, or wholly in an arm dropped on this platform or build, emits no line though tests call it |

Known false positives, all seen on real reports: an `@always_inline` body
whose code the compiler attributed to the caller (a test calls it, its
caller's lines are hit, its own `return` line has no record); a
comptime-branched constant folded at the call site; a body that is
entirely a dropped `comptime if` arm (an instrument compiled in only with a
build flag); and, in the `plain` class too, a function only another
operating system compiles (a macOS-only kqueue backend's functions read as
unrecorded on linux) and a function reached only through such a dropped
arm (its only caller is never compiled here). So the `plain` list of a
library with platform-gated code is not yet a list of untested functions.

- A declaration is a `def` or `fn` line (code, not in a string). The
  signature runs until its `(` `)` and `[` `]` close; code after its `:` on
  that line is a one-line body; otherwise the body runs until the first
  code line indented no deeper than the `def` (a docstring line further
  left, or a line that starts inside a string, does not end it).
- A body of only `...` (a trait's requirement), or none, is no function;
  `pass` is.
- A nested function owns its lines, and is recorded or not on its own: a
  recorded closure does not make the function around it recorded.
- A file no test compiled lists no function: its lines are already counted
  ("Files no test compiled").

It cannot see a `comptime if` arm the compiler dropped inside a recorded
function (the unit is the whole function), nor a function the compiler
emits without line rows (a `nodebug` function may be one; not measured).
Why the line records and not the DWARF subprograms: in a coverage test
binary the library's functions (compiled from its precompiled package)
have no named `DW_TAG_subprogram` at all, only a compile unit named
`<unknown>` with a line table, and a line-tables-only subprogram carries no
`decl_file` or `decl_line` anyway; the line rows are the one place a
library function shows up.

## The code no test compiled (buildrules' uncompiled report)

A mojo_package's `:coverage` ends its reports with `__coverage__/uncompiled.cobertura.xml` and
its branch records with `__coverage__/uncompiled.branches.info` (buildrules, `docs/contract.md`,
"uncompiled"): the executable lines of every function none of whose lines has a record, as found
and not hit, and the arms of their decision words, as not taken. Those two files, told by their
names and by the directory `__coverage__/` they sit in (a file of the same name elsewhere is a
test's report), are read after every other report, and counted like any report **except** for the
shapes that look like an uncalled function without being one:

- an `@always_inline` function (class `always_inline` above) whose name a **hit line outside it
  calls**: all its own lines and arms are left out;
- a function with compile-time arms (class `comptime_if`) whose name a hit line calls: the lines
  and arms **inside its arms** (`comptime if`/`elif`/`else` blocks, a `@parameter` statement) are left
  out; its lines outside the arms are counted;
- nothing else: a plain function, an inlined or gated function no hit line calls, and a nested
  closure under its own class (the outer function keeps its own) are counted, as is every line of a
  file no test compiled (above).

The evidence is **textual and per package**, and counts when in doubt. It is a line of a test's report (its
test source included) with a hit, in the function's own package (a call in another package is none), whose
code (not its comment or strings, nor the interior of a multi-line string) holds a call: the name followed by
`(` or `[`. A declaration line is no call. Which call is evidence for which function:
- a **method** (a declaration that is indented, in a `struct T`): only a call that names the declaring type
  as the receiver, `T(x).m(` or `T.m(`. Any other receiver, a variable or an unknown one included, is no
  evidence, whether or not the package declares the name twice (`a != b` is no call of `__ne__`: write
  `T(a).__ne__(b)`);
- a **free function**: only a hit `f(` in the same file, or in a file that imports the module
  (`from pkg.module import ...`, `import pkg.module`) or the name; a hit call from any other file is none. A free
  function whose name the package declares more than once has none.
A call that this cannot place counts the function as uncovered: no call graph is built, no type is inferred.

**Platform-gated functions** (`covcheck/platform_gate.mojo`). A function of the uncompiled report is also
left out when it is platform-gated: it has at least one use (its own body not counted) and **every** use is
dropped on the measured target. This direction hides code, so a use is anything that could be one: any
occurrence of the function's name as an identifier in the code of its package (tests included): a call
`name(`, `x.name(` or `mod.name(`, a function passed as a value, a method reference. Comments, strings (a
multi-line string's interior too), import lines and the name a declaration gives are not uses; an alias
(`from x import name as z`) makes every use of `z` a use of `name`; a function of the same name elsewhere in
the package that is used live keeps it counted, and a name the package declares more than once is never gated (it is
counted, as the call evidence counts it). A use is dropped when it is in a function the reports show
compiled (one of its own lines has a record), inside one of that function's compile-time arms
(`comptime if`/`elif`/`else`, `@parameter`, and the plain `elif`/`else` continuing such a chain), **and no
line of that arm has a record**: a line without a record in an arm that has others is a continuation line or
a line the compiler attributed elsewhere, and the arm was compiled. A use on the line of the `comptime if`
condition is live: the condition runs whichever arm is compiled. A use inside a platform-gated function is
dropped too, so a chain of them is gated as a whole (a fixpoint). The target is the one the reports were made
for: nothing here names x86 or arm64. Everything else counts: no use (an uncalled function), one live use
(outside every arm, in an arm that has a record, in a function no report shows compiled that is not itself
gated). Functions that use only each other, reachable only from a dropped arm, stay counted: the fixpoint
starts from nothing gated, and each function needs a dropped use. A function the call evidence already leaves
out is not reported as gated as well. The gated functions are listed with their line counts: `platform_gated`
(`package`, `path`, `function`, `line`, `lines`), `platform_gated_functions`, `platform_gated_lines` and
`platform_gated_arms` in the result JSON, and all named in the summary's "Set aside", apart from
`excluded_lines`. A package's line hold then reads: every counted line is hit, and what was left out is listed.

What is left out is reported, not hidden: `excluded_lines`, `excluded_arms` and `excluded_files`
(`package`, `path`, `lines`, `arms`) in the result JSON, and a line in the summary's "Set aside"
when any is left out. The functions stay in `unrecorded_functions_unreliable` only when no line of
theirs has a record in any report. A file the uncompiled report leaves nothing of counts the same
as one that no report names: from its source, without the lines that were left out.

So a `line` hold of a package built with `mojo_package` means: every counted line is hit, and a line
left out is one of an inlined or gated function a test was seen to call. The package's
`coverage_floor.txt` is buildrules' own figure, which leaves nothing out.

## Exemptions

A line no test can reach is exempted in the source by an end-of-line comment:
the line's comment (its first `#` outside every string literal), at the
start of the line or after a space or tab, is exactly the bytes
`# cov: unreachable`, then one space and the reason. It exempts the line it
is on and nothing else. Anything else is not a marker: `#cov:`,
`# cov:unreachable`, `# Cov: unreachable`, `# cov: unreachable:`, a `#`
right after code, a marker after a quote, inside a string literal or a
docstring (on one line or several), or after another comment's text
(`# see # cov: unreachable`). The source is lexed (`covcheck/lexer.mojo`):
`"..."` and `'...'` strings, triple-quoted strings spanning lines, a
backslash keeping the next quote from closing any string (raw strings
included, as in Python), string prefixes such as `r`; a trailing carriage
return (CRLF) is dropped first. The files measured in the reports and the
files no test compiled are read (`--source-root`).

| marker on | status | effect |
|---|---|---|
| a line recorded with 0 hits | `exempt` | the line leaves the line count, its branches the branch count |
| a line that was hit (or has no line record) with a branch never taken | `exempt branches` | the line stays counted (covered); its branches leave the branch count |
| a line that was hit, every branch on it taken | `stale` | none; a `StaleExemption` finding |
| a line with no record and no untaken branch | `no record` | none |
| any line, with no reason | `no reason` | none; an `ExemptionWithoutReason` finding |

Every marker is listed in the summary under "Exemptions (need approval)" and
in the result JSON, and is a `notice` annotation in touched packages. The
tool does not check approval: a marker with a reason takes its line out of
the counts as soon as it is in the source, and approving it is the
reviewer's part.

## The mutants file

The contract a mutation tool writes to (`covcheck/mutants.mojo`):
lines starting with `#` are comments; every other line is exactly five
tab-separated fields:

```text
<path>	<line>	<status>	<operator>	<description>
```

`<path>` is mapped like a report path; `<line>` is a number from 1 to 10^9;
`<status>` is `killed`, `survived`, `timeout` or `error`; `<operator>` is not
empty; `<description>` may be. Only `killed` kills: `timeout` and `error` are
counted apart and are neither killed nor survived. The mutation score is
`killed * 10000 / total` basis points. Each surviving mutant is a
`MutantSurvived` finding and an annotation. Refused, naming `<file>:<line>`:
a carriage return, an empty line, another number of fields, a malformed line
number, an unknown status, an empty path or operator.

The decision (`policy.bzl`, `COVERAGE_BRANCH_GATE`): once a package's
branch coverage is enforced, mutation testing is not its enforced gate;
its branch arms are. Today no build action passes `--mutants`, so
mutation never gates a package. covcheck itself does not treat mutants
apart: given `--mutants`, a surviving mutant is a `MutantSurvived`
finding, and in enforce mode any finding fails `gate` (exit 3).
Making mutation results report-only there is future work.

## Numbers and findings

All numbers are integers. A percentage is basis points,
`hit * 10000 / found` rounded down (2 of 3 is 6666, shown `66.66%`); a package
with nothing found is `n/a`. Per package: line (records found, records with
hits > 0), branch (only when the package has a branch record), mutants.

| finding | when |
|---|---|
| `BelowTarget` | line, or branch when measured, below `--target-bp`, on a metric the package does not hold (labelled `(not held)` in census mode) |
| `BranchNotMeasured` | a package (not a file: one branch record anywhere in the package clears it) with a line record has no branch record in any report (before exemptions), and no branch record file names one of its kept files, while `--target-bp` is above 0: its branch coverage cannot be shown to meet the target, so it is not passing. kcov's Cobertura has no branch data, so with kcov alone every measured package has it, and enforce mode cannot pass on line coverage alone; the summary shows the branch column `not measured`. A branch record file names every measured file its test holds code of, one with no decision with no `BRDA` (`SF:` then `end_of_record`), so a package with no decision at all whose gate reads the records does not have it: its branches are measured, with none to take (test 46's `covfull`; `covfull_unread`, whose gate does not read them, has it) |
| `NotMeasured` | a package in the run (in `gate`, the gated package) has no line record from a report and no exempted recorded line while `--target-bp` is above 0: no report covers it, or none of its paths mapped to it (the lines of files no test compiled do not make it measured) |
| `Regression` | a metric the package holds (`--held`) below `--target-bp`, in place of `BelowTarget`; or not measured (`measured_bp` null): a held line with no line record and no exempted line, in place of `NotMeasured`, a held branch with no branch record, in place of `BranchNotMeasured`. In `gate`, a package with no executable line and no exempted one (every source of the library counted: a library whose sources are all generated) has nothing to cover, and its unmeasured holds are no finding. In `report` a held package is in the run whether a report names it or not |
| `ReachedTarget` | information, never counted (`info_findings`): a metric at or above `--target-bp` that the package does not hold; it says to add the metric to the package's `coverage_held`. Not for a test-only package |
| `MutantSurvived` | a surviving mutant |
| `UnmeasuredFile` | a source file of a measured package that no report names still has lines counted (see Files no test compiled) |
| `UnrunProgram` | a file a package's `mopm.toml` names in `[targets] bins` is program source (left out of the numbers), and no test target of the package depends on the built program (see Program sources) |
| `DeclarationOnlyFile` | information, never counted: a file no report names is declaration-only and counts no line (see Files no test compiled) |
| `BranchUnmeasuredFile` | a file with a line record, in a package one of whose kept files a branch record file names, that no branch record file names and whose line report gives no branch record of its own: cov_branch_classify names every measured file its test holds code of (a decision-free one with no `BRDA`), so this file's branches were not read, and counting them as none would lift the package's branch number. A failure in enforce mode, listed in census mode, as `UnmeasuredFile` is |
| `ExemptionWithoutReason`, `StaleExemption` | see Exemptions |

Conclusion: `failure` with any `Regression`, in every mode (a hold fails
whatever the mode: [The 99% threshold and holds](#the-99-threshold-and-holds)); otherwise `neutral` in
census and neutral mode whatever was found, and in enforce mode `failure`
with any finding, else `success`.

### Test-only packages

A package that is an `--info-package DIR` or under one (`src/tests` covers
`src/tests/e2e/x`, not `src/testsuite`) is measured, counted in the totals
and shown as every package is, but held to no target: whatever the policy
would find in it (every kind above, `BelowTarget` included) is
information.
Those findings move from `findings` to `info_findings` in the result
(which also lists the measured test-only packages, `info_packages`), so
they count for no conclusion and no `gate` exit 3: a test-only package's
gate never fails on a finding, in any mode. An input covcheck refuses
(exit 1 or 2) still fails it, and so does a marker of it that holds a
metric (a test-only package holds nothing; one holding nothing, the gate's
default, is accepted). The summary's status
column says `info` (with the kinds, `info: BelowTarget`), its
findings are listed under `### Info: test-only packages, metrics to hold,
declaration-only files (N)` (with every `ReachedTarget` and
`DeclarationOnlyFile`), the target
line names the directories, the title counts them (`N info`), and the
annotations of its files are `notice` in every mode. The policy names the
directories (`COVERAGE_INFO_ONLY_DIRS`, The build gate).

## The build gate

With `-c komira.coverage=true`, every `mojo_library` on linux-x86_64 has a
coverage build (`tools/build/mojo/README.md`, "Coverage builds"):
each test's coverage binary (at -O0, or at the tests' own level for a library
with `coverage_at_test_level`, whose tests run a shared library of this build)
is run under kcov and gives a Cobertura report in repository paths
(`kcov/README.md`, "cov_run"). The gate is one more
action per library, `mojo_cov_gate` (`cov_gate`, run from
`:cov_gate`):

1. The library's sources are staged at their repository paths: every
   `srcs` file that is a source (a generated build output is not staged; a
   committed source marked `# @generated` is staged and left out by covcheck), every
   test source (a generated one at its output path in the package), and a
   BUCK file at the package's directory, so covcheck's nearest-BUCK rule
   names the package. A tests-cell package is under
   `tools/build/tests/`. Each test source is also named to covcheck
   (`--test-source`), so a welded test outside the package's `tests/`
   (`wire/tests/test_x.mojo`, a test at the package's top) is set aside as
   those under it are, not measured as the library's source.
2. `--repo-files` is every file of that tree (sorted, NUL-separated): the
   gate sees each source of the library, so a source no test compiled is an
   `UnmeasuredFile` (its executable lines count, uncovered) and a library
   with no test is `NotMeasured`; the test sources are left out of the
   numbers.
3. `covcheck gate --package <dir> --mode <M> --target-bp <N> --held
   =<held> --test-source <test>... --cobertura <report>...
   [--branch-lcov <records>...]`, one report per test (none for a library
   with no test), and for a library of `COVERAGE_BRANCH_GATE`
   (`policy.bzl`) or a fixture of the tests cell (unless it passes
   `coverage_branch_gate = False`) each test's branch records
   (`[coverage][branch_info][<test>]`, `branch/README.md`); they are in
   repository paths, so no `PKGDIR=` is given; and `--info-package
   <dir>` for a test-only package (`COVERAGE_INFO_ONLY_DIRS` below).
   `<held>` is the package's `coverage_held`, which `mojo_library` finds
   itself (its `coverage_held`; a BUCK file outside the tests cell may not
   set it), or a marker holding nothing when the package has none, as
   test 46's covlow. Its `result.json` and
   `summary.md` are the library's `[coverage][gate]`
   (`[coverage][gate][result]`, `[coverage][gate][summary]`).

**The README's examples and the `mojo_test` targets a library names** are
its tests too (`tools/build/mojo/README.md`, "Coverage builds"; line
coverage only). The README's run is one more report, `[coverage][tests][readme]`,
which names the program it ran under `buck-out/readme/`: not a repository
file, so covcheck counts it outside the repository and only the library's
lines it reached count. A library naming `coverage_tests` cannot depend on
those tests (they depend on it), so its gate is the target
`<name>_cov_gate` (as a library of the ledger's, below): it runs each
named test's -O0 binary under kcov against the library's sources
(`<name>_cov_gate[tests][<test>]`, through the same `cov_run`) and runs
the same gate over the library's reports and those
(`<name>_cov_gate[gate]`). A named test's source is staged at its
repository path: in the library's package it is a `--test-source`; in
another package it is staged with a BUCK file at that package, so its
lines are another package's, which the gate does not measure. The
library's conda package waits for that gate and those runs. A named test
must depend on the library directly and have a source main and no `args`
(a coverage run passes none), or `<name>_cov_gate` fails at analysis
(test 46's `covmt_stray_cov_gate`, `covmt_args_cov_gate`).

Exit 0 writes the gate's marker. Exit 3 (enforce mode and a finding, or a
`Regression` in any mode) fails the action with `COVERAGE GATE FAILED
(<mode>): <package> (<label> [coverage gate]): covcheck gate exited 3`, `The conda package (<name>_conda) is not
produced until its coverage meets the policy; the library and its
dependents still build.` and the summary; exits 1 and 2 (an input
covcheck refuses, bad usage) fail it in every mode with `COVERAGE GATE ERROR`
and covcheck's message: a malformed held marker fails a census gate too
(test 46's covbad). Census and neutral mode fail on no finding but a
`Regression`: a library under the target on a metric its package holds in
`coverage_held` (test 46's covheld).

**What the gate blocks: the shipped package, nothing else.** The library's
conda package (`<name>_conda`, `tools/build/package/conda.bzl`: both its
`conda_join` and its `conda_release_join`, the `[release]` an uploader
reads) waits for the gate's marker and every coverage run's, which the
library hands it in its `MojoCoverageGateInfo`: a test failing at -O0 or
under kcov leaves the conda package unbuilt with coverage on, and so does a
failing gate (any finding in enforce mode; a `Regression` in every mode). A gate that reads branch records waits for
every branch coverage action of the library's tests, so for such a library
a test failing instrumented, or a branch the classifier refuses, leaves the
conda package unbuilt as well, in every mode. A library with no test has a
gate too (`NotMeasured`), and its conda package (a refused one, since it
has no test) waits for it as well.

The library itself does not wait: its package (`mojo_gate_join`) waits for
its tests alone, as with the switch off, so the library builds, and every
dependent compiles and runs its tests against it, whatever the library's
coverage. A red coverage run or gate keeps the package it measures from
shipping and is on no other target's path (test 46: `covlow_user` builds
against `covlow`, whose gate is red). With the switch off nothing waits for
them. Bundles and OCI images (`tools/build/package/defs.bzl`) do not wait
for the gates of the libraries their program is built from: a program's
libraries are not packages it ships.

**Platforms.** Coverage is measured on linux-x86_64 and never on another
platform (decided: `coverage-linux-x86-64` in
`tools/build/platforms/limits.tsv`; kcov and the LLVM pieces of
branch coverage are pinned for linux-x86_64 only). On another target
platform `-c komira.coverage=true` is a no-op, not an error: the coverage
attributes are None (a `select` in `tools/build/mojo/coverage.bzl`), so a
library and a shared library have the actions they have with the switch
off, and no `[coverage]` (test 41's `coverage_platforms.sh`, on
darwin-arm64).

**Shared libraries.** A `mojo_shared_lib` has a gate too, over its
drivers' reports (each driver run under kcov measuring the library it
loads; `tools/build/mojo/README.md`, "Coverage builds") and its own
sources, in `COVERAGE_SHARED_LIB_MODE` (`policy.bzl`), census: its line
coverage is reported, never enforced. That is its own constant, so moving
`COVERAGE_MODE` to enforce moves no shared library; `enforce` there, or as
any `mojo_shared_lib`'s `coverage_mode` (a fixture of the tests cell
included), is refused in analysis (test 46). Nothing waits for
a shared library's coverage runs or gate: it ships no conda package, and
its published file waits for its release gate alone. Its gate is reported
when its `[coverage]` is built by name: the coverage workflow
(`.github/ci/coverage_measure.sh`) selects `mojo_library` targets only, so
no workflow reports a shared library's gate yet. That gate counts the
library's own sources (its C ABI layer), not the code compiled into it
from its Mojo dependencies (an engine's), which their own tests measure in
their own gates; what a test that loads the library runs of them is in
[The linked census](#the-linked-census).

**Policy** (`policy.bzl`): `COVERAGE_MODE = "census"` and
`COVERAGE_TARGET_BP = 9900`, and `COVERAGE_INFO_ONLY_DIRS = ["src/tests"]`:
test-only packages (`src/` holds what komira ships, and its test-only
packages are under `src/tests/<kind>/`: e2e tests, conformance suites, test
helpers). A library whose package's directory, relative to its cell's root,
is one of these or under one is held to no target: the rule passes its
package to covcheck as `--info-package`, so it is measured and shown (the
gate's summary and result, and the check run `coverage`) and what
covcheck finds is information, never a finding (Test-only packages): its
gate never fails on a finding, in any mode, so its conda package is never
held back by a finding (a test failing at -O0 or under kcov, or an input
covcheck refuses, still holds it back), and it holds no metric. An
entry must be a relative directory (no empty, `.` or `..` segment, no
trailing `/`): `tools/build/mojo/coverage.bzl` fails at load otherwise,
and `coverage_measure.sh` refuses the line. The rule is a path prefix, not a list of packages: a new
package under `src/tests/` is test-only with no edit here, and one
anywhere else is held to the target (`src/testsuite` included: the match
is at a path-segment boundary). Test 46 builds a library of
`tests//src/tests/coverage` (the tests cell's `src/tests`) below the target
green in enforce mode, beside the same library red elsewhere. A fixture of the `tests` cell may name another mode
(`coverage_mode`), and with it its own gate directory (`coverage_gate`, a
`cov_gate_dir` with another script) and held marker (`coverage_held`); anywhere else they are
refused at load, and at analysis (a BUCK file calling the rule itself) a
mode other than the policy's, a link, run, branch or gate directory other
than komira's, a gate reading branch records (`coverage_branch_gate`) for a
library not in `COVERAGE_BRANCH_GATE` or not reading them for one in it, a
held marker not named `coverage_held`, or coverage runs with no gate
for a library not in the ledger is refused.
These refusals are outside the
tests cell, so test 46 cannot plant them there: test 7
(`tests/functional/umbrella_cache.sh`) plants each in a consumer
repository's own cell.

**Before enforce.** Enforce mode is not reachable with kcov alone, so it
is not a one-line change today:
- kcov reports no branch, so every measured package whose gate reads no
  branch records (every library but those of `COVERAGE_BRANCH_GATE`;
  `coverage_branch_gate` in `tools/build/mojo/coverage.bzl`) has
  `BranchNotMeasured` (below) and fails in enforce mode whatever its line
  coverage. Enforce needs that list to hold the libraries (the classifier
  refuses shapes most libraries have today; `branch/README.md`), or a
  decided split of the target into a line target and a branch target that
  stays 0 until then.
- A library whose sources are all generated (a `mojo_aws_client` or
  `mojo_gcp_client`: its hand-written sources pass through the generator
  too) stages no source, so its gate is `NotMeasured` and fails in enforce
  mode; its hand-written code is never measured. It needs measuring (by
  its repository path) or a documented exemption. A library whose
  generated sources are committed files marked `# @generated` on their first
  line (see "Generated sources" above) leaves those files out of its
  numbers; a library with nothing else to measure is `NotMeasured` all the
  same, and its hand-written files are measured.
- **Open decision: files only a README or a `coverage_tests` run reaches,
  in a library whose gate reads branch records.** Those runs give line
  coverage only, so such a file has line records and no branch record:
  `BranchUnmeasuredFile` (listed in census mode, failing in enforce mode).
  `scalar_arithmetic` has four such files (its README reaches them,
  its one test does not). Before enforce, decide between branch records for
  those runs, a test that reaches the files, or accepting the finding; the
  gate does not change this today.

**The ledger** (`COVERAGE_NO_GATE` in `policy.bzl`): the gate
runs `covcheck_bin`, so the Mojo libraries `covcheck_bin` depends on
(`covcheck` and `json`; the tool that runs the examples of their
README is Zig) cannot have the gate as an action of their own:
the library would depend on the gate's directory, which depends on
`covcheck_bin`, which depends on the library. That is a cycle of configured
targets (a dependency of the rule, whatever waits for the gate's output),
so it stays with the gate blocking only what ships. Each has a row with its
reason; their gate is the target `<name>_cov_gate`, the same action over
the library's `MojoCoverageGateInfo`, which their conda package waits for
(with their coverage runs, as every library's does). `no_gate.bxl` fails
unless the ledger names exactly the Mojo libraries `:cov_gate` depends on,
the ledger is within the frozen list `COVERAGE_NO_GATE_CEILING` of
`policy.bzl` (so it only shrinks: a new row also needs a reviewed edit of that list), and each
one's conda package waits for its gate (test 46).

```sh
./buck2 bxl //tools/build/coverage/no_gate.bxl:check -c komira.coverage=true
```

`no_gate_check` gives the same verdict from a buildrules query of the graph
(`buck.type`, `buck.deps` and `coverage_gate` of every target of the cell) and
the ledger written as `no_gate_ledger.tsv`. The pull request's check runs it
beside `no_gate.bxl` (`tools/build/side_by_side/README.md`).

A check that builds only the libraries a change affects sees no coverage
failure unless it also builds their conda packages (`<name>_conda`, an
rdep of the library in its own package), which wait for every gate,
`<name>_cov_gate` included:

```sh
./buck2 build komira//src/retry:retry_conda -c komira.coverage=true
```

**Branch coverage**: kcov reports none; the branch records of `branch/`
are the source, read by the gate of a library of `COVERAGE_BRANCH_GATE`
(`policy.bzl`, each row with its evidence: every library whose tests'
branches all classify and hold an arm, as the sweep of every library found
them, among them `retry`, whose census gate reads 73 of 74 arms,
and `json`, whose `json_cov_gate` reads them) and of every
fixture of the tests cell
but those passing `coverage_branch_gate = False` (test 46's
`covfull_unread`).
Every other measured package has `BranchNotMeasured`; in census mode it is
listed, in enforce mode it fails. Line coverage alone is never read as
meeting a line-and-branch target. The finding is per package: a package
one of whose files has a branch record does not have it; a package with no
decision at all, whose records name its files with no arm, has its
branches measured with none to take. In a package whose branch records are
read, a file with line records that no branch record file names is
`BranchUnmeasuredFile`: its branches were not read, so the package's
branch number would leave it out. The
check run `coverage` (`coverage_measure.sh`, [The coverage
workflow](#the-coverage-workflow)) reads the same branch records for the
same libraries, so for a library of `COVERAGE_BRANCH_GATE` its summary
shows the branch number the gate measures (unless the records or the gate
failed to build: then it lists the library as branch not measured).

```sh
./buck2 build 'komira//src/retry:retry[coverage][gate]' -c komira.coverage=true
```

## The 99% threshold and holds

The target is one number for every package, `COVERAGE_TARGET_BP` in
`policy.bzl`: 9900 basis points (99.00%) of line and of branch coverage.
Below it a package reports `BelowTarget`, which fails nothing in census
mode. A package that reached it on a metric is held there: its own file,
`<package>/coverage_held`, names each metric it holds, one per line,
`line` or `branch`, after any `#` comment lines, with no number (so a
change to one package's holds touches that package's directory alone).
Anything else is refused naming the line, a number, another word or a
metric twice, by covcheck and, for every package, by the census check. A
held metric of a test-only package is refused by covcheck only (its gate
fails); the census check does not look for it. A package with no file
holds nothing.
A held metric below the target, or not measured, is a `Regression`, whose
conclusion is `failure` in census and neutral mode too, so its gate fails
and its conda package is not built (the library and its dependents still
build). A package that does not hold a metric it reached gets a
`ReachedTarget` notice saying to add it; the census check refuses such a
package ([The census](#the-census)), and `census_files split` adds the
metric when the census is refreshed. A metric is held per package and per
metric: most packages have no branch measurement (only the libraries of
`COVERAGE_BRANCH_GATE` read branch records), so a package holds `line`
alone until its branches are measured at the target.

**A hold is never dropped.** The per-change check refuses a change that
drops one: the selector (tools/build/ci/affected.bxl, which the pull request
check runs) reads each changed `coverage_held` at the change's
base and at its head, and answers BROKEN, which fails the check, naming
each metric the base held that the head does not: a line taken out, or the
file deleted while its package stays. A new file, a metric added, and a
file deleted with its package are no refusal.

The gate reads its package's file (`--held F`); the coverage workflow gives
covcheck the file of each package it measured (`--held <package>=<file>`).
In `report` a held package is in the run whether a report names it or not,
so a hold cannot be escaped by dropping a package's tests or report.

## The census

The census of every library under `src/`, the holds it adds and how to
refresh them are in `tools/build/coverage/census.md` in the repository.

## The linked census

A test that loads a shared library of this build (a `mojo_library` whose
`lib_dirs` names a `mojo_shared_lib`'s `[mojo_host_dist]`) runs code of the
libraries compiled into it, and no report of the test or of those libraries
counts it: the shipped library has no line tables. Each such test has one
more run, `[coverage][linked][<test>]`, against the shared library's coverage
build ([Coverage builds](https://github.com/komira-ai/komira/blob/main/tools/build/mojo/coverage.md)),
whose report names every source by its repository path. A line is counted for the package that owns the
file, whichever test ran it.

It is information: it changes no package's own numbers, no gate reads it, and
nothing is held to a target.

`linked.bxl` builds what a change needs:

```sh
./buck2 bxl komira//tools/build/coverage/linked.bxl:runs -c komira.coverage=true \
    @tools/build/coverage/linked_packages.args @packages.txt > runs.tsv
```

`packages.txt` is the changed packages' repository directories, one per line.
A loading library is built when one of them is its own package, the shared
library's, or that of a library compiled into the shared library; then all of its
linked runs are built, and the coverage runs of the tests of each changed package that is
compiled in. When none is reached nothing is built or printed. A run that does
not build is a `failed` record, never a failure of the script.

`covcheck linked --runs runs.tsv` reads the records, one per line, the fields
separated by a tab; any other line is an input error (exit 1):

| record | meaning |
|---|---|
| `library LABEL` | a shared library the runs load |
| `main PATH` | the repository path of its main source: a linked report that names none of them is of a test that loaded no shared library, and its lines are in no row |
| `owner PACKAGE` | a package with a library compiled into one |
| `unattributed IMPORT` | a library compiled into one whose sources the build does not know |
| `linked NAME FILE` | the report of a linked run |
| `own NAME FILE` | a report of a changed package's own tests |
| `failed NAME` | a run that did not build |

The summary has a row for each package that a linked report names a source of:
its executable lines (as `report` counts them) that its own tests ran, that the
linked tests ran, that only the linked tests ran, and that either did. A package
with no `own` report, which is one the change does not touch or one of whose
tests failed to build, reads `not measured here`, not 0. Below the table it names
the runs that did not build, the linked runs that measured no shared library, the
packages compiled in with no line in any linked run, and the libraries with no
sources. The JSON (`--result-out`) holds the same, with `null` where the summary
says `not measured here`:

```mojo
from std.testing import assert_equal
from covcheck.analyze import FORMAT_COBERTURA, Input, Sources
from covcheck.linked import linked_census, linked_json, linked_summary, parse_linked_runs
from covcheck.paths import repo_files_of

var runs = parse_linked_runs("library\t//src/so:so\nmain\tsrc/so/abi.mojo\nlinked\tt\tt.xml\n", "runs.tsv")
var xml = (
    '<coverage><class filename="src/low/a.mojo"><lines><line number="1" hits="1"/>'
    '<line number="2" hits="0"/></lines></class>'
    '<class filename="src/so/abi.mojo"><lines><line number="1" hits="1"/></lines></class></coverage>'
)
var reports: List[Input] = [Input(FORMAT_COBERTURA, "", "t.xml", xml)]
var files: List[String] = ["src/low/BUCK", "src/low/a.mojo", "src/so/BUCK", "src/so/abi.mojo"]
var sources = Sources("")
sources.texts["src/low/a.mojo"] = "a\nb\n"
sources.texts["src/so/abi.mojo"] = "a\n"
var census = linked_census(runs, reports, List[Input](), repo_files_of(files), sources)
assert_equal(census.packages[0].package, "src/low")
assert_equal(census.packages[0].linked_hit, 1)
assert_equal(census.packages[0].found, 2)
assert_equal(linked_summary(census, runs).count("not measured here"), 2)
assert_equal(linked_json(census, runs).count('"own_hit":null'), 2)
```

What it does not count: a README's examples, which have no linked run; a
shared library's gate drivers, which are in that library's own gate; and
generated sources, which no report measures.

A test that loads a shared library may also link one of the libraries compiled
into it. A line of that library counts whichever copy ran it, since the report
names both by the one repository path.

## Outputs of `report`

**Changed lines** (`covcheck/annotate.mojo`), informational
only (no threshold): the added or modified new-side lines of the diff, keyed
by new path (a rename moves lines to the new path; a pure rename, a deletion,
a binary file and a mode change add none; git's C-quoted paths are
unquoted), in files of measured packages whose extension is one of the
measured files'. Each is covered, uncovered, exempt, or not instrumented (no
record, including a file absent from the reports), never counted as covered.
A carriage return inside a hunk body is file content (a CRLF file's changed
line) and is kept. The diff reader (`covcheck/diff.mojo`) refuses, naming
`<diff file>:<line>`: text before the first `diff --git`, a line that is no
diff header or hunk line, a carriage return outside a hunk body, a hunk
before `+++`, a hunk body that disagrees with its counts, a hunk line number
above 10^9, a path without the `a/`/`b/` prefix, a malformed quoted path.

**Touched packages**: the package of every path the diff names, old and new:
the `---`/`+++` paths, `rename from`/`rename to`, `copy to`, and the paths of
the `diff --git` line when they can be told apart (each quoted, or the same
path twice), so a binary file, a mode change and an empty new or deleted file
touch their package too. A copy's source is unchanged and touches nothing.

**Annotations** (one list, sent 50 per request): for every measured file of
every touched package, changed files first, each group by path then line:
`Line not covered` per run of uncovered lines (a run continues over lines
with no record and breaks at a covered or exempt line), `File not compiled
into any test` per run of consecutive executable lines not exempted of a
file no test compiled, `Branch not covered`
per line some of whose branches were not taken (`k of n branches taken on
this line`), `Mutant survived` per surviving mutant, `Coverage exemption`
(`notice`) per marker. Level `warning` in census and neutral mode, `failure`
in enforce mode; `notice` in every mode for a test-only package's files.

The check run carries the first `--max-annotations` (default 1000) of that
list, in that order, and the summary then says
`N annotations omitted (cap M); the full list is in the annotations file`
(or, without `--annotations-out`, that the full list was not written).
The order is what makes the cap safe: the changed files come first, so the
lines the change touched keep their annotations
when a large package's other files are cut. `--annotations-out` writes the
whole list, uncapped.

**Summary** (`covcheck/summary.mojo`): a title line
(total line and branch, changed lines), the caveat above, the mode, the
annotations the cap left out (only when it left some out), a table of
every measured package (touched first: line, branch, mutants, held, status)
and a total row,
the findings, the exemptions, the changed lines with at most 200 uncovered
ranges listed (the rest counted), and what was set aside (files outside the
repository, test sources, mutants). The check run carries it cut at a line
end to GitHub's 65535 with a closing line saying how many bytes were left
out and that the `--summary-out` file has it whole (the result JSON holds
every number, not the summary text).

**Check run** (`covcheck/checkrun.mojo`): `000.json` is
the body of `POST /repos/{owner}/{repo}/check-runs`
(`name`, `head_sha`, `status: "in_progress"`, `output` with `title`,
`summary` and the first 50 annotations); `001.json`, ... are the bodies of
the PATCHes that follow (`output` with the next 50), the last one also
`status: "completed"` and `conclusion`. There is always at least one PATCH:
0 to 100 annotations make two files, 120 make three, 1000 (the default cap)
make 20. Sorted file order is send order. The title is cut to 255 bytes.

For the poster: GitHub's secondary rate limits apply to these
content-creating requests. Send the files one at a time, in order (never
in parallel), at no more than about 80 per minute; the default cap bounds a
run at 20 requests (1 POST and 19 PATCHes).

**Result** (`covcheck/result.mojo`): `conclusion`,
`mode`, `target_bp`, `total`, `diff`, `touched_packages`, `packages`,
`findings`, `exemptions`, `unrecorded_functions` and
`unrecorded_functions_unreliable` (report only: see "Functions with no
recorded line"), `excluded_lines`, `excluded_arms` and `excluded_files` (see
"The code no test compiled") and the set-aside counts; `gate` writes `package`
in place of `total`, `diff`, `touched_packages` and `packages`. A percentage
that does not apply is `null`; a package's `held_line` and `held_branch`
say what it holds. A package's `files` counts every
file in its numbers and `unmeasured_files` those that raised
`UnmeasuredFile` (no report gave them a record, and a line is left counted); a
finding about a whole file has `line` 0, and `count` is the lines an
`UnmeasuredFile` counts (`null` for every other finding).

## The coverage workflow

`.github/workflows/coverage.yml` (workflow `coverage`) runs on each push to
`main` and shows, on the merged commit, the line coverage of what the push
touched, and the branch coverage of the libraries whose
gate reads branch records, as the check run `coverage`: covcheck's summary and
its annotations on the commit's lines. It is
informational: it runs after the merge and on no pull request, so it blocks
nothing, and a drop is fixed forward. Its conclusion is `neutral` in census
mode (the policy's today), and `failure` when a measured package is under
the target on a metric it holds (a `Regression` fails in every mode).
Switching coverage on in `pr / check` waits for the tree-wide sweep of tests that fail at
`-O0` or under kcov: today such a library's conda package is unbuilt in a
coverage build (its dependents build). Of a package built with buildrules' `mojo_package`, `pr / check`
builds `:coverage` only where its `:coverage_floor` reads it; a package with no `coverage_floor.txt` is
measured here alone ([tools/build/ci/README.md](https://github.com/komira-ai/komira/blob/main/tools/build/ci/README.md#the-bxl-selector-affectedbxl), `unfloored_coverage_pattern`).

A run measures its whole push: from `main` before it to the merged commit,
which for a push of one merge is that commit against its first parent, and for
a merge queue group that reached `main` in one push is every merge of the
group. The workflow has no concurrency group, so a newer merge neither cancels
nor replaces a run; runs overlap instead. Why, and what was weighed, is in the
workflow's header.

Job `measure` (`contents: read`, and `id-token: write` for the farm
connection) checks out the merged commit with its history and
runs `.github/ci/coverage_measure.sh` (its header has the details):

1. the diff from the base (`main` before the push) to the merged commit,
   as `--diff` above;
2. the packages of the changed paths (old and new), each the nearest
   directory holding a BUCK file, leaving out the paths of the other cells'
   directories (the `tests` cell's libraries are fixtures, some failing by
   design);
3. the `mojo_library` targets of those packages, each with its
   `coverage_branch_gate` (`buck2 uquery -c komira.coverage=true
   "kind('^mojo_library_rule$', set(//<package>: ...))" --output-attribute
   '^coverage_branch_gate$'`): whether its gate reads its tests' branch
   records. The attribute is what mojo_library sets from
   `COVERAGE_BRANCH_GATE` and the gate reads, so the script's list is the
   gate's own rather than a second parse of `policy.bzl`. The packages built
   with buildrules' `mojo_package` are listed too, as the `:coverage` target
   of each (`kind('^mojo_cov_summary_rule$', ...)` with its `branches`
   attribute, `--output-attribute '^branches$'`); they have no branch gate and
   no `coverage_tests`, and have branch records (`:coverage[branches]`) unless
   the attribute is empty (the package's tests link a native library);
4. one `buck2 build -c komira.coverage=true --keep-going --build-report F
   '<library>[coverage][tests]'...` of all of them, with
   `'<library>[coverage][branch_info]'` beside each library whose gate reads
   branch records (the farm builds them in parallel; that gate already
   waits for those records): their tests' reports, their gates and those
   branch records. Each library's verdict is its entry in the build report
   (one per library, both sub-targets' outputs in it): `SUCCESS`, or `FAIL`
   with only errors of its own gate's action (`mojo_cov_gate` owned by the
   library: an enforce finding or a gate error) or of its own branch
   coverage actions (`mojo_emit_cov_bc`, `mojo_cov_pgo_link`,
   `mojo_cov_branch_run`, `mojo_cov_branch_annotate`,
   `mojo_cov_branch_classify`; the cases hold this list equal to
   `coverage_branch.bzl`'s), every run built, is measured, from the entry's
   `cov/tests/*.xml` paths (`--show-output` prints no path for a sub-target
   with several outputs; buck2 lists what did build for a failed target
   too). Any other failure lists the library as `not measured (coverage
   build failed)`, in the summary and in the check run's summary, and none
   of its reports is used; the job stays green. A dependency's failed run
   or gate does not reach the library's runs (nothing of a library waits
   for coverage, only its conda package does), so a library is measured
   whatever its dependencies' coverage. A measured library whose records are
   read gives its entry's `cov/branch/*.info` paths when the entry is
   `SUCCESS` (one per report of a test, the README's `cov/tests/readme.xml`
   left out: its run has no branch records; another count fails the job,
   as a tool error). The README's report is read like a test's. For a
   library naming `coverage_tests` (a second query,
   `attrregexfilter(coverage_tests, '.', ...)`), the same build also asks
   for `<name>_cov_gate[tests]`, the runs of those tests: that entry must
   be `SUCCESS` (else the library is not measured) and its
   `cov/tests/*.xml` are the library's reports too, so the check run reads
   what its gate reads. When its branch coverage actions failed, or its gate did (which
   reads the same records with covcheck, so `report` could refuse them
   too), none of its records is read and it is listed as `branch not
   measured`, with the reason, in both summaries; the job stays green. A
   `mojo_package`'s `:coverage` is built as `<label>[reports]`, with
   `<label>[branches]` beside it when it has branch records: its entry's
   `*.cobertura.xml` paths are its reports (one kcov report per test, in
   repository paths) and its `__info__/*.info` paths its branch records (one
   lcov file per test, in repository paths, from the compiler's IR; the count
   is checked like a library's); `SUCCESS` is measured, and any failure, a
   library source in no report included or a branch record the classifier
   refused, lists it as not measured (the entry is one, so its lines too). The reports also hold each
   test's own `tests/` source, which `covcheck` sets aside as a test source, so
   the package's numbers are its library's sources (the same as `coverage.txt`'s
   total);
5. `covcheck report` over the reports of the libraries measured and their
   branch records (`--branch-lcov`), with the
   policy's mode and target, each directory of its
   `COVERAGE_INFO_ONLY_DIRS` as an `--info-package` (the root cell's root
   is the repository's, so a directory relative to it is a repository
   directory; a test-only package's findings are information, so they
   neither fail the check run in enforce mode nor annotate above `notice`),
   `git ls-files -z` as `--repo-files`, the head
   as `--head-sha`, and the `coverage_held` of each measured library's
   package only, as `--held <package>=<file>` (a held package is in the
   run, and one not measured here would read as a `Regression`). For a
   `mojo_package`'s package with branch records the file is its `coverage_held`
   as it is, so a held `branch` is read against the records' figure; for one
   without (its tests link a native library) it is a copy without the `branch`
   line, because a held branch with no records is a `Regression`. With no
   report at all (no library touched, none
   measured, none has a test, or the query failed), the script writes the
   summary and a neutral two-body check run itself, in covcheck's shape.

It writes the summary to the job's step summary and uploads the bodies,
`summary.md`, `result.json`, `annotations.json` (every annotation) and the
lists of libraries (touched, reading branch records, not measured, branch
not measured) as an artifact, and no build log (a job log is masked for
the farm's address; an artifact is not).

Job `linked` runs after `measure` and beside `post`, which does not wait for it,
and adds [the linked census](#the-linked-census) of the changed packages (step
2's list, an artifact of `measure`): `linked.bxl` builds the runs, and `covcheck
linked` appends its table to the job's own summary page and writes `linked.json`,
the job's artifact. None of it is in the check run. When the change reaches a
library compiled into a shared library, this is where that shared library's
coverage build is compiled, once for the push; libkomira's takes over an hour.

Job `post` has `checks: write` and nothing else. It checks nothing out and
runs no file of the repository's tree: it downloads the artifact and sends the
bodies with `gh api`, `000.json` as the POST for the merged commit and every
later body as a PATCH, in file order, one second apart. The poster is
written in the workflow (between its `# post_checkrun:` marker lines) and
first checks the bodies' shape: numbered from `000.json` with no gap,
`000.json` naming the check `coverage` and the merged commit, the last body
completing the run. This is a check of shape, not a trust boundary. A
failed POST sends nothing more; a failed PATCH fails the job. The poster
keeps the created run's id in a file until its last PATCH; the job's last
step (`if: failure() || cancelled()`, its function between the
`# complete_checkrun:` markers) PATCHes a run that file still names to
completed, `neutral` with the title `coverage: posting failed`, or
`cancelled` when the job was cancelled, so that no run stays in progress
on the merged commit. A cancel that
ends the job before that step's PATCH is sent still leaves the run in
progress. The artifact has one name in every attempt of the run
(`coverage-<merged commit>`, uploaded with `overwrite`), so "Re-run failed jobs"
on `post` alone finds what the first attempt's `measure` uploaded.

What only a run on GitHub shows: the welded cases (`//:coverage_ci_cases`,
`.github/ci/tests/coverage_ci_cases.sh`) run the poster and the completing
function against a stand-in `gh` over bodies the real covcheck wrote for 0,
1, 51 and 120 annotations; the measure script against stand-ins for git
and buck2 (whose query answers and build reports have buck2's shape; two
reports are ones buck2 wrote, for a library failing in its gate alone and
for one whose branch records failed to build beside its built runs) with
the real covcheck, a listed library's branch records included; and they hold the workflow's text for the calls and the artifact
name. First seen on a real push to `main`: GitHub's API answers, the
artifact's round trip and a re-run of `post` alone, whether the `if:`
conditions run the completing step after a failure, a cancel or a
timeout, the farm build of real coverage targets from the runner, how GitHub
draws the annotations, and which check suite the run is drawn under (a run
created with the workflow's token joins a GitHub Actions suite of the
commit, possibly shown beside another workflow's jobs). The cases run under busybox
`sh` and `awk`; on the runner the measure script runs under dash and mawk
and the poster under bash.

Welded tests outside a package's `tests/`
(named to `gate` with `--test-source`) have no `report` flag yet, so the
check run counts them as that package's source where its gate does not.

## Example

```mojo
from std.testing import assert_equal, assert_true
from covcheck.exempt import marker_in
from covcheck.text import basis_points, render_bp

var m = marker_in("    abort()  # cov: unreachable the caller checked n > 0")
assert_true(m.found)
assert_equal(m.reason, "the caller checked n > 0")
assert_true(not marker_in("    abort()  #cov: unreachable no").found)
assert_equal(render_bp(basis_points(2, 3)), "66.66%")
```

## Mutation score

The branch-strength measure where branch coverage is not enforced
(report-only): what a mutant is, how they are sampled and built, and the
score are in `tools/build/coverage/mutation.md` in the repository.

## Tests

Welded in `:covcheck` (see the comment per test in `BUCK`), over
hand-made fixtures in `tests/fixtures/`, including a
trimmed real kcov report (sandbox and content hashes replaced) and an
end-to-end case whose summary is compared byte for byte with
`tests/fixtures/e2e/summary.md`.
