"""The generated libraries of //src that are built from their generator's output and commit none of it.

`library_form` (defs.bzl) refuses to load a generated library of //src that commits nothing and has no line here,
and one that commits its sources and has a line. So this list is what a check reads that looks at every Mojo
library, or at every Mojo file, of the checkout and would not see a library whose sources are a build output:

- //:pointer_lint_generated and //:runtime_choice_lint_generated read the output of each (//:mojo_tree, the root BUCK);
- //release:unpublished_cases counts each as a Mojo library (release/unpublished.bzl).

One label per line, sorted (form_cases.bzl).
"""

BUILT = [
    "komira//src/aws_logs:aws_logs",
]

def built_outputs(built = BUILT):
    """`{path in the cell: generator target}` of `built`: each output at the directory a library that commits it has."""
    out = {}
    for label in built:
        package, name = label.removeprefix("komira//").split(":")
        out["{}/generated/{}".format(package, name)] = label + "_gen"
    return out
