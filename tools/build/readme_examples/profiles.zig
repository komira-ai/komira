//! The checker's profile of each form (docs/design/task_examples_languages.md,
//! section 6): the settings a task tree is held to, one row per form, in the
//! order the site draws its tabs. A profile names the tree that holds the
//! form's task directories (null while the form has none), the file its
//! example is, the extension of its probes, the fence word that shows it and
//! the near-miss word of that fence that a task page refuses by name. A
//! profile may also name shared files, which every page of its tree shows
//! though they live outside the task directories (the `sql` profile's two
//! files that run its statements), a steps text every page holds word for
//! word, and the statement rules of its example (sql_statements.zig).
//!
//! Every profile has the same other files: `expected_output.txt` (shown in a
//! ```text fence), `page.md`, and `probe_<name>.error.txt` beside each probe.
//! The rules that read a profile are tasks.zig (the directory and the
//! catalogue), task_page.zig and include.zig (the page). Pure: no I/O.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A file every page of a profile shows, kept once for the whole tree beside
/// the task directories (`run_sql.py`), and not in any of them.
pub const Shared = struct {
    /// The file's name, as an include names it (no `/`).
    name: []const u8,
    /// The extension an include of it has, and the fence word that shows it.
    ext: []const u8,
    word: []const u8,
};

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
    /// The files every page of the tree shows beside its example and its
    /// expected output, each held to the file byte for byte; none for most.
    shared: []const Shared = &.{},
    /// The text, whole lines each ended by a line feed, that every page of
    /// the tree holds word for word as consecutive lines, once; null for none.
    steps: ?[]const u8 = null,
    /// Whether the example and every probe program are held to the statement
    /// rules of sql_statements.zig (one statement a line-ending `;` ends).
    statements: bool = false,
};

/// The file every task directory holds beside its program, and the page.
pub const EXPECTED = "expected_output.txt";
pub const PAGE = "page.md";
/// A probe is `probe_<name><ext>` with `probe_<name>.error.txt`.
pub const PROBE = "probe_";
pub const PROBE_ERROR = ".error.txt";

/// The steps every SQL page holds (docs/design/task_examples_languages.md,
/// section 4): how a reader runs the statements with the two shared files.
pub const SQL_STEPS =
    \\To run the statements:
    \\
    \\1. Save them as `example.sql` in an empty folder.
    \\2. Python: run `pip install komira`, save the lines below as `run_sql.py` in that folder, and run `python run_sql.py` there.
    \\3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (the lines use top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save the lines below as `run_sql.ts`, and run `node run_sql.ts` there.
++ "\n";

/// Every profile, in the order of the site's tabs.
pub const PROFILES = [_]Profile{
    .{
        .name = "sql",
        .tree = "python/docs/sql_tasks",
        .example = "example.sql",
        .ext = ".sql",
        .word = "sql",
        .near_miss = "SQL",
        .shared = &.{
            .{ .name = "run_sql.py", .ext = ".py", .word = "python" },
            .{ .name = "run_sql.ts", .ext = ".ts", .word = "typescript" },
        },
        .steps = SQL_STEPS,
        .statements = true,
    },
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
