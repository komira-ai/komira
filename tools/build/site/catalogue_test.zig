//! The catalogue (catalogue.json) and the names list (names.tsv): what they
//! read, and each line they refuse.

const std = @import("std");
const cat = @import("catalogue.zig");
const text = @import("text.zig");
const fixture = @import("fixture.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

test "the catalogue's entries are read in rank order with their issues, a gap having no page" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var r = text.Refusals{ .alloc = a };
    const json =
        \\[
        \\  {"rank": 4, "slug": "d", "category": "Nested/JSON", "question": "Q4?", "status": "gap", "issues": ["komira-ai/komira#9"], "extra": true},
        \\  {"rank": 1, "slug": "a", "category": "Read", "question": "Q1?", "status": "works"},
        \\  {"rank": 3, "slug": "c", "category": "Write", "question": "Q3?", "status": "partial", "issues": ["komira-ai/komira#2374", "komira-ai/other_repo-2#7"]}
        \\]
    ;
    const entries = (try cat.parseCatalogue(a, &r, json)).?;
    try t.expectEqual(@as(usize, 0), r.list.items.len);
    try t.expectEqual(@as(usize, 3), entries.len);
    try t.expectEqual(@as(u32, 1), entries[0].rank);
    try t.expectEqualStrings("a", entries[0].slug);
    try t.expectEqual(cat.Status.works, entries[0].status);
    try t.expect(entries[0].hasPage());
    try t.expectEqual(@as(usize, 0), entries[0].issues.len);
    try t.expectEqual(cat.Status.partial, entries[1].status);
    try t.expect(entries[1].hasPage());
    try t.expectEqualStrings("komira-ai/komira#2374", entries[1].issues[0].label);
    try t.expectEqualStrings("https://github.com/komira-ai/komira/issues/2374", entries[1].issues[0].url);
    try t.expectEqualStrings("https://github.com/komira-ai/other_repo-2/issues/7", entries[1].issues[1].url);
    try t.expectEqual(cat.Status.gap, entries[2].status);
    try t.expect(!entries[2].hasPage());
    try t.expectEqualStrings("Nested/JSON", entries[2].category);
    try t.expectEqualStrings("Q4?", entries[2].question);
}

test "the fixture catalogue is read whole" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    var r = text.Refusals{ .alloc = arena.allocator() };
    const entries = (try cat.parseCatalogue(arena.allocator(), &r, fixture.CATALOGUE)).?;
    try t.expectEqual(@as(usize, 4), entries.len);
}

test "a catalogue that is not a list of entries is refused with the reader's reason" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var r = text.Refusals{ .alloc = a };
    try t.expectEqual(@as(?[]const cat.Entry, null), try cat.parseCatalogue(a, &r, "not json"));
    try t.expectEqual(@as(usize, 1), r.list.items.len);
    try t.expect(std.mem.startsWith(u8, r.list.items[0], "catalogue.json: not a list of entries (rank, slug, category, question, status, issues): "));
}

test "a status other than works, partial or gap is refused with the rank" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var r = text.Refusals{ .alloc = a };
    try t.expectEqual(@as(?[]const cat.Entry, null), try cat.parseCatalogue(a, &r, "[{\"rank\": 1, \"slug\": \"a\", \"category\": \"c\", \"question\": \"q\", \"status\": \"done\"}]"));
    try t.expectEqualStrings("catalogue.json: rank 1: status done is not works, partial or gap", r.list.items[0]);
}

test "an issue that is not komira-ai/<repo>#<number> is refused with its text" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bad = [_][]const u8{ "komira#5", "komira-ai/#5", "komira-ai/x#", "komira-ai/x y#5", "komira-ai/x#5a", "komira-ai/x", "other/x#5" };
    for (bad) |issue| {
        var r = text.Refusals{ .alloc = a };
        const json = try std.fmt.allocPrint(a, "[{{\"rank\": 2, \"slug\": \"a\", \"category\": \"c\", \"question\": \"q\", \"status\": \"gap\", \"issues\": [\"{s}\"]}}]", .{issue});
        try t.expectEqual(@as(?[]const cat.Entry, null), try cat.parseCatalogue(a, &r, json));
        try t.expectEqual(@as(usize, 1), r.list.items.len);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "catalogue.json: rank 2: issue {s} is not komira-ai/<repo>#<number>", .{issue}), r.list.items[0]);
    }
}

test "names.tsv lines are a qualified name, a tab and a relative URL, and each other line is refused with its number" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var r = text.Refusals{ .alloc = a };
    const tsv = "komira.Session\tapi/s.html#komira.Session\n" ++
        "komira\tindex.html\n" ++
        "no tab here\n" ++
        "foo.bar\tx.html\n" ++
        "komira.\tx.html\n" ++
        "komira.1a\tx.html\n" ++
        "komira.a b\tx.html\n" ++
        "komira.x\t/abs.html\n" ++
        "komira.x\thttps://e.test/a\n" ++
        "komira.x\t\n" ++
        "komira.x\ta b.html\n" ++
        "\n" ++
        "komira._ok1\tz.html\n";
    const names = try cat.parseNames(a, &r, tsv);
    try t.expectEqual(@as(usize, 3), names.len);
    try t.expectEqualStrings("komira.Session", names[0].name);
    try t.expectEqualStrings("api/s.html#komira.Session", names[0].url);
    try t.expectEqual(@as(usize, 1), names[0].line);
    try t.expectEqualStrings("komira", names[1].name);
    try t.expectEqualStrings("komira._ok1", names[2].name);
    try t.expectEqual(@as(usize, 13), names[2].line);
    const want = [_][]const u8{
        "names.tsv:3: no tab here: not a qualified name, a tab and a relative URL",
        "names.tsv:4: foo.bar\tx.html: not a qualified name, a tab and a relative URL",
        "names.tsv:5: komira.\tx.html: not a qualified name, a tab and a relative URL",
        "names.tsv:6: komira.1a\tx.html: not a qualified name, a tab and a relative URL",
        "names.tsv:7: komira.a b\tx.html: not a qualified name, a tab and a relative URL",
        "names.tsv:8: komira.x\t/abs.html: not a qualified name, a tab and a relative URL",
        "names.tsv:9: komira.x\thttps://e.test/a: not a qualified name, a tab and a relative URL",
        "names.tsv:10: komira.x\t: not a qualified name, a tab and a relative URL",
        "names.tsv:11: komira.x\ta b.html: not a qualified name, a tab and a relative URL",
        "names.tsv:12: : not a qualified name, a tab and a relative URL",
    };
    try t.expectEqual(want.len, r.list.items.len);
    for (want, r.list.items) |w, got| try t.expectEqualStrings(w, got);
}

test "an empty names.tsv holds no names" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    var r = text.Refusals{ .alloc = arena.allocator() };
    try t.expectEqual(@as(usize, 0), (try cat.parseNames(arena.allocator(), &r, "")).len);
    try t.expectEqual(@as(usize, 0), r.list.items.len);
}
