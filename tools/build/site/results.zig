//! The performance results (`results.tsv`, written by
//! //python/bench/site_compare:run) read and checked, and the blocks that show
//! them: the table of the landing page and the performance page. Pure: no I/O.
//!
//! The file is header lines `# <key>: <value>` for each of KEYS, then the
//! row `task<TAB>library<TAB>median_ms<TAB>min_ms<TAB>max_ms<TAB>runs`, then
//! one row per task of TASKS and library of LIBRARIES. A number is shown as it
//! is written. Without a file the page and the landing section say that no run
//! is recorded and show no numbers.

const std = @import("std");
const sub = @import("subset.zig");
const text = @import("text.zig");
const Allocator = std.mem.Allocator;
const Block = sub.Block;
const Inline = sub.Inline;

pub const KEYS = [_][]const u8{ "cpu", "cores", "memory", "os", "python", "komira", "pandas", "polars", "rows", "date" };
pub const LIBRARIES = [_][]const u8{ "komira", "pandas", "polars" };
pub const TASKS = [_]struct { key: []const u8, title: []const u8 }{
    .{ .key = "read_csv", .title = "Read a CSV file" },
    .{ .key = "filter", .title = "Filter rows" },
    .{ .key = "group_by_sum", .title = "Group by a column and sum another" },
    .{ .key = "join", .title = "Join two tables on a key" },
    .{ .key = "write_parquet", .title = "Write a Parquet file" },
};
pub const COLUMNS = "task\tlibrary\tmedian_ms\tmin_ms\tmax_ms\truns";
pub const COMMAND = "./buck2 build //python/bench/site_compare:run --show-output\n";
pub const NO_RUN = "No run is recorded yet, so no numbers are shown.";

pub const Row = struct { median: []const u8, min: []const u8, max: []const u8, runs: []const u8 };

pub const Results = struct {
    /// The header values, in the order of KEYS.
    header: [KEYS.len][]const u8,
    /// `rows[task][library]`.
    rows: [TASKS.len][LIBRARIES.len]Row,

    fn value(self: Results, comptime key: []const u8) []const u8 {
        return self.header[comptime indexOf(KEYS, key).?];
    }
};

fn indexOf(comptime list: anytype, s: []const u8) ?usize {
    inline for (list, 0..) |entry, i| {
        const name = if (@TypeOf(entry) == []const u8) entry else entry.key;
        if (std.mem.eql(u8, name, s)) return i;
    }
    return null;
}

fn allDigits(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        if (!std.ascii.isDigit(c)) return false;
    }
    return true;
}

/// Digits, then optionally a point and digits.
fn isNumber(s: []const u8) bool {
    const dot = std.mem.indexOfScalar(u8, s, '.') orelse return allDigits(s);
    return allDigits(s[0..dot]) and allDigits(s[dot + 1 ..]);
}

fn isDate(s: []const u8) bool {
    if (s.len != 10 or s[4] != '-' or s[7] != '-') return false;
    if (!allDigits(s[0..4]) or !allDigits(s[5..7]) or !allDigits(s[8..10])) return false;
    const month = (s[5] - '0') * 10 + (s[6] - '0');
    const day = (s[8] - '0') * 10 + (s[9] - '0');
    return month >= 1 and month <= 12 and day >= 1 and day <= 31;
}

/// `a <= b` for two strings that are numbers (isNumber), compared as decimal
/// numbers, not as floats: a number is shown as it was written.
fn atMost(a: []const u8, b: []const u8) bool {
    const a_dot = std.mem.indexOfScalar(u8, a, '.') orelse a.len;
    const b_dot = std.mem.indexOfScalar(u8, b, '.') orelse b.len;
    const a_int = std.mem.trimLeft(u8, a[0..a_dot], "0");
    const b_int = std.mem.trimLeft(u8, b[0..b_dot], "0");
    if (a_int.len != b_int.len) return a_int.len < b_int.len;
    switch (std.mem.order(u8, a_int, b_int)) {
        .lt => return true,
        .gt => return false,
        .eq => {},
    }
    const a_frac = a[@min(a_dot + 1, a.len)..];
    const b_frac = b[@min(b_dot + 1, b.len)..];
    var i: usize = 0;
    while (i < @max(a_frac.len, b_frac.len)) : (i += 1) {
        const x = if (i < a_frac.len) a_frac[i] else '0';
        const y = if (i < b_frac.len) b_frac[i] else '0';
        if (x != y) return x < y;
    }
    return true;
}

/// The results of the file text `data`. A refusal is added to `refusals` and
/// the result is null.
pub fn parse(alloc: Allocator, refusals: *text.Refusals, data: []const u8) Allocator.Error!?Results {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, data, '\n');
    while (it.next()) |l| try lines.append(alloc, l);
    if (lines.items.len > 0 and lines.items[lines.items.len - 1].len == 0) _ = lines.pop();

    var res: Results = undefined;
    var have: [KEYS.len]bool = .{false} ** KEYS.len;
    var failed = false;
    var i: usize = 0;
    while (i < lines.items.len and std.mem.startsWith(u8, lines.items[i], "#")) : (i += 1) {
        const no = i + 1;
        const l = lines.items[i];
        const colon = std.mem.indexOf(u8, l, ": ");
        if (!std.mem.startsWith(u8, l, "# ") or colon == null) {
            try refusals.add("results.tsv:{d}: a header line is '# <key>: <value>'", .{no});
            failed = true;
            continue;
        }
        const key = l[2..colon.?];
        const value = std.mem.trim(u8, l[colon.? + 2 ..], " ");
        const k = indexOf(KEYS, key) orelse {
            try refusals.add("results.tsv:{d}: header key {s} is not one of cpu, cores, memory, os, python, komira, pandas, polars, rows, date", .{ no, key });
            failed = true;
            continue;
        };
        if (have[k]) {
            try refusals.add("results.tsv:{d}: header key {s} is given twice", .{ no, key });
            failed = true;
            continue;
        }
        have[k] = true;
        res.header[k] = value;
        if (value.len == 0) {
            try refusals.add("results.tsv:{d}: header key {s} has no value", .{ no, key });
            failed = true;
        } else if ((std.mem.eql(u8, key, "cores") or std.mem.eql(u8, key, "rows")) and !allDigits(value)) {
            try refusals.add("results.tsv:{d}: {s} {s} is not a whole number", .{ no, key, value });
            failed = true;
        } else if (std.mem.eql(u8, key, "date") and !isDate(value)) {
            try refusals.add("results.tsv:{d}: date {s} is not YYYY-MM-DD", .{ no, value });
            failed = true;
        }
    }
    for (KEYS, have) |key, ok| {
        if (!ok) {
            try refusals.add("results.tsv:{d}: the header has no {s}", .{ i + 1, key });
            failed = true;
        }
    }
    if (i >= lines.items.len) {
        try refusals.add("results.tsv:{d}: no header row task<TAB>library<TAB>median_ms<TAB>min_ms<TAB>max_ms<TAB>runs", .{i + 1});
        return null;
    }
    if (!std.mem.eql(u8, lines.items[i], COLUMNS)) {
        try refusals.add("results.tsv:{d}: the header row is not task<TAB>library<TAB>median_ms<TAB>min_ms<TAB>max_ms<TAB>runs", .{i + 1});
        return null;
    }

    var seen: [TASKS.len][LIBRARIES.len]usize = .{.{0} ** LIBRARIES.len} ** TASKS.len;
    for (lines.items[i + 1 ..], i + 2..) |l, no| {
        var fields: [6][]const u8 = undefined;
        var n: usize = 0;
        var parts = std.mem.splitScalar(u8, l, '\t');
        while (parts.next()) |f| : (n += 1) {
            if (n < fields.len) fields[n] = f;
        }
        if (n != fields.len) {
            try refusals.add("results.tsv:{d}: a row is task, library, median_ms, min_ms, max_ms and runs, separated by tabs", .{no});
            failed = true;
            continue;
        }
        const t = indexOf(TASKS, fields[0]) orelse {
            try refusals.add("results.tsv:{d}: task {s} is not one of read_csv, filter, group_by_sum, join, write_parquet", .{ no, fields[0] });
            failed = true;
            continue;
        };
        const lib = indexOf(LIBRARIES, fields[1]) orelse {
            try refusals.add("results.tsv:{d}: library {s} is not one of komira, pandas, polars", .{ no, fields[1] });
            failed = true;
            continue;
        };
        if (seen[t][lib] != 0) {
            try refusals.add("results.tsv:{d}: {s} {s} is given twice; the first is line {d}", .{ no, fields[0], fields[1], seen[t][lib] });
            failed = true;
            continue;
        }
        seen[t][lib] = no;
        const names = [_][]const u8{ "median_ms", "min_ms", "max_ms" };
        var bad = false;
        for (names, fields[2..5]) |name, v| {
            if (!isNumber(v)) {
                try refusals.add("results.tsv:{d}: {s} {s} is not a number", .{ no, name, v });
                bad = true;
            }
        }
        if (!allDigits(fields[5]) or std.mem.eql(u8, fields[5], "0")) {
            try refusals.add("results.tsv:{d}: runs {s} is not a whole number above 0", .{ no, fields[5] });
            bad = true;
        }
        if (!bad and !(atMost(fields[3], fields[2]) and atMost(fields[2], fields[4]))) {
            try refusals.add("results.tsv:{d}: min_ms, median_ms and max_ms of {s} {s} are not in order", .{ no, fields[0], fields[1] });
            bad = true;
        }
        if (bad) {
            failed = true;
            continue;
        }
        res.rows[t][lib] = .{ .median = fields[2], .min = fields[3], .max = fields[4], .runs = fields[5] };
    }
    for (TASKS, 0..) |task, t| {
        for (LIBRARIES, 0..) |lib, l| {
            if (seen[t][l] == 0) {
                try refusals.add("results.tsv:{d}: no row for task {s} and library {s}", .{ lines.items.len + 1, task.key, lib });
                failed = true;
            }
        }
    }
    if (failed) return null;
    return res;
}

// ---- the blocks ------------------------------------------------------------

fn cell(alloc: Allocator, s: []const u8) Allocator.Error![]const Inline {
    const out = try alloc.alloc(Inline, 1);
    out[0] = .{ .text = s };
    return out;
}

fn cells(alloc: Allocator, values: []const []const u8) Allocator.Error![]const []const Inline {
    const out = try alloc.alloc([]const Inline, values.len);
    for (values, out) |v, *o| o.* = try cell(alloc, v);
    return out;
}

fn para(alloc: Allocator, s: []const u8) Allocator.Error!Block {
    return .{ .para = try cell(alloc, s) };
}

fn heading(alloc: Allocator, level: u8, s: []const u8) Allocator.Error!Block {
    return .{ .heading = .{ .level = level, .inl = try cell(alloc, s) } };
}

fn link(alloc: Allocator, href: []const u8, label: []const u8) Allocator.Error!Block {
    const out = try alloc.alloc(Inline, 1);
    out[0] = .{ .link = .{ .href = href, .children = try cell(alloc, label) } };
    return .{ .para = out };
}

fn item(alloc: Allocator, s: []const u8) Allocator.Error![]const Block {
    const out = try alloc.alloc(Block, 1);
    out[0] = try para(alloc, s);
    return out;
}

/// The table of one task: a row per library with the median, minimum and
/// maximum of its times.
fn taskTable(alloc: Allocator, r: Results, t: usize) Allocator.Error!Block {
    const rows = try alloc.alloc([]const []const Inline, LIBRARIES.len);
    for (LIBRARIES, rows, 0..) |lib, *row, l| {
        const x = r.rows[t][l];
        row.* = try cells(alloc, &.{ lib, x.median, x.min, x.max, x.runs });
    }
    return .{ .table = .{ .head = try cells(alloc, &.{ "Library", "Median ms", "Min ms", "Max ms", "Runs" }), .rows = rows } };
}

/// The performance page after its method: the machine, a table per task, and
/// the command that makes the numbers again. `r` is null when no run is
/// recorded.
pub fn pageBlocks(alloc: Allocator, r: ?Results) Allocator.Error![]const Block {
    var out: std.ArrayList(Block) = .empty;
    try out.append(alloc, try heading(alloc, 2, "Results"));
    if (r) |x| {
        const items = try alloc.alloc([]const Block, 4);
        items[0] = try item(alloc, try std.fmt.allocPrint(alloc, "Machine: {s}, {s} cores, {s} of memory, {s}", .{ x.value("cpu"), x.value("cores"), x.value("memory"), x.value("os") }));
        items[1] = try item(alloc, try std.fmt.allocPrint(alloc, "Versions: CPython {s}, komira {s}, pandas {s}, polars {s}", .{ x.value("python"), x.value("komira"), x.value("pandas"), x.value("polars") }));
        items[2] = try item(alloc, try std.fmt.allocPrint(alloc, "Input: {s} rows, made by the benchmark", .{x.value("rows")}));
        items[3] = try item(alloc, try std.fmt.allocPrint(alloc, "Date: {s}", .{x.value("date")}));
        try out.append(alloc, .{ .list = .{ .ordered = false, .start = 1, .items = items } });
        for (TASKS, 0..) |task, t| {
            try out.append(alloc, try heading(alloc, 3, task.title));
            try out.append(alloc, try taskTable(alloc, x, t));
        }
    } else try out.append(alloc, try para(alloc, NO_RUN));
    try out.append(alloc, try heading(alloc, 2, "Run it again"));
    try out.append(alloc, .{ .code = .{ .lang = "sh", .body = COMMAND, .copy = true } });
    return out.items;
}

/// The landing page's section: the median of each task and library, or the
/// note that no run is recorded, and the link to the page.
pub fn landingBlocks(alloc: Allocator, r: ?Results) Allocator.Error![]const Block {
    var out: std.ArrayList(Block) = .empty;
    try out.append(alloc, try heading(alloc, 2, "Performance"));
    try out.append(alloc, try para(alloc, "pandas, polars and komira on the same tasks."));
    if (r) |x| {
        try out.append(alloc, try para(alloc, try std.fmt.allocPrint(alloc, "Median milliseconds over {s} rows, run on {s}.", .{ x.value("rows"), x.value("date") })));
        const rows = try alloc.alloc([]const []const Inline, TASKS.len);
        for (TASKS, rows, 0..) |task, *row, t| {
            row.* = try cells(alloc, &.{ task.title, x.rows[t][0].median, x.rows[t][1].median, x.rows[t][2].median });
        }
        try out.append(alloc, .{ .table = .{ .head = try cells(alloc, &.{ "Task", LIBRARIES[0], LIBRARIES[1], LIBRARIES[2] }), .rows = rows } });
    } else try out.append(alloc, try para(alloc, NO_RUN));
    try out.append(alloc, try link(alloc, "/performance/", "The method, every number and how to run it again"));
    return out.items;
}
