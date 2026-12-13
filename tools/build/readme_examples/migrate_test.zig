//! `migrate`: the file each example becomes, the README they leave, and the
//! refusals. `migrate` and `migrate --verify` over the migrated README of
//! src/anomaly, which read their fixture from the tests cell, are
//! migrate_fixture_test.zig.

const std = @import("std");
const examples = @import("examples.zig");
const inc = @import("include.zig");
const mig = @import("migrate.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

fn ex(module: bool, code: []const []const u8) examples.Example {
    return .{ .line = 1, .module = module, .code = code, .code_lines = &.{} };
}

test "a mojo example's leading imports, a parenthesised one too, go above main; the rest is indented into it" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const code = [_][]const u8{ "from a import (", "    x,", "    y,", ")", "", "from b import z", "", "# set up", "var q = x", "" };
    try t.expectEqualStrings("from a import (\n    x,\n    y,\n)\n\nfrom b import z\n\n\ndef main() raises:\n    # set up\n    var q = x\n", try mig.exampleFile(a, ex(false, &code)));
}

test "an example of imports alone keeps them in main; one of comments alone gets pass" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("def main() raises:\n    from a import b\n", try mig.exampleFile(a, ex(false, &.{"from a import b"})));
    try t.expectEqualStrings("def main() raises:\n    # nothing\n    pass\n", try mig.exampleFile(a, ex(false, &.{"# nothing"})));
    try t.expectEqualStrings("def main() raises:\n    print(1)\n", try mig.exampleFile(a, ex(false, &.{ "", "print(1)", "" })));
}

test "a module example is its lines as they are, without blank lines at either end" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const code = [_][]const u8{ "", "struct S:", "    var x: Int", "", "def main():", "    pass", "" };
    try t.expectEqualStrings("struct S:\n    var x: Int\n\ndef main():\n    pass\n", try mig.exampleFile(a, ex(true, &code)));
}

const SMALL = "# R\n\n<!-- mojo-hidden\nfrom std.testing import assert_equal\n-->\n```mojo\nvar x = 1\n```\n<!-- mojo-hidden assert_equal(x, 1) -->\n\n" ++
    "~~~~mojo module\ndef main():\n    print(\"```\")\n~~~~\nTail.\n";

test "migrate makes each example a file and its fence and hidden comments an include, keeping every other line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = switch (try mig.migrate(a, SMALL, "R.md")) {
        .migrated => |m| m,
        .refused => |why| {
            std.debug.print("refused: {s}\n", .{why});
            return error.TestUnexpectedResult;
        },
    };
    try t.expectEqual(@as(usize, 2), m.files.len);
    try t.expectEqualStrings("examples/example_1.mojo", m.files[0].path);
    try t.expectEqualStrings("from std.testing import assert_equal\n\n\ndef main() raises:\n    var x = 1\n    assert_equal(x, 1)\n", m.files[0].data);
    try t.expectEqualStrings("examples/example_2.mojo", m.files[1].path);
    try t.expectEqualStrings("def main():\n    print(\"```\")\n", m.files[1].data);
    try t.expectEqualStrings("# R\n\n<!-- include examples/example_1.mojo -->\n```mojo\nfrom std.testing import assert_equal\n\n\ndef main() raises:\n    var x = 1\n    assert_equal(x, 1)\n```\n\n" ++
        "<!-- include examples/example_2.mojo -->\n~~~~mojo\ndef main():\n    print(\"```\")\n~~~~\nTail.\n", m.readme);
    // And the proof holds.
    try t.expectEqual(@as(usize, 0), (try mig.verify(a, SMALL, "R.md", m.readme, m.files)).len);
}

fn refusalOf(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    return switch (try mig.migrate(a, text, "R.md")) {
        .migrated => "",
        .refused => |why| why,
    };
}

test "migrate refuses a README already source-first, an indented example, a line ending in a space, and what the reader refuses" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("R.md:1: the README holds an include marker already: migrate reads a README of the inline model", try refusalOf(a, "<!-- include examples/a.mojo -->\n```mojo\n```\n"));
    try t.expectEqualStrings("R.md:3: the example is indented (in a list item, say): an include marker starts its line, so move the fence out first", try refusalOf(a, "- item\n\n  ```mojo\n  print(1)\n  ```\n"));
    try t.expectEqualStrings("R.md:2: the line ends in a space or a tab, which a shown file may not", try refusalOf(a, "```mojo\nprint(1) \n```\n"));
    try t.expectEqualStrings("R.md:1: `mojo skip`: an example's info string is `mojo` or `mojo module`; nothing else may follow `mojo` (there is no skip word: fence a sketch that cannot run as ```text)", try refusalOf(a, "```mojo skip\n```\n"));
}
