//! "See it work": the three programs of one task, written as SQL, as pandas
//! and as polars (`python/site/see_it_work/<syntax>/`, each folder holding
//! `example.py` and `expected_output.txt`), and the blocks that show them on
//! the landing page as three tabs. Pure: no I/O.

const std = @import("std");
const sub = @import("subset.zig");
const text = @import("text.zig");
const Allocator = std.mem.Allocator;
const Block = sub.Block;

pub const Syntax = struct { key: []const u8, label: []const u8 };

/// In the order the page shows them.
pub const SYNTAXES = [_]Syntax{
    .{ .key = "sql", .label = "SQL" },
    .{ .key = "pandas", .label = "pandas" },
    .{ .key = "polars", .label = "polars" },
};

pub const INTRO = "Group by a column and sum another, written as SQL, as pandas and as polars. Each tab is a whole program that makes its own input, with what it prints.";

pub const Program = struct { example: []const u8, output: []const u8 };

fn fileNamed(files: []const sub.File, name: []const u8) ?[]const u8 {
    for (files) |f| {
        if (std.mem.eql(u8, f.name, name)) return f.data;
    }
    return null;
}

/// The three programs of the folders `dirs`, in the order of SYNTAXES; null,
/// with a refusal added, when a folder is missing, is not one of the three or
/// lacks a file.
pub fn collect(alloc: Allocator, refusals: *text.Refusals, dirs: []const sub.TaskDir) Allocator.Error!?[SYNTAXES.len]Program {
    var out: [SYNTAXES.len]Program = undefined;
    var ok = true;
    for (dirs) |d| {
        var known = false;
        for (SYNTAXES) |s| {
            if (std.mem.eql(u8, s.key, d.folder)) known = true;
        }
        if (!known) {
            try refusals.add("see-it-work/{s}: not one of sql, pandas, polars", .{d.folder});
            ok = false;
        }
    }
    for (SYNTAXES, &out) |s, *p| {
        var dir: ?sub.TaskDir = null;
        for (dirs) |d| {
            if (std.mem.eql(u8, s.key, d.folder)) dir = d;
        }
        const d = dir orelse {
            try refusals.add("see-it-work/{s}: no such folder, with example.py and expected_output.txt", .{s.key});
            ok = false;
            continue;
        };
        const example = fileNamed(d.files, "example.py");
        const output = fileNamed(d.files, "expected_output.txt");
        if (example == null) try refusals.add("see-it-work/{s}: no example.py", .{s.key});
        if (output == null) try refusals.add("see-it-work/{s}: no expected_output.txt", .{s.key});
        if (example == null or output == null) {
            ok = false;
            continue;
        }
        p.* = .{ .example = try sub.wholeLines(alloc, example.?), .output = try sub.wholeLines(alloc, output.?) };
    }
    if (!ok) return null;
    return out;
}

fn raw(html: []const u8) Block {
    return .{ .raw = .{ .html = html, .md = "" } };
}

/// The program, "Output:" and the output.
pub fn programBlocks(alloc: Allocator, p: Program) Allocator.Error![]const Block {
    const out = try alloc.alloc(Block, 3);
    out[0] = .{ .code = .{ .lang = "python", .body = p.example, .copy = true } };
    const label = try alloc.alloc(sub.Inline, 1);
    label[0] = .{ .text = "Output:" };
    out[1] = .{ .para = label };
    out[2] = .{ .code = .{ .lang = "text", .body = p.output, .copy = false } };
    return out;
}

/// The three tabs: a tab list the browser script shows, and a panel per
/// syntax, each a heading, the program and its output. Without the script all
/// three panels are shown, in order.
pub fn tabBlocks(alloc: Allocator, programs: [SYNTAXES.len]Program) Allocator.Error![]const Block {
    var out: std.ArrayList(Block) = .empty;
    var list = text.Buf.init(alloc);
    try list.put("<div class=\"tabs\" data-tabs>\n<div class=\"tablist\" role=\"tablist\" data-tablist>");
    for (SYNTAXES, 0..) |s, i| {
        try list.print("<button type=\"button\" role=\"tab\" data-tab=\"{s}\" aria-selected=\"{s}\">{s}</button>", .{ s.key, if (i == 0) "true" else "false", s.label });
    }
    try list.put("</div>\n");
    try out.append(alloc, raw(list.text()));
    for (SYNTAXES, programs) |s, p| {
        try out.append(alloc, raw(try std.fmt.allocPrint(alloc, "<section class=\"tab-panel\" data-panel=\"{s}\">\n", .{s.key})));
        const head = try alloc.alloc(sub.Inline, 1);
        head[0] = .{ .text = s.label };
        try out.append(alloc, .{ .heading = .{ .level = 3, .inl = head } });
        try out.appendSlice(alloc, try programBlocks(alloc, p));
        try out.append(alloc, raw("</section>\n"));
    }
    try out.append(alloc, raw("</div>\n"));
    return out.items;
}
