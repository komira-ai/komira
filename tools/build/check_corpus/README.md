# The trees check-corpus reads

[`.github/workflows/corpus.yml`](../../../.github/workflows/corpus.yml) runs `buildrules check-corpus` over this checkout after
each merge ([docs/ci.md](../../../docs/ci.md#corpusyml-the-build-files-as-the-engine-reads-them-not-a-gate)). The build engine
reads the cells from [RULES.toml](../../../RULES.toml), where Buck2's prelude and buildrules are external cells pinned by commit
and by the digest of their tree, and it reads each of their files from the directory its `--cell-dir` flag names. This package
builds those directories:

| target | what it is | RULES.toml |
|---|---|---|
| `:buck2` | Buck2's source at the commit of the buck2 release [tools/buck2](../../buck2) pins; `--cell-dir prelude=` names its `prelude/` | `[external_cells.prelude]` |
| `:buildrules` | buildrules at the `commit_hash` of `.buckconfig`'s `[external_cell_buildrules]` | `[external_cells.buildrules]` |

Each is GitHub's archive of the commit, a `pinned_file` (its sha256 and its size in bytes), unpacked by buildrules' pinned
`unpack` with its top directory stripped (`cell_tree`, [defs.bzl](defs.bzl)). The engine computes the digest of each tree before
it reads a file of it and refuses a tree whose digest is not the one RULES.toml holds.

## Moving a pin

A bump of buck2 in `tools/buck2`, or of buildrules' `commit_hash` in `.buckconfig`, moves three things with it: the `commit` of the
external cell in RULES.toml, its `sha256` there, and the archive's URL in [BUCK](BUCK), and its sha256 and size in both targets there that state them. The archive's sha256 and
size are those of the file GitHub serves at the URL. The tree's digest is the one the engine prints when it refuses the old one:
run `buildrules check-corpus` with the new trees and copy the digest from the error. A pin left behind shows as a red run of
`corpus.yml`, never as a wrong answer: the engine refuses the tree, or Buck2 and the engine read different rules and the
differences say where.
