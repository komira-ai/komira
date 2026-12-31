"""Generated sources: how a generated library is built.

`mojo_aws_client`, `mojo_gcp_client`, `mojo_proto_library` and
`mojo_db_proto_library` (tools/build/cloud/{aws,gcp}.bzl, tools/build/mojo/proto.bzl)
generate Mojo from a model or from `.proto` files. A library `<name>` of one of them
is built from its generator's output, a build output nobody commits:

    <name>_gen      the generator's output for the current inputs
    <name>          the library over that output; `<name>[gen]` is the output
                    (a mojo_proto_library with no `test_srcs` is one target,
                    `<name>`, and has no `<name>_gen`)

The model, the `.proto` files, the rule's attributes and the generator are inputs
of the generation action, so a change to one regenerates the output and rebuilds
the library; there is no copy that can be out of date. Generated code is not
committed in any cell: a library whose directory `generated/<name>/` holds a file
is refused when its package loads (`library_form`). See README.md.
"""

load(":built.bzl", "BUILT")

# The directory of a package that would hold `<name>/`, the committed sources of
# the library `<name>`: none may.
GENERATED_DIR = "generated"

def _label(name):
    return "{}//{}:{}".format(native.repository_name().lstrip("@"), native.package_name(), name)

def library_form(target, has_files, built = BUILT):
    """Why the generated library `target` is refused, or None.

    `has_files` is whether its directory `generated/<name>/` holds a file. A
    library is built from its generator's output in every cell, so a committed
    directory is refused in each: the cell `komira`, the cell `tests`, and a
    repository that uses komira as a cell. A library of `komira//src/` has a line
    in `built` (built.bzl), which the checks over every library read.
    """
    if has_files:
        return "generated code is produced by the build and is not committed: delete the directory (tools/build/gen/README.md)"
    if target.startswith("komira//src/") and target not in built:
        return "the library is built from its generator's output and has no line in BUILT (tools/build/gen/built.bzl), so the checks over every library would not see it: add the line, in sorted order"
    return None

def generated_refusal(target, directory, has_files, built = BUILT):
    """The message a generating macro fails with when it loads the library `target`, or None.

    `directory` is the package-relative directory that must hold no file
    (`generated/<name>/` without the slash) and `has_files` whether it holds
    one; the reason is `library_form`'s.
    """
    refusal = library_form(target, has_files, built)
    if not refusal:
        return None
    return "{}: {}{}".format(target, "`{}/` holds files: ".format(directory) if has_files else "", refusal)

def generated_target(name, dir_name = None):
    """The label of the generated library `name` of this package, once `library_form` accepts it.

    The directory that must hold no file is `generated/<dir_name>/`, `dir_name`
    being `name` unless given (`mojo_proto_library`'s `dir_is_import_name` gives
    the import name). Fails with `generated_refusal`'s message when the library
    is refused.
    """
    target = _label(name)
    directory = GENERATED_DIR + "/" + (dir_name or name)
    refusal = generated_refusal(target, directory, bool(glob([directory + "/**"])))
    if refusal:
        fail(refusal)
    return target
