//! The check that a page's Markdown twin and its HTML show the same code.

const std = @import("std");
const sub = @import("subset.zig");
const render = @import("render.zig");
const text = @import("text.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

test "a page written from its blocks passes: code with angle brackets, ampersands, quotes and a fence line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ctx = sub.Ctx{ .alloc = a, .file = "p.md" };
    const blocks = try sub.parse(&ctx, "Text.\n\n````python\nif a < b && \"c\" > 'd':\n```\n    pass\n````\n\n- item\n\n  ```text\n  in a list\n\n  after a blank line\n  ```\n\n```\nsecond\n```\n");
    var h = text.Buf.init(a);
    try render.blocksHtml(&h, blocks, &.{});
    var m = text.Buf.init(a);
    try render.blocksMd(&m, blocks);
    try t.expectEqual(@as(?[]const u8, null), try render.checkTwin(a, "/p/", m.text(), h.text()));
}

test "a twin whose fence is not closed runs to the end, and a fence indented in a list item is read without its indent" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqual(@as(?[]const u8, null), try render.checkTwin(a, "/p/", "```\nx\n", "<pre><code>x\n</code></pre>"));
    try t.expectEqual(@as(?[]const u8, null), try render.checkTwin(a, "/p/", "- a\n  ```\n  x\n  ```\n", "<div><pre><code class=\"language-sh\">x\n</code></pre></div>"));
}

test "HTML entities in the page's code are read back as the bytes they stand for" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqual(@as(?[]const u8, null), try render.checkTwin(a, "/p/", "```\na < b & \"c\" 'd'\n```\n", "<pre><code>a &lt; b &amp; &quot;c&quot; &#39;d&#39;\n</code></pre>"));
}

test "a different number of code blocks is refused with both counts" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "/p/: index.md has 1 code blocks and index.html has 0",
        (try render.checkTwin(a, "/p/", "```\nx\n```\n", "<p>no code</p>")).?,
    );
    try t.expectEqualStrings(
        "/p/: index.md has 0 code blocks and index.html has 1",
        (try render.checkTwin(a, "/p/", "no code\n", "<pre><code>x\n</code></pre>")).?,
    );
}

test "an HTML block that is cut short is not a code block" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const want = "/p/: index.md has 1 code blocks and index.html has 0";
    try t.expectEqualStrings(want, (try render.checkTwin(a, "/p/", "```\nx\n```\n", "<pre><code>x\n")).?);
    try t.expectEqualStrings(want, (try render.checkTwin(a, "/p/", "```\nx\n```\n", "<pre><code")).?);
}

test "the first code block that differs is named by its number, a line feed written as a carriage return included" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "/p/: code block 2 differs between index.md and index.html",
        (try render.checkTwin(a, "/p/", "```\na\n```\n\n```\nb\n```\n", "<pre><code>a\n</code></pre><pre><code>c\n</code></pre>")).?,
    );
    try t.expectEqualStrings(
        "/p/: code block 1 differs between index.md and index.html",
        (try render.checkTwin(a, "/p/", "```\na\nb\n```\n", "<pre><code>a\rb\n</code></pre>")).?,
    );
}
