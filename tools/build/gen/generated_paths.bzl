"""What :no_committed_generated reads: the paths of the checkout that may be under a `generated/` directory.

`generated_paths` writes, one per line and sorted, every path of `tree` (the cell's root doc_tree, which
holds every file of the cell) and of each doc_tree of `cells` (another cell's root doc_tree, its paths
placed under that cell's directory in the checkout) that contains `generated/`. It reads only the paths,
at analysis: no file of a tree is an input of anything. Which of those paths is a committed generated
source is no_committed_generated_test.zig's to say, so the rule holds no logic a case would have to cover.

`[read]` is how many paths each tree holds, one line `<directory> <count>` per tree, `.` for `tree` and
then each directory of `cells` in sorted order: what says the paths were read, since a checkout that
commits no generated source has none to write.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "DocTreeInfo", "declares_docs")

def _generated_paths_impl(ctx):
    paths = list(ctx.attrs.tree[DocTreeInfo].files.keys())
    read = [". {}\n".format(len(paths))]
    for prefix, tree in sorted(ctx.attrs.cells.items()):
        files = tree[DocTreeInfo].files.keys()
        paths += [prefix + "/" + p for p in files]
        read.append("{} {}\n".format(prefix, len(files)))
    paths = sorted([p for p in paths if "generated/" in p])
    out = ctx.actions.write(ctx.label.name + ".txt", "".join([p + "\n" for p in paths]))
    counts = ctx.actions.write(ctx.label.name + "_read.txt", "".join(read))
    return [DefaultInfo(default_output = out, sub_targets = {"read": [DefaultInfo(default_output = counts)]})]

_generated_paths = rule(
    impl = _generated_paths_impl,
    doc = "Every path of `tree` (a doc_tree), and of each doc_tree of `cells` (`{directory of the cell in the checkout: its root doc_tree}`) under that directory, that contains `generated/`, one per line, sorted; `[read]`, the number of paths of each tree.",
    attrs = {
        "cells": attrs.dict(attrs.string(), attrs.dep(providers = [DocTreeInfo]), default = {}),
        "tree": attrs.dep(providers = [DocTreeInfo]),
    },
)

generated_paths = declares_docs(_generated_paths)
