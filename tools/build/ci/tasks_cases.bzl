"""The cases of the common-task examples in the check set's committed roots (run by cases.bxl).

`task_examples` (python/task_examples.bzl) declares one wheel test per task
directory and per probe, and an aggregate of them, `:examples`, so that the
check set's roots (one file per root, roots.bzl) hold the aggregate and no task:
a pull request that adds a task directory then adds or deletes no root file.

The fixture is two trees declared as python/docs/tasks/BUCK declares the real
one (python/docs/task_tree_fixture/): `before` with two task directories (one
with a probe), `after` the same with one directory more. A fixture directory
holds an expected output and, in 2-b, a probe: the macro reads the directory
names and the probe file names, never their contents. The cases configure
them (nothing builds them) and hold:

  - the root files: the roots of each tree, written as the real package's
    labels, give the same root files;
  - the one row: each tree's only root is its `:examples`;
  - what the row builds: every task directory and probe of each tree, the added
    one too, has its own target named after it, and `:examples` reaches it;
  - the real package: its roots are the targets that do not change with the
    tree (`:llms`, the site's text for machines, which depends on `:examples`
    and the pages check `:pages` in their place; the other minors' runs;
    `:frames_only`, which reads the examples that run as frames alone; the
    refusals), and its aggregate reaches every task directory's target;
  - the macOS twins: each tree's `:examples_macos_arm64` holds exactly one
    twin per example and probe, the added directory's too; the selector reaches
    the twins of the examples a change reaches, and the row of EXCLUDED
    (`twins_pattern`) drops every one from the Linux list;
  - what a change selects for macOS, the selector (buildrules' `select`) and
    darwin.bzl run as pr.yml runs them over the `after` tree: a change to one
    task directory's example selects that directory's targets alone and builds
    exactly its twin; one to a directory with a probe builds the example's and
    the probe's twins; a change to the wheel (the placeholder every test
    installs) builds every twin; a change reaching no example builds none.
"""

load("@buildrules//rules/affected:defs.bzl", "make_graph", "select", "without_left_out")
load(":ci_graph.bzl", "check_nodes", "closure", "roots")
load(":darwin.bzl", "SOME", "darwin_select", "twin_labels", "twins_of")
load(":roots.bzl", "root_files")
load(":rules.bzl", "AGGREGATE", "EXCLUDED", "twins_pattern")

TASKS_PACKAGE = "komira//python/docs/tasks"

_FIXTURE = "komira//python/docs/task_tree_fixture"
_BEFORE = _FIXTURE + "/before"
_AFTER = _FIXTURE + "/after"

# The checks of each fixture tree: one target per task directory and per probe, and the aggregate.
_BEFORE_CHECKS = ["1-a", "2-b", "2-b__probe_x", "examples"]
_AFTER_CHECKS = ["1-a", "2-b", "2-b__probe_x", "3-c", "examples"]

# The roots of the real package that do not change with its tree (python/docs/tasks/BUCK).
_REAL_ROOTS = [
    "examples_py311",
    "examples_py312",
    "examples_py314",
    "frames_only",
    "llms",
    "refuses_example_that_calls_sql",
    "refuses_example_that_is_not_python",
    "refuses_example_that_raises",
    "refuses_example_that_registers_a_table",
    "refuses_probe_that_runs",
    "refuses_probe_with_another_error",
    "refuses_wrong_expected_output",
]

def _labels(package, names):
    return ["{}:{}".format(package, n) for n in names]

def _as_real(labels, package):
    """`labels` of `package` written as rows of the real tasks package."""
    return [TASKS_PACKAGE + l[len(package):] for l in labels]

def generated_files_differ(before, after):
    """The paths whose content differs between two maps of generated files (path ->
    content, as `root_files` returns), a path only one side has among them, sorted;
    [] when they are the same."""
    paths = sorted({p: True for p in before.keys() + after.keys()}.keys())
    return [p for p in paths if before.get(p) != after.get(p)]

def _without_doc_tree(nodes):
    """`nodes` without the package's `doc_tree`, which every package declares
    (tools/build/lint/doc_tree.bzl) and which is a root only within one package:
    in the whole check set the parent package's doc_tree depends on it."""
    return {l: n for l, n in nodes.items() if l.split(":")[1] != "doc_tree"}

def _fixture_nodes(ctx, package):
    return _without_doc_tree(check_nodes(ctx, [package + ":"], AGGREGATE.split(":")[0] + ":"))

def task_tree_cases(ctx):
    """The cases above, over the configured fixture and the real package."""
    out = []
    before = _fixture_nodes(ctx, _BEFORE)
    after = _fixture_nodes(ctx, _AFTER)

    # adding a task directory adds or deletes no root file
    files_before = root_files(_as_real(roots(before), _BEFORE), [])
    files_after = root_files(_as_real(roots(after), _AFTER), [])
    differ = generated_files_differ(files_before, files_after)
    if differ:
        out.append("tasks: adding the task directory 3-c changed the root files {}: the roots were {}, then {}".format(
            ", ".join(differ),
            roots(before),
            roots(after),
        ))

    # the one row of each tree is its aggregate
    for package, nodes in [(_BEFORE, before), (_AFTER, after)]:
        if roots(nodes) != [package + ":examples"]:
            out.append("tasks: the roots of {} are {}, wanted only {}:examples".format(package, roots(nodes), package))

    # every task directory and probe, the added one too, is a target named after it that the row builds
    for package, nodes, names in [(_BEFORE, before, _BEFORE_CHECKS), (_AFTER, after, _AFTER_CHECKS)]:
        if sorted(nodes.keys()) != _labels(package, names):
            out.append("tasks: the checks of {} are {}, wanted {}".format(package, sorted(nodes.keys()), _labels(package, names)))
        reached = closure(ctx, package + ":examples")
        lost = [l for l in _labels(package, names) if l not in reached]
        if lost:
            out.append("tasks: {}:examples does not reach {}".format(package, ", ".join(lost)))

    # the real package: one row for its tasks, beside the targets that never change with the tree
    real = _without_doc_tree(check_nodes(ctx, [TASKS_PACKAGE + ":"], AGGREGATE.split(":")[0] + ":", [p for p, _ in EXCLUDED]))
    if roots(real) != _labels(TASKS_PACKAGE, _REAL_ROOTS):
        out.append("tasks: the roots of {} are {}, wanted {}: a task's target must be reached from :examples, not be a row of its own".format(
            TASKS_PACKAGE,
            roots(real),
            _labels(TASKS_PACKAGE, _REAL_ROOTS),
        ))
    # :examples and :pages are not roots of their own: the root :llms reaches both
    via_llms = closure(ctx, TASKS_PACKAGE + ":llms")
    unreached = [l for l in _labels(TASKS_PACKAGE, ["examples", "pages"]) if l not in via_llms]
    if unreached:
        out.append("tasks: {}:llms does not reach {}, which then is no root of the check set".format(TASKS_PACKAGE, ", ".join(unreached)))
    reached = closure(ctx, TASKS_PACKAGE + ":examples")
    per_task = [l for l in real.keys() if l.split(":")[1][0].isdigit()]
    if not per_task:
        out.append("tasks: {} has no target of a task directory".format(TASKS_PACKAGE))
    lost = sorted([l for l in per_task if l not in reached])
    if lost:
        out.append("tasks: {}:examples does not reach {}".format(TASKS_PACKAGE, ", ".join(lost)))

    out += _twin_cases(ctx)

    # the comparison itself: a differing file is named, identical outputs name none
    if generated_files_differ({"a": ["x"], "b": ["y"]}, {"a": ["x"], "b": ["z"]}) != ["b"]:
        out.append("tasks: generated_files_differ must name the one file whose lines differ")
    if generated_files_differ({"a": ["x"]}, {"a": ["x"], "c": []}) != ["c"]:
        out.append("tasks: generated_files_differ must name a file only one side has")
    if generated_files_differ(files_before, files_before) != []:
        out.append("tasks: generated_files_differ must find nothing between identical outputs")
    return out

# A package outside the examples, in the scope of the selection cases: a change to it reaches no
# example (tools/build/ci/cases.bxl's fixture).
_OTHER = "komira//tools/build/ci/fixture"
_OTHER_PKG = "tools/build/ci/fixture/agg"

def _macos_selection(ctx, g, package, changed):
    """The twins pr.yml's macOS part builds for a change to the files `changed`, over the graph `g`:
    the selector's targets, without the twins (the row rules.bzl EXCLUDED holds for the real
    package), through darwin_select with no library of the macOS set."""
    v = select(struct(widen = [], inert = []), changed, g, _OTHER_PKG)
    kept = without_left_out(ctx, v.targets, [twins_pattern(package)])
    v = struct(targets = v.targets, kept = kept)
    twins = twins_of(twin_labels(ctx, [package + ":examples_macos_arm64"])).twins
    return v, darwin_select(kept, [], [AGGREGATE], "komira//release:mopm_darwin_libs", twins, [package + ":examples_macos_arm64"])

def _twin_cases(ctx):
    out = []

    # one twin per example and probe, the added one too
    for package, names in [(_BEFORE, _BEFORE_CHECKS), (_AFTER, _AFTER_CHECKS)]:
        twins = twins_of(twin_labels(ctx, [package + ":examples_macos_arm64"]))
        want = {l: l + "_macos_arm64" for l in _labels(package, [n for n in names if n != "examples"])}
        if twins.failure or twins.twins != want:
            out.append("tasks: the twins of {}:examples_macos_arm64 are {} ({}), wanted {}".format(package, twins.twins, twins.failure, want))

    # what a change builds for macOS
    g = make_graph(ctx, [_AFTER + ":", _OTHER + ":leaf", _OTHER + ":leaf_src"], "komira//" + _OTHER_PKG + ":")
    tree = _AFTER.split("//")[1] + "/"
    for name, changed, twins in [
        ("one example changed builds exactly its twin", [tree + "3-c/expected_output.txt"], ["3-c"]),
        ("a directory with a probe builds its example's and its probe's twins", [tree + "2-b/expected_output.txt"], ["2-b", "2-b__probe_x"]),
        ("a probe changed builds its directory's twins", [tree + "2-b/probe_x.py"], ["2-b", "2-b__probe_x"]),
        ("the wheel changed builds every twin", [tree + "placeholder_wheel.txt"], ["1-a", "2-b", "2-b__probe_x", "3-c"]),
        ("a change that reaches no example builds no twin", ["tools/build/ci/fixture/leaf.txt"], []),
    ]:
        v, got = _macos_selection(ctx, g, _AFTER, changed)
        want = _labels(_AFTER, [t + "_macos_arm64" for t in twins])
        linux = sorted([t for t in v.targets if t.startswith(_AFTER + ":") and t.split(":")[1][0].isdigit() and not t.endswith("_macos_arm64") and not t.endswith("__files")])
        if got.targets != want or (twins and got.kind != SOME):
            out.append("tasks: {}: the macOS part builds {} ({}: {}), wanted {}".format(name, got.targets, got.kind, got.reason, want))
        # the selector reaches the twins themselves (uquery), and the row of EXCLUDED drops every one
        raw = sorted([t for t in v.targets if t.endswith("_macos_arm64") and t != _AFTER + ":examples_macos_arm64"])
        if raw != sorted(want):
            out.append("tasks: {}: the selector reaches the twins {}, wanted {}".format(name, raw, sorted(want)))
        if [t for t in v.kept if t.endswith("_macos_arm64")]:
            out.append("tasks: {}: twins_pattern leaves {} in the Linux list".format(name, [t for t in v.kept if t.endswith("_macos_arm64")]))
        if linux != _labels(_AFTER, twins):
            out.append("tasks: {}: the selector reaches the examples {}, wanted {}".format(name, linux, _labels(_AFTER, twins)))
    return out
