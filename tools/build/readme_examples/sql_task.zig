//! `run-sql-task`: one example of the SQL task tree, or one of its probes,
//! run by the SQL shell as a reader runs it
//! (docs/design/task_examples_languages.md, section 4).
//!
//!   tool run-sql-task --program <komira-sql> --libkomira <libkomira> --tree <dir>
//!       --display <tree name> --scratch <dir> --out <file>
//!       (--task <rank>-<slug> | --probe <rank>-<slug>/<name>) [--expect-failure <line>]
//!
//! It copies the program of <tree>/<task> (`example.sql`, or
//! `probe_<name>.sql`) as `example.sql` into a new empty folder under
//! <scratch>, and runs `<komira-sql> --libkomira <libkomira> -f example.sql`
//! there, with an environment of `TMPDIR` (a folder of its own under
//! <scratch>), `LC_ALL=C` and `TZ=UTC0` and nothing else. An example must
//! exit 0, and what it writes to stdout must be <tree>/<task>/expected_output.txt
//! byte for byte. A probe must be refused (exit 1), and what it writes to
//! stderr must be <tree>/<task>/probe_<name>.error.txt byte for byte.
//!
//! The verdict is one line, a refusal, or none. With D the display name and
//! the task folder, `D/<task>`:
//!
//!   D/expected_output.txt:<n>: expected "<line>", printed "<line>"
//!   D/example.sql: exited <code>: <the first line of its stderr>
//!   D/<file>: killed by signal <n>
//!   D/<file>: stopped without exiting
//!   D/probe_<name>.sql: ran to the end, but probe_<name>.error.txt says it fails with "<line>": ...
//!   D/probe_<name>.sql: exited <code>, and a probe is refused (exit 1): <line>
//!   D/probe_<name>.error.txt:<n>: expected "<line>", printed "<line>"
//!
//! (`missing` stands for a line past the end of a text.) The detail (both
//! texts of a differing output, the run's other stream) is printed before
//! the verdict, which is the last line. Without --expect-failure the run
//! exits 0 and writes `passed` to <out> when there is no refusal, and exits 1
//! otherwise. With it, the run passes only when the refusal is that line,
//! and writes `FAILED AS EXPECTED: <line>` to <out>.
//!
//! The verdicts are pure (this file); cli.zig reads the files and runs the
//! program.

const std = @import("std");
const Allocator = std.mem.Allocator;
const output = @import("output.zig");
const expect_failure = @import("expect_failure.zig");

pub const example_file = "example.sql";
pub const expected_file = "expected_output.txt";

/// What the program did: how it ended, and its two streams.
pub const Run = struct {
    end: expect_failure.End,
    stdout: []const u8,
    stderr: []const u8,
};

/// A refusal: its one line, and the detail printed before it.
pub const Verdict = struct {
    line: []const u8,
    detail: []const u8,
};

/// The first line of `s`, without its line feed.
pub fn firstLine(s: []const u8) []const u8 {
    const end = std.mem.indexOfScalar(u8, s, '\n') orelse s.len;
    return s[0..end];
}

/// `s`, whole, for the detail of a verdict: a line feed added when it has
/// none at its end, nothing when it is empty.
fn shown(a: Allocator, name: []const u8, s: []const u8) Allocator.Error![]const u8 {
    if (s.len == 0) return "";
    const lf: []const u8 = if (s[s.len - 1] == '\n') "" else "\n";
    return std.fmt.allocPrint(a, "--- {s} ---\n{s}{s}--- end ---\n", .{ name, s, lf });
}

fn both(a: Allocator, run: Run) Allocator.Error![]const u8 {
    return std.mem.concat(a, u8, &.{ try shown(a, "stdout", run.stdout), try shown(a, "stderr", run.stderr) });
}

/// The verdict of output.compare: its first line, and the rest as detail.
fn compared(a: Allocator, display: []const u8, want: []const u8, got: []const u8) Allocator.Error!?Verdict {
    const text = (try output.compare(a, display, want, got)) orelse return null;
    const line = firstLine(text);
    return .{ .line = line, .detail = text[line.len + 1 ..] };
}

/// The verdict of a run that did not exit: killed by a signal, or stopped.
fn notExited(a: Allocator, display: []const u8, file: []const u8, run: Run) Allocator.Error!Verdict {
    const line = switch (run.end) {
        .signal => |s| try std.fmt.allocPrint(a, "{s}/{s}: killed by signal {d}", .{ display, file, s }),
        else => try std.fmt.allocPrint(a, "{s}/{s}: stopped without exiting", .{ display, file }),
    };
    return .{ .line = line, .detail = try both(a, run) };
}

/// The verdict of the example of the task folder `display` (`D/<task>`)
/// that ran as `run`, held to the expected output `want`; null when it
/// passed.
pub fn exampleVerdict(a: Allocator, display: []const u8, run: Run, want: []const u8) Allocator.Error!?Verdict {
    switch (run.end) {
        .exited => |code| {
            if (code == 0) {
                const where = try std.fmt.allocPrint(a, "{s}/{s}", .{ display, expected_file });
                const v = (try compared(a, where, want, run.stdout)) orelse return null;
                return .{ .line = v.line, .detail = try std.mem.concat(a, u8, &.{ v.detail, try shown(a, "stderr", run.stderr) }) };
            }
            return .{
                .line = try std.fmt.allocPrint(a, "{s}/{s}: exited {d}: {s}", .{ display, example_file, code, firstLine(run.stderr) }),
                .detail = try both(a, run),
            };
        },
        else => return try notExited(a, display, example_file, run),
    }
}

/// The verdict of the probe `name` of the task folder `display` that ran as
/// `run`, held to its error text `want` (the whole of probe_<name>.error.txt);
/// null when it was refused with exactly that text.
pub fn probeVerdict(a: Allocator, display: []const u8, name: []const u8, run: Run, want: []const u8) Allocator.Error!?Verdict {
    const file = try std.fmt.allocPrint(a, "probe_{s}.sql", .{name});
    switch (run.end) {
        .exited => |code| {
            if (code == 0) {
                return .{
                    .line = try std.fmt.allocPrint(
                        a,
                        "{s}/{s}: ran to the end, but probe_{s}.error.txt says it fails with \"{s}\": " ++
                            "if komira does this now, update the page, its catalogue status and the probe",
                        .{ display, file, name, firstLine(want) },
                    ),
                    .detail = try both(a, run),
                };
            }
            if (code != 1) {
                return .{
                    .line = try std.fmt.allocPrint(a, "{s}/{s}: exited {d}, and a probe is refused (exit 1): {s}", .{ display, file, code, firstLine(run.stderr) }),
                    .detail = try both(a, run),
                };
            }
            const where = try std.fmt.allocPrint(a, "{s}/probe_{s}.error.txt", .{ display, name });
            const v = (try compared(a, where, want, run.stderr)) orelse return null;
            return .{ .line = v.line, .detail = try std.mem.concat(a, u8, &.{ v.detail, try shown(a, "stdout", run.stdout) }) };
        },
        else => return try notExited(a, display, file, run),
    }
}

/// Whether the run passes: with no `expected` refusal, when there is no
/// verdict; with one, when the verdict is exactly that line.
pub fn passes(expected: ?[]const u8, verdict: ?Verdict) bool {
    const want = expected orelse return verdict == null;
    const v = verdict orelse return false;
    return std.mem.eql(u8, v.line, want);
}

/// What the run prints: the detail and the verdict's line, and, when it was
/// to fail with `expected` and did not, why.
pub fn report(a: Allocator, expected: ?[]const u8, verdict: ?Verdict) Allocator.Error![]const u8 {
    if (passes(expected, verdict)) return "";
    if (expected) |want| {
        const v = verdict orelse return std.fmt.allocPrint(a, "run-sql-task: the run passed; it must fail with: {s}\n", .{want});
        return std.fmt.allocPrint(a, "{s}{s}\nrun-sql-task: it must fail with: {s}\n", .{ v.detail, v.line, want });
    }
    const v = verdict.?;
    return std.fmt.allocPrint(a, "{s}{s}\n", .{ v.detail, v.line });
}

/// A task folder's name: one path part, not `.` or `..`.
pub fn isName(s: []const u8) bool {
    if (s.len == 0 or std.mem.eql(u8, s, ".") or std.mem.eql(u8, s, "..")) return false;
    return std.mem.indexOfScalar(u8, s, '/') == null;
}

/// `<task>/<name>` as its two names, or null when it is not two names.
pub fn splitProbe(s: []const u8) ?struct { task: []const u8, name: []const u8 } {
    const slash = std.mem.indexOfScalar(u8, s, '/') orelse return null;
    const task = s[0..slash];
    const name = s[slash + 1 ..];
    if (!isName(task) or !isName(name)) return null;
    return .{ .task = task, .name = name };
}
