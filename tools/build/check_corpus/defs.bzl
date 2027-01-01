"""`cell_tree`: the pinned archive of an external cell's commit, unpacked, for `buildrules check-corpus --cell-dir` (README.md).

The archive is unpacked by buildrules' pinned `unpack` (`buildrules//rules/core:unpack.bzl`), which refuses it unless its sha256 and
size are the pinned ones, and stops at `max_output` decompressed bytes. The one top directory of the archive (`<repository>-<commit>`,
the name GitHub gives the archive of a commit) is stripped, so the output is the commit's tree.
"""

load("@buildrules//rules/core:unpack.bzl", "UNPACK", "unpack_cmd")
load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")

def _cell_tree_impl(ctx):
    out = ctx.actions.declare_output(ctx.label.name, dir = True)
    ctx.actions.run(
        unpack_cmd(
            ctx.label,
            ctx.attrs.unpack,
            ctx.attrs.archive[DefaultInfo].default_outputs[0],
            out,
            ctx.attrs.sha256,
            ctx.attrs.size_bytes,
            ctx.attrs.max_output,
            1,
            "tar.gz",
        ),
        category = "cell_tree_unpack",
    )
    return [DefaultInfo(default_output = out)]

cell_tree_rule = rule(
    impl = _cell_tree_impl,
    doc = "The archive `archive` (pinned by `sha256` and `size_bytes`) unpacked into a directory, its top directory stripped.",
    attrs = {
        "archive": attrs.dep(),
        "max_output": attrs.int(),
        "sha256": attrs.string(),
        "size_bytes": attrs.int(),
        "unpack": attrs.exec_dep(default = UNPACK, providers = [RunInfo]),
    },
)

cell_tree = declares_docs(cell_tree_rule)
