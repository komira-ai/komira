//! The block structure of the Markdown subset: headings, paragraphs, lists,
//! tables, fences and the include markers of a task page, read as HTML.

const std = @import("std");
const sub = @import("subset.zig");
const render = @import("render.zig");
const text = @import("text.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

fn html(a: std.mem.Allocator, src: []const u8) ![]const u8 {
    var ctx = sub.Ctx{ .alloc = a, .file = "p.md" };
    const blocks = try sub.parse(&ctx, src);
    var b = text.Buf.init(a);
    try render.blocksHtml(&b, blocks, &.{});
    return b.text();
}

test "headings and paragraphs: a hash with no space is text, seven hashes are text, a paragraph keeps its line break" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<h1>Title</h1>\n<p>Some <em>text</em> and <code>code</code>\nsecond line.</p>\n<h3>Three</h3>\n<p>#2371 is an issue</p>\n<p>####### seven</p>\n",
        try html(a, "# Title\n\nSome *text* and `code`\nsecond line.\n\n### Three\n\n#2371 is an issue\n\n####### seven\n"),
    );
}

test "a list holds nested lists, a bullet list ends where a numbered list starts, and a numbered list keeps its first number" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<ul>\n<li>one</li>\n<li>two\n<ul>\n<li>nested a</li>\n<li>nested b</li>\n</ul>\n</li>\n<li>three</li>\n</ul>\n<ol start=\"3\">\n<li>three</li>\n<li>four</li>\n</ol>\n",
        try html(a, "- one\n- two\n  - nested a\n  - nested b\n- three\n\n3. three\n4. four\n"),
    );
}

test "a list item may hold a fence after a blank line, and a numbered list starting at 1 has no start attribute" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<ol>\n<li>Step one:\n<div class=\"code\"><pre><code class=\"language-sh\">pip install komira\n</code></pre></div>\n</li>\n<li>Step two.</li>\n</ol>\n",
        try html(a, "1. Step one:\n\n   ```sh\n   pip install komira\n   ```\n\n2. Step two.\n"),
    );
}

test "a list item that starts with a fence, and a list whose marker changes, are two lists" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<ul>\n<li>\n<div class=\"code\"><pre><code class=\"language-sh\">x\n</code></pre></div>\n</li>\n</ul>\n<ul>\n<li>star</li>\n</ul>\n<ol>\n<li>one</li>\n</ol>\n<ol start=\"2\">\n<li>paren</li>\n</ol>\n",
        try html(a, "-\n  ```sh\n  x\n  ```\n\n* star\n\n1. one\n2) paren\n"),
    );
}

test "a line less indented than its item continues the item's paragraph" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("<ul>\n<li>a\nb</li>\n</ul>\n", try html(a, "- a\nb\n"));
}

test "a paragraph ends where a list, a fence, a heading or a thematic break starts, and an ordered list not numbered 1 does not interrupt it" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<p>since\n2026. Then</p>\n<ul>\n<li>item</li>\n</ul>\n<p>x</p>\n<div class=\"code\"><pre><code>y\n</code></pre></div>\n<p>z</p>\n<h2>H</h2>\n<ol>\n<li>one</li>\n</ol>\n",
        try html(a, "since\n2026. Then\n- item\n\nx\n```\ny\n```\nz\n## H\n1. one\n"),
    );
}

test "a fence keeps its body, its first word and a longer closing run, and an indented fence loses its indent" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<div class=\"code\"><pre><code class=\"language-python\">x = 1 &lt; 2\n</code></pre></div>\n<div class=\"code\"><pre><code>```\nx\n</code></pre></div>\n<div class=\"code\"><pre><code>a\n b\n\nc\n</code></pre></div>\n",
        try html(a, "```python title\nx = 1 < 2\n```\n\n````\n```\nx\n````\n\n  ```\n  a\n   b\n\nc\n  ```\n"),
    );
}

test "a table has its header cells, its rows, an escaped pipe in a cell and inline markup in cells" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<div class=\"table\"><table>\n<thead><tr><th>Name</th><th>Value</th></tr></thead>\n<tbody>\n<tr><td>a | b</td><td><strong>c</strong></td></tr>\n<tr><td>x</td><td><code>y</code></td></tr>\n</tbody>\n</table></div>\n",
        try html(a, "| Name | Value |\n| :--- | ---: |\n| a \\| b | **c** |\nx | `y`\n"),
    );
}

test "a line with a pipe that no separator row follows is a paragraph, and a table ends at a line without a pipe" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<p>a | b\nnot a separator</p>\n<div class=\"table\"><table>\n<thead><tr><th>h</th></tr></thead>\n<tbody>\n<tr><td>1</td></tr>\n</tbody>\n</table></div>\n<p>after</p>\n",
        try html(a, "a | b\nnot a separator\n\n| h |\n|---|\n| 1 |\nafter\n"),
    );
}

test "separator rows that are not separators leave a paragraph" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("<p>a | b\n| -x- |</p>\n", try html(a, "a | b\n| -x- |\n"));
    try t.expectEqualStrings("<p>a | b\n| :: |</p>\n", try html(a, "a | b\n| :: |\n"));
    try t.expectEqualStrings("<p>a | b\n|::-::|</p>\n", try html(a, "a | b\n|::-::|\n"));
    try t.expectEqualStrings("<p>a | b\n| - | |</p>\n", try html(a, "a | b\n| - | |\n"));
}

test "on a task page an include is the file's bytes with a copy button, a not-tested fence has none, and a file with no final line feed gets one" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_]sub.File{
        .{ .name = "example.py", .data = "print(1)" },
        .{ .name = "out.txt", .data = "1\n" },
        .{ .name = "empty.txt", .data = "" },
    };
    var ctx = sub.Ctx{ .alloc = a, .file = "p.md", .files = &files };
    const blocks = try sub.parse(&ctx, "<!-- include example.py -->\n```python\nstale\n```\n\n<!-- include out.txt -->\n```text\n```\n\n<!-- include empty.txt -->\n```text\n```\n\n<!-- not-tested: why -->\n```python skip\ndf.head()\n```\n");
    var b = text.Buf.init(a);
    try render.blocksHtml(&b, blocks, &.{});
    try t.expectEqualStrings(
        "<div class=\"code\"><button type=\"button\" data-copy>Copy</button><pre><code class=\"language-python\">print(1)\n</code></pre></div>\n" ++
            "<div class=\"code\"><button type=\"button\" data-copy>Copy</button><pre><code class=\"language-text\">1\n</code></pre></div>\n" ++
            "<div class=\"code\"><button type=\"button\" data-copy>Copy</button><pre><code class=\"language-text\"></code></pre></div>\n" ++
            "<div class=\"code\"><pre><code class=\"language-python\">df.head()\n</code></pre></div>\n",
        b.text(),
    );
}

test "wholeLines ends a non-empty text with a line feed and leaves the rest" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("a\n", try sub.wholeLines(a, "a"));
    try t.expectEqualStrings("a\n", try sub.wholeLines(a, "a\n"));
    try t.expectEqualStrings("", try sub.wholeLines(a, ""));
}

test "angle brackets that start no tag stay text" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("<p>&lt;</p>\n<p>&lt;3 hearts</p>\n", try html(a, "<\n\n<3 hearts\n"));
}

test "lines that look like markers but are not stay paragraph text, an indented one included" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<p>-dash\n<em>star</em>\n+plus\n1999\n3 apples\n# not a heading\n- not an item</p>\n",
        try html(a, "-dash\n*star*\n+plus\n1999\n3 apples\n    # not a heading\n    - not an item\n"),
    );
}

test "a marker followed by a marker is a list in a list, not a thematic break" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("<ul>\n<li>\n<ul>\n<li>\n</li>\n</ul>\n</li>\n</ul>\n", try html(a, "-  -\n"));
}

test "a table's escaped pipe, a backslash before a space and a backslash at the end of a row" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<div class=\"table\"><table>\n<thead><tr><th>a</th><th>b |</th></tr></thead>\n<tbody>\n<tr><td>1 \\</td><td>2 |</td></tr>\n<tr><td>3</td><td>4\\</td></tr>\n</tbody>\n</table></div>\n",
        try html(a, "| a | b \\|\n| --- | --- |\n| 1 \\ | 2 \\|\n| 3 | 4\\\n"),
    );
}
