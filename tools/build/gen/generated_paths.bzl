"""What :no_committed_generated reads: the paths of the checkout that may be under a `generated/` directory.

`generated_paths` writes, one per line and sorted, every path of `tree` (the cell's root doc_tree, which
holds every file of the cell) and of each doc_tree of `cells` (another cell's root doc_tree, its paths
placed under that cell's directory in the checkout) that contains `generated/`. It reads only the paths,
at analysis: no file of a tree is an input of anything. Which of those paths is a committed generated
source is no_committed_generated_test.zig's to say, so the rule holds no logic a case would have to cover.

`form_fixtures` writes FORM_FIXTURES (transition.bzl), the one exception the test accepts, one per line.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "DocTreeInfo", "declares_docs")
load(":transition.bzl", "FORM_FIXTURES")

def _generated_paths_impl(ctx):
    paths = list(ctx.attrs.tree[DocTreeInfo].files.keys())
    for prefix, tree in ctx.attrs.cells.items():
        paths += [prefix + "/" + p for p in tree[DocTreeInfo].files.keys()]
    paths = sorted([p for p in paths if "generated/" in p])
    out = ctx.actions.write(ctx.label.name + ".txt", "".join([p + "\n" for p in paths]))
    return [DefaultInfo(default_output = out)]

_generated_paths = rule(
    impl = _generated_paths_impl,
    doc = "Every path of `tree` (a doc_tree), and of each doc_tree of `cells` (`{directory of the cell in the checkout: its root doc_tree}`) under that directory, that contains `generated/`, one per line, sorted.",
    attrs = {
        "cells": attrs.dict(attrs.string(), attrs.dep(providers = [DocTreeInfo]), default = {}),
        "tree": attrs.dep(providers = [DocTreeInfo]),
    },
)

generated_paths = declares_docs(_generated_paths)

def _form_fixtures_impl(ctx):
    return [DefaultInfo(default_output = ctx.actions.write("form_fixtures.txt", "".join([d + "\n" for d in FORM_FIXTURES])))]

_form_fixtures = rule(
    impl = _form_fixtures_impl,
    doc = "FORM_FIXTURES (transition.bzl), the committed directories that test the committed form itself, one per line.",
    attrs = {},
)

form_fixtures = declares_docs(_form_fixtures)
