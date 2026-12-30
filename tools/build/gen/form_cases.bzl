"""The cases of `library_form` (defs.bzl): which generated libraries commit their sources. gen/BUCK runs them at load."""

load(":built.bzl", "BUILT", "built_outputs")
load(":defs.bzl", "library_form")
load(":transition.bzl", "COMMITTED")

_LISTED = ["komira//src/both:both", "komira//src/listed:listed"]
_BUILT = ["komira//src/both:both", "komira//src/built:built", "komira//src/pkg_built:lib"]

# (what the case holds, label, has files, mopm package, built from its directory, refused)
_CASES = [
    ("a library with a line in BUILT commits nothing and is built from the generator", "komira//src/built:built", False, False, False, False),
    ("a committed directory of such a library is refused", "komira//src/built:built", True, False, False, True),
    ("a new library with no line in BUILT is refused, so no check over every library misses it", "komira//src/new:new", False, False, False, True),
    ("a committed directory of a library in neither list is refused", "komira//src/new:new", True, False, False, True),
    ("a library in both lists is refused", "komira//src/both:both", True, False, True, True),
    ("a library of a mopm package with a line in BUILT commits nothing and is built from the generator", "komira//src/pkg_built:lib", False, True, False, False),
    ("a committed directory of a mopm package's library with a line in BUILT is refused", "komira//src/pkg_built:lib", True, True, False, True),
    ("a library outside src/ that commits nothing needs no line", "komira//tools/x:x", False, False, False, False),
    ("a listed library is built from its directory", "komira//src/listed:listed", True, False, True, False),
    ("a listed library whose directory is gone is not silently built from the generator", "komira//src/listed:listed", False, False, True, False),
    ("another library of a listed one's package is not listed", "komira//src/listed:other", True, False, False, True),
    ("a library of a mopm package is built from its directory", "komira//src/pkg:lib", True, True, True, False),
    ("a library of a mopm package with no directory is not silently built from the generator", "komira//src/pkg:lib", False, True, True, False),
    ("in another cell a library with a directory is built from it", "tests//functional/x:x", True, False, True, False),
    ("in another cell a library without one is built from the generator", "tests//functional/x:x", False, False, False, False),
    ("a mopm package of another cell is no different", "other//src/x:x", False, True, False, False),
]

def library_form_cases():
    for name, target, has_files, mopm_package, committed, refused in _CASES:
        got, refusal = library_form(target, has_files, mopm_package, _LISTED, _BUILT)
        if got != committed or bool(refusal) != refused:
            fail("library_form, case '{}': committed {}, refusal {}".format(name, got, repr(refusal)))

    # No library of src/ is left to convert: one that commits its sources is of a mopm package, which needs no line.
    left = [l for l in COMMITTED if l.startswith("komira//src/")]
    if left:
        fail("COMMITTED (tools/build/gen/transition.bzl) names libraries of src/, which are built from their generator's output: delete each one's generated directory and move its line to tools/build/gen/built.bzl: {}".format(", ".join(left)))

    # Each library of BUILT commits nothing, and a directory of it is refused, in a mopm package too.
    for l in BUILT:
        for mopm_package in [False, True]:
            if library_form(l, False, mopm_package) != (False, None):
                fail("library_form: {} must be built from its generator's output: delete its line from tools/build/gen/transition.bzl".format(l))
            if not library_form(l, True, mopm_package)[1]:
                fail("library_form: a committed generated directory of {} must be refused".format(l))

    if BUILT != sorted({l: None for l in BUILT}.keys()):
        fail("BUILT (tools/build/gen/built.bzl) is not sorted, or lists a library twice")
    got = built_outputs(["komira//src/a:a", "komira//src/b/c:d"])
    want = {"src/a/generated/a": "komira//src/a:a_gen", "src/b/c/generated/d": "komira//src/b/c:d_gen"}
    if got != want:
        fail("built_outputs: got {}, want {}".format(got, want))
