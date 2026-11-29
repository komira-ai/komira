//! The checker's profile of each form (docs/design/task_examples_languages.md,
//! section 6): the settings a task tree is held to, one row per form, in the
//! order the site draws its tabs. A profile names the tree that holds the
//! form's task directories (null while the form has none), the file its
//! example is, the extension of its probes, the fence word that shows it and
//! the near-miss word of that fence that a task page refuses by name.
//!
//! Every profile has the same other files: `expected_output.txt` (shown in a
//! ```text fence), `page.md`, and `probe_<name>.error.txt` beside each probe.
//! The rules that read a profile are tasks.zig (the directory and the
//! catalogue), task_page.zig and include.zig (the page). Pure: no I/O.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Profile = struct {
    /// The form's name: its key in a catalogue entry's `forms`, and the
    /// value of `--profile`.
    name: []const u8,
    /// The directory, from the repository root, whose subdirectories are the
    /// form's task directories; null while the form has no tree.
    tree: ?[]const u8,
    /// The file a task directory's program is.
    example: []const u8,
    /// The extension of the program and of a probe's program.
    ext: []const u8,
    /// The fence word that shows the program.
    word: []const u8,
    /// A spelling of that word a task page refuses, naming `word` instead.
    near_miss: []const u8,
};

/// The file every task directory holds beside its program, and the page.
pub const EXPECTED = "expected_output.txt";
pub const PAGE = "page.md";
/// A probe is `probe_<name><ext>` with `probe_<name>.error.txt`.
pub const PROBE = "probe_";
pub const PROBE_ERROR = ".error.txt";

/// Every profile, in the order of the site's tabs.
pub const PROFILES = [_]Profile{
    .{ .name = "sql", .tree = null, .example = "example.sql", .ext = ".sql", .word = "sql", .near_miss = "SQL" },
    .{ .name = "python", .tree = "python/docs/tasks", .example = "example.py", .ext = ".py", .word = "python", .near_miss = "py" },
    .{ .name = "typescript", .tree = "node/docs/tasks", .example = "example.ts", .ext = ".ts", .word = "typescript", .near_miss = "ts" },
    .{ .name = "mojo", .tree = null, .example = "example.mojo", .ext = ".mojo", .word = "mojo", .near_miss = "Mojo" },
};

/// The profile named `name`, or null.
pub fn named(name: []const u8) ?*const Profile {
    for (PROFILES, 0..) |p, i| {
        if (std.mem.eql(u8, p.name, name)) return &PROFILES[i];
    }
    return null;
}

/// The position of `p` in PROFILES (the profile of that name).
pub fn indexOf(p: *const Profile) usize {
    for (PROFILES, 0..) |q, i| {
        if (std.mem.eql(u8, q.name, p.name)) return i;
    }
    unreachable;
}

/// The profile names as a sentence says them: `sql, python, typescript or mojo`.
pub fn list(alloc: Allocator) Allocator.Error![]const u8 {
    var out = std.ArrayList(u8).empty;
    for (PROFILES, 0..) |p, i| {
        if (i > 0) try out.appendSlice(alloc, if (i + 1 == PROFILES.len) " or " else ", ");
        try out.appendSlice(alloc, p.name);
    }
    return out.toOwnedSlice(alloc);
}
