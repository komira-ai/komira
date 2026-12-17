//! Reading docblocks' report: the rows and refusals the comparison needs, any other key ignored, and anything that is not a
//! report refused.

const std = @import("std");
const report = @import("report.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

test "a report's rows and refusals are read with their keys, and the counts and other keys are ignored" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\{"page":"src/x/README.md","counts":{"blocks":3,"failed":1},"rows":[{"line":5,"lang":"mojo","class":"ran","exit":0},
        \\{"line":12,"lang":"mojo","class":"ran","exit":1,"diff":"exit 1, expected 0\nstderr:\nboom"},
        \\{"line":20,"lang":"mojo","class":"ran","no_run":true,"exit":0},{"line":30,"lang":"sh","class":"skipped","reason":"not run here"}],
        \\"refusals":[],"later":{"key":1}}
    ;
    const r = try report.parse(a, text);
    try t.expectEqualStrings("src/x/README.md", r.page);
    try t.expectEqual(@as(usize, 4), r.rows.len);
    try t.expectEqual(@as(usize, 5), r.rows[0].line);
    try t.expectEqualStrings("ran", r.rows[0].class);
    try t.expect(r.rows[0].diff == null);
    try t.expect(!r.rows[0].no_run);
    try t.expectEqualStrings("exit 1, expected 0\nstderr:\nboom", r.rows[1].diff.?);
    try t.expect(r.rows[2].no_run);
    try t.expectEqualStrings("skipped", r.rows[3].class);
    try t.expectEqual(@as(usize, 0), r.refusals.len);
}

test "a refused page's report holds its refusals and no rows" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try report.parse(a,
        \\{"page":"README.md","rows":[],"refusals":[{"file":"README.md","line":7,"code":"fence-no-lang","message":"a fence with no language"}]}
    );
    try t.expectEqual(@as(usize, 0), r.rows.len);
    try t.expectEqual(@as(usize, 1), r.refusals.len);
    try t.expectEqualStrings("README.md", r.refusals[0].file);
    try t.expectEqual(@as(usize, 7), r.refusals[0].line);
    try t.expectEqualStrings("fence-no-lang", r.refusals[0].code);
    try t.expectEqualStrings("a fence with no language", r.refusals[0].message);
}

test "rows and refusals left out read as none" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try report.parse(arena.allocator(), "{\"page\":\"README.md\"}");
    try t.expectEqual(@as(usize, 0), r.rows.len);
    try t.expectEqual(@as(usize, 0), r.refusals.len);
}

test "what is not a report is refused: not JSON, no page, a row without its line, a line that is not a number" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bad = [_][]const u8{
        "",
        "not json",
        "[]",
        "{\"rows\":[]}",
        "{\"page\":\"README.md\",\"rows\":[{\"lang\":\"mojo\",\"class\":\"ran\"}]}",
        "{\"page\":\"README.md\",\"rows\":[{\"line\":\"five\",\"lang\":\"mojo\",\"class\":\"ran\"}]}",
        "{\"page\":\"README.md\",\"rows\":[{\"line\":-1,\"lang\":\"mojo\",\"class\":\"ran\"}]}",
    };
    for (bad) |b| try t.expectError(error.Malformed, report.parse(a, b));
}

test "out of memory while reading is out of memory, not a malformed report" {
    var buf: [8]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    try t.expectError(error.OutOfMemory, report.parse(fba.allocator(),
        \\{"page":"a long page name that does not fit","rows":[{"line":1,"lang":"mojo","class":"ran"}]}
    ));
}
