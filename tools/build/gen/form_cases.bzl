"""The cases of `library_form` (defs.bzl): which generated libraries commit their sources. gen/BUCK runs them at load."""

load(":defs.bzl", "library_form")

_LISTED = ["komira//src/listed:listed"]

# (what the case holds, label, has files, mopm package, built from its directory, refused)
_CASES = [
    ("a library commits nothing and is built from the generator", "komira//src/new:new", False, False, False, False),
    ("a committed directory of a library that is not listed is refused", "komira//src/new:new", True, False, False, True),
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
        got, refusal = library_form(target, has_files, mopm_package, _LISTED)
        if got != committed or bool(refusal) != refused:
            fail("library_form, case '{}': committed {}, refusal {}".format(name, got, repr(refusal)))

    # aws_logs commits nothing: the shipped list does not name it, and a directory of it is refused.
    if library_form("komira//src/aws_logs:aws_logs", False, False) != (False, None):
        fail("library_form: aws_logs must be built from its generator's output: delete its line from tools/build/gen/transition.bzl")
    if not library_form("komira//src/aws_logs:aws_logs", True, False)[1]:
        fail("library_form: a committed generated directory of aws_logs must be refused")
