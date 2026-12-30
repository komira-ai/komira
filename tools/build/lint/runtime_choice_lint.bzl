"""The runtime choice lint: a library never picks or starts a runtime.

docs/design/work_stealing_runtime.md, "A library never picks or starts a
runtime": only the final program picks the runtime; a library is generic over
`[RT: Runtime]` and uses the reactor its caller passes in. Over every `.mojo`
file of the tree, a library file under src/ that names a concrete runtime type
(`PerCoreAsyncRuntime`, `BlockingRuntime`, `GcpCloudRunRuntime`,
`AwsLambdaRuntime`, `WorkStealingRuntime`) in code is a finding, unless its
package is a row of the known-uses file (`known`, its path in the tree: the
root BUCK keeps it at tests/runtime_choice_known.tsv, outside tools/build/, so a
change to it selects the lints that read it, not the whole check set), which
lists the packages that named one when the lint landed. The file only shrinks:
a row whose package names none is a finding too, and a row added is refused by
the pull request's check, which reads the file at the change base and at HEAD
(tools/build/ci/change/change.zig, `only_shrinks`): a build sees one tree, not
the base's copy. `not_read` names the packages
the lint does not read: the one that defines the runtimes and the entry points
that build one. The Zig tool runtime_choice_lint.zig says which files are
library files and the file's format; it runs in a remote action with no shell,
built behind its scenarios (runtime_choice_lint_test.zig). The verdict is a
`ValidationInfo`, so `./buck2 build //...` (and the pull request's check) fails
on a finding.

Not checked here: `async_rt/runtime/nested_runtime.mojo` holds the rule at run
time, for a call the lint cannot read.
"""

load("@komira//tools/build/platforms:defs.bzl", "TOOL_EXEC")
load(":doc_tree.bzl", "DocTreeInfo")

def _runtime_choice_lint_impl(ctx):
    if ctx.attrs.known not in ctx.attrs.tree[DocTreeInfo].files:
        fail("runtime_choice_lint {}: the known-uses file {} is not a file of the tree".format(ctx.label, ctx.attrs.known))
    if not ctx.attrs.not_read:
        fail("runtime_choice_lint {}: not_read is empty; it names at least the package that defines the runtimes".format(ctx.label))
    staged = ctx.attrs.tree[DefaultInfo].default_outputs[0]
    result = ctx.actions.declare_output("validation.json")
    prefix = "{}//{}".format(ctx.label.cell, ctx.label.package + "/" if ctx.label.package else "")
    cmd = cmd_args(ctx.attrs._tool[RunInfo], result.as_output(), staged, prefix, ctx.attrs.known)
    cmd.add(ctx.attrs.not_read)
    ctx.actions.run(cmd, category = "lint_runtime_choice")
    return [
        DefaultInfo(default_output = result),
        ValidationInfo(validations = [ValidationSpec(name = "runtime_choice_lint", validation_result = result)]),
    ]

runtime_choice_lint_rule = rule(
    impl = _runtime_choice_lint_impl,
    doc = "No library file under src/ of `tree` (a doc_tree target: the root one holds every file of the cell) names a concrete runtime type in code, unless its package is a row of `known` (its path in that tree; rows `<package> <reason>`, tab-separated, in byte order, a file that only shrinks). `not_read` names the packages the lint does not read: the one that defines the runtimes and the entry points that build one. The action is the Zig tool runtime_choice_lint.zig.",
    attrs = {
        "known": attrs.string(),
        "not_read": attrs.list(attrs.string()),
        "tree": attrs.dep(providers = [DocTreeInfo]),
        "_tool": attrs.exec_dep(default = "komira//tools/build/lint:runtime_choice_lint", providers = [RunInfo]),
    },
)

def runtime_choice_lint(**kwargs):
    kwargs.setdefault("exec_compatible_with", TOOL_EXEC)
    runtime_choice_lint_rule(**kwargs)
