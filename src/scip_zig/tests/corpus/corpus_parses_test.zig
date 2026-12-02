//! The corpus of scip_zig is Zig of the release it names on its first line:
//! the compiler this test is built with is that release, and that release's
//! own parser reads the corpus with no error.

const std = @import("std");
const builtin = @import("builtin");

const corpus = @embedFile("langref_forms.zig");

test "the compiler is the release the corpus names" {
    try std.testing.expectEqualStrings("0.12.0", builtin.zig_version_string);
    try std.testing.expect(std.mem.startsWith(u8, corpus, "//! zig-version: " ++ builtin.zig_version_string ++ "\n"));
}

test "the pinned release's parser reads the corpus with no error" {
    var tree = try std.zig.Ast.parse(std.testing.allocator, corpus, .zig);
    defer tree.deinit(std.testing.allocator);
    for (tree.errors) |e| {
        std.debug.print("corpus error at token {d}: {s}\n", .{ e.token, @tagName(e.tag) });
    }
    try std.testing.expectEqual(@as(usize, 0), tree.errors.len);
}
