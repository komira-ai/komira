//! The cases of `assert_remote run`'s command line and exit code
//! (farm_run.zig), //tools/build/ci:farm_run_unit. The run itself, with a
//! stand-in buck2, is held by the buck2-farm action's cases
//! (.github/actions/buck2-farm/action_test.zig, //:buck2_farm_cases).
//!
//! What they catch: a command line without `--log`, without a file, without
//! `--` or without a program and its subcommand taken as a run; a flag of the
//! old run-again command line (`--summary`, `--farm-config`) taken as a run;
//! the program's arguments cut short or reordered; and an exit code for a
//! signal other than 128 plus it.

const std = @import("std");
const t = std.testing;
const fr = @import("farm_run.zig");

test "the log and the command are read from --log <file> -- <program> <subcommand> [args...]" {
    const p = fr.parseArgs(&.{ "--log", "out.log", "--", "./buck2", "build", "//a:b", "//c:d" }).?;
    try t.expectEqualStrings("out.log", p.log);
    try t.expectEqual(@as(usize, 4), p.command.len);
    try t.expectEqualStrings("./buck2", p.command[0]);
    try t.expectEqualStrings("build", p.command[1]);
    try t.expectEqualStrings("//a:b", p.command[2]);
    try t.expectEqualStrings("//c:d", p.command[3]);
}

test "a program and its subcommand alone are a command" {
    const p = fr.parseArgs(&.{ "--log", "out.log", "--", "./buck2", "build" }).?;
    try t.expectEqual(@as(usize, 2), p.command.len);
}

test "a command line that is not --log <file> -- <program> <subcommand> is refused" {
    // nothing, and no subcommand
    try t.expect(fr.parseArgs(&.{}) == null);
    try t.expect(fr.parseArgs(&.{ "--log", "out.log", "--", "./buck2" }) == null);
    // no --log, an empty file, no `--`
    try t.expect(fr.parseArgs(&.{ "out.log", "x", "--", "./buck2", "build" }) == null);
    try t.expect(fr.parseArgs(&.{ "--log", "", "--", "./buck2", "build" }) == null);
    try t.expect(fr.parseArgs(&.{ "--log", "out.log", "./buck2", "build", "//a:b" }) == null);
}

test "the flags of the run-again command line are refused, not passed over" {
    try t.expect(fr.parseArgs(&.{ "--log", "out.log", "--summary", "s.md", "--", "./buck2", "build" }) == null);
    try t.expect(fr.parseArgs(&.{ "--log", "out.log", "--farm-config", "f", "--", "./buck2", "build" }) == null);
    try t.expect(fr.parseArgs(&.{ "--summary", "s.md", "--log", "out.log", "--", "./buck2", "build" }) == null);
}

test "the exit code is buck2's own, or 128 plus the signal that ended it" {
    try t.expectEqual(@as(u8, 0), fr.exitCode(.{ .exited = 0 }));
    try t.expectEqual(@as(u8, 3), fr.exitCode(.{ .exited = 3 }));
    try t.expectEqual(@as(u8, 255), fr.exitCode(.{ .exited = 255 }));
    try t.expectEqual(@as(u8, 137), fr.exitCode(.{ .signal = 9 }));
    try t.expectEqual(@as(u8, 130), fr.exitCode(.{ .signal = 2 }));
}
