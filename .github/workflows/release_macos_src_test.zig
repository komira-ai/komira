//! The step of release-macos.yml that builds every //src library for macOS: part of
//! //:release_macos_cases (release_macos_test.zig imports it). The subject is the bytes of
//! release-macos.yml (the zig_test's `data`).
//!
//! //release:darwin_src_libs (release/darwin_src.bzl) is every library target of //src less
//! DARWIN_SRC_EXCLUDED, and the check of the committed list (tools/build/ci/cases.bxl, in pr.yml's cases
//! step) holds its committed files to the graph. That build is
//! worth something only while the workflow builds it, for macOS, on the farm, and says when it fails.
//! What the cases catch:
//!  - the step is there once, and it is the one line of the file that builds //release:darwin_src_libs;
//!  - its `args:` line is exactly a build for `--target-platforms komira//tools/build/platforms:darwin-arm64`
//!    with `--keep-going` of //release:darwin_src_libs: another platform, no `--keep-going`, another target
//!    or an extra flag is refused;
//!  - it runs through the buck2-farm action with the remote assertion (a step that ran an action on the
//!    runner would pass otherwise) and carries a `timeout-minutes` of its own;
//!  - it is the last build step, after the macOS set and the Python harness tests, so its failure skips
//!    neither; the only buck2 step after it is the analysis of the macOS release set (release-macos.yml
//!    holds that one: //:release_macos_cases);
//!  - a failure of it is reported by name: the job's report names the step, the reader of buck2's log runs
//!    when it failed, and is told its name.
//! Every defect above is written into the real text and must be refused with its message.

const std = @import("std");
const t = std.testing;

const STEP = "      - name: build every //src library for macOS";
const ID = "        id: src";
const BOUND = "        timeout-minutes: ";
const USES = "        uses: ./.github/actions/buck2-farm";
const WITH = "        with:";
const ARGS = "          args: build --target-platforms komira//tools/build/platforms:darwin-arm64 --keep-going //release:darwin_src_libs";
const ASSERT = "          assert-remote: ${{ steps.assert.outputs.path }}";
/// The args line of the analysis step, the one buck2 step that may follow the build of every //src library.
const ANALYSIS_ARGS = "          args: bxl --config-file release/darwin_analysis.buckconfig komira//release/darwin_analysis.bxl:check";
const SET_STEP = "      - name: build the macOS set";
const PYTHON_STEP = "      - name: build the macOS Python harness tests";
const REPORT = "(steps.src.outcome == 'failure' && 'step `build every //src library for macOS` failed (its log says why)')";
const SAID_WHEN = "steps.src.outcome == 'failure')";
const SAID_NAME = "|| 'build every //src library for macOS' }}";

fn lineIndex(lines: []const []const u8, want: []const u8) ?usize {
    for (lines, 0..) |l, i| if (std.mem.eql(u8, l, want)) return i;
    return null;
}

/// Null when release-macos.yml builds //release:darwin_src_libs as the cases above say, else the refusal.
pub fn srcStepRefusal(ar: std.mem.Allocator, workflow: []const u8) !?[]const u8 {
    var list = std.ArrayList([]const u8).empty;
    var it = std.mem.splitScalar(u8, workflow, '\n');
    while (it.next()) |line| try list.append(ar, line);
    const lines = list.items;
    var steps: usize = 0;
    var builds: usize = 0;
    for (lines) |l| {
        if (std.mem.eql(u8, l, STEP)) steps += 1;
        if (!std.mem.startsWith(u8, std.mem.trimLeft(u8, l, " "), "#") and std.mem.indexOf(u8, l, "//release:darwin_src_libs") != null and std.mem.indexOf(u8, l, "args:") != null) builds += 1;
    }
    if (steps != 1) return "release-macos.yml does not have the step `build every //src library for macOS` exactly once";
    if (builds != 1) return "release-macos.yml does not build //release:darwin_src_libs in exactly one `args:` line";
    const at = lineIndex(lines, STEP).?;
    if (at + 6 >= lines.len or !std.mem.eql(u8, lines[at + 1], ID)) return "the step `build every //src library for macOS` does not have `id: src` (the report and the log reader name it by that id)";
    if (!std.mem.startsWith(u8, lines[at + 2], BOUND) or (std.fmt.parseInt(u32, std.mem.trim(u8, lines[at + 2][BOUND.len..], " "), 10) catch 0) == 0)
        return "the step `build every //src library for macOS` has no timeout-minutes of its own (a stall would run into the job's bound, and the run would end cancelled, not failed)";
    if (!std.mem.eql(u8, lines[at + 3], USES) or !std.mem.eql(u8, lines[at + 4], WITH)) return "the step `build every //src library for macOS` builds outside the buck2-farm action (a step that ran locally would pass)";
    if (!std.mem.eql(u8, lines[at + 5], ARGS))
        return try std.fmt.allocPrint(ar, "the step `build every //src library for macOS` is `{s}`, not `{s}`", .{ std.mem.trim(u8, lines[at + 5], " "), std.mem.trim(u8, ARGS, " ") });
    if (!std.mem.eql(u8, lines[at + 6], ASSERT)) return "the step `build every //src library for macOS` does not assert the build remote";
    const set_at = lineIndex(lines, SET_STEP) orelse return "release-macos.yml has no step `build the macOS set`";
    const python_at = lineIndex(lines, PYTHON_STEP) orelse return "release-macos.yml has no step `build the macOS Python harness tests`";
    if (at < set_at or at < python_at) return "the step `build every //src library for macOS` is not after the macOS set and the Python harness tests (its failure would skip them)";
    for (lines[at + 7 ..], at + 7..) |l, i| if (std.mem.indexOf(u8, l, "./.github/actions/buck2-farm") != null) {
        const analysis = i + 2 < lines.len and std.mem.eql(u8, lines[i + 1], WITH) and std.mem.eql(u8, lines[i + 2], ANALYSIS_ARGS);
        if (!analysis) return "the step `build every //src library for macOS` is not the last build step (its failure would skip the ones after it; only the analysis of the macOS release set follows it)";
    };
    if (std.mem.indexOf(u8, workflow, " || " ++ REPORT ++ " || ") == null) return "release-macos's report does not name the step `build every //src library for macOS` when it failed";
    var said = false;
    for (lines) |l| if (std.mem.startsWith(u8, l, "        if: failure() && steps.reader.outcome == 'success' && (") and std.mem.endsWith(u8, l, SAID_WHEN)) {
        said = true;
    };
    if (!said) return "release-macos does not read buck2's log when the step `build every //src library for macOS` failed";
    for (lines) |l| if (std.mem.startsWith(u8, l, "          FAILED_STEP: ${{ ") and std.mem.endsWith(u8, l, SAID_NAME)) return null;
    return "release-macos does not tell the log reader the name of the step `build every //src library for macOS` (FAILED_STEP)";
}

fn cat(ar: std.mem.Allocator, parts: []const []const u8) ![]const u8 {
    return std.mem.concat(ar, u8, parts);
}

fn readData(ar: std.mem.Allocator, rel: []const []const u8) ![]const u8 {
    const w = try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK");
    var parts = std.ArrayList([]const u8).empty;
    try parts.append(ar, w);
    try parts.appendSlice(ar, rel);
    return std.fs.cwd().readFileAlloc(ar, try std.fs.path.join(ar, parts.items), 1 << 22);
}

fn replacedOnce(ar: std.mem.Allocator, text: []const u8, from: []const u8, to: []const u8) ![]const u8 {
    if (std.mem.count(u8, text, from) != 1) {
        std.debug.print("the fixture edit expects `{s}` exactly once\n", .{from});
        return error.FixtureEditNotUnique;
    }
    return std.mem.replaceOwned(u8, ar, text, from, to);
}

fn expectRefusal(ar: std.mem.Allocator, workflow: []const u8, want: []const u8) !void {
    const got = (try srcStepRefusal(ar, workflow)) orelse {
        std.debug.print("accepted; want the refusal `{s}`\n", .{want});
        return error.NotRefused;
    };
    try t.expectEqualStrings(want, got);
}

/// The step as the real file holds it, from its name to its assertion.
fn realStep(ar: std.mem.Allocator, workflow: []const u8) ![]const u8 {
    const from = std.mem.indexOf(u8, workflow, STEP ++ "\n").?;
    const to = std.mem.indexOfPos(u8, workflow, from, ASSERT ++ "\n").? + ASSERT.len + 1;
    return try ar.dupe(u8, workflow[from..to]);
}

test "the real release-macos.yml builds every //src library for darwin-arm64 in its last farm step" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const workflow = try readData(ar, &.{ "workflows", "release-macos.yml" });
    if (try srcStepRefusal(ar, workflow)) |r| {
        std.debug.print("{s}\n", .{r});
        return error.Refused;
    }
}

test "each edit of the real step that loses the build of every //src library is refused with its message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const workflow = try readData(ar, &.{ "workflows", "release-macos.yml" });
    const step = try realStep(ar, workflow);

    // the step gone, renamed, or there twice
    try expectRefusal(ar, try replacedOnce(ar, workflow, step, ""), "release-macos.yml does not have the step `build every //src library for macOS` exactly once");
    try expectRefusal(ar, try replacedOnce(ar, workflow, STEP ++ "\n", "      - name: build src\n"), "release-macos.yml does not have the step `build every //src library for macOS` exactly once");
    const twice = try std.mem.concat(ar, u8, &.{ step, step });
    try expectRefusal(ar, try replacedOnce(ar, workflow, step, twice), "release-macos.yml does not have the step `build every //src library for macOS` exactly once");
    // a second line that builds the list
    try expectRefusal(ar, try replacedOnce(ar, workflow, PYTHON_STEP ++ "\n", "      - run: ./buck2 build //release:darwin_src_libs # args: once more\n" ++ PYTHON_STEP ++ "\n"), "release-macos.yml does not build //release:darwin_src_libs in exactly one `args:` line");
    // the id, the bound, the farm action, the assertion
    try expectRefusal(ar, try replacedOnce(ar, workflow, STEP ++ "\n" ++ ID ++ "\n", STEP ++ "\n        id: every_src\n"), "the step `build every //src library for macOS` does not have `id: src` (the report and the log reader name it by that id)");
    const bound_line = std.mem.sliceTo(step[STEP.len + 1 + ID.len + 1 ..], '\n');
    try expectRefusal(ar, try replacedOnce(ar, workflow, try cat(ar, &.{ ID ++ "\n", bound_line, "\n" }), ID ++ "\n"), "the step `build every //src library for macOS` has no timeout-minutes of its own (a stall would run into the job's bound, and the run would end cancelled, not failed)");
    try expectRefusal(ar, try replacedOnce(ar, workflow, try cat(ar, &.{ ID ++ "\n", bound_line, "\n" }), ID ++ "\n" ++ BOUND ++ "0\n"), "the step `build every //src library for macOS` has no timeout-minutes of its own (a stall would run into the job's bound, and the run would end cancelled, not failed)");
    try expectRefusal(ar, try replacedOnce(ar, workflow, try cat(ar, &.{ ID ++ "\n", bound_line, "\n" }), ID ++ "\n" ++ BOUND ++ "an hour\n"), "the step `build every //src library for macOS` has no timeout-minutes of its own (a stall would run into the job's bound, and the run would end cancelled, not failed)");
    try expectRefusal(ar, try replacedOnce(ar, workflow, try cat(ar, &.{ ID ++ "\n", bound_line, "\n" ++ USES ++ "\n" }), try cat(ar, &.{ ID ++ "\n", bound_line, "\n        uses: ./.github/actions/other\n" })), "the step `build every //src library for macOS` builds outside the buck2-farm action (a step that ran locally would pass)");
    try expectRefusal(ar, try replacedOnce(ar, workflow, ARGS ++ "\n" ++ ASSERT ++ "\n", ARGS ++ "\n"), "the step `build every //src library for macOS` does not assert the build remote");
    // the platform, --keep-going, the target, an extra flag
    const shown = std.mem.trim(u8, ARGS, " ");
    const linux = "          args: build --target-platforms komira//tools/build/platforms:linux-x86_64 --keep-going //release:darwin_src_libs";
    try expectRefusal(ar, try replacedOnce(ar, workflow, ARGS, linux), try std.fmt.allocPrint(ar, "the step `build every //src library for macOS` is `{s}`, not `{s}`", .{ std.mem.trim(u8, linux, " "), shown }));
    const no_keep = "          args: build --target-platforms komira//tools/build/platforms:darwin-arm64 //release:darwin_src_libs";
    try expectRefusal(ar, try replacedOnce(ar, workflow, ARGS, no_keep), try std.fmt.allocPrint(ar, "the step `build every //src library for macOS` is `{s}`, not `{s}`", .{ std.mem.trim(u8, no_keep, " "), shown }));
    const other = "          args: build --target-platforms komira//tools/build/platforms:darwin-arm64 --keep-going //release:mopm_darwin_libs";
    try expectRefusal(ar, try replacedOnce(ar, workflow, ARGS, other), "release-macos.yml does not build //release:darwin_src_libs in exactly one `args:` line");
    const flag = ARGS ++ " --no-remote-cache";
    try expectRefusal(ar, try replacedOnce(ar, workflow, ARGS, flag), try std.fmt.allocPrint(ar, "the step `build every //src library for macOS` is `{s}`, not `{s}`", .{ std.mem.trim(u8, flag, " "), shown }));
    // moved before the Python harness tests: a failure would skip them
    const without = try replacedOnce(ar, workflow, step, "");
    const python_from = std.mem.indexOf(u8, without, "      # The Python test harness on macOS arm64").?;
    const moved = try std.mem.concat(ar, u8, &.{ without[0..python_from], step, without[python_from..] });
    try expectRefusal(ar, moved, "the step `build every //src library for macOS` is not after the macOS set and the Python harness tests (its failure would skip them)");
    // a buck2 step after it
    const after = try std.mem.concat(ar, u8, &.{ step, "      - name: one more\n        uses: ./.github/actions/buck2-farm\n" });
    try expectRefusal(ar, try replacedOnce(ar, workflow, step, after), "the step `build every //src library for macOS` is not the last build step (its failure would skip the ones after it; only the analysis of the macOS release set follows it)");
    // the report, the log reader's condition and the step's name
    try expectRefusal(ar, try replacedOnce(ar, workflow, " || " ++ REPORT, ""), "release-macos's report does not name the step `build every //src library for macOS` when it failed");
    try expectRefusal(ar, try replacedOnce(ar, workflow, " || steps.src.outcome == 'failure')", ")"), "release-macos does not read buck2's log when the step `build every //src library for macOS` failed");
    try expectRefusal(ar, try replacedOnce(ar, workflow, SAID_NAME, "|| 'build the macOS set' }}"), "release-macos does not tell the log reader the name of the step `build every //src library for macOS` (FAILED_STEP)");
}
