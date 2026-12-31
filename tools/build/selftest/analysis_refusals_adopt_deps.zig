//! analysis_refusals_adopt_deps: `mojo_adopted_library` holds its `deps` to the closure of its `lib`
//! (tools/build/mojo/adopt.bzl). `-c adopt_deps.case=...` selects the case of tests//negative/adopt_deps:
//! `missing` and `extra` are refused at analysis, naming the package and the side that lacks it, and
//! `agree` (the control, the same `lib` with the right list) analyses. Catches either direction of the
//! check removed: a dependency the manifest has and the BUCK file lacks building green (the dependents of
//! the label would then compile without it), and one the BUCK file adds that the manifest does not reach.
//! The `native_*` cases hold `native_static`: an adopted library with `c_deps` (metrics' `:lib`) and a dependent whose closure
//! check (`native_refusal_test`) states no unshipped C is refused without `native_static = True` (the closure
//! links the C and no library ships it) and analyses with it; the same library with the C stated as unshipped
//! analyses, so the refusal is about the library's attribute and not about the check. Catches `native_static`
//! not reaching the closure facts of an adopted library.
//! The `shared_native*` cases adopt komira's `:lib`, which carries libkomira as a provided shared native: with no
//! `lib_dirs` the label is refused, naming the library, and with `lib_dirs` it analyses. Catches a shared library
//! handed to a dependent's static link, or dropped with no directory that a run could load it from.
const std = @import("std");
const lib = @import("lib/lib.zig");

const ROWS = [_]lib.Row{
    .{
        .name = "missing",
        .target = "tests//negative/adopt_deps:adopted",
        .text = "is built from runtime_paths, which `deps` does not bring",
        .cfg = &.{"adopt_deps.case=missing"},
    },
    .{
        .name = "extra",
        .target = "tests//negative/adopt_deps:adopted",
        .text = "`deps` brings json, which `lib` (komira//src/resources:lib) is not built from",
        .cfg = &.{"adopt_deps.case=extra"},
    },
    .{
        .name = "native_unshipped",
        .target = "tests//negative/adopt_deps:native_closure",
        .text = "that no library of its closure ships; the test states []",
        .cfg = &.{"adopt_deps.case=native_unshipped"},
    },
    .{
        .name = "shared_native_no_lib_dirs",
        .target = "tests//negative/adopt_deps:adopted",
        .text = "komira//src/komira:lib carries the shared library libkomira.so, which a dependent's link does not take; name the directory that holds it in `lib_dirs`",
        .cfg = &.{"adopt_deps.case=shared_native_no_lib_dirs"},
    },
};

fn body(c: *lib.Ctx) !void {
    try c.refusals(&ROWS);
    // The control: the same `lib` with the list its manifest gives analyses, so the two refusals above are
    // about the lists and not about the case's other attributes.
    const target = "tests//negative/adopt_deps:adopted";
    const res = try c.run(&.{ "audit", "providers", target }, .{ .cfg = &.{"adopt_deps.case=agree"} });
    if (res.ok()) {
        c.pass("agree: {s} analyses with deps = [runtime_paths]", .{target});
    } else {
        c.fail("agree: {s} was refused, but its deps are the closure of its lib (see {s})", .{ target, res.log });
    }
    // The controls of the `native_*` refusal: with the C stated as unshipped the check holds (the closure does
    // link it), and with `native_static = True` the check that states none holds (the library ships it).
    const native_controls = [_][]const u8{ "native_unshipped_stated", "native_static", "shared_native" };
    for (native_controls) |case| {
        const check = if (std.mem.eql(u8, case, "shared_native")) "tests//negative/adopt_deps:adopted" else "tests//negative/adopt_deps:native_closure";
        var buf: [64]u8 = undefined;
        const cfg = try std.fmt.bufPrint(&buf, "adopt_deps.case={s}", .{case});
        const r = try c.run(&.{ "audit", "providers", check }, .{ .cfg = &.{cfg} });
        if (r.ok()) {
            c.pass("{s}: {s} analyses", .{ case, check });
        } else {
            c.fail("{s}: {s} was refused (see {s})", .{ case, check, r.log });
        }
    }
}

pub fn main() u8 {
    return lib.main(body);
}
