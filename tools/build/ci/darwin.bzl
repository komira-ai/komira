"""The macOS part of the pull request check: which of the affected targets are built for darwin-arm64.

    darwin_select(affected, packages, aggregates, darwin_set, twins, twin_sets) -> struct(kind, targets, reason)

`affected` is the list the selector printed (tools/build/ci/affected.bxl: one label per line, the
targets a change reaches, or an aggregate of the check set). `packages` is the macOS set, the
directory names under src/ that release/darwin_libs.bzl builds for darwin-arm64 (DARWIN_PACKAGES).
`twins` maps the label of each common-task example and probe (python/task_examples.bzl) to the
label of its macOS twin, the same run on the macOS arm64 wheel; `twin_sets` are the aggregates of
the twins (DARWIN_TWIN_SETS), which darwin.bxl reads `twins` off (`twins_of`).

The answer, built by pr.yml's step `build for macOS` on the farm's macOS workers:

  WHOLE    the list holds an aggregate (the change could not be mapped, or touches the build
           system): the whole macOS set, `darwin_set` (//release:mopm_darwin_libs), and every
           twin, `twin_sets`.
  SOME     the `:lib` of each package of the set that the change reaches, in the order of
           `packages`, then the twin of each example or probe it reaches, in label order. A `:lib`
           exists only once the package's welded tests passed, so building it runs those tests on a
           Mac; the `:lib` of every package it depends on is built first. A twin is a test: building
           it installs the macOS wheel (built first, on the Macs) and runs the example there. A change
           to the wheel's closure reaches every example, so it builds every twin. A change
           that reaches only macOS-only targets (the macOS wheel, its pinned pyarrow, protobuf
           and CPython), all left out of the check set, is widened by the selector to the
           aggregate, so it is WHOLE.
  NONE     the change reaches no package of the set and no example: no macOS build.
  BROKEN   a line of `affected` is not a target label: the selector's output changed shape, and
           reading it as NONE would pass a change no Mac built. darwin.bxl fails on it.

Only a package's `:lib` is picked, never the other targets of its directory (the adopted label,
`:conda`, the coverage targets): the macOS set is those libraries, and they are what
release-macos.yml builds after the merge. Of the examples' package only the examples and probes
that have a twin are mapped (not the pages check, the aggregate, or the refusal fixtures). A label
of the tests cell is never picked.
"""

WHOLE = "WHOLE"
SOME = "SOME"
NONE = "NONE"
BROKEN = "BROKEN"

def _lib_label(package):
    return "komira//src/{}:lib".format(package)

def _normal(label):
    # The selector prints cell-qualified labels; a bare `//` label is the komira cell's.
    label = label.strip()
    if label.startswith("//"):
        return "komira" + label
    return label

# The aggregates of the macOS twins of the common-task examples (python/docs/tasks/BUCK,
# `task_examples`' `macos`): what WHOLE builds besides the macOS set, and what darwin.bxl reads the
# twins off. release-macos.yml builds them too (DARWIN_PYTHON_HARNESS, release/darwin_libs.bzl).
DARWIN_TWIN_SETS = ["komira//python/docs/tasks:examples_macos_arm64"]

# The suffix of a twin's name (MACOS_TWIN_SUFFIX of python/task_examples.bzl).
TWIN_SUFFIX = "_macos_arm64"

def twins_of(labels):
    """struct(twins, failure): `twins` maps the label each twin of `labels` is the twin of (its
    own label without TWIN_SUFFIX) to the twin's label; `failure` names a label without the suffix,
    else None. A twin set whose deps changed shape fails darwin.bxl, never reads as no twin."""
    twins = {}
    for twin in labels:
        label = _normal(twin)
        if not label.endswith(TWIN_SUFFIX):
            return struct(twins = {}, failure = "darwin: BROKEN: {} is not a macOS twin: its name does not end in {}".format(repr(twin), TWIN_SUFFIX))
        twins[label[:-len(TWIN_SUFFIX)]] = label
    return struct(twins = twins, failure = None)

def twin_labels(ctx, twin_sets):
    """From a BXL script's `ctx`: the labels of the `deps` of each of `twin_sets` (uquery: no platform is configured)."""
    out = []
    for twin_set in twin_sets:
        for node in ctx.uquery().eval(twin_set):
            out += [str(t) for t in node.get_attr("deps")]
    return out

def _count(n, total, what):
    return "{} of the {} {}".format(n, total, what)

def darwin_select(affected, packages, aggregates, darwin_set, twins, twin_sets):
    """See the module documentation."""
    labels = {}
    for line in affected:
        label = _normal(line)
        if not label:
            continue
        if "//" not in label or ":" not in label.split("//", 1)[1]:
            return struct(kind = BROKEN, targets = [], reason = "{} is not a target label: the selector's output changed shape".format(repr(line)))
        labels[label] = True
    for aggregate in aggregates:
        if aggregate in labels:
            return struct(kind = WHOLE, targets = [darwin_set] + twin_sets, reason = "the change is built as {}, so the whole macOS set and every example's macOS twin are".format(aggregate))
    picked = [_lib_label(p) for p in packages if _lib_label(p) in labels]
    examples = [twins[l] for l in sorted(twins.keys()) if l in labels]
    if not picked and not examples:
        return struct(kind = NONE, targets = [], reason = "the change reaches no library of the macOS set and no example")
    reasons = []
    if picked:
        reasons.append(_count(len(picked), len(packages), "libraries of the macOS set"))
    if examples:
        reasons.append(_count(len(examples), len(twins), "examples' macOS twins"))
    return struct(kind = SOME, targets = picked + examples, reason = " and ".join(reasons))

def darwin_answer(affected, packages, aggregates, darwin_set, twins, twin_sets):
    """What darwin.bxl:select does with `affected`: struct(failure, log, stdout).

    `failure` is the message it fails with (BROKEN), else None; `log` is the one line it prints to
    the log, `darwin: <KIND>: <reason>`; `stdout` the labels it prints, one per line. The recorded
    runs of the command (tools/build/ci/darwin_targets/fixtures) hold these lines as it printed them.
    """
    verdict = darwin_select(affected, packages, aggregates, darwin_set, twins, twin_sets)
    if verdict.kind == BROKEN:
        return struct(failure = "darwin: BROKEN: " + verdict.reason, log = None, stdout = [])
    return struct(failure = None, log = "darwin: {}: {}".format(verdict.kind, verdict.reason), stdout = verdict.targets)
