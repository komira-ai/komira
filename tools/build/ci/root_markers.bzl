"""The root markers of the aggregate's package, as the selector maps them.

A root marker is one empty file of the `ci` package, `ci/roots/<cell>/<package>:<name>` or
`ci/test_roots/...` (roots.bzl). The package's own targets own every one of them: its
`doc_tree` (every package declares one over all its files, tools/build/lint/doc_tree.bzl) and
`root_files`. buildrules' selector widens on any target of the aggregate's package, since the
aggregate's list is read there, so a change that adds or deletes a marker would build the whole
check set. A marker changes the list by one root, and what that root is is known from its path.

`with_root_markers(g, aggregates)` is the graph facade of buildrules' `rules/affected` (`g`) with a
marker answered by:

  - the root it names, while the marker is there (a deleted marker's root has left the list: a
    new target that depends on it is what took its place, and that target's own change selects
    it), and
  - the readers of the markers: everything outside the package that depends on one of the
    package's targets other than the aggregates (`//:doc_tree` and the checks over it,
    `//:release_macos_cases` over `:root_files`).

Every marker, present or deleted, is answered through the owner query, never as a deleted file of
the package (which would seed the aggregates). Any other file of the package (`ci/BUCK`, a file
whose path names no label) is the library's as before: it seeds the package and widens. A marker
that names a target the graph does not have fails the reverse-dependency query with Buck2's own
error, as the guard (guard.bxl) does.

This module is pure: cases.bxl runs it over table graphs and over the real one.
"""

load(":roots.bzl", "PACKAGE_DIR", "ROOTS_DIR", "TEST_ROOTS_DIR", "root_label")

def marker_label(path):
    """The label of the root marker at `path` (relative to the cell), or "" when `path` is
    not one: it is not under `ci/roots/` or `ci/test_roots/`, or its path there names no label."""
    for tree in [ROOTS_DIR, TEST_ROOTS_DIR]:
        prefix = PACKAGE_DIR + "/" + tree + "/"
        if path.startswith(prefix):
            return root_label(path.removeprefix(prefix))
    return ""

def _in_package(label):
    rest = label.split("//", 1)[1] if "//" in label else label
    return rest.split(":", 1)[0] == PACKAGE_DIR

def with_root_markers(g, aggregates):
    """The facade `g` with the root markers of `PACKAGE_DIR` answered by the root each names and
    the readers of the markers (the module's doc). `aggregates` are the labels of the package
    that are the check set, not readers of it."""
    state = {}

    def readers():
        if "readers" not in state:
            listers = [t for t in g.package_targets(PACKAGE_DIR) if t not in aggregates]
            state["readers"] = sorted([t for t in g.rdeps(listers) if not _in_package(t)]) if listers else []
        return state["readers"]

    def exists(path):
        return bool(marker_label(path)) or g.exists(path)

    def owners(path):
        label = marker_label(path)
        if not label:
            return g.owners(path)
        return readers() + ([label] if g.exists(path) else [])

    return struct(
        exists = exists,
        owners = owners,
        package_targets = g.package_targets,
        including = g.including,
        rdeps = g.rdeps,
    )
