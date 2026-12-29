//! skill_one_byte_edit_fails: no byte of a link of komira's skill (skill.md) can change and still pass the check
//! of `//python/docs/tasks:skill_examples_link_existing_tested_files` (tools/build/skill_links). The text as
//! written passes against its own links taken as the tested files; with any one byte of a link's destination
//! changed, it is refused.
const std = @import("std");
const t = std.testing;
const sl = @import("skill_links_lib");

const TEXT = @embedFile("skill.md");
const REPO = "https://github.com/komira-ai/komira/blob/main/";
const DISPLAY = "skills/komira/skill.md";

/// One tested example per linked file, named by its directory.
fn examplesOf(a: std.mem.Allocator, links: []const sl.Link) ![]const sl.Example {
    var out = std.ArrayList(sl.Example).empty;
    for (links) |l| {
        if (!std.mem.startsWith(u8, l.dest, REPO)) continue;
        const path = l.dest[REPO.len..];
        const files = try a.alloc([]const u8, 1);
        files[0] = path;
        try out.append(a, .{ .name = std.fs.path.dirname(path).?, .files = files });
    }
    return out.toOwnedSlice(a);
}

test "skill_one_byte_edit_fails: every byte of every link of skill.md is held by the check" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const scan = try sl.scan(a, TEXT);
    const examples = try examplesOf(a, scan.links);
    // The text links tested examples, and passes as written.
    try t.expect(examples.len > 0);
    try t.expectEqual(@as(usize, 0), (try sl.checkLinks(a, DISPLAY, TEXT, REPO, examples)).len);

    var edits: usize = 0;
    for (scan.links) |l| {
        for (l.offset..l.offset + l.dest.len) |i| {
            const edited = try a.dupe(u8, TEXT);
            edited[i] = if (edited[i] == 'Z') 'Y' else 'Z';
            const refusals = try sl.checkLinks(a, DISPLAY, edited, REPO, examples);
            if (refusals.len == 0) {
                std.debug.print("{s}: byte {d} of the link on line {d} changed, and the check still passes\n", .{ DISPLAY, i, l.line });
                return error.TestUnexpectedResult;
            }
            edits += 1;
        }
    }
    try t.expect(edits > 0);
}
