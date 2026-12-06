# The graph tools

The programs the [`[graph]` sub-target](../graph.md) runs, the snapshot of the repository's graph, and
the check that the affected-target selector agrees with the graph.

## The pinned tools

[`BUCK`](BUCK) pins one file: the source archive of a commit of buildrules' main
(`https://github.com/komira-ai/buildrules/archive/<commit>.tar.gz`, Apache-2.0), by sha256 and size. This
repository loads nothing from the buildrules cell for the graph. `:source` unpacks the archive's
`tools/graph_index` directory alone, and the pinned zig (`zig_next`) builds two programs from it, each for
the execution platform of the action that runs it:

- `:graph_index`, the driver every `[graph]` action runs:
  `graph_index --language mojo --package P --indexer EXE --src NAME=PATH... --dep-syms FILE...
  --files-out DIR --syms-out FILE --key-out FILE`. It runs the indexer, checks what it wrote, and writes
  the key ([graph.md](../graph.md)).
- `:syntactic`, the default indexer.

The tools' own unit tests run in buildrules' check at that commit; this repository does not run them
again. Its tests of what they produce are those of [graph.md](../graph.md#tests).

To move to a newer commit, change `_COMMIT` in [`BUCK`](BUCK), then the archive's `sha256` and
`size_bytes` (download it and run `sha256sum`; the `pinned_file` action refuses any other bytes). A
change to the key's format changes every key. Nothing stores keys between builds, so no older key needs
to be read.

## The indexer protocol

An indexer is any program run as

```
INDEXER --language L --package P --files-out DIR --syms-out FILE [--dep-syms FILE]... -- NAME=PATH...
```

It reads each `PATH` (the source named `NAME`), prints `read PATH` on stdout for each file it read, and
writes one `KGFI\x01` object per source below `DIR` and the sorted public symbols to `FILE`: a header
`public.syms 1`, then one line per symbol, `buildrules . <package> . <descriptors>`. The driver refuses
an indexer that fails, prints anything but `read PATH` lines, reads a file the action did not declare, or
leaves outputs that are wrong (not exactly one object per source, an object without the `KGFI` bytes, or
a symbol file without its header).
[`tests//functional/mojo_graph:fixture_indexer`](../../tests/functional/mojo_graph/fixture_indexer.zig)
is a small one.

## The snapshot

`:repo` is the graph of every library of `//src` in one directory ([graph.md](../graph.md)), and `:public`
holds it to the public boundary. [`public_holds.tsv`](public_holds.tsv) and
[`public_hosts.tsv`](public_hosts.tsv) are its ledgers: a row holds a finding of the snapshot only when
`tests/public_boundary_holds.tsv` holds the same rule for the source it comes from.

## Selector agreement

The affected-target selector ([tools/build/ci/affected.bxl](../../ci/affected.bxl)) decides which
tests a change runs, from the owners of the changed files and their dependents. The `[graph]` key decides
which tests' graph inputs a change alters. The check holds the two to each other over landed commits.
For one commit, a test unit (a library's welded tests, `<label>[tests]`, or a `mojo_test`) is:

- **precise** when the commit changes its key, as the key's definition ([graph.md](../graph.md)) gives
  it from the commit's files (no key is built for the check): it changes a source of the unit, or the
  public symbols of a source of a library the unit depends on directly;
- **conservative** when the commit reaches its graph inputs: it changes a source of the unit, or any
  source of a library the unit depends on, directly or not;
- **selected** when the selector, as configured in [rules.bzl](../../ci/rules.bzl), names the unit's
  target, or widens to the whole check set.

For every commit, precise is within conservative and conservative is within selected. The first
follows from the two definitions, so it fails only when one of them is changed so that it no longer
holds. The second is the selector's claim. The check also fails when the graph it reads comes out empty
(no library source, no test unit, or no unit any commit reaches), since every commit would then agree. Only the units the
aggregate `komira//ci:pr` reaches are counted. The selector's answer is read before HEAVY's cost policy:
HEAVY leaves out checks the selector selected, to save their cost, and that is not a disagreement of the
sets.

The parts:

- [`agreement/commits.list`](agreement/commits.list): the commits, a hand-written test input. They are
  landed commits of main, one full id per line, each with one parent. Lines starting with `#` are
  comments.
- `:agreement` ([`agreement/agreement.zig`](agreement/agreement.zig)): for each commit, the files
  `git diff --no-renames` names against its first parent. For each `.mojo` file it reports whether
  `:syntactic` gives the two sides different public symbols (`public`) or the same (`body`); every other
  file is `other`. A deleted or added file is compared with an empty side.
- [`agreement.bxl`](agreement.bxl): reads the tool's lines and computes the three sets over the current
  graph of the selector's universe ([`agreement.bzl`](agreement.bzl)), runs the selector's library on
  each commit's files, and fails, naming each commit and unit, when a set is not within the next one. It
  runs its table cases ([`agreement_cases.bzl`](agreement_cases.bzl)) first. Those cases hold each set's
  definition and the failure lines on a small table graph, so a check that holds nothing fails.

The pull request's check runs the tool on the runner (the checkout holds main's history), then the BXL
script on the farm ([docs/ci.md](../../../../docs/ci.md#selector-agreement)):

```sh
"$AGREEMENT" --commits tools/build/mojo/graph/agreement/commits.list --git git \
    --indexer "$SYNTACTIC" --work "$RUNNER_TEMP/agreement" --out "$RUNNER_TEMP/agreement.txt"
./buck2 bxl komira//tools/build/mojo/graph/agreement.bxl:check \
    @tools/build/mojo/graph/agreement_changes.args @"$RUNNER_TEMP/agreement.txt"
```

The tool's cases are `:agreement_unit` (a fake git and a fake indexer: each kind, git's failures, and
the refusals of the commit list and the arguments, with exact messages) and `:agreement_real_git` (the
pinned git and `:syntactic` over a repository the test makes). `:agreement` is built only when both pass.
