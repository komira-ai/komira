//! lib_dirs_runs: how the welded tests of a library that names a shared
//! library in `lib_dirs` are gated and re-run (tools/build/mojo/README.md),
//! over tests//functional/lib_dirs: `:consumer`'s welded test loads
//! `:door`'s library by name and asserts the 7 its export returns.
//!
//! Each step builds `:consumer` in the scenario's one daemon and reads the
//! build's event log (`buck2 log show`, read as what-ran rows by
//! lib/eventlog.zig): an action is listed when its key is new to the daemon
//! since the step before, whether the farm executed it or answered from its
//! cache. It reads the event log, not `log what-ran`: what-ran leaves out an
//! action the farm ran without reporting it as executing (lib/eventlog.zig).
//!
//!   1. committed: over the committed library the build passes;
//!   2. cached: a second build passes and lists no action, so the result a
//!      later step must not reuse is in the daemon;
//!   3. changed_library: over a library with other bytes (its export returns
//!      8; its own gate still passes) the build fails with the gate's banner
//!      for the test and the value's message, the welded test's run is listed
//!      (executed, or a cache hit where the farm already holds its result over
//!      these bytes), and no compile of the consumer or of its test is: the
//!      library is an input of the run and not of a compile;
//!   4. committed_again: over the committed library again the build passes,
//!      so a good library is in the daemon for 5 and 6;
//!   5. gate_fails: over a library whose gate fails the build fails with the
//!      gate's error, under --keep-going, and no run of the welded test is
//!      listed;
//!   6. library_does_not_compile: over a library that does not compile the
//!      build fails with the compiler's error, and no run of the welded test
//!      is listed (it does not run over the library of step 4).
const std = @import("std");
const lib = @import("lib/lib.zig");

const DOOR = "tests//functional/lib_dirs:door";
const CONSUMER = "tests//functional/lib_dirs:consumer";
const RUN = "mojo_gated_test";
const COMPILES = [_][]const u8{ "mojo_precompile", "mojo_build_test" };

const Step = struct {
    res: lib.runner.Result,
    /// The build's actions, as what-ran rows (lib/eventlog.zig).
    ran: []const u8,
    /// The log of `log show`, which holds the event log the rows come from.
    events: []const u8,
};

/// Builds the consumer over the library of `case` ("" is the committed one)
/// and reads the actions of the build from its event log. Null when the
/// event log could not be read (a failure).
fn step(c: *lib.Ctx, name: []const u8, case: []const u8) !?Step {
    const cfg = try std.fmt.allocPrint(c.a, "lib_dirs.case={s}", .{case});
    const res = try c.run(&.{ "build", "--keep-going", CONSUMER }, .{ .cfg = &.{cfg} });
    const show = try c.run(&.{ "log", "show" }, .{ .configured = false });
    if (!show.ok()) {
        c.fail("{s}: cannot read the event log (see {s})", .{ name, show.log });
        return null;
    }
    var why: []const u8 = "";
    const ran = lib.eventlog.whatRan(c.a, show.stdout, &why) catch |e| switch (e) {
        error.EventLog => {
            c.fail("{s}: {s} (see {s})", .{ name, why, show.log });
            return null;
        },
        else => |other| return other,
    };
    return .{ .res = res, .ran = ran, .events = show.log };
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
        c.fail("cached: a second build of {s} must pass and run no action, but {d} ran (see {s} and {s})", .{ CONSUMER, n, s.res.log, s.events });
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
    const w = lib.whatran.weldedRerun(s.ran, CONSUMER, RUN, &COMPILES);
    if (w.runs == 0) {
        c.fail("{s}: the event log lists no {s} of {s}, executed or from the cache: the changed library is not an input of the run (see {s} and {s})", .{ name, RUN, CONSUMER, s.res.log, s.events });
        return;
    }
    if (w.compiled) |k| {
        c.fail("{s}: {s} of {s} ran again: the library must be an input of the run only (see {s} and {s})", .{ name, k, CONSUMER, s.res.log, s.events });
        return;
    }
    c.pass("{s}: the welded test's run has a new key over the changed library (executed or from the cache), no compile of {s} ran, and it failed on its value", .{ name, CONSUMER });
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
        c.fail("{s}: the welded test of {s} ran {d} time(s), but its library was not published (see {s} and {s})", .{ name, CONSUMER, n, s.res.log, s.events });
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
