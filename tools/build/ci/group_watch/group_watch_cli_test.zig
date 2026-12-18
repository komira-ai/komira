//! The cases of group_watch's executable, //tools/build/ci:group_watch_cli_cases: each runs the built
//! tool (`GROUP_WATCH`, an exec tool) with its flags as pr.yml's step runs it (with `--every 0`, so no
//! case waits), in a directory of the case's own under KOMIRA_TEST_WORK, with `gh` on its PATH being
//! the stand-in (`STAND_IN_GH`, stand_in_gh.zig) answering from the case's `answers` file and
//! recording what it was asked. Each checks the exit code, stderr by exact equality (gh's own stderr
//! passed through, then the tool's lines) and the gh commands asked. The watch's every branch is in
//! group_watch_test.zig; these hold what only the executable does: its flags, its exit codes, what it
//! prints and the gh it runs.
//! What the cases catch:
//!  - a dropped group's run is cancelled and the tool exits 0, after gh's stderr;
//!  - a run whose job check has ended exits 0 with nothing cancelled;
//!  - a failed cancel, and a gh that cannot be started, exit 1 with their line;
//!  - the bound exits 0 with its warning;
//!  - wrong usage, and a ref that is not a merge group's, exit 2 with the usage line, before any gh.
const std = @import("std");
const t = std.testing;

const HEAD = "e9261a08ba90ae1200544c1a26350fb07d07c45f";
const REF = "refs/heads/gh-readonly-queue/main/pr-2640-4e189e5bd3caa0534392e1d24d187072f359194a";
const USAGE = "usage: group_watch --repo <owner/name> --run <run id> --ref <refs/heads/gh-readonly-queue/<branch>/pr-<n>-<sha>> --head <sha> --every <seconds> --minutes <bound>\n";
const FLAGS = [_][]const u8{ "--repo", "komira-ai/komira", "--run", "101", "--ref", REF, "--head", HEAD, "--every", "0", "--minutes", "330" };

const JOBS = "api repos/komira-ai/komira/actions/runs/101/jobs";
const CANCEL = "api --method POST repos/komira-ai/komira/actions/runs/101/cancel";
const ENTRY_START = "api graphql -f query=query($owner:String!,$name:String!,$number:Int!,$branch:String!){repository(owner:$owner,name:$name){mergeQueue(branch:$branch){id} pullRequest(number:$number){mergeQueueEntry{headCommit{oid}}}}} -f owner=komira-ai -f name=komira -f branch=main -F number=2640";

const Outcome = struct { code: u8, stderr: []const u8, asked: []const []const u8 };

/// The answers of the run's jobs, with the job check in `status`, and of the query.
fn jobs(comptime status: []const u8) []const u8 {
    return comptime "0\t{\"jobs\":[{\"name\":\"check\",\"status\":\"" ++ status ++ "\"}]}\t\n";
}
fn entry(comptime value: []const u8) []const u8 {
    return comptime "0\t{\"data\":{\"repository\":{\"mergeQueue\":{\"id\":\"MQ_1\"},\"pullRequest\":{\"mergeQueueEntry\":" ++ value ++ "}}}}\t\n";
}
const RUNNING = jobs("in_progress");
const QUEUED = jobs("queued");
const COMPLETED = jobs("completed");
const OURS = entry("{\"headCommit\":{\"oid\":\"" ++ HEAD ++ "\"}}");
const NO_HEAD = entry("{\"headCommit\":null}");
const NOT_QUEUED = entry("null");

/// A directory of the case's own, named `name`, holding `bin/gh` (the stand-in, unless `with_gh` is
/// false) and `answers`.
fn caseDir(ar: std.mem.Allocator, name: []const u8, answers: []const u8, with_gh: bool) ![]const u8 {
    const dir = try std.fs.path.join(ar, &.{ try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK"), name });
    try std.fs.cwd().makePath(try std.fs.path.join(ar, &.{ dir, "bin" }));
    try std.fs.cwd().writeFile(.{ .sub_path = try std.fs.path.join(ar, &.{ dir, "answers" }), .data = answers });
    if (with_gh) {
        const gh = try std.fs.path.join(ar, &.{ dir, "bin", "gh" });
        try std.fs.cwd().copyFile(try std.process.getEnvVarOwned(ar, "STAND_IN_GH"), std.fs.cwd(), gh, .{});
        var f = try std.fs.cwd().openFile(gh, .{});
        try f.chmod(0o755);
        f.close();
    }
    return dir;
}

/// Runs the built tool with `args` in `dir`, with `dir/bin` alone on its PATH.
fn runTool(ar: std.mem.Allocator, dir: []const u8, args: []const []const u8) !Outcome {
    var argv = std.ArrayList([]const u8).empty;
    try argv.append(ar, try std.process.getEnvVarOwned(ar, "GROUP_WATCH"));
    try argv.appendSlice(ar, args);
    var env = std.process.EnvMap.init(ar);
    try env.put("PATH", try std.fs.path.join(ar, &.{ dir, "bin" }));
    const r = try std.process.Child.run(.{ .allocator = ar, .argv = argv.items, .cwd = dir, .env_map = &env });
    const code: u8 = switch (r.term) {
        .Exited => |c| c,
        else => 255,
    };
    try t.expectEqualStrings("", r.stdout);
    const asked = std.fs.cwd().readFileAlloc(ar, try std.fs.path.join(ar, &.{ dir, "asked" }), 1 << 20) catch |e| switch (e) {
        error.FileNotFound => "",
        else => return e,
    };
    var lines = std.ArrayList([]const u8).empty;
    var it = std.mem.splitScalar(u8, asked, '\n');
    while (it.next()) |l| if (l.len != 0) try lines.append(ar, l);
    return .{ .code = code, .stderr = r.stderr, .asked = lines.items };
}

/// The commands asked are, in order, the jobs read, the entry read and the cancel of `want`
/// (`j`, `e`, `c`).
fn expectAsked(got: []const []const u8, want: []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| switch (w) {
        'j' => try t.expectEqualStrings(JOBS, g),
        'e' => try t.expect(std.mem.startsWith(u8, g, ENTRY_START)),
        'c' => try t.expectEqualStrings(CANCEL, g),
        else => unreachable,
    };
}

test "a dropped group's run is cancelled, and the tool exits 0 after gh's stderr" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const dir = try caseDir(ar, "cancelled", RUNNING ++ OURS ++ RUNNING ++ NO_HEAD ++ RUNNING ++ NO_HEAD ++
        "0\t\tgh: 202 Accepted\\n\n", true);
    const o = try runTool(ar, dir, &FLAGS);
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings(
        "the queue builds this group\n" ++
            "the queue builds another group for the pull request, or none\n" ++
            "gh: 202 Accepted\n" ++
            "::notice::the merge queue no longer builds this group (the queue builds another group for the pull request, or none): this run is cancelled\n",
        o.stderr,
    );
    try expectAsked(o.asked, "jejejec");
}

test "a run whose job check has ended exits 0 with nothing cancelled" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const dir = try caseDir(ar, "ended", RUNNING ++ OURS ++ COMPLETED, true);
    const o = try runTool(ar, dir, &FLAGS);
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings("the queue builds this group\nthe job check has ended: nothing to stop\n", o.stderr);
    try expectAsked(o.asked, "jej");
}

test "a failed cancel exits 1 with its line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const dir = try caseDir(ar, "cancel_failed", QUEUED ++ NOT_QUEUED ++ QUEUED ++ NOT_QUEUED ++ "1\t\tgh: HTTP 409\\n\n", true);
    const o = try runTool(ar, dir, &FLAGS);
    try t.expectEqual(@as(u8, 1), o.code);
    try t.expectEqualStrings("the pull request is not in the queue\ngh: HTTP 409\n::error::the merge queue no longer builds this group, and the cancel of this run failed\n", o.stderr);
    try expectAsked(o.asked, "jejec");
}

test "a gh that cannot be started exits 1 with its line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const dir = try caseDir(ar, "no_gh", "", false); // no gh on the PATH
    const o = try runTool(ar, dir, &FLAGS);
    try t.expectEqual(@as(u8, 1), o.code);
    try t.expectEqualStrings("::error::gh cannot be started\n", o.stderr);
    try expectAsked(o.asked, "");
}

test "the bound exits 0 with its warning" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const dir = try caseDir(ar, "bound", RUNNING ++ "1\t\tgh: HTTP 502\\n\n", true);
    var flags = FLAGS;
    flags[11] = "0";
    const o = try runTool(ar, dir, &flags);
    try t.expectEqual(@as(u8, 0), o.code);
    try t.expectEqualStrings("gh: HTTP 502\nno answer from the queue\n::warning::the job check had not ended after 0 minutes: stopped watching\n", o.stderr);
    try expectAsked(o.asked, "je");
}

test "wrong usage, and a ref that is not a merge group's, exit 2 with the usage line, before any gh" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    var pull = FLAGS;
    pull[5] = "refs/pull/2640/merge";
    const cases = [_][]const []const u8{
        &.{}, // nothing
        FLAGS[0..10], // no --minutes
        FLAGS[0..11], // --minutes with no value
        &pull, // a pull request's ref
    };
    for (cases, 0..) |args, i| {
        const dir = try caseDir(ar, try std.fmt.allocPrint(ar, "usage{d}", .{i}), "", true);
        const o = try runTool(ar, dir, args);
        try t.expectEqual(@as(u8, 2), o.code);
        try t.expectEqualStrings(USAGE, o.stderr);
        try expectAsked(o.asked, "");
    }
}
