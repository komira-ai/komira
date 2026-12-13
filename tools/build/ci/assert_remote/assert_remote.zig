//! assert_remote: reads the output of one `./buck2 build|test|bxl ...` run (the
//! CI action tees it to a file) and exits non-zero unless the run was on the
//! farm: every `Commands:` summary line says `local: 0`, and the run is not
//! a failed one that exited quietly.
//!
//!     assert_remote <log-file>
//!
//! Exit 0: the log shows no local execution. Exit 1: it does not (the reason
//! is on stderr). Exit 2: the log cannot be read or the usage is wrong.
//!
//!     assert_remote run --log <file> -- <buck2> <subcommand> [args...]
//!
//! runs the buck2 command that writes that log, once, and exits with its code
//! (farm_run.zig, beside this file, says what it runs and writes). One
//! executable does both because the buck2-farm action gets one built tool from
//! its caller.
//!
//! What buck2 prints (recorded in fixtures/, measured on the farm):
//!   * a run that executed any action ends with
//!     `Commands: N (cached: N, remote: N, local: N)`, for `build` and for
//!     `bxl` alike;
//!   * `Cache hits: N%` is printed beside `Commands:`, and only then: both
//!     count build actions, and a cache hit is one;
//!   * a run that touched NO build action (everything already built, or a
//!     query-only script) prints neither line. A build run of that kind
//!     prints `Network: up 0B  down 0B`. A test run of that kind can still
//!     move bytes, because it looks its test results up in the farm's cache,
//!     and it ends with `Tests finished:`. Test executions themselves are
//!     never counted in `Commands:`. A bxl run of that kind can still move
//!     bytes too: a script that only configures and analyses, run on a
//!     change that added source files, sent `up 1.1MiB` and ran no action
//!     (fixtures/bxl_analysis_cold.log; the same step on a warm cache sent
//!     `up 0B`), and it ends with `BXL SUCCEEDED`;
//!   * every run ends with a `Network:` line;
//!   * `BUILD FAILED` / `BXL FAILED` end a failed run.
//! So a missing summary is accepted only when the log shows that no build
//! action was touched: the zero-network line, or, with no `Cache hits:`
//! line, a finished test run or a bxl run that ended `BXL SUCCEEDED` and
//! printed its `Network:` line. A local action is counted in `Commands:`
//! whatever the subcommand, so none of these passes a run that executed one
//! locally. A build run is never excused by its bytes: a missing summary
//! beside network traffic in a build log, or beside a `Cache hits:` line in
//! any log, means buck2's output changed shape, and that is a failure: the
//! check must not pass by not finding what it looks for.
const std = @import("std");
const farm_run = @import("farm_run.zig");

pub const Verdict = union(enum) {
    ok,
    /// A `Commands:` line with a nonzero local count.
    local_execution: u64,
    /// A `Commands:` line with no readable `local: N`.
    unreadable_summary,
    /// No `Commands:` line, and the log does not show that no build action
    /// was touched.
    missing_summary,
    /// buck2 said the run failed.
    run_failed,
};

/// The line without buck2's `[timestamp] ` prefix, and without a trailing CR.
fn content(line: []const u8) []const u8 {
    var s = std.mem.trimRight(u8, line, "\r");
    if (s.len > 0 and s[0] == '[') {
        if (std.mem.indexOf(u8, s, "] ")) |i| s = s[i + 2 ..];
    }
    return s;
}

/// The number after `local: ` in a summary line, if it is there and ends at a
/// non-digit.
fn localCount(summary: []const u8) ?u64 {
    const key = "local: ";
    const at = std.mem.indexOf(u8, summary, key) orelse return null;
    const rest = summary[at + key.len ..];
    var end: usize = 0;
    while (end < rest.len and std.ascii.isDigit(rest[end])) end += 1;
    if (end == 0) return null;
    return std.fmt.parseInt(u64, rest[0..end], 10) catch null;
}

fn isZeroNetwork(c: []const u8) bool {
    const zero = "Network: up 0B  down 0B";
    if (!std.mem.startsWith(u8, c, zero)) return false;
    return c.len == zero.len or c[zero.len] == ' ';
}

pub fn verdict(log: []const u8) Verdict {
    var summaries: usize = 0;
    var zero_network = false;
    var network_line = false;
    var cache_hits_line = false;
    var tests_finished = false;
    var bxl_succeeded = false;
    var failed = false;
    var local: u64 = 0;
    var unreadable = false;
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |raw| {
        const c = content(raw);
        if (std.mem.startsWith(u8, c, "Commands: ")) {
            summaries += 1;
            if (localCount(c)) |n| {
                local += n;
            } else {
                unreadable = true;
            }
        } else if (std.mem.startsWith(u8, c, "Network: ")) {
            network_line = true;
            if (isZeroNetwork(c)) zero_network = true;
        } else if (std.mem.startsWith(u8, c, "Cache hits: ")) {
            cache_hits_line = true;
        } else if (std.mem.startsWith(u8, c, "Tests finished: ")) {
            tests_finished = true;
        } else if (std.mem.eql(u8, c, "BXL SUCCEEDED")) {
            bxl_succeeded = true;
        } else if (std.mem.eql(u8, c, "BUILD FAILED") or std.mem.eql(u8, c, "BXL FAILED")) {
            failed = true;
        }
    }
    if (failed) return .run_failed;
    if (unreadable) return .unreadable_summary;
    if (local != 0) return .{ .local_execution = local };
    if (summaries == 0) {
        const analysis_only = bxl_succeeded and network_line;
        const no_build_action = zero_network or (!cache_hits_line and (tests_finished or analysis_only));
        if (!no_build_action) return .missing_summary;
    }
    return .ok;
}

pub fn describe(v: Verdict, w: *std.Io.Writer) std.Io.Writer.Error!void {
    switch (v) {
        .ok => try w.writeAll("assert_remote: ok (no local execution)\n"),
        .local_execution => |n| try w.print("assert_remote: FAILED: {d} action(s) ran locally (`local: {d}` in the Commands summary); builds go through the farm\n", .{ n, n }),
        .unreadable_summary => try w.writeAll("assert_remote: FAILED: a `Commands:` line has no `local: N` field; buck2's summary changed shape\n"),
        .missing_summary => try w.writeAll("assert_remote: FAILED: no `Commands:` summary line, and the log does not show that no build action ran; cannot show it was remote\n"),
        .run_failed => try w.writeAll("assert_remote: FAILED: the log ends a failed buck2 run (BUILD FAILED / BXL FAILED)\n"),
    }
}

/// The largest log the tool reads. A step that runs every test of a large affected set prints each test's output: the log of one such
/// pull request was 530 MB, almost all of it the lines of one package's timing test, and a cap of 256 MiB made the assertion fail on a
/// green run (`FileTooBig`). A log over the cap is still refused, so a run is never passed unread.
pub const max_log_bytes: usize = 2048 * 1024 * 1024;

/// The log at `path` under `dir`, read whole, or null after the reason is on `w` (the caller exits 2). A log over `cap` bytes is
/// refused unread, never truncated: a verdict on part of a log would pass a run it had not seen.
pub fn readLog(a: std.mem.Allocator, dir: std.fs.Dir, path: []const u8, cap: usize, w: *std.Io.Writer) !?[]u8 {
    return dir.readFileAlloc(a, path, cap) catch |e| {
        try w.print("assert_remote: cannot read {s}: {s}\n", .{ path, @errorName(e) });
        try w.flush();
        return null;
    };
}

/// What `main` reads the step's log with: the log named by the command line, under the working directory, capped at `max_log_bytes`.
pub fn readStepLog(a: std.mem.Allocator, path: []const u8, w: *std.Io.Writer) !?[]u8 {
    return readLog(a, std.fs.cwd(), path, max_log_bytes, w);
}

pub fn main() !u8 {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const a = gpa.allocator();
    var buf: [512]u8 = undefined;
    var err = std.fs.File.stderr().writer(&buf);
    const args = try std.process.argsAlloc(a);
    defer std.process.argsFree(a, args);
    if (args.len >= 2 and std.mem.eql(u8, args[1], "run")) return farm_run.main(a, args[2..], &err.interface);
    if (args.len != 2) {
        try err.interface.writeAll("usage: assert_remote <log-file>\n");
        try err.interface.flush();
        return 2;
    }
    const log = try readStepLog(a, args[1], &err.interface) orelse return 2;
    defer a.free(log);
    const v = verdict(log);
    try describe(v, &err.interface);
    try err.interface.flush();
    return if (v == .ok) 0 else 1;
}
