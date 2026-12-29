//! The commands of the llms tool (main.zig): their flags, the files they
//! read and write, what they print and their exit status.
//!
//!     tool site-text --base URL --head F --head-display NAME
//!                    --catalogue F --catalogue-display NAME
//!                    --root D --tree-display NAME --out-dir D [--page PATH]...
//!         The site's text for machines (site_text.zig) from the catalogue
//!         and the task directories under --root (each subdirectory one,
//!         with the files directly in it; files at the top of --root are not
//!         read): writes llms.txt, llms-full.txt, sitemap.xml, robots.txt,
//!         tasks/<slug>/index.md and each file a page links,
//!         tasks/<slug>/<file>, into --out-dir (made if absent). Each
//!         --page is a page of the site's own for the sitemap, in the order
//!         given. Refused, prints each refusal on its own line and writes
//!         nothing (exit 1).
//!     tool answers-check --questions F --questions-display NAME
//!                        --catalogue F --catalogue-display NAME --out F
//!                        [--round NAME=F]...
//!         The check of the questions and of each round of answers
//!         (answers.zig); each --round is a round's file F shown as NAME,
//!         which ends `<YYYY-MM-DD>.tsv`. Passing, writes the summary to
//!         --out (exit 0); refused, prints each refusal on its own line and
//!         writes nothing (exit 1).
//!
//! A flag is `--name value` or `--name=value`; every flag but --page and
//! --round is required once, and none is empty. Everything goes to stdout.
//! Exit status: 0; 1 refused; 2 on bad usage or a file it cannot read or
//! write.

const std = @import("std");
const site_text = @import("site_text.zig");
const answers = @import("answers.zig");
const Allocator = std.mem.Allocator;

/// What the process does: its exit status and the bytes it prints.
pub const Outcome = struct { code: u8, stdout: []const u8 };

pub const USAGE = "usage: tool site-text --base URL --head F --head-display NAME --catalogue F --catalogue-display NAME --root D --tree-display NAME --out-dir D [--page PATH]...\n" ++
    "       tool answers-check --questions F --questions-display NAME --catalogue F --catalogue-display NAME --out F [--round NAME=F]...\n";

fn oom() noreturn {
    @panic("out of memory");
}

fn fmt(alloc: Allocator, comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(alloc, f, args) catch oom();
}

fn usage(alloc: Allocator, why: []const u8) Outcome {
    return .{ .code = 2, .stdout = fmt(alloc, "llms: {s}\n{s}", .{ why, USAGE }) };
}

/// The flags of a command: the value of each of `names`, and the values of
/// the one repeated flag `many`, in the order given.
fn Flags(comptime n: usize) type {
    return union(enum) { got: struct { values: [n][]const u8, many: []const []const u8 }, refused: Outcome };
}

fn flags(alloc: Allocator, argv: []const []const u8, comptime names: []const []const u8, comptime many: []const u8) Flags(names.len) {
    var values: [names.len][]const u8 = .{""} ** names.len;
    var seen: [names.len]bool = .{false} ** names.len;
    var repeated = std.ArrayList([]const u8).empty;
    var i: usize = 2;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        if (!std.mem.startsWith(u8, a, "--")) return .{ .refused = usage(alloc, fmt(alloc, "{s} is not a flag", .{a})) };
        var name = a[2..];
        var value: []const u8 = undefined;
        if (std.mem.indexOfScalar(u8, name, '=')) |eq| {
            value = name[eq + 1 ..];
            name = name[0..eq];
        } else if (i + 1 < argv.len) {
            i += 1;
            value = argv[i];
        } else {
            return .{ .refused = usage(alloc, fmt(alloc, "{s} needs a value", .{a})) };
        }
        if (value.len == 0) return .{ .refused = usage(alloc, fmt(alloc, "--{s} has an empty value", .{name})) };
        if (std.mem.eql(u8, name, many)) {
            repeated.append(alloc, value) catch oom();
            continue;
        }
        const k: usize = blk: {
            inline for (names, 0..) |nm, k| {
                if (std.mem.eql(u8, name, nm)) break :blk k;
            }
            return .{ .refused = usage(alloc, fmt(alloc, "unknown flag --{s}", .{name})) };
        };
        if (seen[k]) return .{ .refused = usage(alloc, fmt(alloc, "--{s} given twice", .{name})) };
        seen[k] = true;
        values[k] = value;
    }
    inline for (names, 0..) |nm, k| {
        if (!seen[k]) return .{ .refused = usage(alloc, "--" ++ nm ++ " is required") };
    }
    return .{ .got = .{ .values = values, .many = repeated.items } };
}

fn read(alloc: Allocator, dir: std.fs.Dir, path: []const u8) union(enum) { data: []const u8, failed: Outcome } {
    const data = dir.readFileAlloc(alloc, path, std.math.maxInt(usize)) catch |e| {
        return .{ .failed = .{ .code = 2, .stdout = fmt(alloc, "llms: cannot read {s}: {s}\n", .{ path, @errorName(e) }) } };
    };
    return .{ .data = data };
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn fileLess(_: void, a: site_text.File, b: site_text.File) bool {
    return std.mem.lessThan(u8, a.name, b.name);
}

/// The task directories under `root`, in name order, each with the files
/// directly in it, in name order.
fn readTasks(alloc: Allocator, dir: std.fs.Dir, root: []const u8) ![]const site_text.Task {
    var top = try dir.openDir(root, .{ .iterate = true });
    defer top.close();
    var names = std.ArrayList([]const u8).empty;
    var it = top.iterate();
    while (try it.next()) |e| {
        if (e.kind == .directory) try names.append(alloc, try alloc.dupe(u8, e.name));
    }
    std.mem.sort([]const u8, names.items, {}, lessThan);
    var out = std.ArrayList(site_text.Task).empty;
    for (names.items) |name| {
        var sub = try top.openDir(name, .{ .iterate = true });
        defer sub.close();
        var files = std.ArrayList(site_text.File).empty;
        var fit = sub.iterate();
        while (try fit.next()) |e| {
            if (e.kind == .directory) continue;
            try files.append(alloc, .{ .name = try alloc.dupe(u8, e.name), .data = try sub.readFileAlloc(alloc, e.name, std.math.maxInt(usize)) });
        }
        std.mem.sort(site_text.File, files.items, {}, fileLess);
        try out.append(alloc, .{ .name = name, .files = files.items });
    }
    return out.items;
}

fn refused(alloc: Allocator, refusals: []const []const u8) Outcome {
    const text = std.mem.join(alloc, "\n", refusals) catch oom();
    return .{ .code = 1, .stdout = fmt(alloc, "{s}\n", .{text}) };
}

fn siteText(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Outcome {
    const f = switch (flags(alloc, argv, &.{ "base", "head", "head-display", "catalogue", "catalogue-display", "root", "tree-display", "out-dir" }, "page")) {
        .got => |g| g,
        .refused => |o| return o,
    };
    const v = f.values;
    const head = switch (read(alloc, dir, v[1])) {
        .data => |d| d,
        .failed => |o| return o,
    };
    const catalogue = switch (read(alloc, dir, v[3])) {
        .data => |d| d,
        .failed => |o| return o,
    };
    const tasks = readTasks(alloc, dir, v[5]) catch |e| {
        return .{ .code = 2, .stdout = fmt(alloc, "llms: cannot read the task directories of {s}: {s}\n", .{ v[5], @errorName(e) }) };
    };
    const result = site_text.build(alloc, .{
        .base = v[0],
        .pages = f.many,
        .head = head,
        .head_display = v[2],
        .catalogue = catalogue,
        .catalogue_display = v[4],
        .tree_display = v[6],
        .tasks = tasks,
    }) catch oom();
    if (result.refusals.len > 0) return refused(alloc, result.refusals);
    for (result.outputs) |o| {
        const path = fmt(alloc, "{s}/{s}", .{ v[7], o.path });
        writeFile(dir, path, o.data) catch |e| {
            return .{ .code = 2, .stdout = fmt(alloc, "llms: cannot write {s}: {s}\n", .{ path, @errorName(e) }) };
        };
    }
    return .{ .code = 0, .stdout = "" };
}

fn writeFile(dir: std.fs.Dir, path: []const u8, data: []const u8) !void {
    if (std.fs.path.dirname(path)) |parent| try dir.makePath(parent);
    try dir.writeFile(.{ .sub_path = path, .data = data });
}

fn answersCheck(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Outcome {
    const f = switch (flags(alloc, argv, &.{ "questions", "questions-display", "catalogue", "catalogue-display", "out" }, "round")) {
        .got => |g| g,
        .refused => |o| return o,
    };
    const v = f.values;
    const questions = switch (read(alloc, dir, v[0])) {
        .data => |d| d,
        .failed => |o| return o,
    };
    const catalogue = switch (read(alloc, dir, v[2])) {
        .data => |d| d,
        .failed => |o| return o,
    };
    var rounds = std.ArrayList(answers.Round).empty;
    for (f.many) |r| {
        const eq = std.mem.indexOfScalar(u8, r, '=') orelse return usage(alloc, fmt(alloc, "--round {s} is not NAME=F", .{r}));
        if (eq == 0 or eq + 1 == r.len) return usage(alloc, fmt(alloc, "--round {s} is not NAME=F", .{r}));
        const data = switch (read(alloc, dir, r[eq + 1 ..])) {
            .data => |d| d,
            .failed => |o| return o,
        };
        rounds.append(alloc, .{ .display = r[0..eq], .data = data }) catch oom();
    }
    const result = answers.check(alloc, .{
        .questions = questions,
        .questions_display = v[1],
        .catalogue = catalogue,
        .catalogue_display = v[3],
        .rounds = rounds.items,
    }) catch oom();
    if (result.refusals.len > 0) return refused(alloc, result.refusals);
    writeFile(dir, v[4], result.summary) catch |e| {
        return .{ .code = 2, .stdout = fmt(alloc, "llms: cannot write {s}: {s}\n", .{ v[4], @errorName(e) }) };
    };
    return .{ .code = 0, .stdout = "" };
}

/// Runs the command of `argv` (argv[0] the program, argv[1] the command)
/// with paths relative to `dir`.
pub fn run(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Outcome {
    if (argv.len < 2) return usage(alloc, "no command");
    if (std.mem.eql(u8, argv[1], "site-text")) return siteText(alloc, dir, argv);
    if (std.mem.eql(u8, argv[1], "answers-check")) return answersCheck(alloc, dir, argv);
    return usage(alloc, fmt(alloc, "unknown command {s}", .{argv[1]}));
}
