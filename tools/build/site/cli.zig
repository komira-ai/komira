//! The command of the site generator (main.zig): its flags, the files it
//! reads and writes, what it prints and its exit status.
//!
//!     generate --catalogue <catalogue.json> --tasks <dir> --see-it-work <dir>
//!              --home <home.md> --install <install.md>
//!              --performance <performance.md> --changelog <CHANGELOG.md>
//!              --reference <dir> --names <names.tsv> --script <site.js>
//!              [--results <results.tsv>]
//!              --base-url <url> --cname <host> --out <dir>
//!
//! Reads the catalogue, each subdirectory of --tasks as a task folder and of
//! --see-it-work as a see-it-work program (its files, not its
//! subdirectories), the Markdown files, every file under --reference (the
//! Sphinx HTML), the names list, the browser script and, when given, the
//! results, and writes the site (site.zig says what it holds) under --out,
//! made if absent. A first word `generate` before the flags is allowed.
//!
//! A flag is `--name value` or `--name=value`; every flag is required but
//! --results, which is absent until a run is committed.
//! Exit status: 0; 1 when the inputs are refused (each reason on its own
//! line of stdout, nothing written); 2 on bad usage or a file it cannot read
//! or write.

const std = @import("std");
const site = @import("site.zig");
const sub = @import("subset.zig");
const Allocator = std.mem.Allocator;

pub const Outcome = struct { code: u8, stdout: []const u8 };

const NAMES = [_][]const u8{ "catalogue", "tasks", "see-it-work", "home", "install", "performance", "changelog", "reference", "names", "script", "results", "base-url", "cname", "out" };

/// The index of each flag in NAMES.
const Flag = enum(usize) { catalogue, tasks, see_it_work, home, install, performance, changelog, reference, names, script, results, base_url, cname, out };

const USAGE = "usage: generate --catalogue F --tasks D --see-it-work D --home F --install F --performance F --changelog F --reference D --names F --script F [--results F] --base-url URL --cname HOST --out D\n";

fn oom() noreturn {
    @panic("out of memory");
}

fn fmt(alloc: Allocator, comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(alloc, f, args) catch oom();
}

fn usage(alloc: Allocator, why: []const u8) Outcome {
    return .{ .code = 2, .stdout = fmt(alloc, "generate: {s}\n" ++ USAGE, .{why}) };
}

const Flags = union(enum) { values: [NAMES.len][]const u8, refused: Outcome };

fn flags(alloc: Allocator, argv: []const []const u8) Flags {
    var values: [NAMES.len][]const u8 = .{""} ** NAMES.len;
    var seen: [NAMES.len]bool = .{false} ** NAMES.len;
    var i: usize = if (argv.len > 1 and std.mem.eql(u8, argv[1], "generate")) 2 else 1;
    while (i < argv.len) : (i += 1) {
        var name = argv[i];
        var value: []const u8 = "";
        if (std.mem.indexOfScalar(u8, name, '=')) |eq| {
            value = name[eq + 1 ..];
            name = name[0..eq];
        } else if (i + 1 < argv.len) {
            i += 1;
            value = argv[i];
        } else return .{ .refused = usage(alloc, fmt(alloc, "{s} needs a value", .{name})) };
        var k: ?usize = null;
        inline for (NAMES, 0..) |n, j| {
            if (std.mem.startsWith(u8, name, "--") and std.mem.eql(u8, name[2..], n)) k = j;
        }
        const at = k orelse return .{ .refused = usage(alloc, fmt(alloc, "unknown flag {s}", .{name})) };
        if (seen[at]) return .{ .refused = usage(alloc, fmt(alloc, "{s} given twice", .{name})) };
        seen[at] = true;
        values[at] = value;
    }
    inline for (NAMES, 0..) |n, j| {
        if (values[j].len == 0 and j != idx(.results)) return .{ .refused = usage(alloc, "--" ++ n ++ " is required") };
    }
    if (!std.mem.startsWith(u8, values[idx(.base_url)], "https://")) return .{ .refused = usage(alloc, "--base-url is an https:// URL") };
    return .{ .values = values };
}

fn lessText(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn readAll(alloc: Allocator, dir: std.fs.Dir, path: []const u8) ![]const u8 {
    return dir.readFileAlloc(alloc, path, std.math.maxInt(usize));
}

/// Each subdirectory of `root`, in name order, with its files in name order.
fn readTasks(alloc: Allocator, dir: std.fs.Dir, root: []const u8) ![]const site.TaskDir {
    var top = try dir.openDir(root, .{ .iterate = true });
    defer top.close();
    var names: std.ArrayList([]const u8) = .empty;
    var it = top.iterate();
    while (try it.next()) |e| {
        if (e.kind == .directory) try names.append(alloc, try alloc.dupe(u8, e.name));
    }
    std.mem.sort([]const u8, names.items, {}, lessText);
    var out: std.ArrayList(site.TaskDir) = .empty;
    for (names.items) |name| {
        var sub_dir = try top.openDir(name, .{ .iterate = true });
        defer sub_dir.close();
        var files: std.ArrayList(sub.File) = .empty;
        var fit = sub_dir.iterate();
        while (try fit.next()) |e| {
            if (e.kind != .file) continue;
            try files.append(alloc, .{ .name = try alloc.dupe(u8, e.name), .data = try readAll(alloc, sub_dir, e.name) });
        }
        try out.append(alloc, .{ .folder = name, .files = files.items });
    }
    return out.items;
}

fn lessFile(_: void, a: site.OutFile, b: site.OutFile) bool {
    return std.mem.lessThan(u8, a.path, b.path);
}

/// Every file under `root`, named relative to it with `/`.
fn readTree(alloc: Allocator, dir: std.fs.Dir, root: []const u8) ![]const site.OutFile {
    var top = try dir.openDir(root, .{ .iterate = true });
    defer top.close();
    var walker = try top.walk(alloc);
    defer walker.deinit();
    var out: std.ArrayList(site.OutFile) = .empty;
    while (try walker.next()) |e| {
        if (e.kind != .file) continue;
        try out.append(alloc, .{ .path = try alloc.dupe(u8, e.path), .data = try readAll(alloc, top, e.path) });
    }
    std.mem.sort(site.OutFile, out.items, {}, lessFile);
    return out.items;
}

fn writeAll(dir: std.fs.Dir, files: []const site.OutFile) !void {
    for (files) |f| {
        if (std.fs.path.dirname(f.path)) |d| try dir.makePath(d);
        try dir.writeFile(.{ .sub_path = f.path, .data = f.data });
    }
}

fn idx(f: Flag) usize {
    return @intFromEnum(f);
}

fn input(alloc: Allocator, dir: std.fs.Dir, v: [NAMES.len][]const u8) !site.Input {
    return .{
        .catalogue = try readAll(alloc, dir, v[idx(.catalogue)]),
        .tasks = try readTasks(alloc, dir, v[idx(.tasks)]),
        .see_it_work = try readTasks(alloc, dir, v[idx(.see_it_work)]),
        .home = try readAll(alloc, dir, v[idx(.home)]),
        .install = try readAll(alloc, dir, v[idx(.install)]),
        .performance = try readAll(alloc, dir, v[idx(.performance)]),
        .results = if (v[idx(.results)].len > 0) try readAll(alloc, dir, v[idx(.results)]) else null,
        .changelog = try readAll(alloc, dir, v[idx(.changelog)]),
        .reference = try readTree(alloc, dir, v[idx(.reference)]),
        .names = try readAll(alloc, dir, v[idx(.names)]),
        .script = try readAll(alloc, dir, v[idx(.script)]),
        .base_url = v[idx(.base_url)],
        .cname = v[idx(.cname)],
    };
}

pub fn run(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Outcome {
    const v = switch (flags(alloc, argv)) {
        .values => |v| v,
        .refused => |o| return o,
    };
    const in = input(alloc, dir, v) catch |e| {
        return .{ .code = 2, .stdout = fmt(alloc, "generate: cannot read the inputs: {s}\n", .{@errorName(e)}) };
    };
    const result = site.build(alloc, in) catch oom();
    if (result.refusals.len > 0) {
        const text = std.mem.join(alloc, "\n", result.refusals) catch oom();
        return .{ .code = 1, .stdout = fmt(alloc, "{s}\n", .{text}) };
    }
    var out = dir.makeOpenPath(v[idx(.out)], .{}) catch |e| {
        return .{ .code = 2, .stdout = fmt(alloc, "generate: cannot write {s}: {s}\n", .{ v[idx(.out)], @errorName(e) }) };
    };
    defer out.close();
    writeAll(out, result.files) catch |e| {
        return .{ .code = 2, .stdout = fmt(alloc, "generate: cannot write {s}: {s}\n", .{ v[idx(.out)], @errorName(e) }) };
    };
    return .{ .code = 0, .stdout = "" };
}
