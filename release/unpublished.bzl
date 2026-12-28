"""What //release:unpublished_cases reads to find the Mojo libraries under src/: paths, and BUCK files.

`src_library_paths` writes, one per line and sorted, every path of `tree` (the cell's root doc_tree,
which holds every file) that is under `src/` and is a `BUCK` file or a `.mojo` file. It reads only the
paths, at analysis: no file of the tree is an input of anything.

`src_library_bucks` is a directory of the BUCK files directly under a `src/<name>/`, each at `<name>/BUCK`: a
library whose sources its generator writes in the build commits no `.mojo` of its own, and its BUCK file says so.

Which paths and which BUCK files make a library is unpublished_test.zig's to say, so the rules hold no logic a
case would have to cover.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "DocTreeInfo", "declares_docs")

def _src_library_paths_impl(ctx):
    paths = sorted([
        p
        for p in ctx.attrs.tree[DocTreeInfo].files.keys()
        if p.startswith("src/") and (p.endswith("/BUCK") or p.endswith(".mojo"))
    ])
    out = ctx.actions.write(ctx.label.name + ".txt", "".join([p + "\n" for p in paths]))
    return [DefaultInfo(default_output = out)]

_src_library_paths = rule(
    impl = _src_library_paths_impl,
    doc = "Every `src/**/BUCK` and `src/**.mojo` path of `tree` (a doc_tree), one per line, sorted.",
    attrs = {"tree": attrs.dep(providers = [DocTreeInfo])},
)

src_library_paths = declares_docs(_src_library_paths)

def _src_library_bucks_impl(ctx):
    bucks = {
        p.removeprefix("src/"): f
        for p, f in ctx.attrs.tree[DocTreeInfo].files.items()
        if p.startswith("src/") and p.endswith("/BUCK") and p.count("/") == 2
    }
    return [DefaultInfo(default_output = ctx.actions.copied_dir(ctx.label.name, bucks))]

_src_library_bucks = rule(
    impl = _src_library_bucks_impl,
    doc = "The `src/<name>/BUCK` files of `tree` (a doc_tree), each at `<name>/BUCK`.",
    attrs = {"tree": attrs.dep(providers = [DocTreeInfo])},
)

src_library_bucks = declares_docs(_src_library_bucks)
