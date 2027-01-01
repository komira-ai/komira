# The twins of the check set's scripts

Twins of the BXL scripts of [`tools/build/ci`](../README.md): a buildrules query
of the graph and a small Zig program that print what the script prints
([the side-by-side check](../../side_by_side/README.md) runs both and compares
them).

## ci_roots: the twin of `targets.bxl:generate`

`targets.bxl:generate` writes one empty file per root of the check set:
`roots/<cell>/<package>:<name>` for a root Buck2 cannot run as a test,
`test_roots/<cell>/<package>:<name>` for one it can. `ci_roots` answers with
the same paths, sorted, one per line (`--out <dir>` also writes them as empty
files).

```sh
ci_roots_twin queries --data <data file>
ci_roots_twin answer --data <data file> --query scope_komira=<file> --query scope_tests=<file> --query platform=<file> [--out <dir>]
```

The queries it asks for, one per cell the rows of `UNIVERSE` name, and the platform:

- `scope_<cell>`: the expression `check_nodes` (`ci_graph.bzl`) builds, for
  that cell's rows, less the aggregate's package when the aggregate is in the
  cell, less each `EXCLUDED` pattern of the cell; it prints `buck.type`,
  `buck.deps`, `labels` and `target_compatible_with`.
- `platform`: `deps(<platform>, 1)`, printing `buck.type`, `actual` and
  `constraint_values`.

The checks are the targets of the scope queries whose kind is not a source
kind and that the platform builds. The roots are the checks no other check
depends on, not counting the dependencies of an execution-platform
registration or of a lint that only names tests. A root is a test root when
its kind holds `test` and the target declares `labels`.

What stays with the script, because a graph of unconfigured targets cannot
say it:

- Compatibility. A `target_compatible_with` that is a list of constraints is
  compared with the platform's; a `select` counts as compatible. A target that
  is a root only because the one dependent on it sits in a branch of a
  `select` for another platform is a root of the script and none of the twin;
  the side-by-side check lists these.
  The twin reads the attribute as data and declares no limit of its own, so
  its sources and fixtures that spell it are left out of `//:limits` (the
  repository's BUCK).
- Dependencies are the `buck.deps` of the target, every branch of a `select`
  included, where the script reads the configured dependencies.
- That a test kind provides `ExternalRunnerTestInfo`. The twin takes the
  declaration of `labels`, which the rules that provide it make and the other
  rules whose names hold `test` do not.

## ci_cases: the twin of `cases.bxl:run`

`cases.bxl:run` runs the cases of the check set: table cases of Starlark
functions and real cases over Buck2's graph. It prints
`cases: table and real cases all passed`, or fails with `<N> case(s) failed:`
and one line per failed case. `ci_cases` answers the same, for the cases that
read the graph and that the graph of unconfigured targets can answer, with the
script's failure texts:

```sh
ci_cases_check queries --data <data file>
ci_cases_check answer --data <data file> --query <name>=<file>...
```

The cases it holds, in the order the script lists them:

- the `EXCLUDED` rows: each names a target (one query of labels per row, in
  its cell);
- the aggregate's side of `_real_cases`: the checks of the fixture package
  `tools/build/ci/fixture` (`leaf`, `lonely`, `mid`, `top`), its roots
  (`lonely`, `top`), and `findings` of `ci_graph.bzl` empty over the closure of
  `agg_complete`, naming `lonely` over that of `agg_missing`, with the
  fail-safe form of the regeneration command;
- `real_cases` of `release/darwin_src.bxl`, which
  [`darwin_src`](../../../../release/query/README.md) holds;
- the roots, checks and closures of `task_tree_cases`
  (`tasks_cases.bzl`): the two fixture task trees (their roots and root files
  before and after a task directory, the checks, `:examples` reaching each),
  and the real tasks package (its roots, `:llms` reaching `:examples` and
  `:pages`, `:examples` reaching every task directory).

The queries: `fixture_scope` and `fixture_graph` (the fixture's targets, and
`deps()` of its two aggregates), `tasks_before` and `tasks_after` (the two
trees), `tasks_scope` (the real tasks package less the aggregate's package and
the `EXCLUDED` rows of its cell, as `check_nodes` asks) and `tasks_graph` (the
package, whole), `excluded_<n>` (the labels of the `n`th `EXCLUDED` row),
`libraries` (the macOS list's query) and `platform`.

The data file is the one every twin reads. Of it this twin reads the keys of
`ci_roots` but `universe` (`aggregate`, `ci_excluded`, `source_kind`,
`registration_kind`, `naming_kind`, `platform`), those of `darwin_src`
(`scope`, `kinds`, `path`, `regenerate`, `excluded`, `one_of_each`), and
`ci_regenerate` (`REGENERATE`). `ci_excluded` and `ci_regenerate` carry the
`ci_` prefix because darwin_src's `excluded` and `regenerate` rows have other
shapes. The checks and roots the task-tree cases want are `tasks_cases.bzl`'s
lists, not a copy: a row `task_tree_before_check` and `task_tree_after_check`
for each of `TASK_TREE_BEFORE_CHECKS` and `TASK_TREE_AFTER_CHECKS`, and a row
`tasks_real_root` for each of `TASKS_REAL_ROOTS`.

What stays with the script, because the graph of unconfigured targets cannot
answer it or because another twin holds it:

- the table cases of Starlark functions (the root files, roots, shipped rules,
  shipped configuration, `heavy_cases`, `python_tests_cases`): they read no
  graph;
- the analysis cases (the registration of execution platforms, the C++ and
  proto toolchains, the adopted darwin cases) and the platform cases of the
  Python and Rust macros: they read providers, which only an analysis gives;
- the Python cases of the real graph (`python_findings` over the aggregate and
  the pinned interpreter): they read the sources of configured targets;
- the selector's parts of `_real_cases` and of `task_tree_cases`
  (`select`, `make_graph`, `without_left_out`, `_twin_cases`) and the
  `root_marker_cases`: they are the affected selector's, which another twin
  replaces;
- `lib_dirs_cases`: a change to the engine selects a package that only loads
  libkomira, which is the selector's too;
- `libkomira_tests_cases`: it asks the analysis which targets are given
  libkomira's directory;
- `runtime_choice_known_cases`: a change to the runtime choice lint's
  known-uses file selects the two lints that read it, which is the selector's
  too;
- `docs_readmes_cases`: the selection of each README's `:docs_readmes`, which is the selector's.
- `docblocks_only_cases` over the committed root files (`_committed_labels`):
  it reads `ci/roots` and `ci/test_roots` from the checkout, not the graph.

A closure is walked in the unconfigured graph, so it follows every branch of a
`select`; a task tree's closure is followed inside its own package.

## The core, for other twins

`roots.zig` is also the module `ci_roots`, which the twin of another script of
the check set imports by name: `scopeQueries` (the expression of each cell of
a scope), `platformConstraints`, `checks`, `roots`, `isTest`, `rootFiles` and
`closure` (the labels a target reaches through `buck.deps` within a cell) and
`platformQuery`.

## Data

The data file is `twins_data.tsv` of `//tools/build/side_by_side:tools`, which
`twins_data` ([`defs.bzl`](../../side_by_side/defs.bzl)) writes from the
Starlark constants of the scripts; the rows `ci_roots` reads:

| key | the row |
| --- | --- |
| `aggregate` | `AGGREGATE` (`rules.bzl`) |
| `ci_excluded` | the pattern of each row of `EXCLUDED` (`rules.bzl`) |
| `naming_kind` | each of `NAMING_KINDS` (`ci_graph.bzl`) |
| `platform` | the platform the checkout builds for |
| `registration_kind` | each of `REGISTRATION_KINDS` (`ci_graph.bzl`) |
| `source_kind` | each of `SOURCE_KINDS` (`rules.bzl`) |
| `universe` | each row of `UNIVERSE` (`rules.bzl`) |
