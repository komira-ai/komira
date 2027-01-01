//! analysis_refusals_lint: the lints' refusals.
//!
//!   - All five copies of the files xor (pointer_lint, public_boundary,
//!     readme_api_coverage, surface_capability_matrix, test_weld): naming
//!     neither `tree` nor `files`, or both, is refused at analysis. Catches
//!     any one of the five `fail()`s deleted.
//!   - retired_names: a `checked` entry, and an `unchecked` entry, naming
//!     no file of the tree are each refused at analysis, by their own
//!     messages. Catches either membership `fail()` deleted.
//!   - The surface capability matrix in a scratch tree (scratch.zig): a row
//!     naming a target that does not exist, and a row naming a test
//!     incompatible with the lint's platform under a package pattern, are
//!     each refused (their fixtures, tools/build/tests/negative/
//!     surface_capability_matrix/{dangling,incompatible}.BUCK, are copied
//!     into BUCK files of the scratch tree only: loadable in the checkout,
//!     they would fail every query over tests//...). Catches the matrix's
//!     dependencies made soft.
//!   - The surface capability matrix and the Python tests
//!     (tools/build/tests/negative/surface_capability_matrix/python): a
//!     planted pandas_e2e package holds a py_test, a python_binding_test and
//!     a python_source_package. A matrix whose two filled cells name the two
//!     tests, with a floor of 2, analyses: each Python test is counted
//!     (`counted`). The same matrix with a third cell naming the source
//!     package is refused: Python that is no test fills no cell
//!     (`python_not_test`). Catches a lint that counts no Python test, and
//!     one that counts every Python target.
//!   - The surface capability matrix's `packages`
//!     (tools/build/tests/functional/surface_capability_matrix:given_package,
//!     tools/build/tests/negative/surface_capability_matrix:given_package_*):
//!     a surface given a package fills its cells with that package's tests
//!     (`given_package` analyses) and no longer with its default package's
//!     (`given_package_default_refused`); a surface it does not name keeps
//!     the default (`given_package_leaves_other_surfaces`); a key that is no
//!     surface is refused (`given_package_not_a_surface`). Catches a lint
//!     that ignores `packages`, applies it to every surface, or applies it
//!     to none.
//!   - The surface capability matrix and the Node tests
//!     (tools/build/tests/negative/surface_capability_matrix/node): a stand-in
//!     polars_e2e package holds a node_binding_test. A matrix whose one
//!     filled cell names it, with a floor of 1, analyses: the Node test is
//!     counted (`counted`). Catches a lint that counts no Node test.
const std = @import("std");
const lib = @import("lib/lib.zig");

const ROWS = [_]lib.Row{
    .{
        .name = "pointer_lint_no_tree",
        .target = "tests//negative/pointer_lint:no_tree",
        .text = "name the files in exactly one of `tree` and `files`",
        .also = &.{ "pointer_lint tests//negative/pointer_lint:no_tree (" },
    },
    .{
        .name = "pointer_lint_both_tree_and_files",
        .target = "tests//negative/pointer_lint:both_tree_and_files",
        .text = "name the files in exactly one of `tree` and `files`",
        .also = &.{ "pointer_lint tests//negative/pointer_lint:both_tree_and_files (" },
    },
    .{
        .name = "public_boundary_no_tree",
        .target = "tests//negative/public_boundary:no_tree",
        .text = "name the files in exactly one of `tree` and `files`",
        .also = &.{ "public_boundary tests//negative/public_boundary:no_tree (" },
    },
    .{
        .name = "public_boundary_both_tree_and_files",
        .target = "tests//negative/public_boundary:both_tree_and_files",
        .text = "name the files in exactly one of `tree` and `files`",
        .also = &.{ "public_boundary tests//negative/public_boundary:both_tree_and_files (" },
    },
    .{
        .name = "readme_api_coverage_no_tree",
        .target = "tests//negative/readme_api_coverage:no_tree",
        .text = "name the files in exactly one of `tree` and `files`",
        .also = &.{ "readme_api_coverage tests//negative/readme_api_coverage:no_tree (" },
    },
    .{
        .name = "readme_api_coverage_both_tree_and_files",
        .target = "tests//negative/readme_api_coverage:both_tree_and_files",
        .text = "name the files in exactly one of `tree` and `files`",
        .also = &.{ "readme_api_coverage tests//negative/readme_api_coverage:both_tree_and_files (" },
    },
    .{
        .name = "test_weld_no_tree",
        .target = "tests//negative/test_weld:no_tree",
        .text = "name the files in exactly one of `tree` and `files`",
        .also = &.{ "test_weld tests//negative/test_weld:no_tree (" },
    },
    .{
        .name = "test_weld_both_tree_and_files",
        .target = "tests//negative/test_weld:both_tree_and_files",
        .text = "name the files in exactly one of `tree` and `files`",
        .also = &.{ "test_weld tests//negative/test_weld:both_tree_and_files (" },
    },
    .{
        .name = "surface_capability_matrix_no_tree",
        .target = "tests//negative/surface_capability_matrix:no_tree",
        .text = "name the files in exactly one of `tree` and `files`",
        .also = &.{ "surface_capability_matrix tests//negative/surface_capability_matrix:no_tree (" },
    },
    .{
        .name = "surface_capability_matrix_both_tree_and_files",
        .target = "tests//negative/surface_capability_matrix:both_tree_and_files",
        .text = "name the files in exactly one of `tree` and `files`",
        .also = &.{ "surface_capability_matrix tests//negative/surface_capability_matrix:both_tree_and_files (" },
    },
    .{
        .name = "surface_capability_matrix_given_package_default_refused",
        .target = "tests//negative/surface_capability_matrix:given_package_default_refused",
        .text = "matrix row 7 (polars, filter): " ++ E ++ "/polars_e2e:test_filter is in " ++ E ++ "/polars_e2e, not " ++ E ++ "/pandas_e2e, the surface's own package",
        .also = &.{"surface_capability_matrix: 1 finding line(s)"},
    },
    .{
        .name = "surface_capability_matrix_given_package_leaves_other_surfaces",
        .target = "tests//negative/surface_capability_matrix:given_package_leaves_other_surfaces",
        .text = "matrix row 5 (pandas, errors): " ++ E ++ "/polars_e2e:test_filter is in " ++ E ++ "/polars_e2e, not " ++ E ++ "/pandas_e2e, the surface's own package",
        .also = &.{"surface_capability_matrix: 1 finding line(s)"},
    },
    .{
        .name = "surface_capability_matrix_given_package_not_a_surface",
        .target = "tests//negative/surface_capability_matrix:given_package_not_a_surface",
        .text = "packages: `spark` is not a surface",
        .also = &.{"surface_capability_matrix: 1 finding line(s)"},
    },
    .{
        .name = "retired_names_stale_checked",
        .target = "tests//negative/retired_names:stale_checked",
        .text = "checked names negative/retired_names/gone/, which names no file of the tree; delete the entry",
        .also = &.{ "retired_names tests//negative/retired_names:stale_checked (" },
    },
    .{
        .name = "retired_names_stale_unchecked",
        .target = "tests//negative/retired_names:stale_unchecked",
        .text = "unchecked names negative/retired_names/gone.json, which is not in the tree; delete the entry",
        .also = &.{ "retired_names tests//negative/retired_names:stale_unchecked (" },
    },
};

const E = "tests//functional/surface_capability_matrix/src/tests/e2e";
const D = "tools/build/tests/negative/surface_capability_matrix";
const P = "tests//negative/surface_capability_matrix/python";
const N = "tests//negative/surface_capability_matrix/node";

fn body(c: *lib.Ctx) !void {
    try c.refusals(&ROWS);
    try pythonTests(c);
    try givenPackage(c);
    try nodeTests(c);
    const tree = c.scratchTree() catch return;
    try lib.scratch.copy(tree, D ++ "/dangling.BUCK", D ++ "/dangling/BUCK");
    try lib.scratch.copy(tree, D ++ "/incompatible.BUCK", D ++ "/incompatible/BUCK");
    try c.refusals(&.{
        .{
            .name = "surface_capability_matrix_dangling",
            .target = "tests//negative/surface_capability_matrix/dangling:dangling",
            .text = "Unknown target `test_join_left` from package `" ++ E ++ "/polars_e2e`",
            .cwd = tree.root,
        },
        .{
            .name = "surface_capability_matrix_incompatible",
            .target = "tests//negative/surface_capability_matrix/incompatible:",
            .text = "because its transitive dep " ++ E ++ "/pandas_e2e:test_mac",
            .cwd = tree.root,
        },
    });
}

/// A surface given a package fills its cells from that package.
fn givenPackage(c: *lib.Ctx) !void {
    const target = "tests//functional/surface_capability_matrix:given_package";
    const res = try c.run(&.{ "audit", "providers", target }, .{});
    if (res.ok()) {
        c.pass("surface_capability_matrix_given_package: {s} analyses, polars filled by a test of the package it is given", .{target});
    } else {
        c.fail("surface_capability_matrix_given_package: {s} must analyse (see {s}); its last lines:\n{s}", .{ target, res.log, lib.text.tail(res.stderr, 12) });
    }
}

/// A Python test fills a cell; a Python target that is no test does not.
fn pythonTests(c: *lib.Ctx) !void {
    const res = try c.run(&.{ "audit", "providers", P ++ ":counted" }, .{});
    if (res.ok()) {
        c.pass("surface_capability_matrix_python_counted: {s}:counted analyses, its py_test and python_binding_test cells counted against a floor of 2", .{P});
    } else {
        c.fail("surface_capability_matrix_python_counted: {s}:counted must analyse, a py_test and a python_binding_test filling its two cells (see {s}); its last lines:\n{s}", .{ P, res.log, lib.text.tail(res.stderr, 12) });
    }
    try c.refusals(&.{
        .{
            .name = "surface_capability_matrix_python_not_test",
            .target = P ++ ":python_not_test",
            .text = "matrix row 5 (pandas, errors): " ++ P ++ "/src/tests/e2e/pandas_e2e:package is no test",
        },
    });
}

/// A Node test fills a cell.
fn nodeTests(c: *lib.Ctx) !void {
    const res = try c.run(&.{ "audit", "providers", N ++ ":counted" }, .{});
    if (res.ok()) {
        c.pass("surface_capability_matrix_node_counted: {s}:counted analyses, its node_binding_test cell counted against a floor of 1", .{N});
    } else {
        c.fail("surface_capability_matrix_node_counted: {s}:counted must analyse, a node_binding_test filling its one cell (see {s}); its last lines:\n{s}", .{ N, res.log, lib.text.tail(res.stderr, 12) });
    }
}

pub fn main() u8 {
    return lib.main(body);
}
