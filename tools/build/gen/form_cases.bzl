"""The cases of `library_form` (defs.bzl): which generated libraries commit their sources. gen/BUCK runs them at load."""

load(":built.bzl", "BUILT", "built_outputs")
load(":defs.bzl", "library_form")
load(":transition.bzl", "COMMITTED")

_LISTED = ["komira//src/both:both", "komira//src/listed:listed"]
_BUILT = ["komira//src/both:both", "komira//src/built:built"]

# (what the case holds, label, has files, built from its directory, refused)
_CASES = [
    ("a library with a line in BUILT commits nothing and is built from the generator", "komira//src/built:built", False, False, False),
    ("a committed directory of such a library is refused", "komira//src/built:built", True, False, True),
    ("a new library with no line in BUILT is refused, so no check over every library misses it", "komira//src/new:new", False, False, True),
    ("a committed directory of a library in neither list is refused", "komira//src/new:new", True, False, True),
    ("a library in both lists is refused", "komira//src/both:both", True, True, True),
    ("a library outside src/ that commits nothing needs no line", "komira//tools/x:x", False, False, False),
    ("a listed library is built from its directory", "komira//src/listed:listed", True, True, False),
    ("a listed library whose directory is gone is not silently built from the generator", "komira//src/listed:listed", False, True, False),
    ("another library of a listed one's package is not listed", "komira//src/listed:other", True, False, True),
    ("in another cell a library with a directory is built from it", "tests//functional/x:x", True, True, False),
    ("in another cell a library without one is built from the generator", "tests//functional/x:x", False, False, False),
]

def library_form_cases():
    for name, target, has_files, committed, refused in _CASES:
        got, refusal = library_form(target, has_files, _LISTED, _BUILT)
        if got != committed or bool(refusal) != refused:
            fail("library_form, case '{}': committed {}, refusal {}".format(name, got, repr(refusal)))

    # No library of src/ is left to convert.
    left = [l for l in COMMITTED if l.startswith("komira//src/")]
    if left:
        fail("COMMITTED (tools/build/gen/transition.bzl) names libraries of src/, which are built from their generator's output: delete each one's generated directory and move its line to tools/build/gen/built.bzl: {}".format(", ".join(left)))

    # Each library of BUILT commits nothing, and a directory of it is refused.
    for l in BUILT:
        if library_form(l, False) != (False, None):
            fail("library_form: {} must be built from its generator's output: delete its line from tools/build/gen/transition.bzl".format(l))
        if not library_form(l, True)[1]:
            fail("library_form: a committed generated directory of {} must be refused".format(l))

    if BUILT != sorted({l: None for l in BUILT}.keys()):
        fail("BUILT (tools/build/gen/built.bzl) is not sorted, or lists a library twice")
    got = built_outputs(["komira//src/a:a", "komira//src/b/c:d"])
    want = {"src/a/generated/a": "komira//src/a:a_gen", "src/b/c/generated/d": "komira//src/b/c:d_gen"}
    if got != want:
        fail("built_outputs: got {}, want {}".format(got, want))
