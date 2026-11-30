//! A README.md generated from its README.source.md (source.zig): what
//! generation writes, the refusals of a source (each naming the source's
//! line), and the freshness check that refuses any byte of README.md that
//! generation would not write.

const std = @import("std");
const inc = @import("include.zig");
const source = @import("source.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

const MAIN = "def main():\n    pass\n";
const HEAD = "<!-- GENERATED FILE - DO NOT EDIT. Source File: README.source.md. To change it, edit README.source.md, then run: c -->\n";

fn src(text: []const u8) source.Source {
    return .{ .text = text, .display = "src/p/README.source.md", .page = "src/p/README.md", .command = "c" };
}

fn gen(a: std.mem.Allocator, text: []const u8, listed: []const inc.Listed) !source.Generated {
    return source.generate(a, &inc.README, src(text), listed);
}

fn refusals(a: std.mem.Allocator, g: source.Generated) ![]const u8 {
    return std.mem.join(a, "\n", g.refusals);
}

test "the header names the source and the command" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("<!-- GENERATED FILE - DO NOT EDIT. Source File: README.source.md. To change it, edit README.source.md, then run: ./buck2 build '//src/p:p[tests][readme][fill]' --out src/p/README.md -->", try source.header(a, "README.source.md", "./buck2 build '//src/p:p[tests][readme][fill]' --out src/p/README.md"));
}

test "generation writes the header, then the source with each include's fence, longer than a fence line in the file" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try gen(a, "# p\n\n<!-- include examples/a.mojo -->\n\nAfter.\n", &.{.{ .path = "examples/a.mojo", .data = "def main():\n    print(1)\n```\n" }});
    try t.expectEqualStrings("", try refusals(a, g));
    try t.expect(g.writable);
    try t.expectEqual(@as(usize, 1), g.shown);
    try t.expectEqualStrings(HEAD ++ "# p\n\n<!-- include examples/a.mojo -->\n````mojo\ndef main():\n    print(1)\n```\n````\n\nAfter.\n", g.text);
}

test "an expected output is written in a text fence, under its own include" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try gen(a, "<!-- include examples/a.mojo -->\n\n<!-- include examples/a.expected_output.txt -->\n", &.{
        .{ .path = "examples/a.mojo", .data = MAIN },
        .{ .path = "examples/a.expected_output.txt", .data = "1\n" },
    });
    try t.expectEqualStrings("", try refusals(a, g));
    try t.expectEqual(@as(usize, 2), g.shown);
    try t.expectEqualStrings(HEAD ++ "<!-- include examples/a.mojo -->\n```mojo\n" ++ MAIN ++ "```\n\n<!-- include examples/a.expected_output.txt -->\n```text\n1\n```\n", g.text);
}

test "a source whose last line is an include with no line feed gets one before the fence" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try gen(a, "# p\n<!-- include examples/a.mojo -->", &.{.{ .path = "examples/a.mojo", .data = MAIN }});
    try t.expectEqualStrings("", try refusals(a, g));
    try t.expectEqualStrings(HEAD ++ "# p\n<!-- include examples/a.mojo -->\n```mojo\n" ++ MAIN ++ "```\n", g.text);
}

test "a source with no include is written as it is after the header, showing nothing" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try gen(a, "# p\n", &.{});
    try t.expectEqualStrings("", try refusals(a, g));
    try t.expect(g.writable);
    try t.expectEqual(@as(usize, 0), g.shown);
    try t.expectEqualStrings(HEAD ++ "# p\n", g.text);
}

test "an include marker inside a fence of the source is shown as it is, not written" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "````markdown\n<!-- include examples/a.mojo -->\n````\n";
    const g = try gen(a, text, &.{});
    try t.expectEqualStrings("", try refusals(a, g));
    try t.expectEqualStrings(HEAD ++ text, g.text);
}

test "a fence under an include in the source is refused, naming the source's lines" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try gen(a, "<!-- include examples/a.mojo -->\n```mojo\nold\n```\n", &.{.{ .path = "examples/a.mojo", .data = MAIN }});
    try t.expectEqualStrings("src/p/README.source.md:1: include examples/a.mojo: a fence stands under it; generation writes the fence into README.md, and README.source.md holds no code, so remove this one\n" ++
        "src/p/README.source.md:2: a ```mojo fence that shows no file: every example of a source-first README is a file of examples/, shown by the line <!-- include examples/<name>.mojo --> under which generation writes its fence", try refusals(a, g));
}

test "a generated line in the source is refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try gen(a, HEAD ++ "# p\n", &.{});
    try t.expectEqualStrings("src/p/README.source.md:1: a `<!-- GENERATED` line opens README.md, which generation writes; README.source.md does not hold one", try refusals(a, g));
}

test "an include generation cannot write is refused at the source's line, and the page is not writable" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { text: []const u8, listed: []const inc.Listed, why: []const u8 }{
        .{ .text = "# p\n<!-- include examples/a.mojo -->\n", .listed = &.{}, .why = "src/p/README.source.md:2: include examples/a.mojo: no such example: the library's readme_examples (its BUCK file) lists no examples/a.mojo" },
        .{ .text = "<!-- include a.mojo -->\n", .listed = &.{}, .why = "src/p/README.source.md:1: include \"a.mojo\": a source-first README shows examples/<name>.mojo or examples/<name>.expected_output.txt, a file of examples/ beside it" },
        .{ .text = "\n<!-- include examples/a.mojo -->\n", .listed = &.{.{ .path = "examples/a.mojo", .data = "" }}, .why = "src/p/README.source.md:2: include examples/a.mojo: src/p/examples/a.mojo is empty" },
    };
    for (cases) |c| {
        const g = try gen(a, c.text, c.listed);
        try t.expectEqualStrings(c.why, try refusals(a, g));
        try t.expect(!g.writable);
    }
}

test "a code fence in the source is refused: every example is a file shown by an include" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try gen(a, "# p\n\n```mojo\nprint(1)\n```\n", &.{});
    try t.expectEqualStrings("src/p/README.source.md:3: a ```mojo fence that shows no file: every example of a source-first README is a file of examples/, shown by the line <!-- include examples/<name>.mojo --> under which generation writes its fence", try refusals(a, g));
    try t.expect(g.writable);
}

test "refusals of the source and of its rules come in source line order" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try gen(a, "```mojo\nx\n```\n<!-- include examples/a.mojo -->\n<!-- GENERATED x -->\n", &.{});
    try t.expectEqualStrings("src/p/README.source.md:1: a ```mojo fence that shows no file: every example of a source-first README is a file of examples/, shown by the line <!-- include examples/<name>.mojo --> under which generation writes its fence\n" ++
        "src/p/README.source.md:4: include examples/a.mojo: no such example: the library's readme_examples (its BUCK file) lists no examples/a.mojo\n" ++
        "src/p/README.source.md:5: a `<!-- GENERATED` line opens README.md, which generation writes; README.source.md does not hold one", try refusals(a, g));
}

test "a listed file no include shows is refused, naming the source" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try gen(a, "# p\n", &.{.{ .path = "examples/a.mojo", .data = MAIN }});
    try t.expectEqualStrings("src/p/README.source.md: examples/a.mojo is listed in readme_examples and no <!-- include examples/a.mojo --> shows it", try refusals(a, g));
}

fn staleOf(a: std.mem.Allocator, page: []const u8, generated: []const u8) !?[]const u8 {
    return source.stale(a, src(""), page, generated);
}

fn staleAt(comptime line: []const u8) []const u8 {
    return "src/p/README.md:" ++ line ++ ": README.md is generated from src/p/README.source.md, and this line is not what generation writes; edit README.source.md, not README.md, then run c";
}

test "the freshness check passes README.md equal to generation byte for byte and refuses any other byte, naming its first differing line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const want = HEAD ++ "# p\n\nProse.\n";
    try t.expect((try staleOf(a, want, want)) == null);
    // A hand edit of the prose.
    try t.expectEqualStrings(staleAt("4"), (try staleOf(a, HEAD ++ "# p\n\nProse, edited.\n", want)).?);
    // README.md without its generated line.
    try t.expectEqualStrings(staleAt("1"), (try staleOf(a, "# p\n\nProse.\n", want)).?);
    // A line added at the end.
    try t.expectEqualStrings(staleAt("5"), (try staleOf(a, want ++ "More.\n", want)).?);
    // An empty README.md.
    try t.expectEqualStrings(staleAt("1"), (try staleOf(a, "", want)).?);
    // The same lines, the last without its line feed, or ended by a carriage return too.
    try t.expectEqualStrings(staleAt("4"), (try staleOf(a, HEAD ++ "# p\n\nProse.", want)).?);
    try t.expectEqualStrings(staleAt("4"), (try staleOf(a, HEAD ++ "# p\n\nProse.\r\n", want)).?);
}

test "withoutHeader takes off a generated page's first line, and nothing else" {
    const with = source.withoutHeader(HEAD ++ "# p\n");
    try t.expectEqualStrings("# p\n", with.body);
    try t.expectEqual(@as(usize, 1), with.lines);
    const without = source.withoutHeader("# p\n");
    try t.expectEqualStrings("# p\n", without.body);
    try t.expectEqual(@as(usize, 0), without.lines);
    const alone = source.withoutHeader("<!-- GENERATED FILE - DO NOT EDIT. Source File: a. To change it, edit a, then run: b -->");
    try t.expectEqualStrings("", alone.body);
    try t.expectEqual(@as(usize, 1), alone.lines);
    // A comment that starts as the header does and lacks its period is not the header.
    const other = source.withoutHeader("<!-- GENERATED FILE - DO NOT EDIT -->\n# p\n");
    try t.expectEqual(@as(usize, 0), other.lines);
}

test "a file shown twice is refused at the second include, naming the source line of the first" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try gen(a, "# p\n\n<!-- include examples/a.mojo -->\n\n<!-- include examples/a.mojo -->\n", &.{.{ .path = "examples/a.mojo", .data = MAIN }});
    try t.expectEqualStrings("src/p/README.source.md:5: include examples/a.mojo: line 3 shows it already; each file is shown once", try refusals(a, g));
}
