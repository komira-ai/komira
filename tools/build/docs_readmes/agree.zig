//! Whether docblocks and the README examples tool agree on one README: the blocks each finds, by the line of the opening fence
//! and the language, and what became of each. Pure: no I/O.
//!
//! The README examples tool's side (//tools/build/readme_examples) is read here from the README itself, with that tool's own
//! readers: its blocks are the fences of the shared Markdown reader (//tools/build/markdown), the language the first word of
//! the info string, and a block it runs is an example of `examples.extract` (a ```mojo or ```mojo module fence). The build gives
//! this comparison the README gate's marker as an input, which exists only when every example compiled and ran, so each
//! example's result is `passed`; every other block is not run. A fence whose info starts with `output` is not a block of
//! either tool (docblocks reads it as the expected output of the block before it).
//!
//! docblocks' side is its report (report.zig). Its class of a row becomes one of the same three results:
//!
//! | row | result |
//! |---|---|
//! | `ran`, no `diff` | passed |
//! | `ran` with `no_run` (compiled or checked only), `ignored`, `written`, `shown`, `skipped`, `checked`, no `diff` | not run |
//! | any row with a `diff`, and `hang`, `output-too-big`, `signal`, `oom`, `refused` | failed |
//!
//! A page docblocks refuses (a `fence-*` or `hidden-*` fault, or a fault of docs.toml) has no rows: each refusal is a
//! disagreement, as the README examples tool ran that page. A README the README examples tool refuses is one too.
//!
//! The two agree when the blocks are the same lines with the same language and each has the same result. Otherwise each line
//! that differs is a disagreement, `<page>:<line>: ...`. The allow list waives the disagreements of a line, with a reason; an
//! entry of the list that waives nothing is itself a disagreement, so the list holds only what still differs.

const std = @import("std");
const md = @import("markdown");
const examples = @import("examples");
const report = @import("report.zig");
const Allocator = std.mem.Allocator;

pub const Result = enum {
    passed,
    failed,
    not_run,
};

/// A block as one of the two tools sees it.
pub const Block = struct {
    line: usize,
    lang: []const u8,
    result: Result,
    /// docblocks' class of the row (`ran`, `shown`, ...); empty for the README examples tool.
    class: []const u8 = "",
    /// The first line of docblocks' `diff` of a failed row; empty otherwise.
    why: []const u8 = "",
};

/// One line the allow list waives, and why.
pub const Allow = struct { line: usize, reason: []const u8 };

pub const Verdict = struct {
    /// Each disagreement no entry of the allow list waives, one line each, in line order.
    disagreements: []const []const u8,
    /// Each line the allow list waived, `<page>:<line>: allowed: <reason>`, in line order.
    waived: []const []const u8,
    /// The blocks the two tools found (the README examples tool's count).
    blocks: usize,
    /// The blocks both ran.
    run_by_both: usize,
};

/// The first word of a fence's info string: its language, or "" when it has none.
pub fn firstWord(info: []const u8) []const u8 {
    var end: usize = 0;
    while (end < info.len and info[end] != ' ' and info[end] != '\t') end += 1;
    return info[0..end];
}

/// The result of a row of docblocks' report.
pub fn resultOf(row: report.Row) Result {
    if (row.diff != null) return .failed;
    const not_run = [_][]const u8{ "ignored", "written", "shown", "skipped", "checked" };
    if (std.mem.eql(u8, row.class, "ran")) return if (row.no_run) .not_run else .passed;
    for (not_run) |c| {
        if (std.mem.eql(u8, row.class, c)) return .not_run;
    }
    return .failed;
}

/// The README examples tool's side: the blocks of `text`, or its refusals of the README (`<page>:<line>: ...`, one per line).
pub const Side = union(enum) { blocks: []const Block, refused: []const u8 };

pub fn readmeExamples(alloc: Allocator, text: []const u8, page: []const u8) Allocator.Error!Side {
    const ex = switch (try examples.extract(alloc, text, page, false)) {
        .examples => |xs| xs,
        .refused => |r| return .{ .refused = r },
    };
    const lines = try md.splitLines(alloc, text);
    var out = std.ArrayList(Block).empty;
    for (try md.fences(alloc, lines)) |f| {
        const lang = firstWord(f.info);
        if (std.mem.eql(u8, lang, "output")) continue;
        const line = f.open_line + 1;
        var run = false;
        for (ex) |e| {
            if (e.line == line) run = true;
        }
        try out.append(alloc, .{ .line = line, .lang = lang, .result = if (run) .passed else .not_run });
    }
    return .{ .blocks = try out.toOwnedSlice(alloc) };
}

/// docblocks' side: the rows of its report, each with its result.
pub fn docblocks(alloc: Allocator, rep: report.Report) Allocator.Error![]const Block {
    const out = try alloc.alloc(Block, rep.rows.len);
    for (rep.rows, out) |row, *b| {
        const diff = row.diff orelse "";
        const nl = std.mem.indexOfScalar(u8, diff, '\n') orelse diff.len;
        b.* = .{ .line = row.line, .lang = row.lang, .result = resultOf(row), .class = row.class, .why = diff[0..nl] };
    }
    return out;
}

/// What a result says in a disagreement: the README examples tool's (`class` empty) or docblocks'.
fn said(alloc: Allocator, b: Block) Allocator.Error![]const u8 {
    return switch (b.result) {
        .passed => "ran it and it passed",
        .not_run => if (b.class.len == 0) "does not run it" else try std.fmt.allocPrint(alloc, "does not run it ({s})", .{b.class}),
        .failed => if (b.why.len == 0)
            try std.fmt.allocPrint(alloc, "ran it and it failed ({s})", .{b.class})
        else
            try std.fmt.allocPrint(alloc, "ran it and it failed ({s}): {s}", .{ b.class, b.why }),
    };
}

/// A disagreement at `line` (0: one no entry of the allow list can waive).
const Found = struct { line: usize, text: []const u8 };

fn byLine(_: void, a: Found, b: Found) bool {
    return a.line < b.line;
}

fn find(blocks: []const Block, line: usize) ?Block {
    for (blocks) |b| {
        if (b.line == line) return b;
    }
    return null;
}

/// Compares the two tools on the README `text`, named `page`, whose docblocks report is `rep`, waiving the lines of `allow`.
pub fn compare(alloc: Allocator, page: []const u8, text: []const u8, rep: report.Report, allow: []const Allow) Allocator.Error!Verdict {
    var found = std.ArrayList(Found).empty;
    var blocks: usize = 0;
    var both: usize = 0;
    switch (try readmeExamples(alloc, text, page)) {
        .refused => |r| try found.append(alloc, .{ .line = 0, .text = try std.fmt.allocPrint(alloc, "{s}: the README examples tool refuses the README, and docblocks reads it:\n{s}", .{ page, r }) }),
        .blocks => |ours| {
            blocks = ours.len;
            if (rep.refusals.len > 0) {
                for (rep.refusals) |r| {
                    const line = if (std.mem.eql(u8, r.file, page)) r.line else 0;
                    try found.append(alloc, .{ .line = line, .text = try std.fmt.allocPrint(alloc, "{s}:{d}: docblocks refuses the page ({s}: {s}), and the README examples tool reads it", .{ r.file, r.line, r.code, r.message }) });
                }
            } else {
                const theirs = try docblocks(alloc, rep);
                for (ours) |o| {
                    const t = find(theirs, o.line) orelse {
                        try found.append(alloc, .{ .line = o.line, .text = try std.fmt.allocPrint(alloc, "{s}:{d}: the README examples tool reads a `{s}` block here and docblocks reports none", .{ page, o.line, o.lang }) });
                        continue;
                    };
                    if (!std.mem.eql(u8, o.lang, t.lang)) {
                        try found.append(alloc, .{ .line = o.line, .text = try std.fmt.allocPrint(alloc, "{s}:{d}: the README examples tool reads a `{s}` block here and docblocks a `{s}` block", .{ page, o.line, o.lang, t.lang }) });
                    } else if (o.result != t.result) {
                        try found.append(alloc, .{ .line = o.line, .text = try std.fmt.allocPrint(alloc, "{s}:{d}: the `{s}` block: the README examples tool {s}; docblocks {s}", .{ page, o.line, o.lang, try said(alloc, o), try said(alloc, t) }) });
                    } else if (o.result == .passed) {
                        both += 1;
                    }
                }
                for (theirs) |t| {
                    if (find(ours, t.line) != null) continue;
                    try found.append(alloc, .{ .line = t.line, .text = try std.fmt.allocPrint(alloc, "{s}:{d}: docblocks reports a `{s}` block here ({s}) and the README examples tool reads none", .{ page, t.line, t.lang, t.class }) });
                }
            }
        },
    }
    var kept = std.ArrayList(Found).empty;
    var waived = std.ArrayList(Found).empty;
    for (found.items) |f| {
        const entry = for (allow) |a| {
            if (f.line != 0 and a.line == f.line) break a;
        } else null;
        if (entry) |a| {
            var seen = false;
            for (waived.items) |w| {
                if (w.line == a.line) seen = true;
            }
            if (!seen) try waived.append(alloc, .{ .line = a.line, .text = try std.fmt.allocPrint(alloc, "{s}:{d}: allowed: {s}", .{ page, a.line, a.reason }) });
        } else try kept.append(alloc, f);
    }
    for (allow) |a| {
        var used = false;
        for (found.items) |f| {
            if (f.line == a.line) used = true;
        }
        if (!used) try kept.append(alloc, .{ .line = a.line, .text = try std.fmt.allocPrint(alloc, "{s}:{d}: the allow list waives this line, and nothing here disagrees: delete its entry", .{ page, a.line }) });
    }
    std.mem.sort(Found, kept.items, {}, byLine);
    std.mem.sort(Found, waived.items, {}, byLine);
    return .{
        .disagreements = try texts(alloc, kept.items),
        .waived = try texts(alloc, waived.items),
        .blocks = blocks,
        .run_by_both = both,
    };
}

fn texts(alloc: Allocator, fs: []const Found) Allocator.Error![]const []const u8 {
    const out = try alloc.alloc([]const u8, fs.len);
    for (fs, out) |f, *o| o.* = f.text;
    return out;
}
