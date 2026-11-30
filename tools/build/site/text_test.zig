//! Escaping, slugs, URL encoding, JSON strings and refusals lists.

const std = @import("std");
const text = @import("text.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

test "escapeHtml escapes the five bytes that matter in text and attributes" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("a &lt;b&gt; &amp; &quot;c&quot; &#39;d&#39;", try text.escapeHtml(a, "a <b> & \"c\" 'd'"));
}

test "unescapeHtml undoes escapeHtml and keeps an ampersand that starts no entity" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const original = "if a < b && c > \"d\" then 'e' &amp";
    try t.expectEqualStrings(original, try text.unescapeHtml(a, try text.escapeHtml(a, original)));
    try t.expectEqualStrings("x & y &unknown; &", try text.unescapeHtml(a, "x &amp; y &unknown; &"));
}

test "slugify keeps lower-case letters and digits and joins the rest with one hyphen" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("what-s-new-in-3-11", try text.slugify(a, "  What's new -- in 3.11?  "));
    try t.expectEqualStrings("", try text.slugify(a, "?!"));
}

test "percentEncode leaves unreserved bytes and encodes the rest" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("Nested%2FJSON", try text.percentEncode(a, "Nested/JSON"));
    try t.expectEqualStrings("Cloud%20storage-a.b_c~", try text.percentEncode(a, "Cloud storage-a.b_c~"));
}

test "json writes a quoted string with its escapes, control bytes as \\u00XX" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    var b = text.Buf.init(arena.allocator());
    try b.json("a\"b\\c\nd\re\tf\x01g<h>");
    try t.expectEqualStrings("\"a\\\"b\\\\c\\nd\\re\\tf\\u0001g<h>\"", b.text());
}

test "Refusals keeps the refusals in the order they were added" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    var r = text.Refusals{ .alloc = arena.allocator() };
    try r.add("one {d}", .{1});
    try r.addText("two");
    try t.expectEqual(@as(usize, 2), r.list.items.len);
    try t.expectEqualStrings("one 1", r.list.items[0]);
    try t.expectEqualStrings("two", r.list.items[1]);
}
