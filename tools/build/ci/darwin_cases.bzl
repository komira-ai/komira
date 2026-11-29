"""The cases of the macOS part of the pull request check (darwin.bzl), which cases.bxl runs.

Table cases: darwin_select over lists written out here, every shape the selector can print (an
aggregate, the default aggregate, the `:lib` of a set package, the other targets of a set package,
a package outside the set, a sub-package, the tests cell, a bare `//` label, blank and padded
lines, a line that is not a label, nothing; the examples' Linux runs alone, beside libraries, and
the other targets of their package). Answer cases: what darwin.bxl:select prints and whether it
fails, line for line, for the lists of its recorded runs (tools/build/ci/darwin_targets/fixtures),
with the shipped list and set. Real cases: the shipped list and the shipped set agree, and the
shipped examples are the python/docs/tasks targets of the release's macOS harness and are declared
there, so what the pull request builds for macOS is a part of what release-macos.yml builds.
"""

load(":darwin.bzl", "BROKEN", "NONE", "SOME", "WHOLE", "darwin_answer", "darwin_select")

_SET = "komira//release:mopm_darwin_libs"
_AGGREGATES = ["komira//ci:pr", "komira//ci:pr_default"]
_PACKAGES = ["a", "b", "c"]
_TRIGGER = "komira//py/examples:examples"
_EXAMPLES = struct(trigger = _TRIGGER, targets = ["komira//py/examples:mac_a", "komira//py/examples:mac_b"])

def _case(name, affected, kind, targets = None, reason = None):
    got = darwin_select(affected, _PACKAGES, _AGGREGATES, _SET, _EXAMPLES)
    out = []
    if got.kind != kind:
        out.append("darwin {}: kind {} ({}), wanted {}".format(name, got.kind, got.reason, kind))
    if targets != None and got.targets != targets:
        out.append("darwin {}: targets {}, wanted {}".format(name, got.targets, targets))
    if reason != None and reason not in got.reason:
        out.append("darwin {}: reason '{}' does not say '{}'".format(name, got.reason, reason))
    return out

def darwin_table_cases():
    out = []
    whole = [_SET] + _EXAMPLES.targets
    out += _case("the aggregate builds the whole set and the examples", ["komira//ci:pr"], WHOLE, whole, "komira//ci:pr, so the whole macOS set and the Python examples are")
    out += _case("the default aggregate builds the whole set and the examples", ["komira//ci:pr_default"], WHOLE, whole, "komira//ci:pr_default")
    out += _case("an aggregate wins over the libraries beside it", ["komira//src/a:lib", "komira//ci:pr_default"], WHOLE, whole)
    out += _case("an aggregate wins over the examples beside it", [_TRIGGER, "komira//ci:pr"], WHOLE, whole)
    out += _case(
        "the libraries reached, in the set's order, once each",
        ["komira//src/c:lib", "komira//src/a:lib", "komira//src/c:lib", "komira//src/a:ci"],
        SOME,
        ["komira//src/a:lib", "komira//src/c:lib"],
        "2 of the 3",
    )
    out += _case("the other targets of a set package build nothing for macOS", ["komira//src/b:ci", "komira//src/b:conda", "komira//src/b:b"], NONE, [])
    out += _case("a library outside the set builds nothing for macOS", ["komira//src/z:lib"], NONE, [])
    out += _case("a sub-package of a set package is not its library", ["komira//src/a/sub:lib", "komira//src/ab:lib"], NONE, [])
    out += _case("the tests cell is never built for macOS", ["tests//functional/src/a:lib"], NONE, [])
    out += _case("a bare label is the komira cell's", ["//src/b:lib"], SOME, ["komira//src/b:lib"])
    out += _case("blank and padded lines", ["", "  komira//src/a:lib  ", "\t"], SOME, ["komira//src/a:lib"])
    out += _case("nothing affected builds nothing", [], NONE, [], "no library of the macOS set and not the Python examples")
    out += _case("the examples alone build their macOS runs", [_TRIGGER], SOME, _EXAMPLES.targets, "0 of the 3 libraries of the macOS set, and the Python examples")
    out += _case(
        "the examples after the libraries, once",
        [_TRIGGER, "komira//src/b:lib", _TRIGGER],
        SOME,
        ["komira//src/b:lib"] + _EXAMPLES.targets,
        "1 of the 3 libraries of the macOS set, and the Python examples",
    )
    out += _case("a bare label of the examples is the komira cell's", ["//py/examples:examples"], SOME, _EXAMPLES.targets)
    out += _case(
        "the other targets of the examples' package build nothing for macOS",
        ["komira//py/examples:1-read", "komira//py/examples:pages", "komira//py/examples:examples_x", "komira//py/examples/sub:examples"],
        NONE,
        [],
    )
    out += _case("libraries without the examples leave the examples out", ["komira//src/a:lib"], SOME, ["komira//src/a:lib"], "1 of the 3 libraries of the macOS set")
    out += _case("a line that is not a label is refused", ["komira//src/a:lib", "affected: AFFECTED: 1 file(s)"], BROKEN, [], "not a target label")
    out += _case("a label with no target name is refused", ["komira//src/a"], BROKEN, [])
    return out

def darwin_real_cases(ctx, packages, darwin_set, examples, harness):
    """The shipped list `packages` (DARWIN_PACKAGES) names exactly the libraries `darwin_set` builds,
    and the whole list selected is the whole set: a package added to one and not the other fails.
    The shipped `examples` (struct(trigger, targets): DARWIN_PYTHON_EXAMPLES_TRIGGER and
    DARWIN_PYTHON_EXAMPLES) are each a declared target, the trigger's package is theirs, and
    the targets are the harness tests of `harness` (DARWIN_PYTHON_HARNESS) in that package, in
    its order: what the pull request builds for macOS is what release-macos.yml builds."""
    out = []
    node = ctx.uquery().eval(darwin_set)
    libs = sorted([str(t) for t in list(node)[0].get_attr("libs")]) if node else []
    selected = darwin_select(["komira//src/{}:lib".format(p) for p in packages], packages, _AGGREGATES, darwin_set, examples)
    if not libs:
        out.append("darwin real: {} has no `libs`: the set changed shape".format(darwin_set))
    if selected.kind != SOME or sorted(selected.targets) != libs:
        out.append("darwin real: selecting every package of DARWIN_PACKAGES gives {} ({}), but {} builds {}".format(selected.targets, selected.kind, darwin_set, libs))
    out += darwin_examples_cases(ctx, examples, harness)
    return out

def darwin_examples_cases(ctx, examples, harness):
    """See darwin_real_cases: the examples' part, for any `examples` and `harness`."""
    out = []
    package = examples.trigger.split(":")[0] + ":"
    if not examples.targets:
        out.append("darwin real: the Python examples name no macOS run")
    in_harness = [t for t in harness if t.startswith(package)]
    if examples.targets != in_harness:
        out.append("darwin real: the Python examples' macOS runs are {}, but the harness tests of {} are {}".format(examples.targets, package, in_harness))
    declared = {str(n.label): True for n in ctx.uquery().eval(package)}
    for t in [examples.trigger] + examples.targets:
        if not t.startswith(package):
            out.append("darwin real: {} is not of the package of the trigger {}".format(t, examples.trigger))
        elif t not in declared:
            out.append("darwin real: {} is not a declared target".format(t))
    return out

def darwin_examples_refusal_cases(ctx, examples, harness):
    """darwin_examples_cases refuses each way the shipped examples and harness can drift apart,
    with its message: a macOS run left out of the harness, a run the harness has that the examples
    lack, a label that is not declared, and one outside the trigger's package. And the shipped pair
    passes."""
    out = []

    def refuses(name, ex, hs, want):
        got = darwin_examples_cases(ctx, ex, hs)
        if want not in got:
            out.append("darwin examples {}: got {}, wanted it to hold {}".format(name, got, repr(want)))

    if darwin_examples_cases(ctx, examples, harness):
        out.append("darwin examples: the shipped pair is refused: {}".format(darwin_examples_cases(ctx, examples, harness)))
    package = examples.trigger.split(":")[0] + ":"
    first = examples.targets[0]
    dropped = [t for t in harness if t != first]
    refuses(
        "a run left out of the harness",
        examples,
        dropped,
        "darwin real: the Python examples' macOS runs are {}, but the harness tests of {} are {}".format(examples.targets, package, examples.targets[1:]),
    )
    fewer = struct(trigger = examples.trigger, targets = examples.targets[1:])
    refuses(
        "a harness run the examples lack",
        fewer,
        harness,
        "darwin real: the Python examples' macOS runs are {}, but the harness tests of {} are {}".format(fewer.targets, package, examples.targets),
    )
    ghost = package + "no_such_run_macos_arm64"
    refuses("a label that is not declared", struct(trigger = examples.trigger, targets = [ghost]), [ghost], "darwin real: {} is not a declared target".format(ghost))
    other = "komira//python:wheel_install_test_macos_arm64"
    refuses(
        "a label outside the trigger's package",
        struct(trigger = examples.trigger, targets = examples.targets + [other]),
        harness,
        "darwin real: {} is not of the package of the trigger {}".format(other, examples.trigger),
    )
    refuses("no macOS run", struct(trigger = examples.trigger, targets = []), [], "darwin real: the Python examples name no macOS run")
    return out

def _answer_case(name, got, failure, log, stdout):
    out = []
    if got.failure != failure:
        out.append("darwin answer {}: fails with {}, wanted {}".format(name, repr(got.failure), repr(failure)))
    if got.log != log:
        out.append("darwin answer {}: logs {}, wanted {}".format(name, repr(got.log), repr(log)))
    if got.stdout != stdout:
        out.append("darwin answer {}: prints {}, wanted {}".format(name, got.stdout, stdout))
    return out

def darwin_answer_cases(packages, darwin_set, examples):
    """What darwin.bxl:select prints, and whether it fails, with the shipped list `packages`, the
    shipped set and the shipped examples: each case's list is the one a recorded run of the command
    was given."""
    aggregates = _AGGREGATES

    def answer(affected):
        return darwin_answer(affected, packages, aggregates, darwin_set, examples)

    out = []
    out += _answer_case(
        "the whole set (select_whole.log)",
        answer(["komira//ci:pr"]),
        None,
        "darwin: WHOLE: the change is built as komira//ci:pr, so the whole macOS set and the Python examples are",
        [darwin_set] + examples.targets,
    )
    out += _answer_case(
        "none (select_none.log)",
        answer(["komira//tools/build/ci:change", "komira//src/encoding:test_hex"]),
        None,
        "darwin: NONE: the change reaches no library of the macOS set and not the Python examples",
        [],
    )
    out += _answer_case(
        "refused (select_broken.log)",
        answer(["komira//src/encoding:lib", "not a label"]),
        "darwin: BROKEN: \"not a label\" is not a target label: the selector's output changed shape",
        None,
        [],
    )
    out += _answer_case(
        "some, in the shipped list's order",
        answer(["komira//src/wkt:lib", "komira//src/encoding:lib"]),
        None,
        "darwin: SOME: 2 of the {} libraries of the macOS set".format(len(packages)),
        ["komira//src/encoding:lib", "komira//src/wkt:lib"],
    )
    out += _answer_case(
        "some, with the Python examples (select_examples.log)",
        answer([examples.trigger, "komira//python/docs/tasks:pages"]),
        None,
        "darwin: SOME: 0 of the {} libraries of the macOS set, and the Python examples".format(len(packages)),
        examples.targets,
    )
    return out
