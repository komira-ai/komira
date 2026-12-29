//! The profile table (profiles.zig): its rows in the site's tab order, the
//! lookup by name and the sentence that lists the names.

const std = @import("std");
const profiles = @import("profiles.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

test "the table has a row for sql, python, typescript and mojo, in the order of the site's tabs" {
    const want = [_][]const u8{ "sql", "python", "typescript", "mojo" };
    try t.expectEqual(want.len, profiles.PROFILES.len);
    for (want, profiles.PROFILES) |w, p| try t.expectEqualStrings(w, p.name);
}

test "each row names its tree, program, probe extension, fence word and near miss" {
    const cases = [_]struct { name: []const u8, tree: ?[]const u8, example: []const u8, ext: []const u8, word: []const u8, near: []const u8 }{
        .{ .name = "sql", .tree = "python/docs/sql_tasks", .example = "example.sql", .ext = ".sql", .word = "sql", .near = "SQL" },
        .{ .name = "python", .tree = "python/docs/tasks", .example = "example.py", .ext = ".py", .word = "python", .near = "py" },
        .{ .name = "typescript", .tree = "node/docs/tasks", .example = "example.ts", .ext = ".ts", .word = "typescript", .near = "ts" },
        .{ .name = "mojo", .tree = null, .example = "example.mojo", .ext = ".mojo", .word = "mojo", .near = "Mojo" },
    };
    for (cases) |c| {
        const p = profiles.named(c.name).?;
        try t.expectEqualStrings(c.name, p.name);
        try t.expectEqualStrings(c.example, p.example);
        try t.expectEqualStrings(c.ext, p.ext);
        try t.expectEqualStrings(c.word, p.word);
        try t.expectEqualStrings(c.near, p.near_miss);
        if (c.tree) |tree| {
            try t.expectEqualStrings(tree, p.tree.?);
        } else {
            try t.expectEqual(@as(?[]const u8, null), p.tree);
        }
    }
}

test "no two profiles share a tree, each program ends in its extension, and the file names every profile shares are the design's" {
    for (profiles.PROFILES, 0..) |p, i| {
        for (profiles.PROFILES[i + 1 ..]) |q| {
            if (p.tree != null and q.tree != null) try t.expect(!std.mem.eql(u8, p.tree.?, q.tree.?));
        }
        try t.expect(std.mem.endsWith(u8, p.example, p.ext));
    }
    try t.expectEqualStrings("expected_output.txt", profiles.EXPECTED);
    try t.expectEqualStrings("page.md", profiles.PAGE);
    try t.expectEqualStrings("probe_", profiles.PROBE);
    try t.expectEqualStrings(".error.txt", profiles.PROBE_ERROR);
}

test "a profile is found by its exact name, and its index is its place in the table" {
    try t.expectEqual(@as(?*const profiles.Profile, null), profiles.named("Python"));
    try t.expectEqual(@as(?*const profiles.Profile, null), profiles.named("go"));
    try t.expectEqual(@as(?*const profiles.Profile, null), profiles.named(""));
    for (profiles.PROFILES, 0..) |p, i| {
        try t.expectEqual(i, profiles.indexOf(profiles.named(p.name).?));
    }
}

test "the names are listed as a sentence says them" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("sql, python, typescript or mojo", try profiles.list(arena.allocator()));
}

test "only the sql profile has shared files, steps and statement rules, and its steps are five whole lines" {
    for (profiles.PROFILES) |p| {
        const is_sql = std.mem.eql(u8, p.name, "sql");
        try t.expectEqual(is_sql, p.shared.len == 2);
        try t.expectEqual(is_sql, p.steps != null);
        try t.expectEqual(is_sql, p.statements);
    }
    const sql = profiles.named("sql").?;
    try t.expectEqualStrings("run_sql.py", sql.shared[0].name);
    try t.expectEqualStrings("../run_sql.py", sql.shared[0].link);
    try t.expectEqualStrings("run_sql.ts", sql.shared[1].name);
    try t.expectEqualStrings("../../../../node/docs/run_sql.ts", sql.shared[1].link);
    const steps = sql.steps.?;
    try t.expectEqual(@as(usize, 5), std.mem.count(u8, steps, "\n"));
    try t.expect(steps[steps.len - 1] == '\n');
    try t.expect(std.mem.indexOf(u8, steps, "\r") == null);
    // Each shared file's link ends in its name after a `/`, and no shared name has a `/`.
    for (sql.shared) |sh| {
        try t.expect(std.mem.endsWith(u8, sh.link, sh.name));
        try t.expectEqual(@as(u8, '/'), sh.link[sh.link.len - sh.name.len - 1]);
        try t.expect(std.mem.indexOfScalar(u8, sh.name, '/') == null);
    }
}
