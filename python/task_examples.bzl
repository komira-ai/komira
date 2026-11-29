"""The wheel tests of the Python task examples (python/docs/tasks/BUCK).

`task_examples(name, files, tree, python, wheels, script)` declares one
`wheel_install_test` per task directory of `files` (the package's
`glob(["*/**"])`), named as the directory, and one per probe,
`<task>__probe_<name>`, each running `script` with `--task <task>` or
`--probe <task>/<name>` over `tree`. It also declares `name`, a
`ci_aggregate` (tools/build/ci/aggregate.bzl) of every one of them. Each wheel
test is a dependency of `name`, so none is a root of the check set: the
check set's root files (ci/roots/, tools/build/ci/roots.bzl) hold `name` alone, and
adding or removing a task directory adds or deletes none. Building `name` builds every
wheel test, and a failing one fails the build under its own label, the
directory's name. What each example prints, or each probe fails with, is held by
its wheel test.

The check of the catalogue against the directories, the pages' freshness
check and the helpers `task_dirs(files)` and `task_probes(files, ext)` that
read the two lists off `files` are shared by every language's tree
(tools/build/readme_examples/task_pages.bzl).
"""

load("@komira//python:install_test.bzl", "wheel_install_test")
load("@komira//tools/build/ci:aggregate.bzl", "ci_aggregate")
load("@komira//tools/build/readme_examples:task_pages.bzl", "probe_target", "task_dirs", "task_probes")

def task_examples(name, files, tree, python, wheels, script):
    """One wheel test per task directory and per probe of `files`, and `name`,
    the aggregate of them all (see the module's doc)."""
    tests = []
    for t in task_dirs(files):
        wheel_install_test(
            name = t,
            python = python,
            wheels = wheels,
            script = script,
            args = ["--task", t],
            files = {"--tasks-dir": tree},
        )
        tests.append(":" + t)
    for p in task_probes(files, ".py"):
        wheel_install_test(
            name = probe_target(p),
            python = python,
            wheels = wheels,
            script = script,
            args = ["--probe", p],
            files = {"--tasks-dir": tree},
        )
        tests.append(":" + probe_target(p))
    ci_aggregate(name = name, deps = tests)
