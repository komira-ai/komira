"""The runs of the SQL task examples by the SQL shell (python/docs/sql_tasks/BUCK).

`sql_task_example(name, tree, display, task, probe, expect_failure)` runs one
example or one probe of the task directories `tree` (a directory whose
subdirectories are `<rank>-<slug>/`) as a build action of the README examples
tool's `run-sql-task` (tools/build/readme_examples/sql_task.zig): the task's
example.sql (a probe: its probe_<name>.sql) is copied as example.sql into a
new empty folder, and the `komira-sql` program built from this package
(`:komira-sql[runnable]`, with the libkomira of `//src/so:libkomira`, given as
`--libkomira`) runs it there as a reader runs it, `komira-sql -f example.sql`.
Exactly one of `task` (`<rank>-<slug>`: what the program writes to stdout is
held to expected_output.txt byte for byte, and it must exit 0) and `probe`
(`<rank>-<slug>/<name>`: the program must refuse it, exit 1, and what it writes
to stderr is held to probe_<name>.error.txt byte for byte) is given. `display`
names the tree in a refusal, `python/docs/sql_tasks`. The output,
`<name>.pass`, exists only if the run passed, or, with `expect_failure`,
failed with exactly that line.

`sql_task_examples(name, files)` declares one run per task directory of
`files` (the package's `glob(["*/**"])`), named as the directory, and one per
probe, `<task>__probe_<name>`, and `name`, a `ci_aggregate`
(tools/build/ci/aggregate.bzl) of them all, as python/task_examples.bzl and
node/task_examples.bzl do for the other trees. Each run reads its own task
directory alone (the filegroup `<task>__files`), so a change to one directory
reaches that directory's runs and no other. Each run is a dependency of
`name`, so none is a root of the check set, and adding or removing a task
directory adds or deletes no root file. A failing run fails the build under
its own label.

The runs execute on linux-x86_64, where the pull request's check builds the
program and libkomira.
"""

load("@komira//tools/build/ci:aggregate.bzl", "ci_aggregate")
load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")
load("@komira//tools/build/readme_examples:task_pages.bzl", "probe_target", "task_dirs", "task_probes")

# The display name of the tree in a refusal.
SQL_TASKS_DISPLAY = "python/docs/sql_tasks"

def _sql_task_example_impl(ctx):
    where = str(ctx.label.raw_target())
    if (ctx.attrs.task == None) == (ctx.attrs.probe == None):
        fail("{}: name exactly one of task and probe".format(where))
    out = ctx.actions.declare_output(ctx.label.name + ".pass")
    scratch = ctx.actions.declare_output(ctx.label.name + ".run", dir = True)
    cmd = cmd_args(
        ctx.attrs._tool[RunInfo],
        "run-sql-task",
        "--program",
        cmd_args(ctx.attrs.program, format = "{}/komira-sql"),
        "--libkomira",
        cmd_args(ctx.attrs.libkomira, format = "{}/libkomira.so"),
        "--tree",
        ctx.attrs.tree,
        "--display",
        ctx.attrs.display,
        "--scratch",
        scratch.as_output(),
        "--out",
        out.as_output(),
    )
    if ctx.attrs.task != None:
        cmd.add("--task", ctx.attrs.task)
    else:
        cmd.add("--probe", ctx.attrs.probe)
    if ctx.attrs.expect_failure != None:
        cmd.add("--expect-failure", ctx.attrs.expect_failure)
    ctx.actions.run(cmd, category = "sql_task_example")
    return [DefaultInfo(default_output = out, other_outputs = [scratch])]

_sql_task_example_rule = rule(
    impl = _sql_task_example_impl,
    doc = "One SQL task example or probe run by komira-sql and held to its expected output or error text (src/sql_shell/task_examples.bzl).",
    attrs = {
        "display": attrs.string(default = SQL_TASKS_DISPLAY),
        "expect_failure": attrs.option(attrs.string(), default = None),
        # The libkomira directory; the program opens its libkomira.so.
        "libkomira": attrs.source(default = "komira//src/so:libkomira[mojo_host_dist]"),
        "probe": attrs.option(attrs.string(), default = None),
        # The program's runnable directory: komira-sql and the runtime libraries it loads.
        "program": attrs.source(default = "komira//src/sql_shell:komira-sql[runnable]"),
        "task": attrs.option(attrs.string(), default = None),
        "tree": attrs.source(),
        "_tool": attrs.exec_dep(default = "komira//tools/build/readme_examples:tool", providers = [RunInfo]),
    },
)

def _sql_task_example_macro(**kwargs):
    kwargs.setdefault("exec_compatible_with", LINUX_X86_64)
    _sql_task_example_rule(**kwargs)

sql_task_example = declares_docs(_sql_task_example_macro)

def sql_task_examples(name, files):
    """One run per task directory and per probe of `files`, and `name`, the
    aggregate of them all (see the module's doc)."""
    runs = []
    for t in task_dirs(files):
        native.filegroup(
            name = t + "__files",
            srcs = [f for f in files if f.split("/")[0] == t],
        )
        sql_task_example(name = t, tree = ":" + t + "__files", task = t)
        runs.append(":" + t)
    for p in task_probes(files, ".sql"):
        sql_task_example(name = probe_target(p), tree = ":" + p.split("/")[0] + "__files", probe = p)
        runs.append(":" + probe_target(p))
    ci_aggregate(name = name, deps = runs)
