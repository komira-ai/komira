//! consumer_cell: a repository that uses komira as a git external cell, as
//! tools/build/consumer.buckconfig describes, has no tests cell (a git
//! external cell is a whole repository; tools/build/tests cannot be mounted
//! from it). A komira library with a README must load and analyse there.
//!
//! The snapshot: a scratch tree of the checkout (scratch.zig), committed into
//! a git repository of its own. The consumer: an empty scratch tree whose
//! .buckconfig is tools/build/consumer.buckconfig with komira fetched from
//! the snapshot (file://, its commit) and the buildrules cell at the pin of
//! the root .buckconfig, which src/json's rules load from (lib/consumer.zig);
//! its toolchains cell is a copy of tools/build/cells/toolchains and its
//! platforms tools/build/platforms/default/BUCK. It names no tests cell and
//! no alias of one. Nothing is built: every command is a query or analysis.
//! The consumer's daemon fetches the buildrules cell at its pin from that
//! cell's origin, as the checkout's own daemon and every scenario's do.
//!
//!   - json_closure: `cquery deps(komira//src/json:json)` in the consumer
//!     succeeds and holds the README examples tool
//!     (komira//tools/build/readme_examples:tool), which every library with
//!     a README runs. Catches a target that a library build reaches naming
//!     the tests cell, which fails to load there: the tool's welded unit test
//!     taking its data from that cell, or a visibility list of a package the
//!     build loads naming it.
//!   - json_analysis: `audit providers komira//src/json:json` in the consumer
//!     succeeds.
//!   - tests_label_refused: a second commit of the snapshot whose
//!     tools/build/readme_examples/BUCK holds one more target, naming a target
//!     of the tests cell; the consumer at that commit refuses json with
//!     buck2's `unknown cell alias`, naming that target. The consumer really
//!     has no tests cell, so the rows above can fail.
const std = @import("std");
const lib = @import("lib/lib.zig");

const JSON = "komira//src/json:json";
const TOOL = "komira//tools/build/readme_examples:tool";
const TESTS_LABEL_BUCK = "tools/build/readme_examples/BUCK";
const TESTS_LABEL_TARGET = "komira//tools/build/readme_examples:consumer_cell_tests_label";

/// `git <words>` in `cwd`, with an identity and no hooks or signing of the
/// machine's: its stdout, or the scenario fails (error.Git) naming its stderr.
fn git(c: *lib.Ctx, cwd: []const u8, words: []const []const u8) ![]const u8 {
    var argv = std.ArrayList([]const u8).empty;
    try argv.appendSlice(c.a, &.{
        "git",
        "-c",
        "commit.gpgsign=false",
        "-c",
        "core.hooksPath=/dev/null",
        "-c",
        "gc.auto=0",
        "-c",
        "init.defaultBranch=main",
        "-c",
        "user.email=selftest@example.invalid",
        "-c",
        "user.name=komira-selftest",
    });
    try argv.appendSlice(c.a, words);
    const shown = try std.mem.join(c.a, " ", words);
    const res = std.process.Child.run(.{ .allocator = c.a, .argv = argv.items, .cwd = cwd, .max_output_bytes = 1 << 22 }) catch |e| {
        c.fail("git {s} in {s}: {s}", .{ shown, cwd, @errorName(e) });
        return error.Git;
    };
    if (res.term != .Exited or res.term.Exited != 0) {
        c.fail("git {s} in {s} failed: {s}", .{ shown, cwd, lib.text.tail(res.stderr, 12) });
        return error.Git;
    }
    return res.stdout;
}

/// Commits every file of the snapshot (`-f`: a tracked file that the
/// checkout's .gitignore matches too) but the two scratch.zig adds (its
/// `.buckroot`, and the checkout's `.buckconfig.local`, which a clone has
/// not): the commit's hash.
fn commit(c: *lib.Ctx, snap: []const u8, message: []const u8) ![]const u8 {
    _ = try git(c, snap, &.{ "add", "-A", "-f", "--", ".", ":(exclude).buckroot", ":(exclude).buckconfig.local" });
    _ = try git(c, snap, &.{ "commit", "-q", "--no-verify", "-m", message });
    return std.mem.trim(u8, try git(c, snap, &.{ "rev-parse", "HEAD" }), " \r\n");
}

fn read(c: *lib.Ctx, root: []const u8, rel: []const u8) ![]const u8 {
    const path = try std.fs.path.join(c.a, &.{ root, rel });
    return std.fs.cwd().readFileAlloc(c.a, path, 1 << 22) catch |e| {
        c.fail("cannot read {s}: {s}", .{ path, @errorName(e) });
        return error.Read;
    };
}

fn write(c: *lib.Ctx, root: []const u8, rel: []const u8, bytes: []const u8) !void {
    writeIn(root, rel, bytes) catch |e| {
        c.fail("cannot write {s} in {s}: {s}", .{ rel, root, @errorName(e) });
        return error.Write;
    };
}

fn writeIn(root: []const u8, rel: []const u8, bytes: []const u8) !void {
    var d = try std.fs.openDirAbsolute(root, .{});
    defer d.close();
    if (std.fs.path.dirname(rel)) |p| try d.makePath(p);
    try d.writeFile(.{ .sub_path = rel, .data = bytes });
}

/// The consumer's .buckconfig, fetching komira from the snapshot at `sha`.
fn configure(c: *lib.Ctx, snap: []const u8, consumer: []const u8, sha: []const u8) !void {
    const root_cfg = try read(c, snap, ".buckconfig");
    const buildrules = (try lib.consumer.pin(c.a, root_cfg, "buildrules")) orelse {
        c.fail("the root .buckconfig pins no buildrules cell ([external_cell_buildrules] with git_origin and commit_hash)", .{});
        return error.Config;
    };
    const origin = try std.fmt.allocPrint(c.a, "file://{s}", .{snap});
    var why: []const u8 = "";
    const cfg = (try lib.consumer.config(c.a, try read(c, snap, "tools/build/consumer.buckconfig"), .{ .origin = origin, .commit = sha }, buildrules, &why)) orelse {
        c.fail("{s}", .{why});
        return error.Config;
    };
    try write(c, consumer, ".buckconfig", cfg);
}

/// The consumer's own cells: toolchains (every file of
/// tools/build/cells/toolchains) and platforms, and the checkout's farm
/// configuration when it has one (on CI it is the machine's).
fn populate(c: *lib.Ctx, snap: []const u8, consumer: []const u8) !void {
    const tc = try std.fs.path.join(c.a, &.{ snap, "tools/build/cells/toolchains" });
    var dir = try std.fs.openDirAbsolute(tc, .{ .iterate = true });
    defer dir.close();
    var it = dir.iterate();
    var n: usize = 0;
    while (try it.next()) |e| {
        if (e.kind != .file) {
            c.fail("tools/build/cells/toolchains/{s} is not a file; the consumer copies files only", .{e.name});
            return error.Config;
        }
        try write(c, consumer, try std.fs.path.join(c.a, &.{ "toolchains", e.name }), try read(c, tc, e.name));
        n += 1;
    }
    if (n == 0) {
        c.fail("tools/build/cells/toolchains holds no file", .{});
        return error.Config;
    }
    try write(c, consumer, "platforms/BUCK", try read(c, snap, "tools/build/platforms/default/BUCK"));
    const local_path = try std.fs.path.join(c.a, &.{ c.r.root, ".buckconfig.local" });
    const local = std.fs.cwd().readFileAlloc(c.a, local_path, 1 << 20) catch null;
    if (local) |bytes| try write(c, consumer, ".buckconfig.local", bytes);
}

fn body(c: *lib.Ctx) !void {
    const snap = (c.scratchTree() catch return).root;
    _ = try git(c, snap, &.{ "init", "-q" });
    const sha = try commit(c, snap, "snapshot");
    const consumer = (c.emptyTree() catch return).root;
    try populate(c, snap, consumer);
    try configure(c, snap, consumer, sha);

    const closure = try c.run(&.{ "cquery", "deps(" ++ JSON ++ ")" }, .{ .cwd = consumer });
    if (!closure.ok()) {
        c.fail("json_closure: cquery deps({s}) failed in a consumer with no tests cell (see {s}); its last lines:\n{s}", .{ JSON, closure.log, lib.text.tail(closure.stderr, 16) });
    } else if (!lib.text.contains(closure.stdout, TOOL ++ " (")) {
        c.fail("json_closure: the closure of {s} does not hold {s}, so the README gate was not reached (see {s})", .{ JSON, TOOL, closure.log });
    } else {
        c.pass("json_closure: the closure of {s} loads in a consumer with no tests cell and holds {s}", .{ JSON, TOOL });
    }

    const analysis = try c.run(&.{ "audit", "providers", JSON }, .{ .cwd = consumer });
    if (analysis.ok()) {
        c.pass("json_analysis: {s} analyses in a consumer with no tests cell", .{JSON});
    } else {
        c.fail("json_analysis: {s} does not analyse in a consumer with no tests cell (see {s}); its last lines:\n{s}", .{ JSON, analysis.log, lib.text.tail(analysis.stderr, 16) });
    }

    // One target of the README tool's package naming the tests cell.
    const buck = try read(c, snap, TESTS_LABEL_BUCK);
    try write(c, snap, TESTS_LABEL_BUCK, try std.fmt.allocPrint(c.a, "{s}\nfilegroup(\n    name = \"consumer_cell_tests_label\",\n    srcs = [\"tests//functional/readme_examples/source_first:fixture\"],\n)\n", .{buck}));
    const with_label = try commit(c, snap, "a target naming the tests cell");
    try configure(c, snap, consumer, with_label);
    try c.refusals(&.{.{
        .name = "tests_label_refused",
        .target = JSON,
        .text = "unknown cell alias: `tests`",
        .also = &.{"`" ++ TESTS_LABEL_TARGET ++ "`"},
        .cwd = consumer,
    }});
}

pub fn main() u8 {
    return lib.main(body);
}
