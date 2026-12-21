# The BXL scripts and their buildrules-query twins

Each BXL script below has a twin. The twin reaches the same verdict from a
`buildrules uquery --json` of the graph store that `buildrules graph from-buck2`
makes, followed by a small Zig program that reads the query's JSON. The pull
request's check runs each script and its twin on the same checkout, and the
step fails on any difference that [`exclusions.tsv`](exclusions.tsv) does not
list.

## What each script answers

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

| old path | new command | output that must match |
|---|---|---|
| `tools/build/rerun/check.bxl:check` under `-c komira.rerun=V` | `buildrules uquery 'komira//...' --json --output-attribute '^(buck\.type\|_rerun)$'` over the store of `buck2 uquery --output-all-attributes --json '//...' -c komira.rerun=V`, then `rerun_check --rerun V --query <json>` ([`rerun/`](../rerun/)) | exit 0 and the same stdout (the `rerun:` lines), or exit 3 and the same message: the BXL `error:` line without `error: ` and `fail: `, against the twin's one stderr line |
| `tools/build/coverage/no_gate.bxl:check` under `-c komira.coverage=true` | `buildrules uquery 'komira//...' --json --output-attribute '^(buck\.type\|buck\.deps\|coverage_gate)$'` over the store of the same uquery under `-c komira.coverage=true`, then `no_gate_check --query <json> --ledger no_gate_ledger.tsv` ([`coverage/`](../coverage/)) | the same, with the stdout being the one success line |

`no_gate_ledger.tsv` is written by `:tools` from `COVERAGE_NO_GATE` and
`COVERAGE_NO_GATE_CEILING`, so the twin reads the same ledger as the script.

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

## Exclusions

[`exclusions.tsv`](exclusions.tsv) has one line per rule, in the form
`rule<TAB><buck.type><TAB><reason>`. One target of a listed rule (the first by
label) runs as a case of its own, and that case must differ. If it agrees, the line is stale and
the step fails until the line is deleted. A line naming a rule that no target
has is stale too.

## Building

`//tools/build/side_by_side:tools` is a directory that holds `side_by_side`,
`rerun_check`, `no_gate_check`, `no_gate_ledger.tsv` and `buildrules`. The
`buildrules` command line comes from the release pinned in
[`buildrules_pins.bzl`](buildrules_pins.bzl): it is fetched by URL and checked
against its SHA-256 and size, never built here and never `latest`. Each Zig
program is built only after its unit tests pass, and its coverage is held to
99% of lines and branches (a floor file beside each).
