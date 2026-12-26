# Twins of darwin_src.bxl and darwin_analysis.bxl

Each program here reads a `buildrules uquery --json` of the graph instead of
Buck2's, and prints what its BXL script prints
([side_by_side/README.md](../../tools/build/side_by_side/README.md) says how the
pull request's check runs the two side by side). Both use the shared command
line of [twinkit](../../tools/build/side_by_side/twinkit.zig).

```sh
darwin_src_list queries --data <file>
darwin_src_list answer --data <file> --query libraries=<json> [--out <dir>]
darwin_analysis_check queries --data <file>
darwin_analysis_check answer --data <file> --query libraries=<json> --query graph=<json>
```

The data file, `twins_data.tsv` of `//tools/build/side_by_side:tools`
(`twins_data` in [defs.bzl](../../tools/build/side_by_side/defs.bzl)), holds
what the scripts load from `release/darwin_src.bzl` and
`release/darwin_libs.bzl`: `scope`, `kinds`, `path`, `regenerate`, `excluded`
(label, reason) and `one_of_each` (kind, label) for the list, and `harness`,
`npm` and `npm_set` for the analysis.

## darwin_src_list

The twin of `release/darwin_src.bxl:generate`. Its one query, `libraries`, is
`kind(<kinds>, <scope>)` over the cell, printing labels. Its answer is the
path of each library's file under `release/` (`darwin_src/<cell>/<package>:<name>`),
sorted, one per line, less the libraries `excluded` names; with `--out`, an empty
file at each. When no library is left it refuses with the failure `generate`
ends in.

[`darwin_src.zig`](darwin_src.zig) also holds the guard the scripts share:
`findings` is the text of `darwin_src_findings`, and `realCases` the failures
of `real_cases` over the library query and the files committed under
`release/darwin_src`. The twins of `darwin_analysis.bxl` and of
`tools/build/ci/cases.bxl` call them.

## darwin_analysis_check

The twin of the part of `release/darwin_analysis.bxl:check` that needs no
configuration. In the script's order it holds that each set label the script
configures is a target of the graph, else Buck2's `Unknown target` message;
that the committed files are the library list's, else the script's refusal;
and that `komira//tools/build/mojo:so_exports` is reached from those labels.
Its answer is one line per label, as `check` prints it with the label
unconfigured.

The graph query is `komira//...` with each target's `buck.deps`. A store holds
one cell, so the walk to the tool follows `buck.deps` within `komira//`. It
holds every branch of a `select`, so a tool the script reaches in the
configured graph is reached here and not the other way round.

What stays with the script: configuring each label for its platform, analysing
it, the `[layout]` output of the sets, and the comparison of the platform of
every Zig tool the closure runs, which need Buck2's analysis.
