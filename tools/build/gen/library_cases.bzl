"""The cases of `library_form` (defs.bzl): a generated library has one form, built from its generator's output in the build. gen/BUCK runs them when the package loads.

`library_form(target, has_files, built)` is what `generated_target` asks when a generating macro loads:
the refusal of the library `target`, whose directory `generated/<name>/` holds a file when `has_files`,
or None. A committed directory is refused in every cell: the cell `komira`, the cell `tests`, and a
repository that uses komira as a cell. The cases also hold BUILT (built.bzl) sorted, with no line
twice, and every library it lists accepted.
"""

load(":built.bzl", "BUILT", "built_outputs")
load(":defs.bzl", "generated_refusal", "library_form")

_BUILT = ["komira//src/built:built"]

# What a library whose directory `generated/<name>/` holds a file is told, whatever its cell.
_COMMITTED = "generated code is produced by the build and is not committed: delete the directory (tools/build/gen/README.md)"

# What a library of `komira//src/` with no line in BUILT is told.
_NO_LINE = "the library is built from its generator's output and has no line in BUILT (tools/build/gen/built.bzl), so the checks over every library would not see it: add the line, in sorted order"

# (what the case holds, label, has files, the refusal or None)
_CASES = [
    ("a committed directory of a library of a repository that uses komira as a cell is refused", "consumer//src/x:x", True, _COMMITTED),
    ("a committed directory of a fixture of the tests cell is refused", "tests//functional/x:x", True, _COMMITTED),
    ("a committed directory of a library of src/ with a line in BUILT is refused", "komira//src/built:built", True, _COMMITTED),
    ("a committed directory of a library of src/ with no line in BUILT is refused as committed", "komira//src/new:new", True, _COMMITTED),
    ("a committed directory of a library outside src/ is refused", "komira//tools/x:x", True, _COMMITTED),
    ("a library of src/ with a line in BUILT and no directory is accepted", "komira//src/built:built", False, None),
    ("a library of src/ with no line in BUILT is refused, so no check over every library misses it", "komira//src/new:new", False, _NO_LINE),
    ("a library outside src/ with no directory needs no line", "komira//tools/x:x", False, None),
    ("a fixture of the tests cell with no directory is accepted", "tests//functional/x:x", False, None),
    ("a library of a repository that uses komira as a cell, with no directory, is accepted", "consumer//src/x:x", False, None),
]

# (what the case holds, label, the directory that must hold no file, has files, the whole message or None):
# the message a generating macro fails with when its package loads (`generated_target`).
_MESSAGES = [
    (
        "a committed directory is named, with the library, in the message",
        "consumer//src/x:x",
        "generated/x",
        True,
        "consumer//src/x:x: `generated/x/` holds files: " + _COMMITTED,
    ),
    (
        "the directory named by the import name (`dir_is_import_name`) is the one named",
        "komira//src/plan_proto:komira_plan_proto_generated",
        "generated/plan_proto",
        True,
        "komira//src/plan_proto:komira_plan_proto_generated: `generated/plan_proto/` holds files: " + _COMMITTED,
    ),
    (
        "a library with no line in BUILT is told so, with no directory named",
        "komira//src/new:new",
        "generated/new",
        False,
        "komira//src/new:new: " + _NO_LINE,
    ),
    ("an accepted library has no message", "komira//src/built:built", "generated/built", False, None),
]

def library_cases():
    for name, target, has_files, want in _CASES:
        got = library_form(target, has_files, built = _BUILT)
        if got != want:
            fail("library_form, case '{}': got {}, want {}".format(name, repr(got), repr(want)))

    for name, target, directory, has_files, want in _MESSAGES:
        got = generated_refusal(target, directory, has_files, built = _BUILT)
        if got != want:
            fail("generated_refusal, case '{}': got {}, want {}".format(name, repr(got), repr(want)))

    # Each library of BUILT is accepted, and a committed directory of it is refused.
    for l in BUILT:
        if library_form(l, False) != None:
            fail("library_form: {} has a line in BUILT (tools/build/gen/built.bzl) and is refused: {}".format(l, library_form(l, False)))
        if library_form(l, True) != _COMMITTED:
            fail("library_form: a committed generated directory of {} must be refused".format(l))

    if BUILT != sorted({l: None for l in BUILT}.keys()):
        fail("BUILT (tools/build/gen/built.bzl) is not sorted, or lists a library twice")
    got = built_outputs(["komira//src/a:a", "komira//src/b/c:d"])
    want = {"src/a/generated/a": "komira//src/a:a_gen", "src/b/c/generated/d": "komira//src/b/c:d_gen"}
    if got != want:
        fail("built_outputs: got {}, want {}".format(got, want))
