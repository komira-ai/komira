"""The case of tests//negative/readme_examples/source_missing (its BUCK file says what it must refuse)."""

load("@komira//tools/build/lint:doc_tree.bzl", "package_docs")
load("@komira//tools/build/mojo:defs.bzl", "mojo_library")

def readme_source_case():
    # Every package declares its doc_tree (tests//:doc_tree collects it),
    # with or without the case.
    package_docs()
    case = read_config("readme_source", "case", "")
    if case == "missing":
        mojo_library(name = "kw", srcs = ["__init__.mojo"], conda = False, readme_examples = [])
