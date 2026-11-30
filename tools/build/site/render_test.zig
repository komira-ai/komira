//! Blocks written as Markdown (the twin of a page) and the anchors of
//! headings.

const std = @import("std");
const sub = @import("subset.zig");
const render = @import("render.zig");
const text = @import("text.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

fn parsed(a: std.mem.Allocator, src: []const u8) ![]const sub.Block {
    var ctx = sub.Ctx{ .alloc = a, .file = "p.md" };
    return sub.parse(&ctx, src);
}

fn md(a: std.mem.Allocator, src: []const u8) ![]const u8 {
    var b = text.Buf.init(a);
    try render.blocksMd(&b, try parsed(a, src));
    return b.text();
}

test "a page written as Markdown keeps its headings, paragraphs, lists, tables and code" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "# T\n\nA **b** *c* `d` [e](/f/).\n\n- one\n- two\n  continued\n\n1. x\n2. y\n\n| A | B |\n| --- | --- |\n| 1 | a \\| b |\n\n```python\nx = 1\n```\n\n",
        try md(a, "# T\n\nA **b** _c_ `d` [e](/f/).\n\n- one\n- two\n  continued\n\n1. x\n2. y\n\n| A | B |\n| - | - |\n| 1 | a \\| b |\n\n```python\nx = 1\n```\n"),
    );
}

test "a nested list is indented under its item, and a blank line inside an item has no trailing spaces" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("- a\n\n  - b\n\n", try md(a, "- a\n  - b\n"));
}

test "a list item that starts with code puts the fence on its own indented line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("-\n  ```sh\n  x\n  ```\n\n", try md(a, "-\n  ```sh\n  x\n  ```\n"));
    try t.expectEqualStrings("1.\n   ```\n   y\n   ```\n\n", try md(a, "1.\n   ```\n   y\n   ```\n"));
}

test "a code span with backticks gets a longer run, padded when it starts or ends with one" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("``a`b`` and `` ` `` and `x`\n\n", try md(a, "``a`b`` and `` ` `` and `x`\n"));
}

test "a code span that ends with a backtick is padded" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("`` a` ``\n\n", try md(a, "`` a` ``\n"));
}

test "a code block that holds a fence line is written with a longer fence" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("````text\n```\nx\n````\n\n", try md(a, "````text\n```\nx\n````\n"));
}

test "a generated part is written as given, and an empty twin writes nothing" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const blocks = [_]sub.Block{
        .{ .raw = .{ .html = "<p>h</p>\n", .md = "m\n\n" } },
        .{ .raw = .{ .html = "<nav></nav>\n", .md = "" } },
    };
    var m = text.Buf.init(a);
    try render.blocksMd(&m, &blocks);
    try t.expectEqualStrings("m\n\n", m.text());
    var h = text.Buf.init(a);
    try render.blocksHtml(&h, &blocks, &.{});
    try t.expectEqualStrings("<p>h</p>\n<nav></nav>\n", h.text());
}

test "headingIds numbers a repeated heading, gives an empty one a name, and skips other levels and blocks" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const blocks = try parsed(a, "## A b\n\npara\n\n## A b\n\n### C\n\n# H1\n\n## ?!\n");
    const ids = try render.headingIds(a, blocks);
    try t.expectEqual(@as(usize, 6), ids.len);
    const want = [_][]const u8{ "a-b", "", "a-b-2", "c", "", "section" };
    for (want, ids) |w, got| try t.expectEqualStrings(w, got);
    var b = text.Buf.init(a);
    try render.blocksHtml(&b, blocks, ids);
    try t.expectEqualStrings(
        "<h2 id=\"a-b\">A b</h2>\n<p>para</p>\n<h2 id=\"a-b-2\">A b</h2>\n<h3 id=\"c\">C</h3>\n<h1>H1</h1>\n<h2 id=\"section\">?!</h2>\n",
        b.text(),
    );
}
