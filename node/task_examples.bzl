"""The runs of the TypeScript common-task examples (node/docs/tasks/BUCK).

`npm_task_example(name, display, tree, task, probe, expect_failure)` runs one
task example or one probe of the task directories `tree` (a directory whose
subdirectories are `<rank>-<slug>/`) as a build action of `node_act
run-task-example` (tools/build/node_tools): the main package's tarball and the
pinned tarballs it resolves to are installed by the pinned npm into an empty
project (`npm install --offline --ignore-scripts --engine-strict`, as
//node:install_test does), the program is type-checked there with the pinned
TypeScript compiler, and run by the pinned Node.js 24 from a new empty
directory with nothing inherited from the environment. Exactly one of `task`
(`<rank>-<slug>`: example.ts, whose output is held to expected_output.txt byte
for byte) and `probe` (`<rank>-<slug>/<name>`: probe_<name>.ts, which must throw
the line of probe_<name>.error.txt) is given. `display` names the tree in a
refusal, `node/docs/tasks`. The output, `<name>.pass`, exists only if the run
passed, or, with `expect_failure`, failed with exactly that line.

`npm_registry_install(name, display, tree, package, tarballs, absent,
expect_failure)` installs the package as anyone installs it and runs every task
example of `tree` against it, in one build action of `node_act
registry-install` (tools/build/node_tools): the tarballs are served by a
loopback npm registry, the pinned npm runs `npm install <package>` against it in
an empty folder, and each task's example.ts is type-checked and run there as
`npm_task_example` runs one. A name of `absent` is answered 404, as the public
registry answers a package it does not hold; any other request outside the
tarballs fails the run. The output, `<name>.pass`, exists only if the install
and every example passed, or, with `expect_failure`, the run failed with exactly
that line.

`npm_sql_tasks(name, tree, run, display, run_display, expect_failure)` is the same
run over a SQL tree (`python/docs/sql_tasks`: `<rank>-<slug>/` directories of
example.sql, expected_output.txt and optional probe_<name>.sql with
probe_<name>.error.txt), in one action, in SQL mode of `run-task-example`: the
program is `run` (`run_sql.ts`, type-checked and named `<run_display>/run_sql.ts`),
and each directory's example.sql and each probe_<name>.sql is run by it, as a
user would run it, from its own new empty directory holding the file as
example.sql. The example's output is held to expected_output.txt, and a probe
must fail with the one line of its probe_<name>.error.txt. A tree with no
directory is refused. `display` names the tree in a refusal,
`python/docs/sql_tasks`.

`npm_task_examples(name, files, tree, display)` declares one run per task
directory of `files` (the package's `glob(["*/**"])`), named as the directory,
and one per probe, `<task>__probe_<name>`, and `name`, a `ci_aggregate`
(tools/build/ci/aggregate.bzl) of them all. Each run is a dependency of `name`,
so none is a root of the check set, and adding or removing a task directory adds
or deletes no root file. A failing run fails the build under its own label.
"""

load("@komira//node:install_test.bzl", "INSTALL_REGISTRY")
load("@komira//tools/build/ci:aggregate.bzl", "ci_aggregate")
load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/node:defs.bzl", "NodeDistInfo", "NpmPackageInfo")
load("@komira//tools/build/node:modules.bzl", "NodeModulesInfo")
load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")
load("@komira//tools/build/readme_examples:task_pages.bzl", "probe_target", "task_dirs", "task_probes")

def _npm_task_example_impl(ctx):
    where = str(ctx.label.raw_target())
    named = [x for x in [ctx.attrs.task, ctx.attrs.probe, ctx.attrs.sql] if x != None]
    if len(named) != 1:
        fail("{}: name exactly one of task, probe and sql".format(where))
    if (ctx.attrs.sql == None) != (ctx.attrs.sql_display == None):
        fail("{}: sql and sql_display go together".format(where))
    dist = ctx.attrs.node[NodeDistInfo]
    npm = ctx.attrs.npm[NpmPackageInfo]
    out = ctx.actions.declare_output(ctx.label.name + ".pass")
    cmd = cmd_args(
        ctx.attrs.act[RunInfo],
        "run-task-example",
        "--node",
        dist.root,
        "--libs",
        dist.native_libs,
        "--npm",
        npm.closure[npm.name][1],
        "--tsc",
        ctx.attrs.tsc[NodeModulesInfo].dir,
        "--out",
        out.as_output(),
        "--tree",
        ctx.attrs.tree[DefaultInfo].default_outputs[0],
        "--display",
        ctx.attrs.display,
        "--install",
        ctx.attrs.install,
    )
    for t in ctx.attrs.tarballs:
        cmd.add("--tarball", t)
    if ctx.attrs.task != None:
        cmd.add("--task", ctx.attrs.task)
    elif ctx.attrs.probe != None:
        cmd.add("--probe", ctx.attrs.probe)
    else:
        cmd.add("--sql", ctx.attrs.sql, "--sql-display", ctx.attrs.sql_display)
    if ctx.attrs.expect_failure != None:
        cmd.add("--expect-failure", ctx.attrs.expect_failure)
    ctx.actions.run(cmd, category = "npm_task_example")
    return [DefaultInfo(default_output = out)]

_npm_task_example = rule(
    impl = _npm_task_example_impl,
    doc = "Installs the npm tarball `install` and `tarballs` into an empty project with the pinned npm, type-checks one task example or probe of `tree` (or, with `sql`, runs every case of a SQL tree) with the pinned TypeScript compiler, and runs it with the pinned Node.js from a new empty directory (tools/build/node_tools, `run-task-example`); the output exists only if the run passed, or, with `expect_failure`, failed with exactly that line.",
    attrs = {
        "act": attrs.exec_dep(default = "komira//tools/build/node_tools:node_act", providers = [RunInfo]),
        "display": attrs.string(),
        "expect_failure": attrs.option(attrs.string(), default = None),
        "install": attrs.source(default = "komira//node:package"),
        "node": attrs.exec_dep(default = "komira//third_party/node:node", providers = [NodeDistInfo]),
        "npm": attrs.exec_dep(default = "komira//third_party/node:npm", providers = [NpmPackageInfo]),
        "probe": attrs.option(attrs.string(), default = None),
        "sql": attrs.option(attrs.source(), default = None),
        "sql_display": attrs.option(attrs.string(), default = None),
        "tarballs": attrs.list(attrs.source(), default = ["komira//node:package_linux_x64"] + INSTALL_REGISTRY),
        "task": attrs.option(attrs.string(), default = None),
        "tree": attrs.dep(),
        "tsc": attrs.dep(default = "komira//node/devtools:modules", providers = [NodeModulesInfo]),
    },
)

def _npm_registry_install_impl(ctx):
    dist = ctx.attrs.node[NodeDistInfo]
    npm = ctx.attrs.npm[NpmPackageInfo]
    out = ctx.actions.declare_output(ctx.label.name + ".pass")
    cmd = cmd_args(
        ctx.attrs.act[RunInfo],
        "registry-install",
        "--node",
        dist.root,
        "--libs",
        dist.native_libs,
        "--npm",
        npm.closure[npm.name][1],
        "--tsc",
        ctx.attrs.tsc[NodeModulesInfo].dir,
        "--out",
        out.as_output(),
        "--tree",
        ctx.attrs.tree[DefaultInfo].default_outputs[0],
        "--display",
        ctx.attrs.display,
        "--package",
        ctx.attrs.package,
    )
    for t in ctx.attrs.tarballs:
        cmd.add("--tarball", t)
    for n in ctx.attrs.absent:
        cmd.add("--absent", n)
    if ctx.attrs.expect_failure != None:
        cmd.add("--expect-failure", ctx.attrs.expect_failure)
    ctx.actions.run(cmd, category = "npm_registry_install")
    return [DefaultInfo(default_output = out)]

_npm_registry_install = rule(
    impl = _npm_registry_install_impl,
    doc = "Serves `tarballs` from a loopback npm registry, runs `npm install <package>` against it in an empty folder with the pinned npm, and type-checks and runs every task example of `tree` there (tools/build/node_tools, `registry-install`); the output exists only if all of it passed, or, with `expect_failure`, the run failed with exactly that line.",
    attrs = {
        "absent": attrs.list(attrs.string(), default = []),
        "act": attrs.exec_dep(default = "komira//tools/build/node_tools:node_act", providers = [RunInfo]),
        "display": attrs.string(),
        "expect_failure": attrs.option(attrs.string(), default = None),
        "node": attrs.exec_dep(default = "komira//third_party/node:node", providers = [NodeDistInfo]),
        "npm": attrs.exec_dep(default = "komira//third_party/node:npm", providers = [NpmPackageInfo]),
        "package": attrs.string(default = "@komira-ai/komira"),
        "tarballs": attrs.list(attrs.source(), default = ["komira//node:package", "komira//node:package_linux_x64"] + INSTALL_REGISTRY),
        "tree": attrs.dep(),
        "tsc": attrs.dep(default = "komira//node/devtools:modules", providers = [NodeModulesInfo]),
    },
)

def _npm_registry_install_macro(**kwargs):
    kwargs.setdefault("exec_compatible_with", LINUX_X86_64)
    _npm_registry_install(**kwargs)

npm_registry_install = declares_docs(_npm_registry_install_macro)

def _npm_task_example_macro(**kwargs):
    kwargs.setdefault("exec_compatible_with", LINUX_X86_64)
    _npm_task_example(**kwargs)

npm_task_example = declares_docs(_npm_task_example_macro)

def npm_sql_tasks(name, tree, run, display, run_display, expect_failure = None):
    """One run over every directory of the SQL tree `tree`, with `run` as the
    program (see the module's doc)."""
    npm_task_example(
        name = name,
        display = display,
        tree = tree,
        sql = run,
        sql_display = run_display,
        expect_failure = expect_failure,
    )

def npm_task_examples(name, files, tree, display):
    """One run per task directory and per probe of `files`, and `name`, the
    aggregate of them all (see the module's doc)."""
    runs = []
    for t in task_dirs(files):
        npm_task_example(name = t, display = display, tree = tree, task = t)
        runs.append(":" + t)
    for p in task_probes(files, ".ts"):
        npm_task_example(name = probe_target(p), display = display, tree = tree, probe = p)
        runs.append(":" + probe_target(p))
    ci_aggregate(name = name, deps = runs)
