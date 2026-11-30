//! The inline structure of the Markdown subset: code spans, emphasis,
//! escapes and links, read as HTML.

const std = @import("std");
const sub = @import("subset.zig");
const render = @import("render.zig");
const text = @import("text.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

const TASKS = [_]sub.TaskRef{.{ .folder = "9-count", .slug = "count-each-value" }};

fn html(a: std.mem.Allocator, src: []const u8) ![]const u8 {
    var ctx = sub.Ctx{ .alloc = a, .file = "p.md", .tasks = &TASKS };
    const blocks = try sub.parse(&ctx, src);
    var b = text.Buf.init(a);
    try render.blocksHtml(&b, blocks, &.{});
    return b.text();
}

test "emphasis: stars and underscores pair, a word's inner underscores and a spaced star are text, an unclosed run is text" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<p>a <em>b</em> <strong>c</strong> <em>d</em> <strong>e</strong> f_g_h 2 * 3 **unclosed *star ***three***</p>\n",
        try html(a, "a *b* **c** _d_ __e__ f_g_h 2 * 3 **unclosed *star ***three***\n"),
    );
}

test "code spans: a longer run holds a shorter one, one space is taken off both ends, a line feed is a space, an unmatched run is text" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<p><code>a`b</code> and <code>pad</code> and <code>`</code> and <code>a b</code> and <code>  </code> and `x</p>\n",
        try html(a, "``a`b`` and ` pad ` and `` ` `` and `a\nb` and `  ` and `x\n"),
    );
}

test "emphasis markers inside a code span, and a code span inside emphasis, stay what they are" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<p>A <code>*</code> sign and <em>an <code>_x_</code> span</em> and <em>a * b</em></p>\n",
        try html(a, "A `*` sign and *an `_x_` span* and *a \\* b*\n"),
    );
}

test "a backslash before punctuation is that punctuation, before anything else it is a backslash" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("<p>* _ \\ \\a \\</p>\n", try html(a, "\\* \\_ \\\\ \\a \\\n"));
}

test "links: titles are dropped, angle brackets and nested brackets and parentheses are read, a bracket that opens no link is text" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<p><a href=\"https://example.test/a?x=1&amp;y=2\">one</a> <a href=\"/path/\">two</a> <a href=\"#frag\">three</a> " ++
            "<a href=\"mailto:a@example.test\">four</a> <a href=\"https://example.test/x\">five</a> " ++
            "<a href=\"http://example.test/\">br [ack]</a> <a href=\"https://e.test/a_(b)\">p</a> " ++
            "plain [bracket] and [open and [q](https://e.test/x</p>\n",
        try html(a, "[one](https://example.test/a?x=1&y=2 \"Title\") [two](/path/) [three](#frag) [four](mailto:a@example.test) " ++
            "[five](<https://example.test/x>) [br [ack]](http://example.test/) [p](https://e.test/a_(b)) " ++
            "plain [bracket] and [open and [q](https://e.test/x\n"),
    );
}

test "a link's text keeps its markup, and a link to a task folder's page is the task's address" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<p><a href=\"/examples/count-each-value/\">count <code>x</code></a> <a href=\"/examples/count-each-value/#notes\">notes</a></p>\n",
        try html(a, "[count `x`](../9-count/page.md) [notes](../9-count/page.md#notes)\n"),
    );
}

test "text with angle brackets, ampersands, a lone bang and quotes is escaped" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("<p>a &lt; b &amp; c &gt; d, x &lt;3, Wow! &quot;q&quot; &#39;s&#39;</p>\n", try html(a, "a < b & c > d, x <3, Wow! \"q\" 's'\n"));
}

test "a heading and a list item take inline markup" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("<h2>Use <code>komira.Session</code></h2>\n<ul>\n<li>a <strong>b</strong></li>\n</ul>\n", try html(a, "## Use `komira.Session`\n\n- a **b**\n"));
}

test "plain gives a heading's text without its markup" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ctx = sub.Ctx{ .alloc = a, .file = "p.md", .tasks = &TASKS };
    const ins = try sub.inlines(&ctx, 1, "A *b* **c** `d` [e *f*](/g/) h");
    try t.expectEqualStrings("A b c d e f h", try sub.plain(a, ins));
}

test "a bracket escaped in a link's text and a code span with no end inside it are read" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<p><a href=\"/x/\">a]b</a> <a href=\"/y/\">c `unclosed</a></p>\n",
        try html(a, "[a\\]b](/x/) [c `unclosed](/y/)\n"),
    );
}

test "an underscore closes only before a non-letter, one at the end of the text closes, and a lone star is text" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("<p>x <em>a_b</em> y and <em>end</em></p>\n<p>lone *</p>\n", try html(a, "x _a_b_ y and _end_\n\nlone *\n"));
}
