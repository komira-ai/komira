//! The list of the generated libraries whose sources are still committed
//! (transition.bzl, built as `:transition`), held sorted, with no repeat, and made
//! of library labels. The first cases run `check` over made-up lists; the last test
//! runs it over the real one and prints what is left to convert.
const std = @import("std");
const t = std.testing;

pub const Problem = error{ Unsorted, Duplicate, NotALabel, GeneratedTarget };

fn isLabel(l: []const u8) bool {
    const cell_end = std.mem.indexOf(u8, l, "//") orelse return false;
    if (cell_end == 0) return false;
    for (l[0..cell_end]) |c| if (!std.ascii.isLower(c)) return false;
    const colon = std.mem.lastIndexOfScalar(u8, l, ':') orelse return false;
    if (colon < cell_end + 2 or colon + 1 >= l.len) return false;
    for (l[colon + 1 ..]) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_')) return false;
    return true;
}

/// Holds the list (`listing`: one label per line) to its rules.
pub fn check(listing: []const u8) Problem!void {
    var prev: []const u8 = "";
    var lines = std.mem.splitScalar(u8, listing, '\n');
    while (lines.next()) |l| {
        if (l.len == 0) continue;
        if (!isLabel(l)) return error.NotALabel;
        // `<name>_gen` and `<name>_fresh` are made by the rule; the list names the library.
        if (std.mem.endsWith(u8, l, "_gen") or std.mem.endsWith(u8, l, "_fresh")) return error.GeneratedTarget;
        switch (std.mem.order(u8, prev, l)) {
            .lt => {},
            .eq => return error.Duplicate,
            .gt => return error.Unsorted,
        }
        prev = l;
    }
}

test "a sorted list of library labels is well formed, and so is the empty one" {
    try check("komira//src/a:a\nkomira//src/b:b\nkomira//tools/x:y\n");
    try check("");
}

test "a list out of order, with a repeat, or with something that is not a library label is refused" {
    try t.expectError(error.Unsorted, check("komira//src/b:b\nkomira//src/a:a\n"));
    try t.expectError(error.Duplicate, check("komira//src/a:a\nkomira//src/a:a\n"));
    try t.expectError(error.NotALabel, check("src/a:a\n"));
    try t.expectError(error.NotALabel, check("komira//src/a\n"));
    try t.expectError(error.NotALabel, check("komira//src/a:\n"));
    try t.expectError(error.NotALabel, check("komira//src/a:a b\n"));
    try t.expectError(error.GeneratedTarget, check("komira//src/a:a_gen\n"));
    try t.expectError(error.GeneratedTarget, check("komira//src/a:a_fresh\n"));
}

test "the real list is well formed; what it names is still to convert" {
    const work = try std.process.getEnvVarOwned(t.allocator, "KOMIRA_TEST_WORK");
    defer t.allocator.free(work);
    var dir = try std.fs.openDirAbsolute(work, .{});
    defer dir.close();
    const listing = try dir.readFileAlloc(t.allocator, "committed.txt", 1 << 20);
    defer t.allocator.free(listing);
    std.debug.print("generated libraries whose sources are still committed:\n{s}", .{listing});
    try check(listing);
}
