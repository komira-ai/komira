"""The check of the common-task pages of every language's tree (python/docs/tasks/BUCK, node/docs/tasks/BUCK, python/docs/sql_tasks/BUCK, src/komira/docs/tasks/BUCK: `:pages`).

`task_pages_check(name, profile, catalogue, catalogue_display, tree, shared)`
runs `tasks-check --profile <profile>` of the README examples tool
(//tools/build/readme_examples:tool, tools/build/readme_examples/tasks.zig and
profiles.zig) over the catalogue `catalogue` (docs/tasks/catalogue.json) and
the task directories of `tree`, a directory whose subdirectories are the task
directories: every directory is named after a catalogue entry that is not a
gap and whose form `profile` names works or is partial, every such entry has
its directory, a directory holds the profile's example (`example.py`,
`example.ts`), expected_output.txt, page.md and nothing but probe pairs, its
page links each of its files (tools/build/readme_examples/task_page.zig;
docs/tasks/README.md, "A page that links its files"), every gap names its
issues, and every non-gap entry records each form
(docs/design/task_examples_languages.md, section 5). A refusal names the
catalogue `catalogue_display` and the task files under the profile's tree, and
fails the build.
`shared` (optional, none by default) maps a file name to a file that every page
of the tree links and that lives outside the task directories: the SQL tree's
`run_sql.py` (docs/design/task_examples_languages.md, section
4). Each pair is given to `tasks-check` as `--shared <name>=<file>`; the names
are exactly the profile's `shared` (tools/build/readme_examples/profiles.zig),
or the tool refuses with a usage error.
The output, `<name>.txt`, is the tool's report: `<directory> <form status>`
per task directory, a line per catalogue entry with its status in each form,
and a line per form counting them. What each example prints, or each probe
fails with, is held by its own run (python/task_examples.bzl,
node/task_examples.bzl), not here.

`task_dirs(files)` and `task_probes(files, ext)` are the two lists a tree's
runs are declared from: the task directories of `files` (the package's
`glob(["*/**"])`), and the probes, `<task>/<name>` for each
`<task>/probe_<name><ext>`. `probe_target(probe)` is the name of a probe's
run, `<task>__probe_<name>`.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")

def _task_pages_check_impl(ctx):
    tree = ctx.attrs.tree[DefaultInfo].default_outputs[0]
    out = ctx.actions.declare_output(ctx.label.name + ".txt")
    ctx.actions.run(
        cmd_args(
            ctx.attrs._tool[RunInfo],
            "tasks-check",
            "--profile",
            ctx.attrs.profile,
            "--catalogue",
            ctx.attrs.catalogue,
            "--catalogue-display",
            ctx.attrs.catalogue_display,
            "--root",
            tree,
            "--out",
            out.as_output(),
            [cmd_args("--shared", cmd_args(name, ctx.attrs.shared[name], delimiter = "=")) for name in sorted(ctx.attrs.shared.keys())],
        ),
        category = "task_pages_check",
    )
    return [DefaultInfo(default_output = out)]

_task_pages_check = rule(
    impl = _task_pages_check_impl,
    doc = "The catalogue of common tasks against one language's task directories and their pages (tools/build/readme_examples/task_pages.bzl); the output is the report, and a refusal fails the build.",
    attrs = {
        "catalogue": attrs.source(),
        "catalogue_display": attrs.string(),
        "profile": attrs.string(),
        "shared": attrs.dict(attrs.string(), attrs.source(), default = {}),
        "tree": attrs.dep(),
        "_tool": attrs.exec_dep(default = "komira//tools/build/readme_examples:tool", providers = [RunInfo]),
    },
)

def _task_pages_check_macro(**kwargs):
    kwargs.setdefault("exec_compatible_with", LINUX_X86_64)
    _task_pages_check(**kwargs)

task_pages_check = declares_docs(_task_pages_check_macro)

def task_dirs(files):
    """The sorted task directories of `files` (paths below the package): the
    first component of every path that has one."""
    return sorted({f.split("/")[0]: True for f in files if "/" in f}.keys())

def task_probes(files, ext):
    """The sorted probes of `files`, `<task>/<name>` for each
    `<task>/probe_<name><ext>` (`ext` the profile's probe extension, `.py`,
    `.ts` or `.mojo`)."""
    return sorted([
        f.split("/")[0] + "/" + f.split("/")[1][len("probe_"):-len(ext)]
        for f in files
        if f.count("/") == 1 and f.split("/")[1].startswith("probe_") and f.endswith(ext)
    ])

def probe_target(probe):
    """The run's name of the probe `<task>/<name>`: `<task>__probe_<name>`."""
    return probe.replace("/", "__probe_")
