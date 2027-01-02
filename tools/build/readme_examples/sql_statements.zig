//! The rules of a SQL example's text (docs/design/task_examples_languages.md,
//! section 4, "One statement at a time"; tasks.zig applies them to the
//! `example.sql` and each `probe_<name>.sql` of a profile with `statements`).
//!
//! The SQL shell, `komira-sql` (src/sql_shell/script.mojo), splits a file at
//! each `;` outside quotes and comments, so it needs none of these rules to
//! cut a statement. They keep every example in the one shape its page shows:
//! each statement ends with `;` at the end of a line, so a reader sees where
//! each statement and its answer begin. A file is held to:
//!
//!   - the last line is a line ended by `;` and a line feed, so the last
//!     statement ends like the others (an empty file is refused too);
//!   - no single-quoted string literal (`''` is a quote inside one) and no
//!     double-quoted name spans lines, for a `;` that ends a line inside one
//!     would look like the end of a statement and is not;
//!   - no `/* ... */` comment: a SQL example uses `--` comments;
//!   - no `--` comment ends its line with `;`, alone on its line or after
//!     code, which would look like the end of a statement and is not;
//!   - no `;` outside a string, a quoted name or a comment has anything after
//!     it on its line (a space, a comment, a second statement), which would
//!     leave two statements on one line (a carriage return before the line
//!     feed is one).
//!
//! A `;`, `--` or `/*` inside a string literal or a quoted name is none of
//! these. A `;` that ends a line in the middle of a statement's code cannot be
//! told from a statement's end, and is the author's to avoid.
//!
//! Each refusal is one line, `<file>:<line>: <why>`, in file order. Pure: no
//! I/O.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The refusals of the SQL text `data` of the file named `name` (as a message
/// names it), in file order; none when it passes.
pub fn check(alloc: Allocator, name: []const u8, data: []const u8) Allocator.Error![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    var line: usize = 1;
    var i: usize = 0;
    while (i < data.len) {
        const c = data[i];
        switch (c) {
            '\n' => {
                line += 1;
                i += 1;
            },
            '\'', '"' => {
                const start = line;
                var spans = false;
                i += 1;
                while (i < data.len) : (i += 1) {
                    if (data[i] == '\n') {
                        spans = true;
                        line += 1;
                    } else if (data[i] == c) {
                        // A doubled quote is a quote of the literal, not its end.
                        if (i + 1 < data.len and data[i + 1] == c) {
                            i += 1;
                        } else {
                            i += 1;
                            break;
                        }
                    }
                }
                if (spans) {
                    const what = if (c == '\'') "a string literal that spans lines: a SQL example keeps each string on one line" else "a quoted name that spans lines: a SQL example keeps each name on one line";
                    try out.append(alloc, try std.fmt.allocPrint(alloc, "{s}:{d}: {s}", .{ name, start, what }));
                }
            },
            '/' => {
                if (i + 1 < data.len and data[i + 1] == '*') {
                    const start = line;
                    i += 2;
                    while (i < data.len and !(data[i] == '*' and i + 1 < data.len and data[i + 1] == '/')) : (i += 1) {
                        if (data[i] == '\n') line += 1;
                    }
                    i = @min(i + 2, data.len);
                    try out.append(alloc, try std.fmt.allocPrint(alloc, "{s}:{d}: a /* */ comment: a SQL example uses -- comments", .{ name, start }));
                } else {
                    i += 1;
                }
            },
            '-' => {
                if (i + 1 < data.len and data[i + 1] == '-') {
                    const end = std.mem.indexOfScalarPos(u8, data, i, '\n') orelse data.len;
                    if (data[end - 1] == ';') {
                        try out.append(alloc, try std.fmt.allocPrint(alloc, "{s}:{d}: a -- comment that ends its line with ;: a SQL example does not end a comment with ;", .{ name, line }));
                    }
                    i = end;
                } else {
                    i += 1;
                }
            },
            ';' => {
                if (i + 1 < data.len and data[i + 1] != '\n') {
                    try out.append(alloc, try std.fmt.allocPrint(alloc, "{s}:{d}: a ; followed by more on its line: a SQL example ends a statement with ; at the end of its line, and puts nothing after it", .{ name, line }));
                    // One refusal per line: skip to its end.
                    i = std.mem.indexOfScalarPos(u8, data, i, '\n') orelse data.len;
                } else {
                    i += 1;
                }
            },
            else => i += 1,
        }
    }
    if (lastLineRefusal(data)) |last| {
        try out.append(alloc, try std.fmt.allocPrint(alloc, "{s}:{d}: the last line is not a line ended by ; and a line feed: a SQL example ends each statement with ; at the end of a line, and the file with a line feed", .{ name, last }));
    }
    return out.toOwnedSlice(alloc);
}

/// The number of the last line of `data`, when it is not a line ended by `;`
/// and a line feed (1 for an empty file); null when it is one.
fn lastLineRefusal(data: []const u8) ?usize {
    const lines = std.mem.count(u8, data, "\n");
    if (data.len == 0) return 1;
    if (data[data.len - 1] != '\n') return lines + 1;
    if (data.len < 2 or data[data.len - 2] != ';') return lines;
    return null;
}
