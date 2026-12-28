//! The rules of a SQL example's text (sql_statements.zig), each refusal word
//! for word with its file and line.

const std = @import("std");
const sql = @import("sql_statements.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

const LAST = "f.sql:{d}: the last line is not a line ended by ; and a line feed: a SQL example ends each statement with ; at the end of a line, and the file with a line feed";
const STRING = "f.sql:{d}: a string literal that spans lines: a SQL example keeps each string on one line";
const NAME = "f.sql:{d}: a quoted name that spans lines: a SQL example keeps each name on one line";
const BLOCK = "f.sql:{d}: a /* */ comment: a SQL example uses -- comments";
const SEMI = "f.sql:{d}: a -- comment that ends its line with ;: a SQL example does not end a comment with ;";
const AFTER = "f.sql:{d}: a ; followed by more on its line: a SQL example ends a statement with ; at the end of its line, and puts nothing after it";

/// A refusal wanted: its text with `{d}` for the line, and the line.
const Want = struct { []const u8, usize };

fn expectRefusals(data: []const u8, want: []const Want) !void {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try sql.check(a, "f.sql", data);
    if (got.len != want.len) {
        for (got) |g| std.debug.print("refusal: {s}\n", .{g});
    }
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        const number = try std.fmt.allocPrint(a, "{d}", .{w[1]});
        try t.expectEqualStrings(try std.mem.replaceOwned(u8, a, w[0], "{d}", number), g);
    }
}

fn expectPasses(data: []const u8) !void {
    try expectRefusals(data, &.{});
}

test "statements each ended by a semicolon at the end of a line, and a final line feed, pass" {
    try expectPasses("SELECT 1;\n");
    try expectPasses("SELECT 1;\nSELECT 2;\n");
    try expectPasses("-- the first\nSELECT a,\n       b\nFROM t;\n-- the second\nSELECT 2;\n");
    try expectPasses("COPY (SELECT 1 AS a UNION ALL SELECT 2) TO 'x.csv' (FORMAT csv, HEADER true);\n");
}

test "a file whose last line is not ended by a semicolon and a line feed is refused, naming that line" {
    try expectRefusals("", &.{.{ LAST, 1 }});
    try expectRefusals("SELECT 1", &.{.{ LAST, 1 }});
    try expectRefusals("SELECT 1;", &.{.{ LAST, 1 }});
    try expectRefusals("SELECT 1;\nSELECT 2", &.{.{ LAST, 2 }});
    try expectRefusals("SELECT 1;\nSELECT 2\n", &.{.{ LAST, 2 }});
    try expectRefusals("SELECT 1;\n\n", &.{.{ LAST, 2 }});
    try expectRefusals("SELECT 1; \n", &.{ .{ AFTER, 1 }, .{ LAST, 1 } });
    try expectRefusals("\n", &.{.{ LAST, 1 }});
}

test "a string literal that spans lines is refused at the line it starts on; a doubled quote does not end it" {
    try expectRefusals("SELECT 'a\nb';\n", &.{.{ STRING, 1 }});
    try expectRefusals("SELECT 1;\nSELECT 'it''s\nhere' AS s;\n", &.{.{ STRING, 2 }});
    // A literal of several lines is named once.
    try expectRefusals("SELECT 'a\nb\nc';\n", &.{.{ STRING, 1 }});
    // Two doubled quotes and a quote at the end are inside one line.
    try expectPasses("SELECT 'it''s', '''' ;\n");
    try expectPasses("SELECT '';\n");
}

test "a double-quoted name that spans lines is refused at the line it starts on" {
    try expectRefusals("SELECT 1 AS \"a\nb\";\n", &.{.{ NAME, 1 }});
    try expectPasses("SELECT 1 AS \"a\"\"b\";\n");
    // A quote of the other kind inside a name or a string is plain text.
    try expectPasses("SELECT 'say \"hi\"' AS \"it's\";\n");
}

test "a string literal never closed is refused once, at the line it starts on" {
    try expectRefusals("SELECT 'a;\n", &.{.{ STRING, 1 }});
}

test "a block comment is refused at the line it starts on, one line or many" {
    try expectRefusals("/* note */\nSELECT 1;\n", &.{.{ BLOCK, 1 }});
    try expectRefusals("SELECT 1;\n/* a\nb */\nSELECT 2;\n", &.{.{ BLOCK, 2 }});
    try expectRefusals("SELECT /* x */ 1;\n", &.{.{ BLOCK, 1 }});
    // A quote inside the comment is the comment's text, not a literal.
    try expectRefusals("/* it's */\nSELECT 1;\n", &.{.{ BLOCK, 1 }});
    // A comment never closed runs to the end of the file.
    try expectRefusals("SELECT 1;\n/* open\n", &.{ .{ BLOCK, 2 }, .{ LAST, 2 } });
}

test "a line comment that ends its line with a semicolon is refused, alone on its line or after code" {
    try expectRefusals("-- note;\nSELECT 1;\n", &.{.{ SEMI, 1 }});
    try expectRefusals("SELECT 1;\nSELECT 2 -- note;\n", &.{.{ SEMI, 2 }});
    try expectRefusals("SELECT 1 -- a;\n, 2 -- b;\n;\n", &.{ .{ SEMI, 1 }, .{ SEMI, 2 } });
    // A comment that ends otherwise is fine, with a semicolon inside it.
    try expectPasses("-- a; b\nSELECT 1;\n-- done; really\nSELECT 2;\n");
}

test "a semicolon with anything after it on its line is refused once per line: a space, a comment, a second statement" {
    try expectRefusals("SELECT 1; -- done\nSELECT 2;\n", &.{.{ AFTER, 1 }});
    try expectRefusals("SELECT 1;SELECT 2;\n", &.{.{ AFTER, 1 }});
    try expectRefusals("SELECT 1; SELECT 2; SELECT 3;\n", &.{.{ AFTER, 1 }});
    try expectRefusals("SELECT 1;\nSELECT 2;\t\nSELECT 3;\n", &.{.{ AFTER, 2 }});
    // Inside a string or a quoted name a semicolon is text.
    try expectPasses("SELECT 'a; b' AS s, 1 AS \"x; y\";\n");
}

test "a semicolon before a carriage return and line feed is refused, the last one as the last line too" {
    try expectRefusals("SELECT 1;\r\nSELECT 2;\n", &.{.{ AFTER, 1 }});
    try expectRefusals("SELECT 1;\r\n", &.{ .{ AFTER, 1 }, .{ LAST, 1 } });
}

test "a semicolon, a line comment or a block comment inside a string or a quoted name is none of them" {
    try expectPasses("SELECT 'a;' AS s;\n");
    try expectPasses("SELECT '-- not a comment;' AS s;\n");
    try expectPasses("SELECT '/* not a comment */' AS s;\n");
    try expectPasses("SELECT 1 AS \"-- x;\";\n");
    try expectPasses("SELECT 1 AS \"/* x */\";\n");
    // A single dash or slash is an operator.
    try expectPasses("SELECT 4 - 1, 4 / 2;\n");
}

test "every refusal of a file is reported, in file order" {
    try expectRefusals("/* a */\nSELECT 'x\ny'; -- z;\nSELECT 1", &.{
        .{ BLOCK, 1 },
        .{ STRING, 2 },
        .{ AFTER, 3 },
        .{ LAST, 4 },
    });
}
