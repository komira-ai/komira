"""The check of the common-task pages (python/docs/tasks/BUCK, `:pages`).

`task_pages_check(name, catalogue, tree, catalogue_display, display)` runs
`tasks-check` of the README examples tool (//tools/build/readme_examples:tool,
tools/build/readme_examples/tasks.zig) over the catalogue `catalogue`
(docs/tasks/catalogue.json) and the task directories of `tree`, a directory
whose subdirectories are the task directories: every directory is named after
a catalogue entry that is not a gap and holds example.py, expected_output.txt,
page.md and nothing but probe pairs, its page shows its files through include
markers that equal them byte for byte (tools/build/readme_examples/task_page.zig),
and every gap names its issues. A refusal names the catalogue
`catalogue_display` and the task files under `display`, and fails the build.
The output, `<name>.txt`, is the tool's report: `<directory> <status>` per task
directory. What each example prints, or each probe fails with, is held by its wheel
test, not here.

`task_examples(name, files, python, wheels, script, macos = None, visibility = None)`
declares those wheel tests: one `wheel_install_test` per task directory of
`files` (the package's `glob(["*/**"])`), named as the directory, and one per
probe, `<task>__probe_<name>`, each running `script` with `--task <task>` or
`--probe <task>/<name>`. A test reads only its own task directory: the
filegroup `<task>__files`, the files of `files` under it, so a change to one
task directory reaches that directory's tests and no other (the whole tree is
the pages check's). It also declares `name`, a `ci_aggregate`
(tools/build/ci/aggregate.bzl) of every one of them. Each wheel test is a
dependency of `name`, so none is a root of the check set: the check set's root
files (ci/roots/, tools/build/ci/roots.bzl) hold `name` alone, and adding or
removing a task directory adds or deletes none. Building `name` builds every
wheel test, and a failing one fails the build under its own label, the
directory's name. `task_dirs(files)` and `task_probes(files)` are the two
lists it reads off `files`.

`macos`, when given, is `struct(python, wheels)`: the macOS arm64 interpreter
and wheels. Each test then has a macOS twin, the same run on those, named
`<test>_macos_arm64` (`macos_twin`), configured for darwin-arm64 alone and
reading the same `<task>__files`, and `<name>_macos_arm64` is the
`ci_aggregate` of the twins. The twins are left out of the check set
(tools/build/ci/rules.bzl, EXCLUDED): the macOS part of the pull request check
(tools/build/ci/darwin.bzl) builds the twin of each test a change reaches, and
release-macos.yml builds the aggregate.

`visibility`, when given, is the visibility of `name` and of the macOS
aggregate (the tests keep the cell's default): the site build
(python/site/defs.bzl) reads both as inputs.
"""

load("@komira//python:install_test.bzl", "wheel_install_test")
load("@komira//tools/build/ci:aggregate.bzl", "ci_aggregate")
load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/platforms:defs.bzl", "DARWIN_ARM64", "LINUX_X86_64")

def _task_pages_check_impl(ctx):
    tree = ctx.attrs.tree[DefaultInfo].default_outputs[0]
    out = ctx.actions.declare_output(ctx.label.name + ".txt")
    ctx.actions.run(
        cmd_args(
            ctx.attrs._tool[RunInfo],
            "tasks-check",
            "--catalogue",
            ctx.attrs.catalogue,
            "--catalogue-display",
            ctx.attrs.catalogue_display,
            "--root",
            tree,
            "--display",
            ctx.attrs.display,
            "--out",
            out.as_output(),
        ),
        category = "task_pages_check",
    )
    return [DefaultInfo(default_output = out)]

_task_pages_check = rule(
    impl = _task_pages_check_impl,
    doc = "The catalogue of common tasks against one language's task directories (python/task_examples.bzl); the output is the report, and a refusal fails the build.",
    attrs = {
        "catalogue": attrs.source(),
        "catalogue_display": attrs.string(),
        "display": attrs.string(),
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

def task_probes(files):
    """The sorted probes of `files`, `<task>/<name>` for each
    `<task>/probe_<name>.py`."""
    return sorted([
        f.split("/")[0] + "/" + f.split("/")[1][len("probe_"):-len(".py")]
        for f in files
        if f.count("/") == 1 and f.split("/")[1].startswith("probe_") and f.endswith(".py")
    ])

def probe_target(probe):
    """The wheel test's name of the probe `<task>/<name>`: `<task>__probe_<name>`."""
    return probe.replace("/", "__probe_")

# The suffix of a test's macOS twin (`task_examples`' `macos`).
MACOS_TWIN_SUFFIX = "_macos_arm64"

def macos_twin(test):
    """The name of the macOS twin of the test named `test`."""
    return test + MACOS_TWIN_SUFFIX

def task_examples(name, files, python, wheels, script, macos = None, visibility = None):
    """One wheel test per task directory and per probe of `files`, and `name`,
    the aggregate of them all; with `macos`, their macOS twins and their
    aggregate (see the module's doc)."""
    vis = {} if visibility == None else {"visibility": visibility}
    runs = []
    for t in task_dirs(files):
        native.filegroup(
            name = t + "__files",
            srcs = [f for f in files if f.split("/")[0] == t],
        )
        runs.append(struct(name = t, args = ["--task", t], files = ":" + t + "__files"))
    for p in task_probes(files):
        runs.append(struct(name = probe_target(p), args = ["--probe", p], files = ":" + p.split("/")[0] + "__files"))
    for r in runs:
        wheel_install_test(
            name = r.name,
            python = python,
            wheels = wheels,
            script = script,
            args = r.args,
            files = {"--tasks-dir": r.files},
        )
    ci_aggregate(name = name, deps = [":" + r.name for r in runs], **vis)
    if macos == None:
        return
    for r in runs:
        wheel_install_test(
            name = macos_twin(r.name),
            python = macos.python,
            wheels = macos.wheels,
            script = script,
            args = r.args,
            files = {"--tasks-dir": r.files},
            exec_compatible_with = DARWIN_ARM64,
            target_compatible_with = DARWIN_ARM64,  # komira-limit:pypi-wheel-macos-arm64-examples
        )
    ci_aggregate(
        name = macos_twin(name),
        deps = [":" + macos_twin(r.name) for r in runs],
        target_compatible_with = DARWIN_ARM64,  # komira-limit:pypi-wheel-macos-arm64-examples
        **vis
    )
