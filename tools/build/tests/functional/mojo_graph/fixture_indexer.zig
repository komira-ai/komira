//! fixture_indexer: an indexer of the graph_index protocol (tools/build/mojo/graph/README.md) for the key
//! tests of this package. The real indexer writes the package and the source's path into every symbol id,
//! so two libraries of different labels never have equal public symbols; this one writes only the names:
//! each line of a source that starts with `def NAME(` and whose NAME does not start with `_` is the symbol
//! `buildrules . fixture . NAME().`, so two libraries with the same public functions have the same
//! public.syms whatever their bodies, labels and paths.
//!
//! usage: fixture_indexer --language L --package P --files-out DIR --syms-out FILE
//!            [--dep-syms FILE]... [--doc-json FILE] -- NAME=PATH...
//!
//! For each NAME=PATH it prints `read PATH`, and writes DIR/NAME.kgfi holding the five bytes `KGFI\x01`. It
//! reads no `--dep-syms` or `--doc-json`. Exit status 0, or 2 with a line on stderr for a command line it
//! cannot read.

const std = @import("std");

fn usage(comptime fmt: []const u8, args: anytype) u8 {
    std.debug.print("fixture_indexer: " ++ fmt ++ "\n", args);
    return 2;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    var files_out: ?[]const u8 = null;
    var syms_out: ?[]const u8 = null;
    var i: usize = 1;
    while (i < argv.len and !std.mem.eql(u8, argv[i], "--")) : (i += 2) {
        if (i + 1 >= argv.len) return usage("{s} has no value", .{argv[i]});
        if (std.mem.eql(u8, argv[i], "--files-out")) files_out = argv[i + 1];
        if (std.mem.eql(u8, argv[i], "--syms-out")) syms_out = argv[i + 1];
    }
    const dir = files_out orelse return usage("no --files-out", .{});
    const syms_path = syms_out orelse return usage("no --syms-out", .{});
    if (i >= argv.len) return usage("no --", .{});
    const stdout = std.fs.File.stdout();
    var names = std.ArrayList([]const u8).empty;
    for (argv[i + 1 ..]) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse return usage("{s} is not NAME=PATH", .{pair});
        const name = pair[0..eq];
        const path = pair[eq + 1 ..];
        try stdout.writeAll(try std.fmt.allocPrint(a, "read {s}\n", .{path}));
        const text = try std.fs.cwd().readFileAlloc(a, path, 1 << 24);
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            if (!std.mem.startsWith(u8, line, "def ")) continue;
            const rest = line[4..];
            const paren = std.mem.indexOfScalar(u8, rest, '(') orelse continue;
            const fn_name = rest[0..paren];
            if (fn_name.len == 0 or fn_name[0] == '_') continue;
            try names.append(a, fn_name);
        }
        const out = try std.fmt.allocPrint(a, "{s}/{s}.kgfi", .{ dir, name });
        if (std.fs.path.dirname(out)) |d| try std.fs.cwd().makePath(d);
        try std.fs.cwd().writeFile(.{ .sub_path = out, .data = "KGFI\x01" });
    }
    std.mem.sort([]const u8, names.items, {}, lessThan);
    var syms = std.ArrayList(u8).empty;
    try syms.appendSlice(a, "public.syms 1\n");
    var last: ?[]const u8 = null;
    for (names.items) |n| {
        if (last != null and std.mem.eql(u8, last.?, n)) continue;
        try syms.appendSlice(a, try std.fmt.allocPrint(a, "buildrules . fixture . {s}().\n", .{n}));
        last = n;
    }
    try std.fs.cwd().writeFile(.{ .sub_path = syms_path, .data = syms.items });
    return 0;
}
