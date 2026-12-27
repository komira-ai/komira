//! lib_dirs_runs: how the welded tests of a library that names a shared
//! library in `lib_dirs` are gated and re-run (tools/build/mojo/README.md),
//! over tests//functional/lib_dirs: `:consumer`'s welded test loads
//! `:door`'s library by name and asserts the 7 its export returns. Each step
//! builds `:consumer` in one daemon, so `log what-ran` lists only the actions
//! whose key changed since the step before:
//!
//!   1. as committed, it builds, and a second build runs no action of it: the
//!      result a later step must not reuse is there;
//!   2. a library with other bytes (its export returns 8; its own gate still
//!      passes) runs the welded test again, which fails on the value, and
//!      compiles neither the consumer nor its test again: the library is an
//!      input of the run and not of a compile;
//!   3. as committed again it builds, so a good library is on disk for 4 and 5;
//!   4. a library whose gate fails: `:consumer` fails with the gate's error,
//!      and its welded test does not run, under --keep-going too;
//!   5. a library that does not compile: `:consumer` fails with the compiler's
//!      error, and its welded test does not run over the library of step 3.
const std = @import("std");
const lib = @import("lib/lib.zig");

const DOOR = "tests//functional/lib_dirs:door";
const CONSUMER = "tests//functional/lib_dirs:consumer";
const RUN = "mojo_gated_test";
const COMPILES = [_][]const u8{ "mojo_precompile", "mojo_build_test" };

const Step = struct { res: lib.runner.Result, ran: []const u8 };

/// Builds the consumer over the library of `case` ("" is the committed one)
/// and reads what ran. Null when what-ran could not be read (a failure).
fn step(c: *lib.Ctx, name: []const u8, case: []const u8) !?Step {
    const cfg = try std.fmt.allocPrint(c.a, "lib_dirs.case={s}", .{case});
    const res = try c.run(&.{ "build", "--keep-going", CONSUMER }, .{ .cfg = &.{cfg} });
    const wr = try c.run(&.{ "log", "what-ran" }, .{ .configured = false });
    if (!wr.ok()) {
        c.fail("{s}: cannot read what-ran (see {s})", .{ name, wr.log });
        return null;
    }
    return .{ .res = res, .ran = wr.stdout };
}

fn has(res: lib.runner.Result, want: []const u8) bool {
    return lib.text.contains(res.stderr, want) or lib.text.contains(res.stdout, want);
}

fn builds(c: *lib.Ctx, name: []const u8) !void {
    const s = try step(c, name, "") orelse return;
    if (s.res.ok()) {
        c.pass("{s}: {s} builds over the committed library", .{ name, CONSUMER });
    } else {
        c.fail("{s}: {s} must build over the committed library (see {s}); its last lines:\n{s}", .{ name, CONSUMER, s.res.log, lib.text.tail(s.res.stderr, 12) });
    }
}

fn cached(c: *lib.Ctx) !void {
    const s = try step(c, "cached", "") orelse return;
    const n = lib.whatran.read(s.ran).actions;
    if (s.res.ok() and n == 0) {
        c.pass("cached: a second build of {s} runs no action", .{CONSUMER});
    } else {
        c.fail("cached: a second build of {s} must pass and run no action, but {d} ran (see {s})", .{ CONSUMER, n, s.res.log });
    }
}

fn changedBytes(c: *lib.Ctx) !void {
    const name = "changed_library";
    const s = try step(c, name, "wrong_value") orelse return;
    const banner = "GATED TEST FAILED: " ++ CONSUMER ++ ":tests/test_consumer.mojo (exit 1)";
    const value = "door_value of the loaded libdoor";
    if (s.res.ok()) {
        c.fail("{s}: {s} passed over a library that answers 8 (see {s})", .{ name, CONSUMER, s.res.log });
        return;
    }
    if (!has(s.res, banner) or !has(s.res, value)) {
        c.fail("{s}: {s} failed without `{s}` and `{s}` (see {s}); its last lines:\n{s}", .{ name, CONSUMER, banner, value, s.res.log, lib.text.tail(s.res.stderr, 12) });
        return;
    }
    if (lib.whatran.ranIn(s.ran, CONSUMER, RUN) == 0) {
        c.fail("{s}: what-ran lists no {s} of {s} on the farm (see {s})", .{ name, RUN, CONSUMER, s.res.log });
        return;
    }
    for (COMPILES) |k| if (lib.whatran.ofIn(s.ran, CONSUMER, k) != 0) {
        c.fail("{s}: {s} of {s} ran again: the library must be an input of the run only (see {s})", .{ name, k, CONSUMER, s.res.log });
        return;
    };
    c.pass("{s}: the welded test ran again over the changed library, with no compile, and failed on its value", .{name});
}

/// Over the library of `case`, which is never published, the consumer fails
/// with `why` and its welded test is not run.
fn unpublished(c: *lib.Ctx, name: []const u8, case: []const u8, why: []const u8) !void {
    const s = try step(c, name, case) orelse return;
    if (s.res.ok()) {
        c.fail("{s}: {s} built, but {s} is not published (see {s})", .{ name, CONSUMER, DOOR, s.res.log });
        return;
    }
    if (!has(s.res, why)) {
        c.fail("{s}: {s} failed without `{s}` (see {s}); its last lines:\n{s}", .{ name, CONSUMER, why, s.res.log, lib.text.tail(s.res.stderr, 12) });
        return;
    }
    const n = lib.whatran.ofIn(s.ran, CONSUMER, RUN);
    if (n != 0) {
        c.fail("{s}: the welded test of {s} ran {d} time(s), but its library was not published (see {s})", .{ name, CONSUMER, n, s.res.log });
        return;
    }
    c.pass("{s}: {s} fails with `{s}` and its welded test does not run", .{ name, CONSUMER, why });
}

fn body(c: *lib.Ctx) !void {
    try builds(c, "committed");
    try cached(c);
    try changedBytes(c);
    try builds(c, "committed_again");
    try unpublished(c, "gate_fails", "gate_red", "the gate of libdoor refuses it");
    try unpublished(c, "library_does_not_compile", "no_compile", "door_value_is_not_defined");
}

pub fn main() u8 {
    return lib.main(body);
}
