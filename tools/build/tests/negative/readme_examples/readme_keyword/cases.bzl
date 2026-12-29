"""The cases of tests//negative/readme_examples/readme_keyword (its BUCK file says what each must refuse)."""

load("@komira//tools/build/lint:doc_tree.bzl", "package_docs")
load("@komira//tools/build/mojo:defs.bzl", "mojo_library")

def readme_keyword_case():
    # Every package declares its doc_tree (tests//:doc_tree collects it),
    # with or without a case.
    package_docs()
    case = read_config("readme_keyword", "case", "")
    if case == "true_without_readme":
        mojo_library(name = "kw", srcs = ["__init__.mojo"], conda = False, readme = True)
    elif case == "not_bool":
        mojo_library(name = "kw", srcs = ["__init__.mojo"], conda = False, readme = "README.md")
    elif case == "data_readme_false":
        mojo_library(name = "kw", srcs = ["__init__.mojo"], conda = False, readme = False, readme_data = ["__init__.mojo"])
    elif case == "data_without_readme":
        mojo_library(name = "kw", srcs = ["__init__.mojo"], conda = False, readme_data = ["__init__.mojo"])
    elif case:
        fail("readme_keyword.case: unknown case `{}`".format(case))

def readme_data_published_case():
    """tests//negative/readme_examples/readme_data_published: a package with a
    README.md and a mopm.toml, whose library lists `readme_data` only for
    `-c readme_keyword.case=data_published`."""
    package_docs()
    if read_config("readme_keyword", "case", "") == "data_published":
        mojo_library(name = "kw", srcs = ["__init__.mojo"], conda = False, readme_data = ["__init__.mojo"])
