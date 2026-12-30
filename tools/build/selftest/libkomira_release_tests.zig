//! libkomira_release_tests: a release of libkomira runs the tests that load
//! it. The two commands of the release workflows (the list of
//! release/libkomira_tests.bxl, then `buck2 test --build-default-info` over
//! it) run here over a stand-in library, `:door` of
//! tests//negative/libkomira_tests. Each case is a value of the fixture's
//! `libkomira_tests.case`:
//!
//!   - as committed: the list is exactly the targets whose runs are given the
//!     library's directory (by `lib_dirs`, `deps` or `test_deps`, a library or
//!     a mojo_test), without the one that only has the library as data, and
//!     both commands pass, the mojo_test having run;
//!   - red_library: a welded test that loads the library fails;
//!   - red_program: a mojo_test that loads the library fails;
//!   - added: one more package that loads the library, whose test fails, is
//!     listed with no other change;
//!   - no loader: a scope where nothing loads the library is refused, since
//!     `buck2 test` over an empty list passes.
//!
//! In each red case the library itself builds: building what a release ships
//! does not run the test, and the release's commands fail on it.
const std = @import("std");
const lib = @import("lib/lib.zig");

const LABELS = "//release/libkomira_tests.bxl:labels";
const P = "tests//negative/libkomira_tests:";
const DOOR = P ++ "door";
const COMMITTED = [_][]const u8{ P ++ "carried", P ++ "carried_by_tests", P ++ "client", P ++ "program" };
const WITH_ADDED = [_][]const u8{P ++ "added"} ++ COMMITTED;
const VALUE = "door_value of the loaded libdoor";
const NO_LOADER = "libkomira_tests: no target's tests load a shared library of " ++ P ++ ", so a release would run none";

const Red = struct { case: []const u8, list: []const []const u8, text: []const u8 };

const REDS = [_]Red{
    .{ .case = "red_library", .list = &COMMITTED, .text = "GATED TEST FAILED: " ++ P ++ "carried_by_tests:tests/test_answers_eight.mojo (exit 1)" },
    .{ .case = "red_program", .list = &COMMITTED, .text = P ++ "program" },
    .{ .case = "added", .list = &WITH_ADDED, .text = "GATED TEST FAILED: " ++ P ++ "added:tests/test_answers_eight.mojo (exit 1)" },
};

fn has(res: lib.runner.Result, want: []const u8) bool {
    return lib.text.contains(res.stderr, want) or lib.text.contains(res.stdout, want);
}

/// The release's list over the fixture, held to `want`. Null after a failure.
fn list(c: *lib.Ctx, name: []const u8, cfg: []const []const u8, want: []const []const u8) !?[]const []const u8 {
    const res = try c.run(&.{ "bxl", LABELS, "--", "--library", P, "--universe", P }, .{ .cfg = cfg });
    if (!res.ok()) {
        c.fail("{s}: the list failed (see {s}); its last lines:\n{s}", .{ name, res.log, lib.text.tail(res.stderr, 12) });
        return null;
    }
    const got = try lib.text.lines(c.a, res.stdout);
    if (!lib.text.eqlLists(got, want)) {
        c.fail("{s}: the list is [{s}], not [{s}] (see {s})", .{ name, try lib.text.join(c.a, got, " "), try lib.text.join(c.a, want, " "), res.log });
        return null;
    }
    return got;
}

/// The release's second command over `labels`.
fn runTests(c: *lib.Ctx, cfg: []const []const u8, labels: []const []const u8) !lib.runner.Result {
    const words = try std.mem.concat(c.a, []const u8, &.{ &.{ "test", "--build-default-info" }, labels });
    return c.run(words, .{ .cfg = cfg });
}

fn committed(c: *lib.Ctx) !void {
    const labels = try list(c, "committed", &.{}, &COMMITTED) orelse return;
    const res = try runTests(c, &.{}, labels);
    if (!res.ok()) {
        c.fail("committed: the tests must pass (see {s}); the last lines:\n{s}", .{ res.log, lib.text.tail(res.stderr, 12) });
        return;
    }
    if (!has(res, "Pass 1.")) {
        c.fail("committed: the mojo_test did not run (see {s}); the last lines:\n{s}", .{ res.log, lib.text.tail(res.stderr, 12) });
        return;
    }
    c.pass("committed: the list is the loaders of {s}, and their tests pass", .{DOOR});
}

fn red(c: *lib.Ctx, r: Red) !void {
    const cfg = &[_][]const u8{try std.fmt.allocPrint(c.a, "libkomira_tests.case={s}", .{r.case})};
    const built = try c.run(&.{ "build", DOOR }, .{ .cfg = cfg });
    if (!built.ok()) {
        c.fail("{s}: {s} must build: no test of a loader is part of it (see {s}); the last lines:\n{s}", .{ r.case, DOOR, built.log, lib.text.tail(built.stderr, 12) });
        return;
    }
    const labels = try list(c, r.case, cfg, r.list) orelse return;
    const res = try runTests(c, cfg, labels);
    if (res.ok()) {
        c.fail("{s}: the release's tests passed over a test that fails (see {s})", .{ r.case, res.log });
        return;
    }
    for ([_][]const u8{ r.text, VALUE }) |want| if (!has(res, want)) {
        c.fail("{s}: the release's tests failed without `{s}` (see {s}); the last lines:\n{s}", .{ r.case, want, res.log, lib.text.tail(res.stderr, 12) });
        return;
    };
    c.pass("{s}: {s} builds, and the release's tests fail on the test that loads it", .{ r.case, DOOR });
}

fn noLoader(c: *lib.Ctx) !void {
    // The library alone is the scope, so what loads it is outside.
    const res = try c.run(&.{ "bxl", LABELS, "--", "--library", P, "--universe", DOOR }, .{});
    if (!res.ok() and has(res, NO_LOADER)) {
        c.pass("no_loader: a list of nothing is refused", .{});
    } else {
        c.fail("no_loader: the list must be refused with `{s}` (see {s}); the last lines:\n{s}", .{ NO_LOADER, res.log, lib.text.tail(res.stderr, 12) });
    }
}

fn body(c: *lib.Ctx) !void {
    try noLoader(c);
    try committed(c);
    for (REDS) |r| try red(c, r);
}

pub fn main() u8 {
    return lib.main(body);
}
