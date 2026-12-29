//! The cases of the pull request's check on both of its events, and of the coverage run after each
//! merge, //:pr_workflow_cases: a `zig_test` run as a build action. The subjects are the bytes of the workflows (the zig_test's `data`, under
//! KOMIRA_TEST_WORK/workflows/<name>.yml) and of docs/ci.md (KOMIRA_TEST_WORK/ci.md).
//!
//! The decision these hold: main takes pull requests only through GitHub's merge queue, and the one
//! required status check, `check`, is the job `check` of pr.yml for a pull request and for a merge
//! group alike (docs/ci.md, "The merge queue"). A required check that never reports on a merge group
//! holds the queue until its timeout, and one whose job is skipped there counts as passed, so the queue
//! would merge what nothing built.
//! What the cases catch:
//!  - pr.yml's `on:` is exactly `pull_request` into main and `merge_group` of type `checks_requested`
//!    into main: no merge group trigger, another event, type or branch is refused;
//!  - the job `check` exists once, and its `if:` lets every merge group through (and a pull request only
//!    from a branch of this repository); a step's `if:` never names the event, so no step is left out
//!    of one event's run;
//!  - the concurrency group falls back to the ref when there is no pull request number, so merge groups
//!    never share one group and cancel each other;
//!  - the change is written by the change tool (tools/build/ci/change, whose own cases run its choice
//!    of base: HEAD^1 of a pull request's merge commit, the base_sha of a merge group): the job builds
//!    the tool before the step, and the step runs it alone, with the event, the merge group's
//!    base_sha and the output directory; the job never reads the moving `pull_request.base.sha`;
//!  - the job's `timeout-minutes` is below the queue's `check_response_timeout_minutes` that docs/ci.md
//!    sets, so a stalled check ends red before the queue gives up on it;
//!  - no other workflow has a job `check`, so the required context has one source;
//!  - a merge group's run stops once the queue drops its group: the job `group_watch` runs on every
//!    merge group and on nothing else, may cancel its run, builds the watch tool
//!    (tools/build/ci/group_watch, whose own cases run its reads and its cancel) before the step that
//!    runs it, and that step runs it alone, with this run, the group's ref and head, a read every two
//!    minutes, and a bound the step outlasts, so the tool ends by itself;
//!  - coverage.yml runs on each push to main and on nothing else, with no path filter; it measures from
//!    main before the push to the pushed commit, so every merge of a push of several (the queue moves
//!    main past up to five at once) is measured; it has no concurrency group, so a newer merge neither
//!    cancels nor replaces a run; and the job that holds the write token checks nothing out and has no
//!    farm identity, while the job that runs the repository's code cannot write.
//! Each case writes one defect into the real text and expects the refusal with its message.

const std = @import("std");
const t = std.testing;

const JOB = "check";
const ON = [_][]const u8{
    "  pull_request:",
    "    branches: [main]",
    "  merge_group:",
    "    types: [checks_requested]",
    "    branches: [main]",
};
const CONDITION = "    if: github.event_name == 'merge_group' || github.event.pull_request.head.repo.full_name == github.repository";
const GROUP = "pr-${{ github.event.pull_request.number || github.ref }}";
const GROUP_BASE = "          GROUP_BASE: ${{ github.event.merge_group.base_sha }}";
const BUILD_CHANGE = "        run: echo \"path=$(./buck2 build komira//tools/build/ci:change --show-full-simple-output)\" >> \"$GITHUB_OUTPUT\"";
const CHANGE_ID = "        id: change";
const CHANGE_PATH = "          CHANGE: ${{ steps.change.outputs.path }}";
const RUN_CHANGE = "        run: '\"$CHANGE\" --event \"$GITHUB_EVENT_NAME\" --group-base \"$GROUP_BASE\" --out \"$RUNNER_TEMP\"'";
const QUEUE_TIMEOUT_KEY = "\"check_response_timeout_minutes\": ";
const WATCH_JOB = "group_watch";
const WATCH_CONDITION = "    if: github.event_name == 'merge_group'";
const WATCH_CANCEL = "      actions: write";
const BUILD_WATCH = "        run: echo \"path=$(./buck2 build komira//tools/build/ci:group_watch --show-full-simple-output)\" >> \"$GITHUB_OUTPUT\"";
const WATCH_ID = "        id: group_watch";
const WATCH_PATH = "          GROUP_WATCH: ${{ steps.group_watch.outputs.path }}";
const WATCH_TOKEN = "          GH_TOKEN: ${{ github.token }}";
const WATCH_MINUTES = 320;
const RUN_WATCH = std.fmt.comptimePrint("        run: '\"$GROUP_WATCH\" --repo \"$GITHUB_REPOSITORY\" --run \"$GITHUB_RUN_ID\" --ref \"$GITHUB_REF\" --head \"$GITHUB_SHA\" --every 120 --minutes {d}'", .{WATCH_MINUTES});

const COVERAGE_ON = [_][]const u8{
    "  push:",
    "    branches: [main]",
};
const COVERAGE_BASE = "          BASE_SHA: ${{ github.event.before }}";
const COVERAGE_HEAD = "          HEAD_SHA: ${{ github.sha }}";
const COVERAGE_REF = "          ref: ${{ github.sha }}";
const COVERAGE_HISTORY = "          fetch-depth: 0";
const COVERAGE_RUN = "          .github/ci/coverage_measure.sh --base \"$BASE_SHA\" --head \"$HEAD_SHA\" \\";
const COVERAGE_MEASURE_PERMISSIONS = [_][]const u8{ "      contents: read", "      id-token: write" };
const COVERAGE_POST_PERMISSIONS = [_][]const u8{"      checks: write"};

fn indentOf(line: []const u8) usize {
    return line.len - std.mem.trimLeft(u8, line, " ").len;
}

/// The lines under the top-level key `key:` (without comments and blank lines), or null when the
/// workflow has no such key.
fn topLines(ar: std.mem.Allocator, text: []const u8, key: []const u8) !?[]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    var inside = false;
    var found = false;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " ");
        if (trimmed.len == 0 or trimmed[0] == '#') continue;
        if (line[0] != ' ') {
            inside = line.len == key.len + 1 and std.mem.startsWith(u8, line, key) and line[key.len] == ':';
            if (inside) found = true;
            continue;
        }
        if (inside) try out.append(ar, line);
    }
    if (!found) return null;
    return try out.toOwnedSlice(ar);
}

/// The ids of the jobs of `jobs:` (keys at two spaces of indent), in order.
fn jobIds(ar: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    const lines = (try topLines(ar, text, "jobs")) orelse return out.toOwnedSlice(ar);
    for (lines) |line| {
        const trimmed = std.mem.trim(u8, line, " ");
        if (indentOf(line) == 2 and std.mem.endsWith(u8, trimmed, ":")) try out.append(ar, trimmed[0 .. trimmed.len - 1]);
    }
    return out.toOwnedSlice(ar);
}

/// The lines of the job `name` (without comments and blank lines), or null; `count` is how many jobs
/// have that id.
fn jobLines(ar: std.mem.Allocator, text: []const u8, name: []const u8, count: *usize) !?[]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    const lines = (try topLines(ar, text, "jobs")) orelse return null;
    var inside = false;
    var found = false;
    for (lines) |line| {
        const trimmed = std.mem.trim(u8, line, " ");
        if (indentOf(line) == 2 and std.mem.endsWith(u8, trimmed, ":")) {
            inside = std.mem.eql(u8, trimmed[0 .. trimmed.len - 1], name);
            if (inside) {
                count.* += 1;
                found = true;
                out.clearRetainingCapacity();
            }
            continue;
        }
        if (inside) try out.append(ar, line);
    }
    if (!found) return null;
    return try out.toOwnedSlice(ar);
}

/// The lines of the step whose `- name:` is `name` (its name line first), up to the next step.
fn stepLines(job: []const []const u8, name: []const u8) ?[]const []const u8 {
    var start: ?usize = null;
    for (job, 0..) |line, i| {
        const is_step = std.mem.startsWith(u8, line, "      - ");
        if (start) |s| {
            if (is_step) return job[s..i];
        } else if (is_step and std.mem.eql(u8, std.mem.trim(u8, line["      - ".len..], " "), name)) {
            start = i;
        }
    }
    if (start) |s| return job[s..];
    return null;
}

fn has(lines: []const []const u8, exact: []const u8) bool {
    for (lines) |l| if (std.mem.eql(u8, l, exact)) return true;
    return false;
}

fn mentions(lines: []const []const u8, needle: []const u8) bool {
    for (lines) |l| if (std.mem.indexOf(u8, l, needle) != null) return true;
    return false;
}

/// The value of `key` under the top-level `concurrency:`, or null.
fn concurrencyValue(ar: std.mem.Allocator, text: []const u8, key: []const u8) !?[]const u8 {
    const lines = (try topLines(ar, text, "concurrency")) orelse return null;
    for (lines) |line| {
        const rest = std.mem.trimLeft(u8, line, " ");
        if (std.mem.startsWith(u8, rest, key) and rest.len > key.len and rest[key.len] == ':') return std.mem.trim(u8, rest[key.len + 1 ..], " ");
    }
    return null;
}

/// The job's own `timeout-minutes` (at four spaces), or null.
fn jobMinutes(job: []const []const u8) !?u32 {
    const key = "    timeout-minutes: ";
    for (job) |line| if (std.mem.startsWith(u8, line, key)) return try std.fmt.parseInt(u32, line[key.len..], 10);
    return null;
}

/// The queue's `check_response_timeout_minutes` as docs/ci.md sets it, or null.
fn queueTimeout(doc: []const u8) !?u32 {
    const at = std.mem.indexOf(u8, doc, QUEUE_TIMEOUT_KEY) orelse return null;
    const v = doc[at + QUEUE_TIMEOUT_KEY.len ..];
    var end: usize = 0;
    while (end < v.len and std.ascii.isDigit(v[end])) end += 1;
    if (end == 0) return null;
    return try std.fmt.parseInt(u32, v[0..end], 10);
}

/// Null if pr.yml holds the check's contract on both events (against the queue timeout of `doc`),
/// else the refusal.
fn checkPr(ar: std.mem.Allocator, text: []const u8, doc: []const u8) !?[]const u8 {
    const on = (try topLines(ar, text, "on")) orelse return "pr.yml has no on:";
    if (!mentions(on, "merge_group")) return "pr.yml does not run on a merge group: the required check would never report there and would hold the queue";
    if (on.len != ON.len) return "pr.yml's on: is not exactly pull_request into main and merge_group of type checks_requested into main";
    for (on, ON) |got, want| if (!std.mem.eql(u8, got, want)) return "pr.yml's on: is not exactly pull_request into main and merge_group of type checks_requested into main";

    var count: usize = 0;
    const job = (try jobLines(ar, text, JOB, &count)) orelse return "pr.yml has no job check: the required context check would never report";
    if (count != 1) return "pr.yml has more than one job check";
    var ifs: usize = 0;
    for (job) |line| {
        if (std.mem.startsWith(u8, line, "    if:")) ifs += 1;
        if (indentOf(line) > 4 and std.mem.startsWith(u8, std.mem.trimLeft(u8, line, " -"), "if:") and std.mem.indexOf(u8, line, "github.event") != null)
            return "a step of the job check has an if: on the event: that step would be left out of one event's run";
    }
    if (ifs != 1 or !has(job, CONDITION)) return "the job check's if: does not let every merge group through: a skipped job counts as passed, and the queue would merge what nothing built";

    const group = (try concurrencyValue(ar, text, "group")) orelse return "pr.yml has no concurrency group";
    if (!std.mem.eql(u8, group, GROUP)) return "pr.yml's concurrency group is not the pull request number with the ref as fallback: merge groups would share one group and cancel each other";

    const tool = stepLines(job, "name: build the change tool") orelse return "the job check does not build the change tool";
    if (!has(tool, CHANGE_ID) or !has(tool, BUILD_CHANGE)) return "the job check does not build the change tool";
    const change = stepLines(job, "name: the change") orelse return "the job check has no step the change";
    if (!has(change, GROUP_BASE)) return "the step the change does not read the merge group's base_sha";
    // the base of each event is chosen by the tool (tools/build/ci/change, whose cases run it);
    // the step runs it, and nothing else, with the event, the group base and where to write
    var runs: usize = 0;
    for (change) |line| {
        if (std.mem.startsWith(u8, std.mem.trimLeft(u8, line, " "), "run:")) runs += 1;
    }
    if (runs != 1 or !has(change, CHANGE_PATH) or !has(change, RUN_CHANGE)) return "the step the change does not run the change tool, alone, with the event, the group base and the output directory";
    if (@intFromPtr(tool.ptr) > @intFromPtr(change.ptr)) return "the job check runs the change before it builds the change tool";
    if (mentions(job, "pull_request.base.sha")) return "the job check reads pull_request.base.sha, which is main when the event fired, not the change base";

    const minutes = (try jobMinutes(job)) orelse return "the job check has no timeout-minutes";
    const limit = (try queueTimeout(doc)) orelse return "docs/ci.md sets no check_response_timeout_minutes for the queue";
    if (minutes >= limit) return "the job check's timeout-minutes is not below the queue's check_response_timeout_minutes: the queue would give up before the check ends";
    return null;
}

/// The step's own `timeout-minutes` (at eight spaces), or null.
fn stepMinutes(step: []const []const u8) !?u32 {
    const key = "        timeout-minutes: ";
    for (step) |line| if (std.mem.startsWith(u8, line, key)) return try std.fmt.parseInt(u32, line[key.len..], 10);
    return null;
}

/// Null if pr.yml stops a merge group's run once the queue drops the group, else the refusal.
fn checkWatch(ar: std.mem.Allocator, text: []const u8) !?[]const u8 {
    var count: usize = 0;
    const job = (try jobLines(ar, text, WATCH_JOB, &count)) orelse return "pr.yml has no job group_watch: a merge group's run would build to its bound after the queue dropped the group";
    if (count != 1) return "pr.yml has more than one job group_watch";
    var ifs: usize = 0;
    for (job) |line| {
        if (std.mem.startsWith(u8, line, "    if:")) ifs += 1;
    }
    if (ifs != 1 or !has(job, WATCH_CONDITION)) return "the job group_watch does not run on every merge group and on nothing else";
    if (!has(job, WATCH_CANCEL)) return "the job group_watch has no actions: write: it could not cancel its run";
    const tool = stepLines(job, "name: build the group watch") orelse return "the job group_watch does not build the watch tool";
    if (!has(tool, WATCH_ID) or !has(tool, BUILD_WATCH)) return "the job group_watch does not build the watch tool";
    const watch = stepLines(job, "name: stop when the queue drops the group") orelse return "the job group_watch has no step stop when the queue drops the group";
    var runs: usize = 0;
    for (watch) |line| {
        if (std.mem.startsWith(u8, std.mem.trimLeft(u8, line, " "), "run:")) runs += 1;
    }
    if (runs != 1 or !has(watch, WATCH_PATH) or !has(watch, WATCH_TOKEN) or !has(watch, RUN_WATCH)) return "the step stop when the queue drops the group does not run the watch tool, alone, with the run, the group's ref and head, a read every two minutes and its bound";
    if (@intFromPtr(tool.ptr) > @intFromPtr(watch.ptr)) return "the job group_watch runs the watch before it builds the watch tool";
    const minutes = (try stepMinutes(watch)) orelse return "the step stop when the queue drops the group has no timeout-minutes";
    if (minutes <= WATCH_MINUTES) return "the step stop when the queue drops the group ends before the watch's own bound: the tool would not end by itself";
    return null;
}

/// Whether the job's own `permissions:` (at four spaces) hold exactly `want`, in that order.
fn permissionsAre(job: []const []const u8, want: []const []const u8) bool {
    const at = for (job, 0..) |line, i| {
        if (std.mem.eql(u8, line, "    permissions:")) break i;
    } else return false;
    var n: usize = 0;
    for (job[at + 1 ..]) |line| {
        if (indentOf(line) <= 4) break;
        if (n == want.len or !std.mem.eql(u8, line, want[n])) return false;
        n += 1;
    }
    return n == want.len;
}

/// Null if coverage.yml measures every push to main, whole, and posts on the pushed commit from a job
/// that runs none of its code, else the refusal.
fn checkCoverage(ar: std.mem.Allocator, text: []const u8) !?[]const u8 {
    const on = (try topLines(ar, text, "on")) orelse return "coverage.yml has no on:";
    const on_refusal = "coverage.yml's on: is not exactly push to main, with no path filter";
    if (on.len != COVERAGE_ON.len) return on_refusal;
    for (on, COVERAGE_ON) |got, want| if (!std.mem.eql(u8, got, want)) return on_refusal;

    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trimLeft(u8, line, " ");
        if (std.mem.startsWith(u8, trimmed, "#")) continue;
        if (std.mem.startsWith(u8, trimmed, "concurrency:")) return "coverage.yml has a concurrency group: a newer merge would cancel or replace a run, and what that merge changed would go unmeasured";
        if (std.mem.indexOf(u8, line, "github.event.pull_request") != null) return "coverage.yml reads the pull request, which a push does not have";
    }

    var count: usize = 0;
    const measure = (try jobLines(ar, text, "measure", &count)) orelse return "coverage.yml has no job measure";
    const post = (try jobLines(ar, text, "post", &count)) orelse return "coverage.yml has no job post";
    if (count != 2) return "coverage.yml defines a job more than once";
    if (!permissionsAre(measure, &COVERAGE_MEASURE_PERMISSIONS)) return "the job measure's permissions are not contents: read and id-token: write alone: it runs the repository's code";
    if (!permissionsAre(post, &COVERAGE_POST_PERMISSIONS)) return "the job post's permissions are not checks: write alone";
    if (mentions(post, "actions/checkout@") or mentions(post, "uses: ./")) return "the job post reads the repository's code beside its write token";

    if (!has(measure, COVERAGE_REF) or !has(measure, COVERAGE_HISTORY)) return "the job measure does not check out the pushed commit with its history";
    const step = stepLines(measure, "name: measure") orelse return "the job measure has no step measure";
    if (!has(step, COVERAGE_BASE)) return "the step measure's base is not main before the push: a push of several merges would be measured in part";
    if (!has(step, COVERAGE_HEAD) or !has(step, COVERAGE_RUN)) return "the step measure does not measure from its base to the pushed commit";
    const send = stepLines(post, "name: post the check run") orelse return "the job post has no step post the check run";
    if (!has(send, COVERAGE_HEAD)) return "the check run is not posted on the pushed commit";
    return null;
}

/// Null if no workflow other than pr.yml has a job `check`, else the refusal.
fn checkOneSource(ar: std.mem.Allocator, name: []const u8, text: []const u8) !?[]const u8 {
    if (std.mem.eql(u8, name, "pr.yml")) return null;
    for (try jobIds(ar, text)) |id| if (std.mem.eql(u8, id, JOB)) return "a workflow other than pr.yml has a job check: the required context would have two sources";
    return null;
}

fn readData(ar: std.mem.Allocator, rel: []const []const u8) ![]const u8 {
    const w = try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK");
    var parts = std.ArrayList([]const u8).empty;
    try parts.append(ar, w);
    try parts.appendSlice(ar, rel);
    return std.fs.cwd().readFileAlloc(ar, try std.fs.path.join(ar, parts.items), 1 << 22);
}

fn replaced(ar: std.mem.Allocator, text: []const u8, from: []const u8, to: []const u8) ![]const u8 {
    if (std.mem.indexOf(u8, text, from) == null) {
        std.debug.print("the case's anchor is not in the text: {s}\n", .{from});
        return error.NoAnchor;
    }
    return std.mem.replaceOwned(u8, ar, text, from, to);
}

/// `text` with the step that starts at `step` (up to the next step) moved to just before `before`.
fn moved(ar: std.mem.Allocator, text: []const u8, step: []const u8, before: []const u8) ![]const u8 {
    const start = std.mem.indexOf(u8, text, step) orelse return error.NoAnchor;
    const rest = text[start + step.len ..];
    const end = start + step.len + (std.mem.indexOf(u8, rest, "\n      - ") orelse return error.NoAnchor) + 1;
    const block = text[start..end];
    const without = try std.mem.concat(ar, u8, &.{ text[0..start], text[end..] });
    return replaced(ar, without, before, try std.mem.concat(ar, u8, &.{ block, before }));
}

fn expectRefused(ar: std.mem.Allocator, text: []const u8, doc: []const u8, want: []const u8) !void {
    const got = (try checkPr(ar, text, doc)) orelse {
        std.debug.print("accepted a pr.yml that must be refused with: {s}\n", .{want});
        return error.Accepted;
    };
    if (std.mem.indexOf(u8, got, want) == null) {
        std.debug.print("refused with \"{s}\", wanted \"{s}\"\n", .{ got, want });
        return error.WrongRefusal;
    }
}

test "the real pr.yml reports the check on a pull request and on a merge group, and no other workflow has a job check" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const pr = try readData(ar, &.{ "workflows", "pr.yml" });
    const doc = try readData(ar, &.{"ci.md"});
    if (try checkPr(ar, pr, doc)) |why| {
        std.debug.print("pr.yml: {s}\n", .{why});
        return error.Refused;
    }
    if (try checkWatch(ar, pr)) |why| {
        std.debug.print("pr.yml: {s}\n", .{why});
        return error.Refused;
    }
    const path = try std.fs.path.join(ar, &.{ try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK"), "workflows" });
    var dir = try std.fs.cwd().openDir(path, .{ .iterate = true });
    defer dir.close();
    var read: usize = 0;
    var it = dir.iterate();
    while (try it.next()) |e| {
        if (!std.mem.endsWith(u8, e.name, ".yml")) continue;
        read += 1;
        if (try checkOneSource(ar, e.name, try dir.readFileAlloc(ar, e.name, 1 << 22))) |why| {
            std.debug.print("{s}: {s}\n", .{ e.name, why });
            return error.Refused;
        }
    }
    // pr.yml, coverage.yml, release.yml and the others are read: an empty directory proves nothing
    try t.expect(read >= 3);
}

test "each edit of the real pr.yml that leaves a merge group without the check is refused with its message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const pr = try readData(ar, &.{ "workflows", "pr.yml" });
    const doc = try readData(ar, &.{"ci.md"});
    // the trigger
    try expectRefused(ar, try replaced(ar, pr, "  merge_group:\n    types: [checks_requested]\n    branches: [main]\n", ""), doc, "does not run on a merge group");
    try expectRefused(ar, try replaced(ar, pr, "    types: [checks_requested]\n    branches: [main]\n", "    types: [checks_requested]\n"), doc, "on: is not exactly");
    try expectRefused(ar, try replaced(ar, pr, "    types: [checks_requested]\n", ""), doc, "on: is not exactly");
    try expectRefused(ar, try replaced(ar, pr, "    types: [checks_requested]\n", "    types: [destroyed]\n"), doc, "on: is not exactly");
    try expectRefused(ar, try replaced(ar, pr, "  merge_group:\n", "  push:\n  merge_group:\n"), doc, "on: is not exactly");
    try expectRefused(ar, try replaced(ar, pr, "    branches: [main]\n", "    branches: [main, release]\n"), doc, "on: is not exactly");
    // the job's condition: today's pull-request-only condition skips every merge group
    try expectRefused(ar, try replaced(ar, pr, CONDITION ++ "\n", "    if: github.event.pull_request.head.repo.full_name == github.repository\n"), doc, "does not let every merge group through");
    try expectRefused(ar, try replaced(ar, pr, CONDITION ++ "\n", "    if: github.event_name == 'pull_request'\n"), doc, "does not let every merge group through");
    try expectRefused(ar, try replaced(ar, pr, CONDITION ++ "\n", ""), doc, "does not let every merge group through");
    try expectRefused(ar, try replaced(ar, pr, CONDITION ++ "\n", CONDITION ++ "\n    if: false\n"), doc, "does not let every merge group through");
    // a step left out of one event
    try expectRefused(ar, try replaced(ar, pr, "      - name: build\n", "      - name: build\n        if: github.event_name == 'pull_request'\n"), doc, "a step of the job check has an if: on the event");
    // the job itself
    try expectRefused(ar, try replaced(ar, pr, "\n  check:\n", "\n  build:\n"), doc, "has no job check");
    try expectRefused(ar, try std.fmt.allocPrint(ar, "{s}\n  check:\n    runs-on: ubuntu-24.04\n", .{pr}), doc, "more than one job check");
    // the concurrency group: the pull request number alone is empty on every merge group
    try expectRefused(ar, try replaced(ar, pr, "  group: " ++ GROUP ++ "\n", "  group: pr-${{ github.event.pull_request.number }}\n"), doc, "merge groups would share one group");
    try expectRefused(ar, try replaced(ar, pr, "  group: " ++ GROUP ++ "\n", ""), doc, "has no concurrency group");
    // the change base
    try expectRefused(ar, try replaced(ar, pr, GROUP_BASE ++ "\n", "          GROUP_BASE: ${{ github.event.merge_group.head_sha }}\n"), doc, "does not read the merge group's base_sha");
    // the change tool: built, and run alone with the event, the group base and the output directory
    try expectRefused(ar, try replaced(ar, pr, "      - name: build the change tool\n", "      - name: build the tools\n"), doc, "does not build the change tool");
    try expectRefused(ar, try replaced(ar, pr, BUILD_CHANGE ++ "\n", "        run: echo \"path=$(./buck2 build komira//tools/build/ci:assert_remote --show-full-simple-output)\" >> \"$GITHUB_OUTPUT\"\n"), doc, "does not build the change tool");
    try expectRefused(ar, try replaced(ar, pr, CHANGE_ID ++ "\n", "        id: tool\n"), doc, "does not build the change tool");
    try expectRefused(ar, try replaced(ar, pr, RUN_CHANGE ++ "\n", "        run: '\"$CHANGE\" --event pull_request --group-base \"$GROUP_BASE\" --out \"$RUNNER_TEMP\"'\n"), doc, "does not run the change tool");
    try expectRefused(ar, try replaced(ar, pr, RUN_CHANGE ++ "\n", "        run: '\"$CHANGE\" --event \"$GITHUB_EVENT_NAME\" --group-base \"\" --out \"$RUNNER_TEMP\"'\n"), doc, "does not run the change tool");
    try expectRefused(ar, try replaced(ar, pr, RUN_CHANGE ++ "\n", "        run: git diff --name-only HEAD^1...HEAD > \"$RUNNER_TEMP/changed.txt\"\n"), doc, "does not run the change tool");
    try expectRefused(ar, try replaced(ar, pr, RUN_CHANGE ++ "\n", RUN_CHANGE ++ "\n        run: git diff --name-only HEAD^1...HEAD > \"$RUNNER_TEMP/changed.txt\"\n"), doc, "does not run the change tool");
    try expectRefused(ar, try replaced(ar, pr, CHANGE_PATH ++ "\n", "          CHANGE: ./change\n"), doc, "does not run the change tool");
    try expectRefused(ar, try moved(ar, pr, "      - name: build the change tool\n", "      - name: select the affected targets\n"), doc, "before it builds the change tool");
    try expectRefused(ar, try replaced(ar, pr, "      - name: the change\n", "      - name: the files\n"), doc, "has no step the change");
    try expectRefused(ar, try replaced(ar, pr, GROUP_BASE ++ "\n", GROUP_BASE ++ "\n          PR_BASE: ${{ github.event.pull_request.base.sha }}\n"), doc, "reads pull_request.base.sha");
    // the job's bound against the queue's
    try expectRefused(ar, try replaced(ar, pr, "    timeout-minutes: 350\n", "    timeout-minutes: 360\n"), doc, "not below the queue's");
    try expectRefused(ar, try replaced(ar, pr, "    timeout-minutes: 350\n", ""), doc, "has no timeout-minutes");
    try expectRefused(ar, pr, try replaced(ar, doc, QUEUE_TIMEOUT_KEY ++ "360", QUEUE_TIMEOUT_KEY ++ "300"), "not below the queue's");
    try expectRefused(ar, pr, try replaced(ar, doc, QUEUE_TIMEOUT_KEY, "\"check_timeout\": "), "sets no check_response_timeout_minutes");
}

fn expectWatchRefused(ar: std.mem.Allocator, text: []const u8, want: []const u8) !void {
    const got = (try checkWatch(ar, text)) orelse {
        std.debug.print("accepted a pr.yml that must be refused with: {s}\n", .{want});
        return error.Accepted;
    };
    if (std.mem.indexOf(u8, got, want) == null) {
        std.debug.print("refused with \"{s}\", wanted \"{s}\"\n", .{ got, want });
        return error.WrongRefusal;
    }
}

test "each edit of the real pr.yml that leaves a dropped group's run building is refused with its message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const pr = try readData(ar, &.{ "workflows", "pr.yml" });
    const doc = try readData(ar, &.{"ci.md"});
    // the whole job gone, as pr.yml was before it: the check alone is still accepted, the watch is not
    const at = std.mem.indexOf(u8, pr, "\n  # A merge group's run stops once the queue") orelse return error.NoAnchor;
    const without = pr[0 .. at + 1];
    try t.expect(try checkPr(ar, without, doc) == null);
    try expectWatchRefused(ar, without, "has no job group_watch");
    try expectWatchRefused(ar, try replaced(ar, pr, "\n  group_watch:\n", "\n  watch:\n"), "has no job group_watch");
    try expectWatchRefused(ar, try std.fmt.allocPrint(ar, "{s}\n  group_watch:\n    runs-on: ubuntu-24.04\n", .{pr}), "more than one job group_watch");
    // its condition: on a pull request too, on no event, or on none at all
    try expectWatchRefused(ar, try replaced(ar, pr, WATCH_CONDITION ++ "\n", "    if: always()\n"), "on every merge group and on nothing else");
    try expectWatchRefused(ar, try replaced(ar, pr, WATCH_CONDITION ++ "\n", "    if: github.event_name == 'pull_request'\n"), "on every merge group and on nothing else");
    try expectWatchRefused(ar, try replaced(ar, pr, WATCH_CONDITION ++ "\n", ""), "on every merge group and on nothing else");
    try expectWatchRefused(ar, try replaced(ar, pr, WATCH_CONDITION ++ "\n", WATCH_CONDITION ++ "\n    if: false\n"), "on every merge group and on nothing else");
    // its permission to cancel
    try expectWatchRefused(ar, try replaced(ar, pr, WATCH_CANCEL ++ "\n", "      actions: read\n"), "has no actions: write");
    // the tool: built, and run alone with this run, the group's ref and head, the reads and the bound
    try expectWatchRefused(ar, try replaced(ar, pr, "      - name: build the group watch\n", "      - name: build the tools\n"), "does not build the watch tool");
    try expectWatchRefused(ar, try replaced(ar, pr, BUILD_WATCH ++ "\n", "        run: echo \"path=$(./buck2 build komira//tools/build/ci:change --show-full-simple-output)\" >> \"$GITHUB_OUTPUT\"\n"), "does not build the watch tool");
    try expectWatchRefused(ar, try replaced(ar, pr, WATCH_ID ++ "\n", "        id: watch\n"), "does not build the watch tool");
    try expectWatchRefused(ar, try replaced(ar, pr, "      - name: stop when the queue drops the group\n", "      - name: watch\n"), "has no step stop when the queue drops the group");
    const changed = [_][]const u8{
        "--head \"$GITHUB_SHA\"", "--head \"$GROUP_BASE\"", // the group's base, not its head
        "--ref \"$GITHUB_REF\"", "--ref \"$GITHUB_HEAD_REF\"",
        "--run \"$GITHUB_RUN_ID\"", "--run \"$GITHUB_RUN_NUMBER\"",
        "--every 120", "--every 3600", // a read an hour: hours, not minutes
        "--repo \"$GITHUB_REPOSITORY\"", "--repo komira-ai/other",
    };
    var i: usize = 0;
    while (i < changed.len) : (i += 2) {
        try expectWatchRefused(ar, try replaced(ar, pr, RUN_WATCH, try std.mem.replaceOwned(u8, ar, RUN_WATCH, changed[i], changed[i + 1])), "does not run the watch tool");
    }
    try expectWatchRefused(ar, try replaced(ar, pr, RUN_WATCH ++ "\n", RUN_WATCH ++ "\n        run: gh run cancel \"$GITHUB_RUN_ID\"\n"), "does not run the watch tool");
    try expectWatchRefused(ar, try replaced(ar, pr, WATCH_PATH ++ "\n", "          GROUP_WATCH: ./group_watch\n"), "does not run the watch tool");
    try expectWatchRefused(ar, try replaced(ar, pr, WATCH_TOKEN ++ "\n", ""), "does not run the watch tool");
    // the tool run before it is built: the build step moved after the watch, the job's last step
    const build_at = std.mem.indexOf(u8, pr, "      - name: build the group watch\n") orelse return error.NoAnchor;
    const watch_at = std.mem.indexOf(u8, pr, "      - name: stop when the queue drops the group\n") orelse return error.NoAnchor;
    const swapped = try std.mem.concat(ar, u8, &.{ pr[0..build_at], pr[watch_at..], pr[build_at..watch_at] });
    try expectWatchRefused(ar, swapped, "runs the watch before it builds the watch tool");
    // the step's bound against the watch's own
    const step_bound = "      - name: stop when the queue drops the group\n        timeout-minutes: 325\n";
    try expectWatchRefused(ar, try replaced(ar, pr, step_bound, "      - name: stop when the queue drops the group\n        timeout-minutes: 320\n"), "ends before the watch's own bound");
    try expectWatchRefused(ar, try replaced(ar, pr, step_bound, "      - name: stop when the queue drops the group\n"), "has no timeout-minutes");
}

fn expectCoverageRefused(ar: std.mem.Allocator, text: []const u8, want: []const u8) !void {
    const got = (try checkCoverage(ar, text)) orelse {
        std.debug.print("accepted a coverage.yml that must be refused with: {s}\n", .{want});
        return error.Accepted;
    };
    if (std.mem.indexOf(u8, got, want) == null) {
        std.debug.print("refused with \"{s}\", wanted \"{s}\"\n", .{ got, want });
        return error.WrongRefusal;
    }
}

test "the real coverage.yml measures each push to main from main before it to the pushed commit, in a run no newer merge cancels" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    if (try checkCoverage(ar, try readData(ar, &.{ "workflows", "coverage.yml" }))) |why| {
        std.debug.print("coverage.yml: {s}\n", .{why});
        return error.Refused;
    }
}

test "each edit of the real coverage.yml that leaves a merge unmeasured, or gives its code the write token, is refused with its message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const cov = try readData(ar, &.{ "workflows", "coverage.yml" });
    const on = "  push:\n    branches: [main]\n";
    // the trigger: a pull request instead or as well, another branch, a push left out by its paths
    try expectCoverageRefused(ar, try replaced(ar, cov, on, "  pull_request:\n    branches: [main]\n"), "on: is not exactly");
    try expectCoverageRefused(ar, try replaced(ar, cov, on, on ++ "  pull_request:\n"), "on: is not exactly");
    try expectCoverageRefused(ar, try replaced(ar, cov, on, "  push:\n    branches: [release]\n"), "on: is not exactly");
    try expectCoverageRefused(ar, try replaced(ar, cov, on, on ++ "    paths-ignore: ['**.md']\n"), "on: is not exactly");
    // a concurrency group, of the workflow (even one that cancels no running run: its pending run is
    // replaced) or of a job
    try expectCoverageRefused(ar, try replaced(ar, cov, "\njobs:\n", "\nconcurrency:\n  group: coverage\n  cancel-in-progress: false\n\njobs:\n"), "has a concurrency group");
    try expectCoverageRefused(ar, try replaced(ar, cov, "\n  measure:\n", "\n  measure:\n    concurrency: coverage\n"), "has a concurrency group");
    // the range: the last merge of a push alone, or nothing
    try expectCoverageRefused(ar, try replaced(ar, cov, COVERAGE_BASE, "          BASE_SHA: HEAD^1"), "measured in part");
    try expectCoverageRefused(ar, try replaced(ar, cov, COVERAGE_BASE, "          BASE_SHA: ${{ github.sha }}"), "measured in part");
    try expectCoverageRefused(ar, try replaced(ar, cov, COVERAGE_BASE, "          BASE_SHA: ${{ github.event.pull_request.base.sha }}"), "reads the pull request");
    try expectCoverageRefused(ar, try replaced(ar, cov, COVERAGE_RUN, "          .github/ci/coverage_measure.sh --base \"$HEAD_SHA\" --head \"$HEAD_SHA\" \\"), "from its base to the pushed commit");
    // the checkout: a moving branch, or no history to find the base in
    try expectCoverageRefused(ar, try replaced(ar, cov, COVERAGE_REF, "          ref: main"), "does not check out the pushed commit");
    try expectCoverageRefused(ar, try replaced(ar, cov, COVERAGE_HISTORY, "          fetch-depth: 1"), "does not check out the pushed commit");
    // the commit the check run is posted on (each HEAD_SHA in turn is replaced: measure's is read first)
    const send = std.mem.indexOf(u8, cov, "      - name: post the check run\n") orelse return error.NoAnchor;
    try expectCoverageRefused(ar, try std.mem.concat(ar, u8, &.{ cov[0..send], try replaced(ar, cov[send..], COVERAGE_HEAD, "          HEAD_SHA: ${{ github.event.before }}") }), "not posted on the pushed commit");
    // the two jobs' permissions, and the code beside the write token
    try expectCoverageRefused(ar, try replaced(ar, cov, "      id-token: write\n", "      id-token: write\n      checks: write\n"), "the job measure's permissions");
    try expectCoverageRefused(ar, try replaced(ar, cov, "      checks: write\n", "      checks: write\n      contents: read\n"), "the job post's permissions");
    try expectCoverageRefused(ar, try replaced(ar, cov, "      - name: post the check run\n", "      - uses: actions/checkout@v7\n      - name: post the check run\n"), "beside its write token");
}

test "a job check in a workflow other than pr.yml is refused, and pr.yml's own is not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const other = "name: x\non: pull_request\njobs:\n  lint:\n    runs-on: ubuntu-24.04\n  check:\n    runs-on: ubuntu-24.04\n";
    try t.expect(try checkOneSource(ar, "coverage.yml", other) != null);
    try t.expect(try checkOneSource(ar, "pr.yml", other) == null);
    // a step or a key named check inside a job is not a job
    try t.expect(try checkOneSource(ar, "coverage.yml", "name: x\njobs:\n  lint:\n    steps:\n      - name: check\n    check:\n") == null);
    try t.expect(try checkOneSource(ar, "coverage.yml", "name: x\non: push\n") == null);
}

test "the readers see each spelling they are given" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    // a top-level key is read up to the next one, comments and blank lines left out
    const lines = (try topLines(ar, "on:\n  # a note\n\n  push:\njobs:\n  a:\n", "on")).?;
    try t.expectEqual(@as(usize, 1), lines.len);
    try t.expectEqualStrings("  push:", lines[0]);
    try t.expect(try topLines(ar, "name: x\n", "on") == null);
    // `on:` is not `once:`
    try t.expect(try topLines(ar, "once:\n  push:\n", "on") == null);
    // the queue timeout is the number after the key, and a key with no number is no timeout
    try t.expectEqual(@as(?u32, 45), try queueTimeout("x \"check_response_timeout_minutes\": 45,\n"));
    try t.expectEqual(@as(?u32, null), try queueTimeout("x \"check_response_timeout_minutes\": none\n"));
    // the last step of a job is read to the job's end
    const job = [_][]const u8{ "      - name: a", "        run: x", "      - name: b", "        run: y" };
    try t.expectEqual(@as(usize, 2), stepLines(&job, "name: b").?.len);
    try t.expect(stepLines(&job, "name: c") == null);
}
