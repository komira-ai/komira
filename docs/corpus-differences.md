# Differences between Buck2's targets and the build engine's

After each merge, [`corpus.yml`](../.github/workflows/corpus.yml) runs `buildrules check-corpus`, from the buildrules release
this repository pins, over the merged commit ([docs/ci.md](ci.md#corpusyml-the-build-files-as-the-engine-reads-them-not-a-gate)).
buildrules' build engine evaluates every `BUCK` file of the root cell, reading the cells from [RULES.toml](../RULES.toml), and the
command compares the targets it gets with those `./buck2 uquery --output-all-attributes --json '//...'` prints for the same
commit. It prints one line per difference, then the counts:

```text
unlisted: | attribute | `komira//pkg:a` | `out` | `"x"` | `"y"` |
packages 12, nodes 40, differences 1 (listed 0, unlisted 1, stale 0)
```

`nodes` counts the targets Buck2 printed. A difference is of one of these kinds:

- `package`: a package the engine could not evaluate. The Buck2 text is how many targets Buck2 printed for it, and the engine text is
  the error. Its targets are not also reported as missing.
- `missing node`: a target Buck2 printed and the engine did not.
- `extra node`: a target the engine printed and Buck2 did not.
- `attribute`: an attribute of a target both printed, whose two values differ, or that only one of them printed (`absent` on the other
  side).

The run fails on a difference this page does not list, on a row of this page that no difference matches, and on a run that compares
no node. Each row below is the line the command printed for one difference, followed by the question whose answer decides whether
the engine or Buck2's reading is the one to follow. A change that adds or removes a difference changes its row here.

| kind | node | attribute | Buck2 | engine | question |
|---|---|---|---|---|---|
