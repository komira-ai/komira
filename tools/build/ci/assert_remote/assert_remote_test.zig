//! Each test is a defect assert_remote would let through if it were wrong.
//! The logs in fixtures/ are recorded buck2 output (a build, a bxl run, each
//! once with actions run on the farm and once fully cached, a bxl run that
//! only configured and analysed but uploaded its inputs, and a failed
//! build). A log buck2 never printed here (an action run locally, a changed
//! summary) is a recorded one with the one line changed, in the test.
const std = @import("std");
const ar = @import("assert_remote.zig");
const t = std.testing;

const build_remote = @embedFile("fixtures/build_remote.log");
const build_cached = @embedFile("fixtures/build_cached.log");
const bxl_remote = @embedFile("fixtures/bxl_remote.log");
const bxl_analysis_cold = @embedFile("fixtures/bxl_analysis_cold.log");
const bxl_cached = @embedFile("fixtures/bxl_cached.log");
const build_unknown_target = @embedFile("fixtures/build_failed_unknown_target.log");
const test_none_ran = @embedFile("fixtures/test_none_ran.log");
const test_cached_remote = @embedFile("fixtures/test_cached_remote.log");

fn edit(a: std.mem.Allocator, log: []const u8, from: []const u8, to: []const u8) ![]u8 {
    try t.expect(std.mem.indexOf(u8, log, from) != null); // the recorded log has the line the case changes
    return std.mem.replaceOwned(u8, a, log, from, to);
}

fn drop(a: std.mem.Allocator, log: []const u8, prefix_of_line: []const u8) ![]u8 {
    var out = std.ArrayList(u8).empty;
    var it = std.mem.splitScalar(u8, log, '\n');
    var dropped: usize = 0;
    while (it.next()) |l| {
        if (std.mem.indexOf(u8, l, prefix_of_line) != null) {
            dropped += 1;
            continue;
        }
        try out.appendSlice(a, l);
        try out.append(a, '\n');
    }
    try t.expect(dropped == 1);
    return out.toOwnedSlice(a);
}

test "a build whose actions all ran remotely passes" {
    try t.expectEqual(ar.Verdict.ok, ar.verdict(build_remote));
}

test "a bxl run whose actions all ran remotely passes: bxl prints the same summary" {
    try t.expect(std.mem.indexOf(u8, bxl_remote, "Commands: 5 (cached: 3, remote: 2, local: 0)") != null);
    try t.expectEqual(ar.Verdict.ok, ar.verdict(bxl_remote));
}

test "a fully cached build prints no summary and passes on its zero-byte network line" {
    try t.expect(std.mem.indexOf(u8, build_cached, "Commands:") == null);
    try t.expectEqual(ar.Verdict.ok, ar.verdict(build_cached));
}

test "a fully cached bxl run prints no summary and passes on its zero-byte network line" {
    try t.expect(std.mem.indexOf(u8, bxl_cached, "Commands:") == null);
    try t.expectEqual(ar.Verdict.ok, ar.verdict(bxl_cached));
}

test "a bxl run that only configured and analysed passes though it uploaded its inputs: no build action, no summary" {
    try t.expect(std.mem.indexOf(u8, bxl_analysis_cold, "Commands:") == null);
    try t.expect(std.mem.indexOf(u8, bxl_analysis_cold, "Cache hits:") == null);
    try t.expect(std.mem.indexOf(u8, bxl_analysis_cold, "Network: up 1.1MiB  down 18KiB") != null);
    try t.expectEqual(ar.Verdict.ok, ar.verdict(bxl_analysis_cold));
}

test "an analysing bxl run with a cache-hits line but no summary fails: a build action ran and its summary is missing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try edit(arena.allocator(), bxl_analysis_cold, "[2026-12-11T06:00:28.827+00:00] Network:", "Cache hits: 100%\n[2026-12-11T06:00:28.827+00:00] Network:");
    try t.expectEqual(ar.Verdict.missing_summary, ar.verdict(log));
}

test "an analysing bxl run whose summary counts a local action fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try edit(arena.allocator(), bxl_analysis_cold, "[2026-12-11T06:00:28.827+00:00] Network:", "Cache hits: 0%\nCommands: 1 (cached: 0, remote: 0, local: 1)\n[2026-12-11T06:00:28.827+00:00] Network:");
    try t.expectEqual(ar.Verdict{ .local_execution = 1 }, ar.verdict(log));
}

test "a build that moved bytes with no summary fails though its log is otherwise the analysing bxl run's: only a bxl run is excused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try edit(arena.allocator(), bxl_analysis_cold, "BXL SUCCEEDED", "BUILD SUCCEEDED");
    try t.expectEqual(ar.Verdict.missing_summary, ar.verdict(log));
}

test "a bxl run with no summary and no network line fails: a log without buck2's closing lines is not a pass" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try drop(arena.allocator(), bxl_analysis_cold, "Network:");
    try t.expectEqual(ar.Verdict.missing_summary, ar.verdict(log));
    try t.expectEqual(ar.Verdict.missing_summary, ar.verdict("BXL SUCCEEDED\n"));
}

test "a bxl run that moved bytes with no summary and no success line fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try drop(arena.allocator(), bxl_analysis_cold, "BXL SUCCEEDED");
    try t.expectEqual(ar.Verdict.missing_summary, ar.verdict(log));
}

test "a success word inside another line is not the bxl run's success line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try edit(arena.allocator(), bxl_analysis_cold, "BXL SUCCEEDED", "darwin_analysis: BXL SUCCEEDED");
    try t.expectEqual(ar.Verdict.missing_summary, ar.verdict(log));
}

test "a failed analysing bxl run fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try edit(arena.allocator(), bxl_analysis_cold, "BXL SUCCEEDED", "BXL FAILED");
    try t.expectEqual(ar.Verdict.run_failed, ar.verdict(log));
}

test "a test run with nothing to execute passes: no action, no summary" {
    try t.expectEqual(ar.Verdict.ok, ar.verdict(test_none_ran));
}

test "a test run whose results all came from the farm's cache passes: no build action, no summary, bytes moved" {
    try t.expect(std.mem.indexOf(u8, test_cached_remote, "Commands:") == null);
    try t.expect(std.mem.indexOf(u8, test_cached_remote, "Cache hits:") == null);
    try t.expect(std.mem.indexOf(u8, test_cached_remote, "Network: up 0B") == null);
    try t.expectEqual(ar.Verdict.ok, ar.verdict(test_cached_remote));
}

test "a test run with a cache-hits line but no summary fails: a build action ran and its summary is missing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try edit(arena.allocator(), test_cached_remote, "Network: up 11KiB", "Cache hits: 100%\nNetwork: up 11KiB");
    try t.expectEqual(ar.Verdict.missing_summary, ar.verdict(log));
}

test "a test run whose summary counts a local action fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try edit(arena.allocator(), test_cached_remote, "Network: up 11KiB", "Cache hits: 0%\nCommands: 2 (cached: 0, remote: 0, local: 2)\nNetwork: up 11KiB");
    try t.expectEqual(ar.Verdict{ .local_execution = 2 }, ar.verdict(log));
}

test "a build with no summary and bytes moved fails even without a cache-hits line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const log = try drop(a, try drop(a, build_remote, "Commands:"), "Cache hits:");
    try t.expectEqual(ar.Verdict.missing_summary, ar.verdict(log));
}

test "local: 3 fails and names the count" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try edit(arena.allocator(), build_remote, "local: 0)", "local: 3)");
    try t.expectEqual(ar.Verdict{ .local_execution = 3 }, ar.verdict(log));
}

test "local: 10 fails: the count is read whole, not as a prefix 1 or as a leading 0 test" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try edit(arena.allocator(), build_remote, "local: 0)", "local: 10)");
    try t.expectEqual(ar.Verdict{ .local_execution = 10 }, ar.verdict(log));
}

test "a bxl run with a local action fails like a build" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try edit(arena.allocator(), bxl_remote, "local: 0)", "local: 1)");
    try t.expectEqual(ar.Verdict{ .local_execution = 1 }, ar.verdict(log));
}

test "two summaries: one local action anywhere fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bad = try edit(a, build_remote, "local: 0)", "local: 2)");
    const both = try std.mem.concat(a, u8, &.{ build_remote, bad });
    try t.expectEqual(ar.Verdict{ .local_execution = 2 }, ar.verdict(both));
}

test "no summary line while bytes moved fails: output of another shape is not a pass" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try drop(arena.allocator(), build_remote, "Commands:");
    try t.expectEqual(ar.Verdict.missing_summary, ar.verdict(log));
}

test "a renamed summary line fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try edit(arena.allocator(), build_remote, "Commands:", "Actions:");
    try t.expectEqual(ar.Verdict.missing_summary, ar.verdict(log));
}

test "a summary with no local field fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try edit(arena.allocator(), build_remote, ", local: 0)", ")");
    try t.expectEqual(ar.Verdict.unreadable_summary, ar.verdict(log));
}

test "an empty log fails" {
    try t.expectEqual(ar.Verdict.missing_summary, ar.verdict(""));
}

test "a failed run fails even with a good summary above it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try edit(arena.allocator(), build_remote, "BUILD SUCCEEDED", "BUILD FAILED");
    try t.expectEqual(ar.Verdict.run_failed, ar.verdict(log));
}

test "a failed run with no action fails: the zero-byte network line does not excuse it" {
    try t.expectEqual(ar.Verdict.run_failed, ar.verdict(build_unknown_target));
}

test "a failed bxl run fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const log = try edit(arena.allocator(), bxl_cached, "BXL SUCCEEDED", "BXL FAILED");
    try t.expectEqual(ar.Verdict.run_failed, ar.verdict(log));
}

test "CRLF line ends read the same" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const crlf = try std.mem.replaceOwned(u8, a, build_remote, "\n", "\r\n");
    try t.expectEqual(ar.Verdict.ok, ar.verdict(crlf));
    const bad = try edit(a, crlf, "local: 0)", "local: 4)");
    try t.expectEqual(ar.Verdict{ .local_execution = 4 }, ar.verdict(bad));
}

test "a network line with traffic is not the zero line" {
    try t.expectEqual(ar.Verdict.missing_summary, ar.verdict("Network: up 0B  down 12KiB\nBUILD SUCCEEDED\n"));
    try t.expectEqual(ar.Verdict.ok, ar.verdict("Network: up 0B  down 0B  session X\nBUILD SUCCEEDED\n"));
}

/// A scratch directory holding `name` with `size` bytes of `x`.
fn logOfSize(dir: std.fs.Dir, name: []const u8, size: usize) !void {
    const f = try dir.createFile(name, .{});
    defer f.close();
    var chunk = [_]u8{'x'} ** 256;
    var left = size;
    while (left > 0) {
        const n = @min(left, chunk.len);
        try f.writeAll(chunk[0..n]);
        left -= n;
    }
}

test "a log under the cap is read whole" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try logOfSize(tmp.dir, "log", 1000);
    var w = std.Io.Writer.Allocating.init(t.allocator);
    defer w.deinit();
    const log = (try ar.readLog(t.allocator, tmp.dir, "log", 1024, &w.writer)).?;
    defer t.allocator.free(log);
    try t.expectEqual(@as(usize, 1000), log.len);
    try t.expectEqualStrings("", w.written());
}

test "a log of exactly the cap is read; one byte more is refused unread, with the reason on the writer" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try logOfSize(tmp.dir, "at_cap", 1024);
    try logOfSize(tmp.dir, "over_cap", 1025);
    var w = std.Io.Writer.Allocating.init(t.allocator);
    defer w.deinit();
    const log = (try ar.readLog(t.allocator, tmp.dir, "at_cap", 1024, &w.writer)).?;
    defer t.allocator.free(log);
    try t.expectEqual(@as(usize, 1024), log.len);
    try t.expect(try ar.readLog(t.allocator, tmp.dir, "over_cap", 1024, &w.writer) == null);
    try t.expectEqualStrings("assert_remote: cannot read over_cap: FileTooBig\n", w.written());
}

test "a log that does not exist is refused with the reason on the writer" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var w = std.Io.Writer.Allocating.init(t.allocator);
    defer w.deinit();
    try t.expect(try ar.readLog(t.allocator, tmp.dir, "nope", 1024, &w.writer) == null);
    try t.expectEqualStrings("assert_remote: cannot read nope: FileNotFound\n", w.written());
}

test "the step's log is read under max_log_bytes: a 530 MB log fits, so a few KiB must" {
    try t.expect(ar.max_log_bytes >= 600 * 1000 * 1000);
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try logOfSize(tmp.dir, "log", 64 * 1024);
    const path = try tmp.dir.realpathAlloc(t.allocator, "log");
    defer t.allocator.free(path);
    var w = std.Io.Writer.Allocating.init(t.allocator);
    defer w.deinit();
    const log = (try ar.readStepLog(t.allocator, path, &w.writer)).?;
    defer t.allocator.free(log);
    try t.expectEqual(@as(usize, 64 * 1024), log.len);
}
