"""`side_by_side_tools`: the directory the side-by-side check runs from (README.md).

It holds each of `tools` under its name, and `no_gate_ledger.tsv`: a line `ledger<TAB><label>` for
each row of `ledger` and `ceiling<TAB><label>` for each of `ceiling`, the file no_gate_check reads
in place of policy.bzl. One output, so the pull request's check builds one target and runs
`<dir>/side_by_side`.
"""

def _side_by_side_tools_impl(ctx):
    files = {name: dep[DefaultInfo].default_outputs[0] for name, dep in ctx.attrs.tools.items()}
    lines = ["ledger\t" + k for k in ctx.attrs.ledger] + ["ceiling\t" + k for k in ctx.attrs.ceiling]
    files["no_gate_ledger.tsv"] = ctx.actions.write("no_gate_ledger.tsv", "".join([line + "\n" for line in lines]))
    return [DefaultInfo(default_output = ctx.actions.copied_dir(ctx.label.name, files))]

side_by_side_tools = rule(
    impl = _side_by_side_tools_impl,
    doc = "The directory the side-by-side check runs from: its tools and the coverage ledger (tools/build/side_by_side/README.md).",
    attrs = {
        "ceiling": attrs.list(attrs.string()),
        "ledger": attrs.list(attrs.string()),
        "tools": attrs.dict(attrs.string(), attrs.dep()),
    },
)
