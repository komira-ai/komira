//! `migrate` and `migrate --verify` over the migrated README of src/anomaly:
//! the fixture of tests//functional/readme_examples/source_first, whose files
//! that library compiles and runs. Its own test target,
//! `:readme_examples_fixture_unit`, reads the fixture from the tests cell, so
//! it is declared only where that cell exists (BUCK); main.zig does not import
//! this file, so the welded `:readme_examples_unit` reads nothing from that
//! cell.

const std = @import("std");
const inc = @import("include.zig");
const mig = @import("migrate.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

const DISPLAY = "src/anomaly/README.md";

const Fixture = struct {
    inline_readme: []const u8,
    readme: []const u8,
    files: []const inc.Listed,
};

fn fixture(a: std.mem.Allocator) !Fixture {
    const work = try std.process.getEnvVarOwned(a, "KOMIRA_TEST_WORK");
    const dir = try std.fs.path.join(a, &.{ work, "anomaly" });
    var d = try std.fs.cwd().openDir(dir, .{});
    defer d.close();
    var files = std.ArrayList(inc.Listed).empty;
    for (1..5) |n| {
        const path = try mig.fileName(a, n);
        try files.append(a, .{ .path = path, .data = try d.readFileAlloc(a, path, 1 << 20) });
    }
    return .{
        .inline_readme = try d.readFileAlloc(a, "inline.md", 1 << 20),
        .readme = try d.readFileAlloc(a, "README.md", 1 << 20),
        .files = files.items,
    };
}

test "migrate of src/anomaly's README is the fixture, byte for byte" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f = try fixture(a);
    const m = switch (try mig.migrate(a, f.inline_readme, DISPLAY)) {
        .migrated => |m| m,
        .refused => |why| {
            std.debug.print("refused: {s}\n", .{why});
            return error.TestUnexpectedResult;
        },
    };
    try t.expectEqualStrings(f.readme, m.readme);
    try t.expectEqual(f.files.len, m.files.len);
    for (f.files, m.files) |want, got| {
        try t.expectEqualStrings(want.path, got.path);
        try t.expectEqualStrings(want.data, got.data);
    }
}

test "migrate --verify proves the fixture: fresh, the same programs, the README changed only inside its examples" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f = try fixture(a);
    const refused = try mig.verify(a, f.inline_readme, DISPLAY, f.readme, f.files);
    try t.expectEqualStrings("", try std.mem.join(a, "\n", refused));
}

test "migrate --verify refuses one extra edit of the prose, naming its line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f = try fixture(a);
    const edited = try std.mem.replaceOwned(u8, a, f.readme, "A series is checked before", "A series is validated before");
    const refused = try mig.verify(a, f.inline_readme, DISPLAY, edited, f.files);
    try t.expectEqualStrings("src/anomaly/README.md:20: the migrated README differs from the old one outside the examples:" ++
        " `A series is validated before anything computes on it:` where the old one has `A series is checked before anything computes on it:` (its line 20)", try std.mem.join(a, "\n", refused));
}

test "migrate --verify refuses a changed assert in a file and its fence, naming the file's line and the README's" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f = try fixture(a);
    const from = "assert_equal(good.validate(), SERIES_OK)";
    const to = "assert_equal(good.validate(), SERIES_REJECT_UNORDERED)";
    // Both changed, so the README is fresh: only the proof can tell.
    const readme = try std.mem.replaceOwned(u8, a, f.readme, from, to);
    const files = try a.dupe(inc.Listed, f.files);
    files[0].data = try std.mem.replaceOwned(u8, a, files[0].data, from, to);
    const refused = try mig.verify(a, f.inline_readme, DISPLAY, readme, files);
    try t.expectEqualStrings("src/anomaly/examples/example_1.mojo:9: not the program the gate runs today for the example at src/anomaly/README.md:23:" ++
        " `" ++ to ++ "` where that program has `" ++ from ++ "`\n" ++
        "src/anomaly/README.md:32: the example from old line 23 shows other code than it ran: `" ++ to ++ "` where the old README has `" ++ from ++ "`", try std.mem.join(a, "\n", refused));
}

test "migrate --verify refuses a missing file and one no example has" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f = try fixture(a);
    const files = [_]inc.Listed{ f.files[0], f.files[1], f.files[2], .{ .path = "examples/notes.txt", .data = "x\n" } };
    const refused = try mig.verify(a, f.inline_readme, DISPLAY, f.readme, &files);
    try t.expectEqualStrings("src/anomaly/README.md:98: include examples/example_4.mojo: no such example: the library's readme_examples (its BUCK file) lists no examples/example_4.mojo\n" ++
        "src/anomaly/README.md: examples/notes.txt is listed in readme_examples and no <!-- include examples/notes.txt --> shows it\n" ++
        "src/anomaly/README.md: examples/notes.txt is no example's file: the old README has 4 examples, so the files are example_1 to example_4\n" ++
        "src/anomaly/README.md: examples/example_4.mojo, the example at line 90, is missing", try std.mem.join(a, "\n", refused));
}

test "migrate --verify refuses an include naming another example's file" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f = try fixture(a);
    // The first two includes swapped, with their fences: fresh, but out of order.
    const one = "<!-- include examples/example_1.mojo -->";
    const two = "<!-- include examples/example_2.mojo -->";
    var readme = try std.mem.replaceOwned(u8, a, f.readme, one, "@ONE@");
    readme = try std.mem.replaceOwned(u8, a, readme, two, one);
    readme = try std.mem.replaceOwned(u8, a, readme, "@ONE@", two);
    // The fences now show the other file, so fill would rewrite both: stale.
    const refused = try mig.verify(a, f.inline_readme, DISPLAY, readme, f.files);
    const text = try std.mem.join(a, "\n", refused);
    try t.expect(std.mem.indexOf(u8, text, "src/anomaly/README.md:22: the include of the example at old line 23 names examples/example_2.mojo, not examples/example_1.mojo") != null);
    try t.expect(std.mem.indexOf(u8, text, "src/anomaly/README.md:44: the include of the example at old line 42 names examples/example_1.mojo, not examples/example_2.mojo") != null);
    try t.expect(std.mem.indexOf(u8, text, "is stale") != null);
}
