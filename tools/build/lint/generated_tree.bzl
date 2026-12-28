"""A doc_tree with generated sources in it, for the lints that read every Mojo file.

    generated_tree(name = "mojo_tree", tree = ":doc_tree", generated = {
        "src/aws_logs/generated/aws_logs": "//src/aws_logs:aws_logs[gen]",
    })

A library built from its generator's output (tools/build/gen/README.md) commits none of its sources, so a
doc_tree does not hold them. This is the files of `tree` and, at each path of `generated`, that generator's
output directory: a lint that takes it as its `tree` holds the generated code to the rules of a committed file.
A path that holds a file of `tree` already is refused at analysis.
"""

load(":doc_tree.bzl", "DocTreeInfo", "declares_docs")

def _generated_tree_impl(ctx):
    files = dict(ctx.attrs.tree[DocTreeInfo].files)
    for path in ctx.attrs.generated:
        committed = [f for f in files if f == path or f.startswith(path + "/")]
        if committed:
            fail("generated_tree {}: {} holds the committed file {}: a library commits its generated sources or has a row here, not both".format(ctx.label, path, committed[0]))
    files.update(ctx.attrs.generated)
    return [
        DefaultInfo(default_output = ctx.actions.copied_dir("tree", files)),
        DocTreeInfo(files = files),
    ]

_generated_tree = rule(
    impl = _generated_tree_impl,
    doc = "The files of `tree` (a doc_tree) with the directories of `generated` ({path in the tree: generator output}) in it.",
    attrs = {
        "generated": attrs.dict(attrs.string(), attrs.source(allow_directory = True)),
        "tree": attrs.dep(providers = [DocTreeInfo]),
    },
)

generated_tree = declares_docs(_generated_tree)
