//! The rules of a task page (`page.md` of a task directory; tasks.zig
//! checks the directory and the catalogue, docs/tasks/README.md says how a
//! page is written). A page that holds no include marker and links a file
//! of its directory links its files,
//! `[example.py](example.py)`, in the form docblocks reads, and a fence of
//! any profile's code word on it says `ignore (<reason>)` (include.zig says
//! what such a page is held to). Every other page shows its
//! files through include markers, held by the same rules, from the same
//! code, as a package README's: the task row of include.zig's rule table for
//! the profile of the tree (profiles.zig; its files are those of the task
//! directory, named alone; the profile's program is shown in the profile's
//! fence word and `.txt` in ```text; it shows the profile's example and
//! `expected_output.txt`; a fence of any profile's code word that shows no
//! file gives a not-tested reason; a near miss of such a word is refused by
//! name). Its own rules are the first line,
//! `# ` and the task's question, and, for a profile with steps, that the page
//! holds them (profiles.zig) word for word as whole consecutive lines, once.
//!
//! Each refusal names `<page>:<line>`. The marker words are markers.zig's,
//! the one place they are spelled.

const std = @import("std");
const md = @import("markdown");
const include = @import("include.zig");
const profiles = @import("profiles.zig");
const Allocator = std.mem.Allocator;

/// A file of a task directory: its name and its bytes, null for a
/// subdirectory.
pub const File = struct {
    name: []const u8,
    data: ?[]const u8,
};

/// The marker words (markers.zig).
pub const MARKERS = include.MARKERS;

/// The files of a task directory a page may show: every file, by its name
/// (a subdirectory is none; tasks.zig refuses it).
pub fn listed(alloc: Allocator, files: []const File) Allocator.Error![]const include.Listed {
    var out = std.ArrayList(include.Listed).empty;
    for (files) |f| {
        const data = f.data orelse continue;
        try out.append(alloc, .{ .path = f.name, .data = data });
    }
    return out.toOwnedSlice(alloc);
}

/// Appends to `refusals` each refusal of the page text `page`, named
/// `page_name`, of a tree of the profile `profile`, for the task whose
/// question is `question` and whose directory holds `files`.
pub fn check(alloc: Allocator, profile: *const profiles.Profile, refusals: *std.ArrayList([]const u8), page_name: []const u8, question: []const u8, page: []const u8, files: []const File) Allocator.Error!void {
    const lines = try md.splitLines(alloc, page);
    const title = try std.mem.concat(alloc, u8, &.{ "# ", question });
    if (lines.len == 0 or !std.mem.eql(u8, lines[0], title)) {
        try refusals.append(alloc, try std.fmt.allocPrint(alloc, "{s}:1: the first line is not \"{s}\"", .{ page_name, title }));
    }
    const c = try include.check(alloc, include.taskKind(profile), page, page_name, try listed(alloc, files));
    try refusals.appendSlice(alloc, c.refusals);
    if (profile.steps) |steps| {
        switch (try stepsHeld(alloc, lines, steps)) {
            0 => try refusals.append(alloc, try std.fmt.allocPrint(alloc, "{s}: the page does not hold the steps every {s} page shows, word for word (profiles.zig)", .{ page_name, profile.name })),
            1 => {},
            else => try refusals.append(alloc, try std.fmt.allocPrint(alloc, "{s}: the page holds the steps every {s} page shows more than once", .{ page_name, profile.name })),
        }
    }
}

/// How many times the lines of `steps` (whole lines, each ended by a line
/// feed) stand in `lines` as consecutive whole lines.
fn stepsHeld(alloc: Allocator, lines: []const []const u8, steps: []const u8) Allocator.Error!usize {
    const body = if (steps.len > 0 and steps[steps.len - 1] == '\n') steps[0 .. steps.len - 1] else steps;
    var want = std.ArrayList([]const u8).empty;
    var it = std.mem.splitScalar(u8, body, '\n');
    while (it.next()) |l| try want.append(alloc, l);
    var n: usize = 0;
    if (lines.len < want.items.len) return 0;
    for (0..lines.len - want.items.len + 1) |at| {
        for (want.items, 0..) |w, k| {
            if (!std.mem.eql(u8, lines[at + k], w)) break;
        } else n += 1;
    }
    return n;
}
