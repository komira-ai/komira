"""The steal lint: a task that any worker may run keeps no state of a thread.

docs/design/work_stealing_runtime.md, "Thread safety in Mojo": a task of
`WorkStealingRuntime` may resume on a different thread from the one that ran
its last step, and the compiler cannot check a struct's fields against a
trait. Over every `.mojo` file of the tree, a struct that declares
`StealableTask` (or a trait of the tree that refines it) holding a field of a
type on the design's deny list (an `UnsafePointer` or a `Pointer` borrow, a
`TaskContext` or a worker's or reactor's address, a `Reactor` or
`IoSubsystem`, a `MorselStepCtx`, a borrowed erased handle, a per-thread pool
or `HttpServer` state), directly, inside another type, or through an alias or
a struct of its own file, is a finding. So is a call in such a struct that
builds a borrowed erased handle, and a tree in which no struct declares the
trait. The Zig tool steal_lint.zig says what it reads and matches; it runs in
a remote action with no shell, built behind its scenarios
(steal_lint_test.zig), one per denied type among them. The verdict is a
`ValidationInfo`, so `./buck2 build //...` (and the pull request's check)
fails on a finding.
"""

load("@komira//tools/build/platforms:defs.bzl", "TOOL_EXEC")
load(":doc_tree.bzl", "DocTreeInfo")

def _steal_lint_impl(ctx):
    staged = ctx.attrs.tree[DefaultInfo].default_outputs[0]
    result = ctx.actions.declare_output("validation.json")
    prefix = "{}//{}".format(ctx.label.cell, ctx.label.package + "/" if ctx.label.package else "")
    ctx.actions.run(cmd_args(ctx.attrs._tool[RunInfo], result.as_output(), staged, prefix), category = "lint_steal")
    return [
        DefaultInfo(default_output = result),
        ValidationInfo(validations = [ValidationSpec(name = "steal_lint", validation_result = result)]),
    ]

steal_lint_rule = rule(
    impl = _steal_lint_impl,
    doc = "No struct of `tree` (a doc_tree target: the root one holds every file of the cell) that declares StealableTask holds a field of a denied type (docs/design/work_stealing_runtime.md, \"Thread safety in Mojo\"). The action is the Zig tool steal_lint.zig, which says what it reads and the deny list.",
    attrs = {
        "tree": attrs.dep(providers = [DocTreeInfo]),
        "_tool": attrs.exec_dep(default = "komira//tools/build/lint:steal_lint", providers = [RunInfo]),
    },
)

def steal_lint(**kwargs):
    kwargs.setdefault("exec_compatible_with", TOOL_EXEC)
    steal_lint_rule(**kwargs)
