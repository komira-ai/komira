"""The wheel tests of the Python and SQL task examples (python/docs/tasks/BUCK,
python/docs/sql_tasks/BUCK).

`task_examples(name, files, python, wheels, script, macos = None, probe_ext = ".py", extra_files = {})`
declares one `wheel_install_test` per task directory of `files` (the
package's `glob(["*/**"])`), named as the directory, and one per probe,
`<task>__probe_<name>`, each running `script` with `--task <task>` or
`--probe <task>/<name>`. A test reads only its own task directory: the
filegroup `<task>__files`, the files of `files` under it, so a change to one
task directory reaches that directory's tests and no other (the whole tree is
the pages check's). It also declares `name`, a `ci_aggregate`
(tools/build/ci/aggregate.bzl) of every one of them. Each wheel test is a
dependency of `name`, so none is a root of the check set: the check set's root
files (ci/roots/, tools/build/ci/roots.bzl) hold `name`, or a target that
depends on it (python/docs/tasks/BUCK's `:llms`), alone, and adding or
removing a task directory adds or deletes none. Building `name` builds every
wheel test, and a failing one fails the build under its own label, the
directory's name. What each example prints, or each probe fails with, is held
by its wheel test.

`probe_ext` is the extension of a probe's file (`.sql` for the SQL tree), and
`extra_files` is {flag: source}: files every test is given beside its task
directory, as `<flag> <path>` (the SQL tree's `--run-sql`, the `run_sql.py` its
tests run on each folder's `example.sql`). The defaults leave the Python tree's
tests as they were.

`macos`, when given, is `struct(python, wheels)`: the macOS arm64 interpreter
and wheels. Each test then has a macOS twin, the same run on those, named
`<test>_macos_arm64` (`macos_twin`), configured for darwin-arm64 alone and
reading the same `<task>__files`, and `<name>_macos_arm64` is the
`ci_aggregate` of the twins. The twins are left out of the check set
(tools/build/ci/rules.bzl, EXCLUDED): no pull request builds them, and
release-macos.yml builds the aggregate after the merge.

`task_doc_examples(files, probe_ext = ".py")` declares, for each task
directory of `files`, `doc_examples_<task>`: the example files of the
directory (every file of it, the page and the probes too) as docblocks' docs
tools take a tested example (buildrules' rules/docs, `DocExamplesInfo`), its
marker written only after the directory's wheel tests above passed (the
example's and each probe's). It returns their labels, which the docs check of
the tree (`docs_site`'s `examples`) holds to the example roots of its
docs.toml: a file under a root that none of them lists fails with
`example-untested`. The tests are the wheel tests: this rule runs nothing
of its own but `docblocks digest`, the marker doc_examples writes.

The check of the catalogue against the directories, the pages' check
and the helpers `task_dirs(files)` and `task_probes(files, ext)` that
read the two lists off `files` are shared by every language's tree
(tools/build/readme_examples/task_pages.bzl).
"""

load("@buildrules//rules/docs:defs.bzl", "DocExamplesInfo")
load("@komira//python:install_test.bzl", "wheel_install_test")
load("@komira//tools/build/ci:aggregate.bzl", "ci_aggregate")
load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/platforms:defs.bzl", "DARWIN_ARM64", "LINUX_X86_64")
load("@komira//tools/build/readme_examples:task_pages.bzl", "probe_target", "task_dirs", "task_probes")

# The suffix of a test's macOS twin (`task_examples`' `macos`).
MACOS_TWIN_SUFFIX = "_macos_arm64"

def macos_twin(test):
    """The name of the macOS twin of the test named `test`."""
    return test + MACOS_TWIN_SUFFIX

def task_examples(name, files, python, wheels, script, macos = None, probe_ext = ".py", extra_files = {}):
    """One wheel test per task directory and per probe of `files`, and `name`,
    the aggregate of them all; with `macos`, their macOS twins and their
    aggregate (see the module's doc)."""
    runs = []
    for t in task_dirs(files):
        native.filegroup(
            name = t + "__files",
            srcs = [f for f in files if f.split("/")[0] == t],
        )
        runs.append(struct(name = t, args = ["--task", t], files = ":" + t + "__files"))
    for p in task_probes(files, probe_ext):
        runs.append(struct(name = probe_target(p), args = ["--probe", p], files = ":" + p.split("/")[0] + "__files"))
    for r in runs:
        wheel_install_test(
            name = r.name,
            python = python,
            wheels = wheels,
            script = script,
            args = r.args,
            files = {"--tasks-dir": r.files} | extra_files,
        )
    ci_aggregate(name = name, deps = [":" + r.name for r in runs])
    if macos == None:
        return
    for r in runs:
        wheel_install_test(
            name = macos_twin(r.name),
            python = macos.python,
            wheels = macos.wheels,
            script = script,
            args = r.args,
            files = {"--tasks-dir": r.files} | extra_files,
            exec_compatible_with = DARWIN_ARM64,
            target_compatible_with = DARWIN_ARM64,  # komira-limit:pypi-wheel-macos-arm64-examples
        )
    ci_aggregate(
        name = macos_twin(name),
        deps = [":" + macos_twin(r.name) for r in runs],
        target_compatible_with = DARWIN_ARM64,  # komira-limit:pypi-wheel-macos-arm64-examples
    )

def _short_path(src):
    return src.short_path

def _task_doc_examples_impl(ctx):
    srcs = sorted(ctx.attrs.srcs, key = _short_path)
    passed = []
    for t in ctx.attrs.runs:
        passed += t[DefaultInfo].default_outputs

    # The marker of doc_examples: the sha256 of the files, made only once every
    # test's output is there (each exists only when its run passed).
    marker = ctx.actions.declare_output(ctx.label.name + ".sha256")
    ctx.actions.run(
        cmd_args(ctx.attrs._docblocks[RunInfo], "digest", "--out", marker.as_output(), "--src", srcs, hidden = passed),
        category = "task_doc_examples",
    )
    files = [ctx.label.package + "/" + s.short_path for s in srcs]
    return [DefaultInfo(default_output = marker), DocExamplesInfo(files = files, marker = marker)]

_task_doc_examples_rule = rule(
    impl = _task_doc_examples_impl,
    doc = "The files of one task directory as a tested example of docblocks' docs tools; the marker exists only when the directory's wheel tests passed (python/task_examples.bzl).",
    attrs = {
        # The files of the task directory, files of the tree.
        "srcs": attrs.list(attrs.source()),
        # The wheel tests of the directory: its example's and each probe's.
        "runs": attrs.list(attrs.dep()),
        "_docblocks": attrs.exec_dep(default = "buildrules//tools/docs/docblocks:docblocks", providers = [RunInfo]),
    },
)

_task_doc_examples = declares_docs(_task_doc_examples_rule)

def task_doc_examples(files, probe_ext = ".py", visibility = None):
    """`doc_examples_<task>` for each task directory of `files`, over the
    wheel tests `task_examples` declares for it (see the module's doc); the
    labels of them all. `visibility` is given to each (a skill that links a
    task's files depends on its target)."""
    out = []
    probes = task_probes(files, probe_ext)
    for t in task_dirs(files):
        name = "doc_examples_" + t
        _task_doc_examples(
            name = name,
            srcs = [f for f in files if f.split("/")[0] == t],
            runs = [":" + t] + [":" + probe_target(p) for p in probes if p.split("/")[0] == t],
            exec_compatible_with = LINUX_X86_64,
            visibility = visibility,
        )
        out.append(":" + name)
    return out
