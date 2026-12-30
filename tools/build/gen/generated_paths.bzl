"""What :no_committed_generated reads: the paths of the checkout that may be under a `generated/` directory.

`generated_paths` writes, one per line and sorted, every path of `tree` (the cell's root doc_tree, which
holds every file of the cell) that contains `generated/`. It reads only the paths, at analysis: no file
of the tree is an input of anything. Which of those paths is a committed generated source is
no_committed_generated_test.zig's to say, so the rule holds no logic a case would have to cover.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "DocTreeInfo", "declares_docs")

def _generated_paths_impl(ctx):
    paths = sorted([p for p in ctx.attrs.tree[DocTreeInfo].files.keys() if "generated/" in p])
    out = ctx.actions.write(ctx.label.name + ".txt", "".join([p + "\n" for p in paths]))
    return [DefaultInfo(default_output = out)]

_generated_paths = rule(
    impl = _generated_paths_impl,
    doc = "Every path of `tree` (a doc_tree) that contains `generated/`, one per line, sorted.",
    attrs = {
        "tree": attrs.dep(providers = [DocTreeInfo]),
    },
)

generated_paths = declares_docs(_generated_paths)
