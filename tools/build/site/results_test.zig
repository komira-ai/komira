//! The results file (`results.tsv`): what it must hold and the message of
//! each refusal, naming the line.

const std = @import("std");
const results = @import("results.zig");
const text = @import("text.zig");
const fixture = @import("fixture.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

/// Refuses `data` with exactly the messages `want`.
fn expectRefused(a: std.mem.Allocator, data: []const u8, want: []const []const u8) !void {
    var refusals = text.Refusals{ .alloc = a };
    const got = try results.parse(a, &refusals, data);
    var same = got == null and refusals.list.items.len == want.len;
    if (same) {
        for (want, refusals.list.items) |w, g| same = same and std.mem.eql(u8, w, g);
    }
    if (same) return;
    for (refusals.list.items) |m| std.debug.print("refused: {s}\n", .{m});
    for (want) |m| std.debug.print("wanted:  {s}\n", .{m});
    return error.TestUnexpectedRefusals;
}

fn replaced(a: std.mem.Allocator, from: []const u8, to: []const u8) ![]const u8 {
    return std.mem.replaceOwned(u8, a, fixture.RESULTS, from, to);
}

test "a complete file is read: the header values and a row per task and library, numbers as written" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var refusals = text.Refusals{ .alloc = a };
    const r = (try results.parse(a, &refusals, fixture.RESULTS)).?;
    try t.expectEqual(@as(usize, 0), refusals.list.items.len);
    try t.expectEqualStrings("Test CPU", r.header[0]);
    try t.expectEqualStrings("2026-11-29", r.header[9]);
    try t.expectEqualStrings("3.5", r.rows[4][1].median);
    try t.expectEqualStrings("3.0", r.rows[4][2].max);
    try t.expectEqualStrings("5", r.rows[0][0].runs);
}

test "the header lines are refused: not a key line, an unknown key, a key twice, no value, a count or a date that is malformed" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectRefused(a, try replaced(a, "# cpu: Test CPU\n", "#cpu: Test CPU\n"), &.{ "results.tsv:1: a header line is '# <key>: <value>'", "results.tsv:11: the header has no cpu" });
    try expectRefused(a, try replaced(a, "# cpu: Test CPU\n", "# cpu Test CPU\n"), &.{ "results.tsv:1: a header line is '# <key>: <value>'", "results.tsv:11: the header has no cpu" });
    try expectRefused(a, try replaced(a, "# cores: 8\n", "# cores: 8\n# gpu: none\n"), &.{"results.tsv:3: header key gpu is not one of cpu, cores, memory, os, python, komira, pandas, polars, rows, date"});
    try expectRefused(a, try replaced(a, "# cores: 8\n", "# cores: 8\n# cores: 8\n"), &.{"results.tsv:3: header key cores is given twice"});
    try expectRefused(a, try replaced(a, "# os: Linux 6.1\n", "# os: \n"), &.{"results.tsv:4: header key os has no value"});
    try expectRefused(a, try replaced(a, "# cores: 8\n", "# cores: eight\n"), &.{"results.tsv:2: cores eight is not a whole number"});
    try expectRefused(a, try replaced(a, "# rows: 1000000\n", "# rows: 1e6\n"), &.{"results.tsv:9: rows 1e6 is not a whole number"});
    const dates = [_][]const u8{ "29-11-2026", "2026-13-01", "2026-11-00", "2026/11/29", "2026-1x-29" };
    for (dates) |d| {
        try expectRefused(a, try replaced(a, "# date: 2026-11-29\n", try std.fmt.allocPrint(a, "# date: {s}\n", .{d})), &.{try std.fmt.allocPrint(a, "results.tsv:10: date {s} is not YYYY-MM-DD", .{d})});
    }
}

test "a header that lacks a key is refused naming each missing key at the line of the header row" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const keys = [_][]const u8{ "cpu", "cores", "memory", "os", "python", "komira", "pandas", "polars", "rows", "date" };
    for (keys) |k| {
        var out = std.ArrayList(u8).empty;
        var lines = std.mem.splitScalar(u8, fixture.RESULTS, '\n');
        const prefix = try std.fmt.allocPrint(a, "# {s}:", .{k});
        while (lines.next()) |l| {
            if (std.mem.startsWith(u8, l, prefix)) continue;
            try out.appendSlice(a, l);
            try out.append(a, '\n');
        }
        try expectRefused(a, out.items[0 .. out.items.len - 1], &.{try std.fmt.allocPrint(a, "results.tsv:10: the header has no {s}", .{k})});
    }
    try expectRefused(a, "", &.{
        "results.tsv:1: the header has no cpu",         "results.tsv:1: the header has no cores",  "results.tsv:1: the header has no memory",
        "results.tsv:1: the header has no os",          "results.tsv:1: the header has no python", "results.tsv:1: the header has no komira",
        "results.tsv:1: the header has no pandas",      "results.tsv:1: the header has no polars", "results.tsv:1: the header has no rows",
        "results.tsv:1: the header has no date",        "results.tsv:1: no header row task<TAB>library<TAB>median_ms<TAB>min_ms<TAB>max_ms<TAB>runs",
    });
}

test "the header row must be the one the benchmark writes" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectRefused(a, try replaced(a, "task\tlibrary\tmedian_ms\tmin_ms\tmax_ms\truns", "task\tlibrary\tmedian\tmin\tmax\truns"), &.{"results.tsv:11: the header row is not task<TAB>library<TAB>median_ms<TAB>min_ms<TAB>max_ms<TAB>runs"});
    try expectRefused(a, fixture.RESULTS_HEADER, &.{"results.tsv:11: no header row task<TAB>library<TAB>median_ms<TAB>min_ms<TAB>max_ms<TAB>runs"});
}

test "a row is refused when it is short, names an unknown task or library, repeats one, or holds a bad number" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectRefused(a, try replaced(a, "read_csv\tkomira\t1.5\t1.0\t2.0\t5\n", "read_csv\tkomira\t1.5\t1.0\t2.0\n"), &.{
        "results.tsv:12: a row is task, library, median_ms, min_ms, max_ms and runs, separated by tabs",
        "results.tsv:27: no row for task read_csv and library komira",
    });
    try expectRefused(a, try replaced(a, "read_csv\tkomira\t1.5\t1.0\t2.0\t5\n", "read_csv\tkomira\t1.5\t1.0\t2.0\t5\t6\n"), &.{
        "results.tsv:12: a row is task, library, median_ms, min_ms, max_ms and runs, separated by tabs",
        "results.tsv:27: no row for task read_csv and library komira",
    });
    try expectRefused(a, try replaced(a, "filter\tkomira", "sort\tkomira"), &.{
        "results.tsv:15: task sort is not one of read_csv, filter, group_by_sum, join, write_parquet",
        "results.tsv:27: no row for task filter and library komira",
    });
    try expectRefused(a, try replaced(a, "join\tpandas", "join\tduckdb"), &.{
        "results.tsv:22: library duckdb is not one of komira, pandas, polars",
        "results.tsv:27: no row for task join and library pandas",
    });
    try expectRefused(a, try replaced(a, "read_csv\tpandas\t3.5\t3.0\t4.0\t5", "read_csv\tkomira\t3.5\t3.0\t4.0\t5"), &.{
        "results.tsv:13: read_csv komira is given twice; the first is line 12",
        "results.tsv:27: no row for task read_csv and library pandas",
    });
}

test "a number that is not a number, a run count that is not above zero, and times out of order are refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bad = [_][]const u8{ "fast", "-1", "1e3", "1.", ".5", "", "inf", "nan", "1,5" };
    for (bad) |b| {
        try expectRefused(a, try replaced(a, "read_csv\tkomira\t1.5\t1.0\t2.0\t5\n", try std.fmt.allocPrint(a, "read_csv\tkomira\t{s}\t1.0\t2.0\t5\n", .{b})), &.{
            try std.fmt.allocPrint(a, "results.tsv:12: median_ms {s} is not a number", .{b}),
        });
        try expectRefused(a, try replaced(a, "read_csv\tkomira\t1.5\t1.0\t2.0\t5\n", try std.fmt.allocPrint(a, "read_csv\tkomira\t1.5\t{s}\t2.0\t5\n", .{b})), &.{
            try std.fmt.allocPrint(a, "results.tsv:12: min_ms {s} is not a number", .{b}),
        });
        try expectRefused(a, try replaced(a, "read_csv\tkomira\t1.5\t1.0\t2.0\t5\n", try std.fmt.allocPrint(a, "read_csv\tkomira\t1.5\t1.0\t{s}\t5\n", .{b})), &.{
            try std.fmt.allocPrint(a, "results.tsv:12: max_ms {s} is not a number", .{b}),
        });
    }
    const runs = [_][]const u8{ "0", "five", "-2", "", "2.5" };
    for (runs) |n| {
        try expectRefused(a, try replaced(a, "read_csv\tkomira\t1.5\t1.0\t2.0\t5\n", try std.fmt.allocPrint(a, "read_csv\tkomira\t1.5\t1.0\t2.0\t{s}\n", .{n})), &.{
            try std.fmt.allocPrint(a, "results.tsv:12: runs {s} is not a whole number above 0", .{n}),
        });
    }
    try expectRefused(a, try replaced(a, "read_csv\tkomira\t1.5\t1.0\t2.0\t5\n", "read_csv\tkomira\t1.5\t1.6\t2.0\t5\n"), &.{"results.tsv:12: min_ms, median_ms and max_ms of read_csv komira are not in order"});
    try expectRefused(a, try replaced(a, "read_csv\tkomira\t1.5\t1.0\t2.0\t5\n", "read_csv\tkomira\t2.5\t1.0\t2.0\t5\n"), &.{"results.tsv:12: min_ms, median_ms and max_ms of read_csv komira are not in order"});
}

test "a file with no row of a task and library is refused naming each, and a final line without a line feed is read" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const header_and_columns = fixture.RESULTS_HEADER ++ fixture.RESULTS_COLUMNS;
    try expectRefused(a, header_and_columns, &.{
        "results.tsv:12: no row for task read_csv and library komira",  "results.tsv:12: no row for task read_csv and library pandas",
        "results.tsv:12: no row for task read_csv and library polars",  "results.tsv:12: no row for task filter and library komira",
        "results.tsv:12: no row for task filter and library pandas",    "results.tsv:12: no row for task filter and library polars",
        "results.tsv:12: no row for task group_by_sum and library komira", "results.tsv:12: no row for task group_by_sum and library pandas",
        "results.tsv:12: no row for task group_by_sum and library polars", "results.tsv:12: no row for task join and library komira",
        "results.tsv:12: no row for task join and library pandas",      "results.tsv:12: no row for task join and library polars",
        "results.tsv:12: no row for task write_parquet and library komira", "results.tsv:12: no row for task write_parquet and library pandas",
        "results.tsv:12: no row for task write_parquet and library polars",
    });
    var refusals = text.Refusals{ .alloc = a };
    const r = try results.parse(a, &refusals, fixture.RESULTS[0 .. fixture.RESULTS.len - 1]);
    try t.expect(r != null);
    try expectRefused(a, try replaced(a, "write_parquet\tpolars\t2.5\t2.0\t3.0\t5\n", "\n"), &.{
        "results.tsv:26: a row is task, library, median_ms, min_ms, max_ms and runs, separated by tabs",
        "results.tsv:27: no row for task write_parquet and library polars",
    });
}

test "a refused results file refuses the whole build and writes no file" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var in = fixture.input();
    in.results = try replaced(a, "# date: 2026-11-29\n", "# date: yesterday\n");
    const r = try @import("site.zig").build(a, in);
    try t.expectEqual(@as(usize, 0), r.files.len);
    try t.expectEqual(@as(usize, 1), r.refusals.len);
    try t.expectEqualStrings("results.tsv:10: date yesterday is not YYYY-MM-DD", r.refusals[0]);
}

test "times are compared as decimal numbers: whole parts of different length, equal times, and fractions of different length" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const row = "read_csv\tkomira\t1.5\t1.0\t2.0\t5\n";
    const accepted = [_][]const u8{ "10.25\t9.5\t100", "3\t1\t5", "2\t2\t2", "1.50\t1.5\t1.500", "7\t007\t7.1", "5.25\t5.2\t5.3" };
    for (accepted) |times| {
        var refusals = text.Refusals{ .alloc = a };
        const data = try replaced(a, row, try std.fmt.allocPrint(a, "read_csv\tkomira\t{s}\t5\n", .{times}));
        try t.expect((try results.parse(a, &refusals, data)) != null);
    }
    const refused = [_][]const u8{ "9.5\t10.0\t20", "2.0\t3.0\t4.0", "9\t10\t11", "1.5\t1.0\t1.45", "1.5\t1.05\t1.4", "1\t1\t0.9" };
    for (refused) |times| {
        var parts = std.mem.splitScalar(u8, times, '\t');
        const median = parts.next().?;
        const min = parts.next().?;
        const max = parts.next().?;
        try expectRefused(a, try replaced(a, row, try std.fmt.allocPrint(a, "read_csv\tkomira\t{s}\t{s}\t{s}\t5\n", .{ median, min, max })), &.{
            "results.tsv:12: min_ms, median_ms and max_ms of read_csv komira are not in order",
        });
    }
}
