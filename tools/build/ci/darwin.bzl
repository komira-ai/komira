"""The macOS part of the pull request check: which of the affected targets are built for darwin-arm64.

    darwin_select(affected, packages, aggregates, darwin_set, harness_libs) -> struct(kind, targets, reason)

`affected` is the list the selector printed (tools/build/ci/affected.bxl: one label per line, the
targets a change reaches, or an aggregate of the check set). `packages` is the macOS set, the
directory names under src/ that release/darwin_libs.bzl builds for darwin-arm64 (DARWIN_PACKAGES).
`harness_libs` is the Mojo libraries the macOS Python harness tests load (DARWIN_HARNESS_LIBS of
release/darwin_libs.bzl: the wheel's native library and the hello test's shared library), labels.

The answer, built by pr.yml's step `build for macOS` on the farm's macOS workers:

  WHOLE    the list holds an aggregate (the change could not be mapped, or touches the build
           system): the whole macOS set, `darwin_set` (//release:mopm_darwin_libs), then every
           library of `harness_libs`.
  SOME     the `:lib` of each package of the set that the change reaches, in the order of
           `packages`, then each library of `harness_libs` the change reaches, in their order. A
           `:lib` exists only once the package's welded tests passed, so building it runs those
           tests on a Mac; the `:lib` of every package it depends on is built first, and a harness
           library is built with the Mojo libraries it links and their welded tests. These are what
           release-macos.yml builds after the merge, in the same configuration, so the merge
           group's check leaves it those actions in the cache; the macOS wheel and the Python
           harness tests themselves are built only there.
  NONE     the change reaches no package of the set and no harness library: no macOS build.
  BROKEN   a line of `affected` is not a target label: the selector's output changed shape, and
           reading it as NONE would pass a change no Mac built. darwin.bxl fails on it.

Only a package's `:lib` is picked, never the other targets of its directory (the adopted label,
`:conda`, the coverage targets), and of the rest only the harness libraries: the macOS set is those
libraries, and they and the harness libraries are what release-macos.yml builds after the merge. A
label of the tests cell is never picked.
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

def _harness_part(picked, harness_libs):
    # The reason's clause for the harness libraries, empty when there are none to choose from.
    if not harness_libs:
        return ""
    return ", and {} of the {} libraries of the macOS Python harness tests".format(len(picked), len(harness_libs))

def darwin_select(affected, packages, aggregates, darwin_set, harness_libs = []):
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
            whole = ", and every library of the macOS Python harness tests" if harness_libs else ""
            return struct(kind = WHOLE, targets = [darwin_set] + list(harness_libs), reason = "the change is built as {}, so the whole macOS set is{}".format(aggregate, whole))
    picked = [_lib_label(p) for p in packages if _lib_label(p) in labels]
    harness = []
    for lib in harness_libs:
        label = _normal(lib)
        if label in labels and label not in harness:
            harness.append(label)
    if not picked and not harness:
        none = " or of the macOS Python harness tests" if harness_libs else ""
        return struct(kind = NONE, targets = [], reason = "the change reaches no library of the macOS set{}".format(none))
    return struct(kind = SOME, targets = picked + harness, reason = "{} of the {} libraries of the macOS set{}".format(len(picked), len(packages), _harness_part(harness, harness_libs)))

def darwin_answer(affected, packages, aggregates, darwin_set, harness_libs = []):
    """What darwin.bxl:select does with `affected`: struct(failure, log, stdout).

    `failure` is the message it fails with (BROKEN), else None; `log` is the one line it prints to
    the log, `darwin: <KIND>: <reason>`; `stdout` the labels it prints, one per line. The recorded
    runs of the command (tools/build/ci/darwin_targets/fixtures) are samples of that output, which
    darwin_targets reads by its verdict word and labels only; they are older than this text.
    """
    verdict = darwin_select(affected, packages, aggregates, darwin_set, harness_libs)
    if verdict.kind == BROKEN:
        return struct(failure = "darwin: BROKEN: " + verdict.reason, log = None, stdout = [])
    return struct(failure = None, log = "darwin: {}: {}".format(verdict.kind, verdict.reason), stdout = verdict.targets)

def harness_uncovered(libraries, covered):
    """The labels of `libraries` (the Mojo libraries of the macOS Python harness tests' closure) that
    are not in `covered` (the closure of the harness libraries and of the macOS set), sorted: a library
    the pull request's macOS part would leave release-macos.yml to build cold."""
    have = {_normal(c): True for c in covered}
    return sorted([_normal(l) for l in libraries if _normal(l) not in have])
