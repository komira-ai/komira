"""The cases of the macOS part of the pull request check (darwin.bzl), which cases.bxl runs.

Table cases: darwin_select over lists written out here, every shape the selector can print (an
aggregate, the default aggregate, the `:lib` of a set package, the other targets of a set package,
a package outside the set, a sub-package, the tests cell, a bare `//` label, blank and padded
lines, a line that is not a label, nothing), and with harness libraries (one reached alone, after
the set's libraries, once each, a bare label, none reached, the aggregate adding all of them, and
which of a closure's libraries are left uncovered). Answer cases: what darwin.bxl:select prints and
whether it fails, line for line, for the lists the recorded runs (tools/build/ci/darwin_targets/
fixtures) were given and more, with the shipped list, set and harness libraries. Real cases: the shipped list and the
shipped set agree, so what the pull request builds for macOS is a part of what release-macos.yml
builds; and every Mojo library of the macOS Python harness tests' closure is in the closure of the
shipped harness libraries or of the set, each harness library being in that closure, so the pull
request's macOS part leaves release-macos.yml none of them to build cold.
"""

load(":darwin.bzl", "BROKEN", "NONE", "SOME", "WHOLE", "darwin_answer", "darwin_select", "harness_uncovered")

_SET = "komira//release:mopm_darwin_libs"
_AGGREGATES = ["komira//ci:pr", "komira//ci:pr_default"]
_PACKAGES = ["a", "b", "c"]
_HARNESS = ["komira//src/so:libkomira", "komira//x/shared_lib:plain"]

def _case(name, affected, kind, targets = None, reason = None, harness_libs = []):
    got = darwin_select(affected, _PACKAGES, _AGGREGATES, _SET, harness_libs)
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
    out += _case("the aggregate builds the whole set", ["komira//ci:pr"], WHOLE, [_SET], "komira//ci:pr")
    out += _case("the default aggregate builds the whole set", ["komira//ci:pr_default"], WHOLE, [_SET], "komira//ci:pr_default")
    out += _case("an aggregate wins over the libraries beside it", ["komira//src/a:lib", "komira//ci:pr_default"], WHOLE, [_SET])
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
    out += _case("nothing affected builds nothing", [], NONE, [], "no library")
    out += _case("a line that is not a label is refused", ["komira//src/a:lib", "affected: AFFECTED: 1 file(s)"], BROKEN, [], "not a target label")
    out += _case("a label with no target name is refused", ["komira//src/a"], BROKEN, [])

    # harness libraries
    h = _HARNESS
    out += _case("a harness library reached alone", ["komira//src/so:libkomira", "komira//src/so:so"], SOME, ["komira//src/so:libkomira"], "0 of the 3 libraries of the macOS set, and 1 of the 2 libraries of the macOS Python harness tests", harness_libs = h)
    out += _case(
        "harness libraries come after the set's, in their order, once each",
        ["komira//x/shared_lib:plain", "komira//src/b:lib", "komira//src/so:libkomira", "//x/shared_lib:plain"],
        SOME,
        ["komira//src/b:lib", "komira//src/so:libkomira", "komira//x/shared_lib:plain"],
        "1 of the 3 libraries of the macOS set, and 2 of the 2 libraries of the macOS Python harness tests",
        harness_libs = h,
    )
    out += _case("a set library with no harness library reached", ["komira//src/a:lib"], SOME, ["komira//src/a:lib"], "1 of the 3 libraries of the macOS set, and 0 of the 2", harness_libs = h)
    out += _case("other targets of a harness library's package build nothing", ["komira//src/so:so", "komira//src/so:libkomira_x86_64_v2"], NONE, [], "no library of the macOS set or of the macOS Python harness tests", harness_libs = h)
    out += _case("the aggregate builds the set and every harness library", ["komira//src/so:libkomira", "komira//ci:pr"], WHOLE, [_SET] + h, "so the whole macOS set is, and every library of the macOS Python harness tests", harness_libs = h)
    out += _case("a line that is not a label is refused before a harness library is picked", ["komira//src/so:libkomira", "nope"], BROKEN, [], harness_libs = h)

    # the closure's libraries a pull request would leave uncovered
    if harness_uncovered(["komira//src/a:a", "//src/b:b"], ["komira//src/b:b", "komira//src/a:a"]) != []:
        out.append("darwin harness_uncovered: a covered closure must leave nothing uncovered")
    got = harness_uncovered(["komira//src/z:z", "komira//src/a:a", "//src/y:y"], ["komira//src/a:a"])
    if got != ["komira//src/y:y", "komira//src/z:z"]:
        out.append("darwin harness_uncovered: the uncovered libraries, sorted and cell-qualified, are {}, wanted [komira//src/y:y, komira//src/z:z]".format(got))
    if harness_uncovered([], ["komira//src/a:a"]) != []:
        out.append("darwin harness_uncovered: no library leaves nothing uncovered")
    return out

# The rule kinds of a Mojo library: what building a harness library builds, with its welded tests.
_MOJO_LIBRARY_KINDS = "^(mojo_library_rule|mojo_gated_lib_rule|mojo_shared_lib_rule|mojo_system_lib_rule)$"

def darwin_real_cases(ctx, packages, darwin_set, harness = [], harness_libs = []):
    """The shipped list `packages` (DARWIN_PACKAGES) names exactly the libraries `darwin_set` builds,
    and the whole list selected is the whole set: a package added to one and not the other fails.
    Every Mojo library of the closure of `harness` (DARWIN_PYTHON_HARNESS) is in the closure of
    `harness_libs` (DARWIN_HARNESS_LIBS) or of the set, and each of `harness_libs` is in the closure
    of `harness`: a harness test that comes to load another library, or a harness library it stops
    loading, fails."""
    out = []
    node = ctx.uquery().eval(darwin_set)
    libs = sorted([str(t) for t in list(node)[0].get_attr("libs")]) if node else []
    selected = darwin_select(["komira//src/{}:lib".format(p) for p in packages], packages, _AGGREGATES, darwin_set)
    if not libs:
        out.append("darwin real: {} has no `libs`: the set changed shape".format(darwin_set))
    if selected.kind != SOME or sorted(selected.targets) != libs:
        out.append("darwin real: selecting every package of DARWIN_PACKAGES gives {} ({}), but {} builds {}".format(selected.targets, selected.kind, darwin_set, libs))
    if harness:
        q = ctx.uquery()
        closure = q.deps(q.eval("set({})".format(" ".join(harness))))
        libraries = [str(t.label) for t in q.kind(_MOJO_LIBRARY_KINDS, closure)]
        covered = [str(t.label) for t in q.deps(q.eval("set({})".format(" ".join(list(harness_libs) + [darwin_set]))))]
        missing = harness_uncovered(libraries, covered)
        if missing:
            out.append("darwin real: the Mojo libraries {} of DARWIN_PYTHON_HARNESS's closure are in the closure of neither DARWIN_HARNESS_LIBS nor {}: add the library that links them to DARWIN_HARNESS_LIBS (release/darwin_libs.bzl), or pr.yml's macOS part leaves release-macos.yml to build them cold".format(missing, darwin_set))
        in_closure = {str(t.label): True for t in closure}
        for lib in harness_libs:
            if lib not in in_closure:
                out.append("darwin real: DARWIN_HARNESS_LIBS names {}, which DARWIN_PYTHON_HARNESS's closure does not hold".format(lib))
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

def darwin_answer_cases(packages, darwin_set, harness_libs = []):
    """What darwin.bxl:select prints, and whether it fails, with the shipped list `packages`, the
    shipped set and the shipped harness libraries: the lists the recorded runs of the command were
    given, and more."""
    aggregates = _AGGREGATES

    def answer(affected):
        return darwin_answer(affected, packages, aggregates, darwin_set, harness_libs)

    whole = ", and every library of the macOS Python harness tests" if harness_libs else ""
    none = " or of the macOS Python harness tests" if harness_libs else ""

    def harness_part(n):
        return ", and {} of the {} libraries of the macOS Python harness tests".format(n, len(harness_libs)) if harness_libs else ""

    out = []
    out += _answer_case(
        "the whole set",
        answer(["komira//ci:pr"]),
        None,
        "darwin: WHOLE: the change is built as komira//ci:pr, so the whole macOS set is" + whole,
        [darwin_set] + list(harness_libs),
    )
    out += _answer_case(
        "none",
        answer(["komira//tools/build/ci:change", "komira//src/encoding:test_hex"]),
        None,
        "darwin: NONE: the change reaches no library of the macOS set" + none,
        [],
    )
    out += _answer_case(
        "refused",
        answer(["komira//src/encoding:lib", "not a label"]),
        "darwin: BROKEN: \"not a label\" is not a target label: the selector's output changed shape",
        None,
        [],
    )
    out += _answer_case(
        "some, in the shipped list's order",
        answer(["komira//src/wkt:lib", "komira//src/encoding:lib"]),
        None,
        "darwin: SOME: 2 of the {} libraries of the macOS set{}".format(len(packages), harness_part(0)),
        ["komira//src/encoding:lib", "komira//src/wkt:lib"],
    )
    if harness_libs:
        out += _answer_case(
            "some, a harness library after the set's",
            answer([harness_libs[0], "komira//src/encoding:lib"]),
            None,
            "darwin: SOME: 1 of the {} libraries of the macOS set{}".format(len(packages), harness_part(1)),
            ["komira//src/encoding:lib", harness_libs[0]],
        )
    return out
