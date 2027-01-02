//! The cases of the macOS loopback set in the workflows that call farm-connect, part of
//! //:farm_connect_cases (action_test.zig imports this file, and reads the steps with its reader).
//!
//! A Mojo library with `access = ["loopback"]` (tools/build/mojo/access.bzl) fails analysis for
//! macOS, naming `[komira_re] darwin_arm64_loopback_properties`, on a farm connection that sets
//! the macOS worker set without that key. farm-connect writes the key from its input
//! `darwin-loopback-properties`, so every workflow step that passes `darwin-properties` passes
//! exactly `darwin-loopback-properties: ${{ vars.FARM_DARWIN_ARM64_LOOPBACK_PROPERTIES }}` too.
//! No step is excepted: the key adds an execution platform for those libraries and changes nothing
//! for a build that reaches none of them. release.yml builds the macOS packages, whose set
//! //release:mopm_darwin_libs holds //src/http_server, a mojo_package with `access = ["loopback"]`:
//! buildrules reads the same pairs as `[buildrules_re] macos_loopback_properties` (.buckconfig), and
//! that package fails analysis for macOS without them too.
//!
//! What the cases catch:
//!  - a step of any workflow (the zig_test's `data`, KOMIRA_TEST_WORK/workflows) that passes the
//!    macOS worker set without the loopback set, or with any other value (the worker set's
//!    variable, an empty value, pairs written in the file), is refused with its file, the line of
//!    its `uses:` and the value it passes, so the macOS builds of pypi.yml and npm.yml as they were
//!    before they passed it are refused;
//!  - the real steps: each real step that passes the macOS worker set, with its loopback line taken
//!    out or its value changed, is refused at its own line; release-macos.yml, pypi.yml, npm.yml and
//!    release.yml each hold such a step, so the case reads the steps it is about;
//!  - the reader: the loopback set of the next step, of a nested key or of `env:` is not the step's,
//!    and a step that passes no macOS worker set (a linux-only connection) needs none.

const std = @import("std");
const t = std.testing;
const at = @import("action_test.zig");

/// The one value a step that passes the macOS worker set gives `darwin-loopback-properties`.
pub const LOOPBACK_VALUE = "${{ vars.FARM_DARWIN_ARM64_LOOPBACK_PROPERTIES }}";

/// The workflows each of which holds a step with the macOS worker set: the case reads them.
const MACOS_WORKFLOWS = [_][]const u8{ "npm.yml", "pypi.yml", "release-macos.yml", "release.yml" };

/// The refusal of the step of `file` whose `uses:` is at `line` and that passes the macOS worker set
/// with `got` (null: no loopback set) as its loopback set.
fn refusal(ar: std.mem.Allocator, file: []const u8, line: usize, got: ?[]const u8) ![]const u8 {
    return std.fmt.allocPrint(ar, "{s}:{d}: the farm-connect step passes darwin-properties with darwin-loopback-properties: {s}; want darwin-loopback-properties: {s}, without which a Mojo library with access = [\"loopback\"] fails analysis for macOS", .{ file, line, got orelse "<none>", LOOPBACK_VALUE });
}

/// The refusals of the steps of the workflow `file` (its text `text`) that pass the macOS worker set
/// without exactly LOOPBACK_VALUE as the loopback set, in the order of the steps.
pub fn refusals(ar: std.mem.Allocator, file: []const u8, text: []const u8) ![]const []const u8 {
    const cs = try at.farmConnectCallers(ar, text);
    var out = std.ArrayList([]const u8).empty;
    for (cs.callers) |c| {
        if (c.darwin == null) continue;
        if (c.darwin_loopback) |v| if (std.mem.eql(u8, v, LOOPBACK_VALUE)) continue;
        try out.append(ar, try refusal(ar, file, c.line, c.darwin_loopback));
    }
    return out.items;
}

fn expectRefusals(ar: std.mem.Allocator, file: []const u8, text: []const u8, want: []const []const u8) !void {
    const got = try refusals(ar, file, text);
    const same = got.len == want.len and for (want, got) |w, g| {
        if (!std.mem.eql(u8, w, g)) break false;
    } else true;
    if (same) return;
    for (want) |w| std.debug.print("want: {s}\n", .{w});
    for (got) |g| std.debug.print("got:  {s}\n", .{g});
    return error.WrongRefusals;
}

fn work(ar: std.mem.Allocator) ![]const u8 {
    return std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK");
}

fn readWorkflow(ar: std.mem.Allocator, name: []const u8) ![]const u8 {
    return std.fs.cwd().readFileAlloc(ar, try std.fs.path.join(ar, &.{ try work(ar), "workflows", name }), 1 << 22);
}

/// The 1-based line `n` of `text` replaced by `new` (a whole line without its line break), or
/// taken out when `new` is null.
fn withLine(ar: std.mem.Allocator, text: []const u8, n: usize, new: ?[]const u8) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    var i: usize = 0;
    var first = true;
    while (it.next()) |l| {
        i += 1;
        const line = if (i == n) (new orelse continue) else l;
        if (!first) try out.append(ar, '\n');
        first = false;
        try out.appendSlice(ar, line);
    }
    return out.items;
}

/// A workflow of one job whose steps are `steps` (lines under `steps:`).
fn workflow(ar: std.mem.Allocator, steps: []const u8) ![]const u8 {
    return std.fmt.allocPrint(ar, "name: new\non:\n  push:\n    branches: [main]\njobs:\n  build:\n    runs-on: ubuntu-24.04\n    steps:\n{s}", .{steps});
}

const USES = "      - uses: ./.github/actions/farm-connect\n        with:\n";
const LINUX = "          farm-properties: ${{ vars.FARM_LINUX_X86_64_PROPERTIES }}\n";
const DARWIN = "          darwin-properties: ${{ vars.FARM_DARWIN_ARM64_PROPERTIES }}\n          darwin-macos-hosts: ${{ vars.FARM_DARWIN_MACOS_HOSTS }}\n";
const LOOPBACK = "          darwin-loopback-properties: " ++ LOOPBACK_VALUE ++ "\n";
const TLS = "          tls: ${{ vars.FARM_TLS || 'false' }}\n";
/// The line of the first step's `uses:` in `workflow`'s text.
const FIRST = 9;

test "every workflow step that passes the macOS worker set passes the loopback set from its variable" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    var dir = try std.fs.cwd().openDir(try std.fs.path.join(ar, &.{ try work(ar), "workflows" }), .{ .iterate = true });
    defer dir.close();
    var files: usize = 0;
    var wrong: usize = 0;
    var di = dir.iterate();
    while (try di.next()) |e| {
        if (!std.mem.endsWith(u8, e.name, ".yml")) continue;
        files += 1;
        for (try refusals(ar, e.name, try dir.readFileAlloc(ar, e.name, 1 << 22))) |r| {
            std.debug.print("{s}\n", .{r});
            wrong += 1;
        }
    }
    try t.expect(files > 0);
    try t.expectEqual(@as(usize, 0), wrong);
    // the workflows that build for macOS each hold a step with the macOS worker set
    for (MACOS_WORKFLOWS) |name| {
        var macos: usize = 0;
        for ((try at.farmConnectCallers(ar, try readWorkflow(ar, name))).callers) |c| {
            if (c.darwin != null) macos += 1;
        }
        if (macos == 0) std.debug.print("{s}: no farm-connect step passes darwin-properties\n", .{name});
        try t.expect(macos > 0);
    }
}

test "each real step with the macOS worker set is refused at its line without its loopback set, or with another value" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    for (MACOS_WORKFLOWS) |name| {
        const text = try readWorkflow(ar, name);
        for ((try at.farmConnectCallers(ar, text)).callers) |c| {
            if (c.darwin == null or c.darwin_loopback_line == 0) continue;
            try expectRefusals(ar, name, try withLine(ar, text, c.darwin_loopback_line, null), &.{try refusal(ar, name, c.line, null)});
            const other = "          darwin-loopback-properties: ${{ vars.FARM_DARWIN_ARM64_PROPERTIES }}";
            try expectRefusals(ar, name, try withLine(ar, text, c.darwin_loopback_line, other), &.{try refusal(ar, name, c.line, "${{ vars.FARM_DARWIN_ARM64_PROPERTIES }}")});
        }
    }
}

test "a step with the macOS worker set and the loopback set passes; without it, or with another value, it is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try expectRefusals(ar, "new.yml", try workflow(ar, USES ++ LINUX ++ DARWIN ++ LOOPBACK ++ TLS), &.{});
    // the loopback set before the macOS worker set is the same step's
    try expectRefusals(ar, "new.yml", try workflow(ar, USES ++ LOOPBACK ++ LINUX ++ DARWIN ++ TLS), &.{});
    try expectRefusals(ar, "new.yml", try workflow(ar, USES ++ LINUX ++ DARWIN ++ TLS), &.{try refusal(ar, "new.yml", FIRST, null)});
    for ([_][]const u8{
        "${{ vars.FARM_DARWIN_ARM64_PROPERTIES }}",
        "${{ vars.FARM_DARWIN_ARM64_LOOPBACK_PROPERTIES || '' }}",
        "${{ secrets.FARM_DARWIN_ARM64_LOOPBACK_PROPERTIES }}",
        "''",
        "net=loopback",
    }) |other| {
        const line = try std.fmt.allocPrint(ar, "          darwin-loopback-properties: {s}\n", .{other});
        try expectRefusals(ar, "new.yml", try workflow(ar, try std.mem.concat(ar, u8, &.{ USES, LINUX, DARWIN, line, TLS })), &.{try refusal(ar, "new.yml", FIRST, other)});
    }
}

test "a step with no macOS worker set needs no loopback set, and one of several steps without it is the one refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    // a linux-only connection, and one whose macOS worker set is nested or under env: (no input of the step)
    try expectRefusals(ar, "new.yml", try workflow(ar, USES ++ LINUX ++ TLS), &.{});
    try expectRefusals(ar, "new.yml", try workflow(ar, USES ++ LINUX ++ "          other:\n            darwin-properties: ${{ vars.FARM_DARWIN_ARM64_PROPERTIES }}\n" ++ TLS ++ "        env:\n" ++ DARWIN), &.{});
    // two steps with the macOS worker set: the second lacks the loopback set
    const two = USES ++ LINUX ++ DARWIN ++ LOOPBACK ++ TLS ++ USES ++ LINUX ++ DARWIN ++ TLS;
    try expectRefusals(ar, "new.yml", try workflow(ar, two), &.{try refusal(ar, "new.yml", FIRST + 7, null)});
}

test "reader: a loopback set nested in another key, under env: or of the next step is not the step's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try expectRefusals(ar, "new.yml", try workflow(ar, USES ++ LINUX ++ DARWIN ++ "          other:\n  " ++ LOOPBACK ++ TLS), &.{try refusal(ar, "new.yml", FIRST, null)});
    try expectRefusals(ar, "new.yml", try workflow(ar, USES ++ LINUX ++ DARWIN ++ TLS ++ "        env:\n" ++ LOOPBACK), &.{try refusal(ar, "new.yml", FIRST, null)});
    const next = USES ++ LINUX ++ DARWIN ++ TLS ++ "      - uses: ./.github/actions/other\n        with:\n" ++ LOOPBACK;
    try expectRefusals(ar, "new.yml", try workflow(ar, next), &.{try refusal(ar, "new.yml", FIRST, null)});
    // the reader records the line of the step's loopback set
    const cs = try at.farmConnectCallers(ar, try workflow(ar, USES ++ LINUX ++ DARWIN ++ LOOPBACK ++ TLS));
    try t.expectEqual(@as(usize, 1), cs.callers.len);
    try t.expectEqual(@as(usize, FIRST + 5), cs.callers[0].darwin_loopback_line);
    try t.expectEqualStrings(LOOPBACK_VALUE, cs.callers[0].darwin_loopback.?);
}
