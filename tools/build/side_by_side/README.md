# The BXL scripts and their buildrules-query twins

Each BXL script below has a twin. The twin reaches the same verdict from a
`buildrules uquery --json` of the graph store that `buildrules graph from-buck2`
makes, followed by a small Zig program that reads the query's JSON. The pull
request's check runs each script and its twin on the same checkout, and the
step fails on any difference that [`exclusions.tsv`](exclusions.tsv) does not
list. `release/darwin_analysis.bxl` configures for macOS, which no pull request
does, so release-macos.yml runs that one beside its twin, after its analysis
step (`--set macos`).

## What each script answers

**`release/darwin_analysis.bxl`.** Does every target of the macOS release set
(the macOS libraries, the Python harness tests, the release's directory, the
macOS npm targets) configure and analyse for its platform, with the committed
list of `release/darwin_src` current and `so_exports` reached by the tools its
actions run? It prints one line per target if so, and otherwise refuses with
the first failure.

**`release/darwin_src.bxl:generate`.** Which library targets of `//src` does
the macOS build of every library build, the query `kind(DARWIN_SRC_KINDS,
DARWIN_SRC_SCOPE)` less `DARWIN_SRC_EXCLUDED`? It writes one empty file per
library, `darwin_src/<cell>/<package>:<name>`, and prints the directory.

**`tools/build/ci/cases.bxl:run`.** Do the cases of the check set's generator and
guard hold, over Starlark tables and over the real graph (the fixture package,
the task trees, the real tasks package, the macOS list, the `EXCLUDED` rows)?
It prints one line if every case passes, and otherwise refuses with the count
and each failed case.

**`tools/build/ci/targets.bxl:generate`.** Which targets of the check set are
its roots: the checks of `UNIVERSE`, less `EXCLUDED`, that build for the host
platform and that no other check depends on? It writes one empty file per
root, `roots/<cell>/<package>:<name>`, or under `test_roots/` for a test, and
prints the directory.

**`tools/build/rerun/check.bxl`.** Does every label named by
`-c komira.rerun=<label>#<n>,...` name a target whose rule runs its test
actions again under `KOMIRA_RERUN`? If so, it prints one `rerun:` line for each
label. If not, it refuses the value and names the first label that fails, or
says why the value cannot be parsed.

**`tools/build/coverage/no_gate.bxl`.** Does the ledger `COVERAGE_NO_GATE`
(`tools/build/coverage/policy.bzl`) still name exactly the Mojo libraries in
the closure of `komira//tools/build/coverage:cov_gate`, and no rows beyond its
frozen list `COVERAGE_NO_GATE_CEILING`? It also checks that none of those
libraries has a gate of its own, and that each library's `<name>_cov_gate` is
waited for by its conda package. It prints one line if so; otherwise it refuses
with the rows and targets that fail.

**`tools/build/readme_e2e/cases.bxl:run`.** Do the README e2e guard's cases hold,
and does the release's staged set reach the farm as `STAGED` says (`stage` and
`assembled` name the real targets, and `:taken` takes `:set`)? It prints one
line if every case passes, and otherwise refuses with the count and each failed
case.

| old path | new command | output that must match |
|---|---|---|
| `release/darwin_analysis.bxl:check` under `--config-file release/darwin_analysis.buckconfig` (release-macos.yml, `--set macos`) | `buildrules uquery 'kind("<kinds>", komira//src/...)' --json` and `buildrules uquery 'komira//...' --json --output-attribute '^buck\.deps$'` over the store of the uquery under the same config file, then `darwin_analysis_check answer --data twins_data.tsv --query libraries=<json> --query graph=<json>` ([`release/query/`](../../../release/query/)) | the verdict (exit 0 or 3), and a refusal's message; the stdout of an accepted run is not compared, since the script prints configured labels |
| `release/darwin_src.bxl:generate` | `buildrules uquery 'kind("<kinds>", komira//src/...)' --json`, then `darwin_src_list answer --data twins_data.tsv --query libraries=<json> --out <dir>` ([`release/query/`](../../../release/query/)) | the paths of the files under the directory the script prints and under `<dir>` |
| `tools/build/ci/cases.bxl:run` | the queries `ci_cases_check queries --data twins_data.tsv` prints (the fixture package, the task trees, the real tasks package, each `EXCLUDED` row, the macOS list, the platform), then `ci_cases_check answer --data twins_data.tsv --query <name>=<json>...` ([`ci/query/`](../ci/query/)) | exit 0 and the same stdout (`cases: table and real cases all passed`), or exit 3 and the same first line |
| `tools/build/ci/targets.bxl:generate` | a `buildrules uquery` of the scope of each cell of `UNIVERSE`, less `EXCLUDED`, printing `^(buck\.type\|buck\.deps\|labels\|target_compatible_with)$`, and of the platform, then `ci_roots answer --data twins_data.tsv --query scope_komira=<json> --query scope_tests=<json> --query platform=<json> --out <dir>` ([`ci/query/`](../ci/query/)) | the paths of the files under the directory the script prints and under `<dir>`, less the `line` rows of `exclusions.tsv` |
| `tools/build/rerun/check.bxl:check` under `-c komira.rerun=V` | `buildrules uquery 'komira//...' --json --output-attribute '^(buck\.type\|_rerun)$'` over the store of `buck2 uquery --output-all-attributes --json '//...' -c komira.rerun=V`, then `rerun_check --rerun V --query <json>` ([`rerun/`](../rerun/)) | exit 0 and the same stdout (the `rerun:` lines), or exit 3 and the same message: the BXL `error:` line without `error: ` and `fail: `, against the twin's one stderr line |
| `tools/build/coverage/no_gate.bxl:check` under `-c komira.coverage=true` | `buildrules uquery 'komira//...' --json --output-attribute '^(buck\.type\|buck\.deps\|coverage_gate)$'` over the store of the same uquery under `-c komira.coverage=true`, then `no_gate_check --query <json> --ledger no_gate_ledger.tsv` ([`coverage/`](../coverage/)) | the same, with the stdout being the one success line |
| `tools/build/readme_e2e/cases.bxl:run` | `buildrules uquery 'komira//release/staged_set:taken' --json --output-attribute '^(buck\.type\|buck\.deps)$'`, then `readme_e2e_cases_check answer --data twins_data.tsv --query taken=<json>` ([`readme_e2e/query/`](../readme_e2e/query/)) | exit 0 and the same stdout (`readme_e2e cases: all passed`), or exit 3 and the same first line |

`no_gate_ledger.tsv` is written by `:tools` from `COVERAGE_NO_GATE` and
`COVERAGE_NO_GATE_CEILING`, so the twin reads the same ledger as the script.
`twins_data.tsv` is written by `:tools` from the constants the target-list
scripts load (`twins_data` in [`defs.bzl`](defs.bzl)), so each twin reads the
same tables as its script.

What a twin of a target-list script holds, and what stays with its script, is
in its package's README. In short: a twin holds what the unconfigured graph
shows. The table cases of Starlark functions, the cases that read providers or
configured sources, and the selector's cases stay with the scripts. A failing
`cases.bxl` therefore counts more failed cases than its twin, and the first
lines differ. The pull request's check fails on the script's own step either way.

## How the twins read the graph

- **Why `_rerun` stands in for `RerunInfo`.** check.bxl asks analysis for
  `RerunInfo`. Every komira rule that calls `rerun_env` declares the hidden
  attribute `_rerun`, and that attribute's default is `[komira] rerun`. The
  unconfigured graph therefore shows `_rerun == V` on exactly the targets
  whose test actions take `KOMIRA_RERUN` under that value. buildrules' own
  rules carry a `_rerun` read from `[buildrules] rerun`, which is a different
  value, so their targets are refused, as check.bxl refuses them.
- **The closure stays in the cell.** The store holds one cell, so no_gate_check
  walks `buck.deps` from `cov_gate` within `komira//`. A Mojo library of
  another cell that sits in the closure would be missed. No such library is
  there today, and if one appeared the comparison would fail.
- **Unconfigured, not configured.** no_gate.bxl walks the configured graph
  (`cquery`), and no_gate_check walks the unconfigured `buck.deps`, which hold
  every branch of a `select` and no toolchain dependencies. A library reached
  only one way and not the other makes the two closures differ, and the step
  reports the difference. The twin also sorts the lists in its messages,
  while the script prints them in cquery's order, so a refusal that names
  several targets can differ in order alone.
- **Errors match Buck2's.** A label of a target or a package the cell lacks gets
  the same message as Buck2's error. A label of another cell gets a message of
  the twin's own, because the store holds no other cell.

## The cases

`side_by_side` picks the rerun cases from `buck2 uquery` of `buck.type` and
`_rerun` under the sentinel value `komira//tools/build/side_by_side:select#1`:

- one value naming the first target of each rule whose `_rerun` holds the
  sentinel;
- a target of each excluded rule, as a case of its own;
- a target that has no `_rerun`;
- a target whose `_rerun` holds another value;
- a missing target, and a missing package;
- an entry with no `#<n>`, an empty value, and a label with no cell.

The no_gate case is the one configuration `-c komira.coverage=true`. Any command
that exits with something other than a verdict or a refusal fails the step,
and the step names that command.

## The list cases

Each target-list script runs once, beside its twin, on the checkout as it is.
A twin speaks one protocol ([`twinkit.zig`](twinkit.zig)):

- `<twin> queries --data <file>` prints the queries it reads, one per line:
  `<name><TAB><cell><TAB><attribute regex><TAB><expression>`. An empty regex
  asks for labels alone.
- `side_by_side` answers each one with `buildrules uquery <expression> --json
  [--output-attribute <regex>]` over the store of its cell: `//...` for the
  root cell, `tests//functional/...` for `tests` (the rest of that cell fails
  by design). The store of `tests` also holds each package outside that tree
  which a query names by a label, such as a row of `EXCLUDED` that names a
  negative fixture: the script subtracts it, and Buck2 loads its package to do
  so. The run makes one store for each cell, configuration and set of such
  packages, and shares it across cases.
- `<twin> answer --data <file> --query <name>=<json>... [--out <dir>]` exits 0
  with its lines on stdout, or 3 with its refusal, whose first line is the one
  compared with the script's `error:` line. A difference prints every line of
  the refusal, so it names each case the twin failed. With `--out`, it also writes each
  line as an empty file under `<dir>`.

The data file is the twin's copy of the Starlark constants the script loads.
`:tools` writes it from those same constants, so the two cannot drift apart.

A case is compared in one of three ways:

- **files.** The script prints the directory it filled. The paths under that
  directory are compared with those under the twin's `--out`, and each path
  one side writes and the other does not is reported on its own.
- **verdict.** Exit 0 and the same stdout, or exit 3 and the same message.
- **verdict only.** As verdict, except that the stdout of an accepted run is
  not compared, because the script prints configured labels.

`--set pr` (the default) runs check.bxl, no_gate.bxl and the pull request's
list cases. `--set macos` runs the macOS analysis, under
`--config-file release/darwin_analysis.buckconfig`, which release-macos.yml
runs. The pull request's check configures nothing for macOS.

## Exclusions

[`exclusions.tsv`](exclusions.tsv) has two kinds of line.

- `rule<TAB><buck.type><TAB><reason>`, for check.bxl. One target of a listed
  rule (the first by label) runs as a case of its own, and that case must
  differ. If it agrees, the line is stale and the step fails until the line is
  deleted. A line naming a rule that no target has is stale too.
- `line<TAB><case><TAB><path><TAB><reason>`, for a case compared by files.
  The path is one that one side writes and the other does not. When both sides
  write it, or neither does, the line is stale. A line naming a case that no
  set compares by files is stale too.

## Building

`//tools/build/side_by_side:tools` is a directory that holds `side_by_side`,
each twin, `no_gate_ledger.tsv`, `twins_data.tsv` and `buildrules`. The
`buildrules` command line comes from the release pinned in
[`buildrules_pins.bzl`](buildrules_pins.bzl): it is fetched by URL and checked
against its SHA-256 and size, never built here and never `latest`. Each Zig
program is built only after its unit tests pass, and its coverage is held to
99% of lines and branches (a floor file beside each).
