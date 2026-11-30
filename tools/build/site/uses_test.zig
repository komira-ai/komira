//! What an example uses of the reference: the `komira.<name>` it writes and
//! the method calls whose name one class has.

const std = @import("std");
const cat = @import("catalogue.zig");
const text = @import("text.zig");
const fixture = @import("fixture.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

fn namesOf(a: std.mem.Allocator, tsv: []const u8) ![]const cat.Name {
    var r = text.Refusals{ .alloc = a };
    return cat.parseNames(a, &r, tsv);
}

fn used(a: std.mem.Allocator, example: []const u8, names: []const cat.Name) ![]const u8 {
    var out = text.Buf.init(a);
    for (try cat.uses(a, example, names)) |u| {
        try out.put(u.name);
        try out.putByte(' ');
    }
    return out.text();
}

test "an example's names, through komira. and through an import alias, and its unambiguous methods, sorted" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const names = try namesOf(a, fixture.NAMES);
    try t.expectEqualStrings(
        "komira.Session komira.Session.sql komira.pl.scan_csv komira.read_csv ",
        try used(a, fixture.READ_CSV_EXAMPLE, names),
    );
}

test "a method name two classes have is not linked, and a method of one class is" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const names = try namesOf(a, fixture.NAMES);
    try t.expectEqualStrings("", try used(a, "df.head()\n", names));
    const one = try namesOf(a, "komira.DataFrame.head\tf.html#h\nkomira.pl.scan_csv\tp.html#s\nkomira\ti.html\n");
    try t.expectEqualStrings("komira.DataFrame.head ", try used(a, "df.head()\nx.scan_csv(1)\n", one));
}

test "a name the reference lacks falls back to its longest prefix it has" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const names = try namesOf(a, fixture.NAMES);
    try t.expectEqualStrings("komira.Session ", try used(a, "komira.Session.nope(1)\n", names));
    try t.expectEqualStrings("", try used(a, "komira.nothing\n", names));
}

test "an alias of the package itself and of a module link their names; other names do not" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const names = try namesOf(a, fixture.NAMES);
    try t.expectEqualStrings(
        "komira.read_csv ",
        try used(a, "import komira as k\nk.read_csv('x')\nfoo.read_csv\nmykomira.read_csv\nx.komira.Session\n1.5\n", names),
    );
    try t.expectEqualStrings("", try used(a, "import os as o\nfrom komira import Session\no.path\n", names));
}

test "method calls are read only as .name( with a name that starts a call" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const names = try namesOf(a, "komira.Session.sql\ts.html#sql\n");
    try t.expectEqualStrings("", try used(a, "a.\nb.(\nc.sql\nd.sql", names));
    try t.expectEqualStrings("komira.Session.sql ", try used(a, "s.sql(1); s.sql(2)", names));
}

test "text that only looks like a name is skipped: after a digit or a call, a dot before a digit or at the end, an import that is no alias" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const names = try namesOf(a, "komira.Session\ts.html#s\nkomira.Session.sql\ts.html#q\n");
    try t.expectEqualStrings(
        "komira.Session komira.Session.sql ",
        try used(a, "import a b c\nx = 1abc\ny = (a).b\nz = a.5\nkomira.Session().sql(1)\ne.", names),
    );
}
