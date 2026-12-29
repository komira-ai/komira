# komira.dev: the site's output

The site's design is `docs/design/komira_dev.md`, proposed in komira-ai/komira#2543. This package holds
`:site`, the directory komira builds for the site: each generated part of the site, built from source
by its generator in the build, at its path from the site's root. Nothing generated is checked in: the
site's build, which is not in this repository (the design's "Where the site lives"), is to copy this
directory, and a change to a docstring, a doc comment or a generator needs no
regenerated files in the pull request.

| path in `:site` | the site's path | built by |
|---|---|---|
| `reference/python/` | `/reference/python/` | `//python/docs/reference:html`, Sphinx autodoc ([README](../docs/reference/README.md)) |
| `reference/typescript/` | `/reference/typescript/` | `//node/docs/reference:html`, TypeDoc ([README](../../node/docs/reference/README.md)) |

```sh
./buck2 build //python/site:site --show-output
```

`:site` is the rule `site_dir` ([site.bzl](site.bzl)): it copies each built directory whole to its
path. `:site_test` ([site_test.zig](site_test.zig)) builds `:site` and fails unless it holds, each non-empty, the Python
reference's pages (`index.html`, `genindex.html`, `search.html`, `searchindex.js`, `komira.html`,
`komira.pl.html`), its `names.tsv` with the lines of `komira.DataFrame`, `komira.pl.col` and
`komira.read_csv`, and the TypeScript reference's `index.html`. It is the root of the pull request's
check (`ci/roots/komira/python/site:site_test`) that builds both references, so a reference that
does not build fails the pull request: a missing docstring or a Sphinx warning fails
`//python/docs/reference:html`, and a missing doc comment or a TypeDoc warning fails
`//node/docs/reference:html`.
