//! What the Markdown subset refuses, each with the exact message and the line.

const std = @import("std");
const sub = @import("subset.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

const FILES = [_]sub.File{
    .{ .name = "example.py", .data = "print(1)\n" },
    .{ .name = "data.csv", .data = "a,b\n" },
};

fn refusal(a: std.mem.Allocator, src: []const u8, files: ?[]const sub.File) ![]const u8 {
    var ctx = sub.Ctx{ .alloc = a, .file = "p.md", .files = files };
    _ = sub.parse(&ctx, src) catch |e| {
        try t.expect(e == error.Refused);
        return ctx.message;
    };
    return error.TestExpectedRefusal;
}

test "raw HTML is refused as a block, inside a paragraph, in a heading, and as any comment on a page with no markers" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const want = "p.md:1: raw HTML is outside the Markdown subset";
    try t.expectEqualStrings(want, try refusal(a, "<div>x</div>\n", null));
    try t.expectEqualStrings(want, try refusal(a, "text <b>bold</b>\n", null));
    try t.expectEqualStrings(want, try refusal(a, "# <b>\n", null));
    try t.expectEqualStrings(want, try refusal(a, "<!-- a comment -->\n", null));
    try t.expectEqualStrings(want, try refusal(a, "<!-- include example.py -->\n```python\n```\n", null));
    try t.expectEqualStrings("p.md:2: raw HTML is outside the Markdown subset", try refusal(a, "a\n<!-- x -->\n", null));
    try t.expectEqualStrings(want, try refusal(a, "<!-- a comment -->\n", &FILES));
    try t.expectEqualStrings(want, try refusal(a, "<!-- -->\n", &FILES));
    try t.expectEqualStrings(want, try refusal(a, "<!--abc-->\n", &FILES));
    try t.expectEqualStrings(want, try refusal(a, "<!-- include x --\n", &FILES));
    try t.expectEqualStrings(want, try refusal(a, "</p>\n", null));
    try t.expectEqualStrings(want, try refusal(a, "<?x?>\n", null));
    try t.expectEqualStrings(want, try refusal(a, "a </b>\n", null));
    try t.expectEqualStrings(want, try refusal(a, "a <!-- x -->\n", null));
    try t.expectEqualStrings(want, try refusal(a, "a <?x\n", null));
    try t.expectEqualStrings(want, try refusal(a, "<!-- not-tested: -->\n```\n```\n", &FILES));
}

test "a block quote, a thematic break, a setext heading and an indented code block are refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("p.md:1: a block quote is outside the Markdown subset", try refusal(a, "> quote\n", null));
    try t.expectEqualStrings("p.md:3: a thematic break is outside the Markdown subset", try refusal(a, "a\n\n* * *\n", null));
    try t.expectEqualStrings("p.md:2: a thematic break is outside the Markdown subset", try refusal(a, "para\n---\n", null));
    try t.expectEqualStrings("p.md:2: a setext heading is outside the Markdown subset", try refusal(a, "Title\n=====\n", null));
    try t.expectEqualStrings("p.md:2: a setext heading is outside the Markdown subset", try refusal(a, "Title\n-\n", null));
    try t.expectEqualStrings("p.md:1: an indented code block is outside the Markdown subset", try refusal(a, "    code\n", null));
    try t.expectEqualStrings("p.md:1: an indented code block is outside the Markdown subset", try refusal(a, "-     code\n", null));
    try t.expectEqualStrings("p.md:2: a block quote is outside the Markdown subset", try refusal(a, "a\n> q\n", null));
    try t.expectEqualStrings("p.md:2: a thematic break is outside the Markdown subset", try refusal(a, "- a\n---\n", null));
}

test "an image and a reference-style link are refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("p.md:1: an image is outside the Markdown subset", try refusal(a, "![alt](x.png)\n", null));
    try t.expectEqualStrings("p.md:1: a reference-style link is outside the Markdown subset", try refusal(a, "[a][b]\n", null));
}

test "a link that is not an https URL, an absolute path, an anchor or a task's page is refused with its target" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const generic = "a link is an https URL, an absolute path, an #anchor or ../<folder>/page.md of a task";
    try t.expectEqualStrings("p.md:1: link other.md: " ++ generic, try refusal(a, "[a](other.md)\n", null));
    try t.expectEqualStrings("p.md:1: link : " ++ generic, try refusal(a, "[a]()\n", null));
    try t.expectEqualStrings("p.md:1: link ../9-x: " ++ generic, try refusal(a, "[a](../9-x)\n", null));
    try t.expectEqualStrings("p.md:1: link ../9-x/page.mdx: " ++ generic, try refusal(a, "[a](../9-x/page.mdx)\n", null));
    try t.expectEqualStrings("p.md:1: link javascript:alert(1): " ++ generic, try refusal(a, "[a](javascript:alert(1))\n", null));
    try t.expectEqualStrings("p.md:1: link <x: " ++ generic, try refusal(a, "[a](<x)\n", null));
    try t.expectEqualStrings("p.md:1: link ../9-x/page.md: no task folder 9-x has a page", try refusal(a, "[a](../9-x/page.md)\n", null));
    try t.expectEqualStrings("p.md:1: link ../9-x/page.md#n: no task folder 9-x has a page", try refusal(a, "[a](../9-x/page.md#n)\n", null));
}

test "a fence that is not closed, and a table of the wrong width, are refused at their line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("p.md:3: the code fence is not closed", try refusal(a, "text\n\n```python\nx\n", null));
    try t.expectEqualStrings("p.md:2: the separator row has 1 cells, the header row 2", try refusal(a, "| a | b |\n| --- |\n", null));
    try t.expectEqualStrings("p.md:3: a table row has 1 cells, the header row 2", try refusal(a, "| a | b |\n| --- | --- |\n| 1 |\n", null));
}

test "a refusal inside a list item names the line of the file" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("p.md:3: a block quote is outside the Markdown subset", try refusal(a, "- a\n\n  > quote\n", null));
    try t.expectEqualStrings("p.md:5: a block quote is outside the Markdown subset", try refusal(a, "- a\n- b\n\n- c\n  > quote\n", null));
}

test "a marker on a task page needs a fence on the next line, a file of the task directory, and a .py or .txt file" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("p.md:1: <!-- include example.py -->: the next line is not a code fence", try refusal(a, "<!-- include example.py -->\ntext\n", &FILES));
    try t.expectEqualStrings("p.md:2: <!-- not-tested: why -->: the next line is not a code fence", try refusal(a, "text\n<!-- not-tested: why -->", &FILES));
    try t.expectEqualStrings("p.md:1: include nope.py: the task directory has no such file", try refusal(a, "<!-- include nope.py -->\n```python\n```\n", &FILES));
    try t.expectEqualStrings("p.md:1: include data.csv: a page includes only .py and .txt files", try refusal(a, "<!-- include data.csv -->\n```text\n```\n", &FILES));
    try t.expectEqualStrings("p.md:2: the code fence is not closed", try refusal(a, "<!-- include example.py -->\n```python\nx\n", &FILES));
}
