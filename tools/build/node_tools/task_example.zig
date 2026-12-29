// Why Zig: build tools are Zig (tools/build/README.md). The TypeScript task
// examples (docs/design/task_examples_languages.md, section 4) are run by
// node_act, beside the install test whose install step they share.
//! node_act run-task-example: one task example of the TypeScript tree, or one
//! of its probes, run as a user gets the package.
//!
//!   node_act run-task-example --node <dir> --libs <dir> --npm <dir> --tsc <dir>
//!       [--out <file>] --tree <dir> --display <tree name> --install <tgz>
//!       [--tarball <tgz>]... (--task <rank>-<slug> | --probe <rank>-<slug>/<name>)
//!       [--expect-failure <line>]
//!
//! It installs the tarballs into an empty project as install-test does
//! (`installProject`), copies the program (`example.ts`, or `probe_<name>.ts`)
//! of <tree>/<task> into the project, type-checks it with the `tsc` of <tsc>
//! (a node_modules directory holding typescript/), and runs it with the pinned
//! node from a new empty folder through a small ES module that imports the
//! file inside try/catch and writes what it threw to a JSON file. A task is
//! held to its expected_output.txt byte for byte; a probe is held to the one
//! line of its probe_<name>.error.txt, `<name>: <message>` of the error the
//! import rejects with.
//!
//! The verdict is one line, a refusal, or none. With D the display name and
//! the task folder, `D/<task>`:
//!
//!   D/<file>:<line>:<col>: <tsc's message>      a type error (tsc's first line)
//!   D/example.ts:<line>: threw <name>: <message>   the example threw
//!   D/<file>: exited <code>                     it exited non-zero, or wrote no result
//!   D/expected_output.txt:<n>: expected "<line>", printed "<line>"
//!   D/probe_<name>.ts: ran to the end, but probe_<name>.error.txt says ...
//!   D/probe_<name>.error.txt:1: expected "<line>", threw "<line>"
//!   D/probe_<name>.ts: threw <name>: <message>, and a probe fails for ...
//!   install: <reason>                           the install step failed
//!
//! SQL mode (`--sql <run_sql.ts> --sql-display <name>`, no --task or --probe)
//! runs the SQL tree of docs/design/task_examples_languages.md, section 4: it
//! installs once, copies run_sql.ts into the project and type-checks it (a type
//! error is named `<sql-display>/run_sql.ts:<line>:<col>: ...`), then for each
//! task folder of <tree> in name order runs its example.sql and then each
//! probe_<name>.sql in name order, every case from its own new empty folder
//! that holds the case's file copied as example.sql, through the same ES module,
//! which imports the project's run_sql.ts there. With D = `<--display>/<folder>`:
//!
//!   D/expected_output.txt:<n>: expected "<line>", printed "<line>"
//!   D/example.sql: failed: <message>            the example threw: a komira error's
//!                                               message, any other error `<Type>: <message>`
//!   D/probe_<name>.sql: ran to the end, but probe_<name>.error.txt says it fails with "<want>": if komira does this now, update the page, its catalogue status and the probe
//!   D/probe_<name>.error.txt:1: expected "<want>", failed with "<got>"
//!   <display>: no task directory                the tree holds no task folder
//!
//! Every case runs. The first refusal is the verdict; the others are written
//! as `also failed: <line>` in the detail before it.
//!
//! The detail (tsc's output, the run's standard error, both texts of a
//! differing output) is printed before the verdict, which is the last line of
//! standard error. Without --expect-failure the run exits 0 and writes <out>
//! (when --out is given) when there is no refusal, and exits 1 otherwise. With it, the run passes
//! only when the refusal is that line.

const std = @import("std");
const U = @import("act_util");
const N = @import("node_act.zig");
const output = @import("output");

pub const example_file = "example.ts";
pub const expected_file = "expected_output.txt";

// ---- the program the project runs ---------------------------------------------

/// The ES module node runs (`--input-type=module --eval`) in place of the
/// example: it imports the file by its URL (argument 1) and writes what the
/// import rejected with, or that it ran to the end, as JSON to the file of
/// argument 2. The arguments of `node --eval CODE a b` are `[node, a, b]`.
pub const wrapper_source =
    \\import { writeFileSync } from "node:fs";
    \\const [, url, out] = process.argv;
    \\const r = { ran: true, name: "", message: "", code: "", stack: "" };
    \\try {
    \\  await import(url);
    \\} catch (e) {
    \\  const err = e instanceof Error;
    \\  r.ran = false;
    \\  r.name = err ? e.name : typeof e;
    \\  r.message = err ? e.message : String(e);
    \\  r.code = String((e && e.code) || "");
    \\  r.stack = err ? String(e.stack) : "";
    \\}
    \\writeFileSync(out, JSON.stringify(r));
    \\
;

/// What the wrapper wrote: whether the import ran to the end, and otherwise
/// the thrown value's name (`typeof` for what is no Error), message, `code`
/// and stack.
pub const Result = struct {
    ran: bool,
    name: []const u8,
    message: []const u8,
    code: []const u8,
    stack: []const u8,
};

/// The wrapper's JSON; `error.BadResult` when it is no such object.
pub fn parseResult(a: std.mem.Allocator, json: []const u8) error{ BadResult, OutOfMemory }!Result {
    const parsed = std.json.parseFromSlice(Result, a, json, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.BadResult,
    };
    return parsed.value;
}

/// `path` (absolute) as a file URL: every byte outside letters, digits and
/// `-._~/` percent-encoded, so that the URL is the one node names in a stack.
pub fn fileUrl(a: std.mem.Allocator, path: []const u8) std.mem.Allocator.Error![]u8 {
    var out = std.ArrayList(u8).empty;
    try out.appendSlice(a, "file://");
    for (path) |c| {
        if (std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "-._~/", c) != null) {
            try out.append(a, c);
        } else {
            try out.print(a, "%{X:0>2}", .{c});
        }
    }
    return out.toOwnedSlice(a);
}

/// The type check: the compiler of `tsc_dir`, run by the pinned node, over
/// `file` with `--noEmit`, strict, against the types of the installed package.
pub fn tscArgv(a: std.mem.Allocator, node_exe: []const u8, tsc_dir: []const u8, file: []const u8) std.mem.Allocator.Error![]const []const u8 {
    var argv = std.ArrayList([]const u8).empty;
    try argv.append(a, node_exe);
    try argv.append(a, try std.fs.path.join(a, &.{ tsc_dir, "typescript", "bin", "tsc" }));
    try argv.appendSlice(a, &.{
        "--noEmit",          "--pretty",                "false",
        "--strict",          "--target",                "es2022",
        "--lib",             "es2023,es2024.string,esnext.disposable",
        "--module",          "nodenext",                "--moduleResolution",
        "nodenext",          "--types",                 "node",
        "--erasableSyntaxOnly", "--verbatimModuleSyntax", "--skipLibCheck",
    });
    try argv.append(a, file);
    return argv.toOwnedSlice(a);
}

/// The run: the pinned node over `wrapper_source`, given the file's URL and
/// the path the result is written to.
pub fn runArgv(a: std.mem.Allocator, node_exe: []const u8, url: []const u8, result_path: []const u8) std.mem.Allocator.Error![]const []const u8 {
    const argv = try a.alloc([]const u8, 6);
    argv[0] = node_exe;
    argv[1] = "--input-type=module";
    argv[2] = "--eval";
    argv[3] = wrapper_source;
    argv[4] = url;
    argv[5] = result_path;
    return argv;
}

// ---- verdicts -------------------------------------------------------------------

/// A refusal: its line, and the detail printed before it.
pub const Verdict = struct { line: []const u8, detail: []const u8 = "" };

/// `s` with each line feed and carriage return written out (`\n`, `\r`), so
/// that a verdict stays one line.
pub fn oneLine(a: std.mem.Allocator, s: []const u8) std.mem.Allocator.Error![]const u8 {
    if (std.mem.indexOfAny(u8, s, "\r\n") == null) return s;
    var out = std.ArrayList(u8).empty;
    for (s) |c| switch (c) {
        '\n' => try out.appendSlice(a, "\\n"),
        '\r' => try out.appendSlice(a, "\\r"),
        else => try out.append(a, c),
    };
    return out.toOwnedSlice(a);
}

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

/// The line of `:<line>:<col>` at the start of `rest`, followed by the end of
/// the text or a `)`; null for any other text.
fn frameLine(rest: []const u8) ?u32 {
    if (rest.len == 0 or rest[0] != ':') return null;
    var i: usize = 1;
    const line_at = i;
    while (i < rest.len and isDigit(rest[i])) i += 1;
    if (i == line_at or i >= rest.len or rest[i] != ':') return null;
    const line = std.fmt.parseInt(u32, rest[line_at..i], 10) catch return null;
    i += 1;
    const col_at = i;
    while (i < rest.len and isDigit(rest[i])) i += 1;
    if (i == col_at or (i < rest.len and rest[i] != ')')) return null;
    return line;
}

/// The line of the first frame of `stack` that is in the file `url`: a line
/// `at <url>:<line>:<col>`, `at async <url>:...` or `at f (<url>:...)`. The URL
/// must be the whole file (`example.tsx` is not `example.ts`). Null when no
/// frame is in the file.
pub fn firstFrameLine(stack: []const u8, url: []const u8) ?u32 {
    var lines = std.mem.splitScalar(u8, stack, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, line, "at ")) continue;
        var from: usize = 0;
        while (std.mem.indexOfPos(u8, line, from, url)) |at| {
            from = at + 1;
            if (at > 0 and line[at - 1] != ' ' and line[at - 1] != '(') continue;
            if (frameLine(line[at + url.len ..])) |n| return n;
        }
    }
    return null;
}

/// `<display>/<file>:<line>:<col>: <rest>` from tsc's first line
/// `<file>(<line>,<col>): <rest>`, or null when the line is not that.
pub fn tscLocation(a: std.mem.Allocator, display: []const u8, file: []const u8, first: []const u8) std.mem.Allocator.Error!?[]const u8 {
    if (!std.mem.startsWith(u8, first, file) or first.len <= file.len or first[file.len] != '(') return null;
    const loc = first[file.len + 1 ..];
    const close = std.mem.indexOf(u8, loc, "): ") orelse return null;
    const comma = std.mem.indexOfScalar(u8, loc[0..close], ',') orelse return null;
    const line = loc[0..comma];
    const col = loc[comma + 1 .. close];
    if (line.len == 0 or col.len == 0) return null;
    for (line) |c| if (!isDigit(c)) return null;
    for (col) |c| if (!isDigit(c)) return null;
    return try std.fmt.allocPrint(a, "{s}/{s}:{s}:{s}: {s}", .{ display, file, line, col, loc[close + 3 ..] });
}

fn firstLine(s: []const u8) []const u8 {
    return std.mem.trimRight(u8, std.mem.sliceTo(s, '\n'), "\r");
}

/// The refusal of a type check that exited `code` with `stdout` and `stderr`
/// (tsc writes its diagnostics to standard output), or null when it exited 0.
/// A first line that is not `<file>(<line>,<col>): <rest>` is named as
/// `<display>/<file>: tsc: <line>`, and an empty output as `tsc exited <code>`.
pub fn typeVerdict(a: std.mem.Allocator, display: []const u8, file: []const u8, code: u8, stdout: []const u8, stderr: []const u8) std.mem.Allocator.Error!?Verdict {
    if (code == 0) return null;
    const text = if (std.mem.trim(u8, stdout, " \r\n").len > 0) stdout else stderr;
    const detail = try std.fmt.allocPrint(a, "{s}{s}", .{ stdout, stderr });
    const first = firstLine(std.mem.trimLeft(u8, text, "\r\n"));
    if (try tscLocation(a, display, file, first)) |line| return .{ .line = line, .detail = detail };
    if (first.len > 0) return .{ .line = try std.fmt.allocPrint(a, "{s}/{s}: tsc: {s}", .{ display, file, first }), .detail = detail };
    return .{ .line = try std.fmt.allocPrint(a, "{s}/{s}: tsc exited {d}", .{ display, file, code }), .detail = detail };
}

/// What the run of the program left: its exit status, its standard output and
/// the wrapper's result, null when the wrapper wrote none.
pub const Run = struct { code: u8, stdout: []const u8, result: ?Result };

fn exited(a: std.mem.Allocator, display: []const u8, file: []const u8, code: u8) std.mem.Allocator.Error!Verdict {
    return .{ .line = try std.fmt.allocPrint(a, "{s}/{s}: exited {d}", .{ display, file, code }) };
}

/// `D/<file>[:<line>]: threw <name>: <message>`, the line taken from the first
/// stack frame in `url`.
fn threw(a: std.mem.Allocator, display: []const u8, file: []const u8, url: []const u8, r: Result) std.mem.Allocator.Error!Verdict {
    const message = try oneLine(a, r.message);
    if (firstFrameLine(r.stack, url)) |n| {
        return .{ .line = try std.fmt.allocPrint(a, "{s}/{s}:{d}: threw {s}: {s}", .{ display, file, n, r.name, message }) };
    }
    return .{ .line = try std.fmt.allocPrint(a, "{s}/{s}: threw {s}: {s}", .{ display, file, r.name, message }) };
}

/// The refusal of the run of a task's example, or null when it ran to the
/// end, exited 0 and printed `want` byte for byte. `display` is `<tree>/<task>`
/// and `url` the file URL of the example.
pub fn exampleVerdict(a: std.mem.Allocator, display: []const u8, url: []const u8, run: Run, want: []const u8) std.mem.Allocator.Error!?Verdict {
    const r = run.result orelse return try exited(a, display, example_file, run.code);
    if (!r.ran) return try threw(a, display, example_file, url, r);
    if (run.code != 0) return try exited(a, display, example_file, run.code);
    return try compared(a, display, run.stdout, want);
}

/// The refusal of `printed` against `want`, the text of `<display>/expected_output.txt`,
/// or null when they are the same byte for byte.
fn compared(a: std.mem.Allocator, display: []const u8, printed: []const u8, want: []const u8) std.mem.Allocator.Error!?Verdict {
    const shown = try std.fmt.allocPrint(a, "{s}/{s}", .{ display, expected_file });
    const text = (try output.compare(a, shown, want, printed)) orelse return null;
    // The first line of the compare is the verdict; the rest is the detail.
    const end = std.mem.indexOfScalar(u8, text, '\n') orelse text.len;
    return .{ .line = text[0..end], .detail = if (end < text.len) text[end + 1 ..] else "" };
}

/// The one line of a probe's `.error.txt`: the file less its final line feed.
pub fn probeWant(text: []const u8) []const u8 {
    return if (std.mem.endsWith(u8, text, "\n")) text[0 .. text.len - 1] else text;
}

/// The refusal of the run of probe `name` of the task `display`, or null when
/// it threw `want` (`<name>: <message>`). A probe that ran to the end is
/// refused, and so is one that threw a SyntaxError or failed to find a module,
/// before the error is compared with `want`.
pub fn probeVerdict(a: std.mem.Allocator, display: []const u8, name: []const u8, run: Run, want: []const u8) std.mem.Allocator.Error!?Verdict {
    const file = try std.fmt.allocPrint(a, "probe_{s}.ts", .{name});
    const r = run.result orelse return try exited(a, display, file, run.code);
    const want_line = try oneLine(a, want);
    if (r.ran) {
        return .{ .line = try std.fmt.allocPrint(a, "{s}/{s}: ran to the end, but probe_{s}.error.txt says it fails with \"{s}\": if komira does this now, update the page, its catalogue status and the probe", .{ display, file, name, want_line }) };
    }
    if (std.mem.eql(u8, r.name, "SyntaxError") or std.mem.eql(u8, r.code, "ERR_MODULE_NOT_FOUND")) {
        return .{ .line = try std.fmt.allocPrint(a, "{s}/{s}: threw {s}: {s}, and a probe fails for what komira cannot do yet, never for a SyntaxError or a module that cannot be found", .{ display, file, r.name, try oneLine(a, r.message) }) };
    }
    const got = try std.fmt.allocPrint(a, "{s}: {s}", .{ r.name, r.message });
    if (std.mem.eql(u8, got, want)) return null;
    return .{ .line = try std.fmt.allocPrint(a, "{s}/probe_{s}.error.txt:1: expected \"{s}\", threw \"{s}\"", .{ display, name, want_line, try oneLine(a, got) }) };
}

// ---- the SQL tree ----------------------------------------------------------------

pub const sql_file = "example.sql";
pub const run_file = "run_sql.ts";

/// The names of the error classes of the package (the classes of
/// node/src/errors.ts, each of which sets `name` to its class name). An error
/// with one of these names is the engine's refusal; any other error is the
/// harness's or the platform's, and is written with its type.
pub const komira_error_names = [_][]const u8{
    "KomiraError",
    "LibraryLoadError",
    "UnsupportedCpuError",
    "UnsupportedOperation",
};

/// Whether `name` is the name of one of the package's error classes.
pub fn isKomiraError(name: []const u8) bool {
    for (komira_error_names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

/// What a failed SQL run says it failed with, on one line: the message of
/// komira's error, and `<name>: <message>` of any other thrown value.
pub fn failureText(a: std.mem.Allocator, r: Result) std.mem.Allocator.Error![]const u8 {
    const message = try oneLine(a, r.message);
    if (isKomiraError(r.name)) return message;
    return std.fmt.allocPrint(a, "{s}: {s}", .{ r.name, message });
}

/// The refusal of the run of a SQL task's example, or null when it ran to the
/// end, exited 0 and printed `want` byte for byte. `display` is `<tree>/<folder>`.
pub fn sqlExampleVerdict(a: std.mem.Allocator, display: []const u8, run: Run, want: []const u8) std.mem.Allocator.Error!?Verdict {
    const r = run.result orelse return try exited(a, display, sql_file, run.code);
    if (!r.ran) return .{ .line = try std.fmt.allocPrint(a, "{s}/{s}: failed: {s}", .{ display, sql_file, try failureText(a, r) }) };
    if (run.code != 0) return try exited(a, display, sql_file, run.code);
    return try compared(a, display, run.stdout, want);
}

/// The refusal of the run of SQL probe `name` of the folder `display`, or null
/// when it failed with `want`, the one line of its error file.
pub fn sqlProbeVerdict(a: std.mem.Allocator, display: []const u8, name: []const u8, run: Run, want: []const u8) std.mem.Allocator.Error!?Verdict {
    const file = try std.fmt.allocPrint(a, "probe_{s}.sql", .{name});
    const r = run.result orelse return try exited(a, display, file, run.code);
    const want_line = try oneLine(a, want);
    if (r.ran) {
        return .{ .line = try std.fmt.allocPrint(a, "{s}/{s}: ran to the end, but probe_{s}.error.txt says it fails with \"{s}\": if komira does this now, update the page, its catalogue status and the probe", .{ display, file, name, want_line }) };
    }
    const got = try failureText(a, r);
    if (std.mem.eql(u8, got, want)) return null;
    return .{ .line = try std.fmt.allocPrint(a, "{s}/probe_{s}.error.txt:1: expected \"{s}\", failed with \"{s}\"", .{ display, name, want_line, got }) };
}

/// The refusal of a tree that holds no task folder.
pub fn noTaskLine(a: std.mem.Allocator, display: []const u8) std.mem.Allocator.Error![]const u8 {
    return std.fmt.allocPrint(a, "{s}: no task directory", .{display});
}

/// The one refusal of all the cases' refusals, in the order the cases ran:
/// the first is the verdict, and each other is `also failed: <line>` after the
/// first's detail. Null when there is none.
pub fn firstFailure(a: std.mem.Allocator, failures: []const Verdict) std.mem.Allocator.Error!?Verdict {
    if (failures.len == 0) return null;
    var detail = std.ArrayList(u8).empty;
    try detail.appendSlice(a, failures[0].detail);
    for (failures[1..]) |v| try detail.print(a, "also failed: {s}\n", .{v.line});
    return .{ .line = failures[0].line, .detail = try detail.toOwnedSlice(a) };
}

/// `X` of a file named `probe_X.sql`; null for any other name.
pub fn probeName(file: []const u8) ?[]const u8 {
    const head = "probe_";
    const tail = ".sql";
    if (file.len <= head.len + tail.len) return null;
    if (!std.mem.startsWith(u8, file, head) or !std.mem.endsWith(u8, file, tail)) return null;
    return file[head.len .. file.len - tail.len];
}

fn nameLess(_: void, l: []const u8, r: []const u8) bool {
    return std.mem.lessThan(u8, l, r);
}

/// `names` in name (byte) order.
pub fn sortNames(names: [][]const u8) void {
    std.mem.sort([]const u8, names, {}, nameLess);
}

/// What a run comes to: the text of the marker file to write, or the line
/// that ends the run with exit status 1.
pub const Decision = union(enum) { pass: []const u8, fail: []const u8 };

/// The decision for `verdict` (null: no refusal). Without `expected` the run
/// passes when there is none. With it, the run passes only when the refusal is
/// exactly that line.
pub fn decide(a: std.mem.Allocator, expected: ?[]const u8, verdict: ?[]const u8) std.mem.Allocator.Error!Decision {
    const want = expected orelse {
        const line = verdict orelse return .{ .pass = "PASS\n" };
        return .{ .fail = line };
    };
    const got = verdict orelse return .{ .fail = try std.fmt.allocPrint(a, "run_task_example: was expected to fail with \"{s}\", and it passed", .{want}) };
    if (std.mem.eql(u8, got, want)) return .{ .pass = try std.fmt.allocPrint(a, "PASS (failed as expected: {s})\n", .{want}) };
    return .{ .fail = try std.fmt.allocPrint(a, "run_task_example: was expected to fail with \"{s}\", and it failed with \"{s}\"", .{ want, got }) };
}

// ---- the command ----------------------------------------------------------------

/// Whether `s` names one folder: not empty, not `.` or `..`, no `/`.
pub fn isName(s: []const u8) bool {
    return s.len > 0 and !std.mem.eql(u8, s, ".") and !std.mem.eql(u8, s, "..") and std.mem.indexOfScalar(u8, s, '/') == null and std.mem.indexOfScalar(u8, s, 0) == null;
}

/// A probe flag `<rank>-<slug>/<name>` in its two names; null for any other text.
pub fn splitProbe(s: []const u8) ?struct { task: []const u8, name: []const u8 } {
    const slash = std.mem.indexOfScalar(u8, s, '/') orelse return null;
    const task = s[0..slash];
    const name = s[slash + 1 ..];
    if (!isName(task) or !isName(name)) return null;
    return .{ .task = task, .name = name };
}

/// The end of a run: the detail and the verdict (or the decision's message)
/// on standard error, and `out`, when given, written on a pass.
fn finish(a: std.mem.Allocator, out: ?[]const u8, expected: ?[]const u8, verdict: ?Verdict) u8 {
    const decision = decide(a, expected, if (verdict) |v| v.line else null) catch return 2;
    switch (decision) {
        .pass => |text| {
            const path = out orelse return 0;
            U.writeAll(std.fs.cwd(), path, text) catch |e| return N.usage("cannot write {s}: {s}", .{ path, @errorName(e) });
            return 0;
        },
        .fail => |line| {
            if (verdict) |v| std.debug.print("{s}", .{v.detail});
            std.debug.print("{s}\n", .{line});
            return 1;
        },
    }
}

/// `first` and `second` as one text.
fn joined(a: std.mem.Allocator, first: []const u8, second: []const u8) []const u8 {
    return std.fmt.allocPrint(a, "{s}{s}", .{ first, second }) catch second;
}

/// What one SQL case came to: the refusal (or none), or the exit status of a
/// run that could not be made.
const CaseOutcome = union(enum) { verdict: ?Verdict, code: u8 };

/// What the cases of a SQL run share.
const SqlRuns = struct {
    a: std.mem.Allocator,
    scratch: []const u8,
    node_exe: []const u8,
    env: *const std.process.EnvMap,
    url: []const u8,
    result_path: []const u8,
    cases: usize = 0,

    /// One case: `<folder>/<file>` copied as example.sql into a new empty
    /// folder, run there by the wrapper, held to `<folder>/<held>`. `probe` is
    /// the name of the probe, or null for the folder's example.
    fn run(self: *SqlRuns, folder: []const u8, display: []const u8, probe: ?[]const u8) CaseOutcome {
        const a = self.a;
        const file: []const u8 = if (probe) |p| (std.fmt.allocPrint(a, "probe_{s}.sql", .{p}) catch return .{ .code = 2 }) else sql_file;
        const held: []const u8 = if (probe) |p| (std.fmt.allocPrint(a, "probe_{s}.error.txt", .{p}) catch return .{ .code = 2 }) else expected_file;
        const file_path = std.fs.path.join(a, &.{ folder, file }) catch return .{ .code = 2 };
        const held_path = std.fs.path.join(a, &.{ folder, held }) catch return .{ .code = 2 };
        const sql = std.fs.cwd().readFileAlloc(a, file_path, 1 << 24) catch |e| return .{ .code = N.usage("cannot read {s}: {s}", .{ file_path, @errorName(e) }) };
        const want = std.fs.cwd().readFileAlloc(a, held_path, 1 << 24) catch |e| return .{ .code = N.usage("cannot read {s}: {s}", .{ held_path, @errorName(e) }) };
        self.cases += 1;
        const dir = std.fmt.allocPrint(a, "{s}/cases/{d}", .{ self.scratch, self.cases }) catch return .{ .code = 2 };
        std.fs.cwd().makePath(dir) catch |e| return .{ .code = N.usage("cannot create {s}: {s}", .{ dir, @errorName(e) }) };
        const sql_path = std.fs.path.join(a, &.{ dir, sql_file }) catch return .{ .code = 2 };
        U.writeAll(std.fs.cwd(), sql_path, sql) catch |e| return .{ .code = N.usage("cannot write {s}: {s}", .{ sql_path, @errorName(e) }) };
        std.fs.cwd().deleteFile(self.result_path) catch {};
        const argv = runArgv(a, self.node_exe, self.url, self.result_path) catch return .{ .code = 2 };
        const ran = U.runCapture(a, argv, self.env, dir) catch |e| return .{ .code = N.usage("cannot run node: {s}", .{@errorName(e)}) };
        const result: ?Result = blk: {
            const json = std.fs.cwd().readFileAlloc(a, self.result_path, 1 << 24) catch break :blk null;
            break :blk parseResult(a, json) catch null;
        };
        const r = Run{ .code = ran.code, .stdout = ran.stdout, .result = result };
        const found = if (probe) |p|
            (sqlProbeVerdict(a, display, p, r, probeWant(want)) catch return .{ .code = 2 })
        else
            (sqlExampleVerdict(a, display, r, want) catch return .{ .code = 2 });
        const v = found orelse return .{ .verdict = null };
        return .{ .verdict = .{ .line = v.line, .detail = joined(a, ran.stderr, v.detail) } };
    }
};

/// Every case of the SQL tree `tree`: each folder in name order, its example
/// and then its probes in name order. The one refusal, or the exit status of
/// a run that could not be made.
fn runSqlTree(a: std.mem.Allocator, tree: []const u8, display_tree: []const u8, runs: *SqlRuns) CaseOutcome {
    var dir = std.fs.cwd().openDir(tree, .{ .iterate = true }) catch |e| return .{ .code = N.usage("cannot open {s}: {s}", .{ tree, @errorName(e) }) };
    defer dir.close();
    var tasks = std.ArrayList([]const u8).empty;
    var it = dir.iterate();
    while (it.next() catch |e| return .{ .code = N.usage("cannot read {s}: {s}", .{ tree, @errorName(e) }) }) |e| {
        if (e.kind != .directory) continue;
        tasks.append(a, a.dupe(u8, e.name) catch return .{ .code = 2 }) catch return .{ .code = 2 };
    }
    if (tasks.items.len == 0) return .{ .verdict = .{ .line = noTaskLine(a, display_tree) catch return .{ .code = 2 } } };
    sortNames(tasks.items);
    var failures = std.ArrayList(Verdict).empty;
    for (tasks.items) |task| {
        const folder = std.fs.path.join(a, &.{ tree, task }) catch return .{ .code = 2 };
        const display = std.fmt.allocPrint(a, "{s}/{s}", .{ display_tree, task }) catch return .{ .code = 2 };
        var probes = std.ArrayList([]const u8).empty;
        var files = std.fs.cwd().openDir(folder, .{ .iterate = true }) catch |e| return .{ .code = N.usage("cannot open {s}: {s}", .{ folder, @errorName(e) }) };
        defer files.close();
        var fit = files.iterate();
        while (fit.next() catch |e| return .{ .code = N.usage("cannot read {s}: {s}", .{ folder, @errorName(e) }) }) |e| {
            if (e.kind == .directory) continue;
            if (probeName(e.name)) |p| probes.append(a, a.dupe(u8, p) catch return .{ .code = 2 }) catch return .{ .code = 2 };
        }
        sortNames(probes.items);
        switch (runs.run(folder, display, null)) {
            .code => |c| return .{ .code = c },
            .verdict => |v| if (v) |x| failures.append(a, x) catch return .{ .code = 2 },
        }
        for (probes.items) |p| switch (runs.run(folder, display, p)) {
            .code => |c| return .{ .code = c },
            .verdict => |v| if (v) |x| failures.append(a, x) catch return .{ .code = 2 },
        };
    }
    return .{ .verdict = firstFailure(a, failures.items) catch return .{ .code = 2 } };
}

pub fn cmdRunTaskExample(a: std.mem.Allocator, args: []const []const u8) u8 {
    const cmd = "run-task-example";
    const spec = [_]U.Spec{
        .{ .name = "node" }, .{ .name = "libs" },    .{ .name = "npm" },     .{ .name = "tsc" },
        .{ .name = "out" },  .{ .name = "tree" },    .{ .name = "display" }, .{ .name = "install" },
        .{ .name = "tarball" }, .{ .name = "task" }, .{ .name = "probe" },   .{ .name = "expect-failure" },
        .{ .name = "sql" },  .{ .name = "sql-display" },
    };
    var bad: []const u8 = "";
    const f = U.parseFlags(a, args, &spec, &bad) catch |e| return N.usage(cmd ++ ": {s}: {s}", .{ @errorName(e), bad });
    const node = f.need("node") catch return N.usage(cmd ++ " needs --node", .{});
    const libs = f.need("libs") catch return N.usage(cmd ++ " needs --libs", .{});
    const npm = f.need("npm") catch return N.usage(cmd ++ " needs --npm", .{});
    const tsc = f.need("tsc") catch return N.usage(cmd ++ " needs --tsc", .{});
    // Without --out the exit status alone is the verdict: the run of a
    // doc_examples target (node/task_examples.bzl), whose marker is its own.
    const out = f.one("out");
    const tree = f.need("tree") catch return N.usage(cmd ++ " needs --tree", .{});
    const display_tree = f.need("display") catch return N.usage(cmd ++ " needs --display", .{});
    const install = f.need("install") catch return N.usage(cmd ++ " needs --install", .{});
    const expected_failure = f.one("expect-failure");
    const task_flag = f.one("task");
    const probe_flag = f.one("probe");
    const sql_flag = f.one("sql");
    const sql_display = f.one("sql-display");
    if (sql_flag != null) {
        if (task_flag != null or probe_flag != null) return N.usage(cmd ++ " takes --sql, or --task or --probe, not both", .{});
        if (sql_display == null) return N.usage(cmd ++ " needs --sql-display with --sql", .{});
    } else {
        if (sql_display != null) return N.usage(cmd ++ " takes --sql-display only with --sql", .{});
        if (task_flag == null and probe_flag == null) return N.usage(cmd ++ " needs --task, --probe or --sql", .{});
        if (task_flag != null and probe_flag != null) return N.usage(cmd ++ " takes --task or --probe, not both", .{});
    }
    var task: []const u8 = "";
    var probe: ?[]const u8 = null;
    if (task_flag) |t| {
        if (!isName(t)) return N.usage(cmd ++ ": --task is <rank>-<slug>, not {s}", .{t});
        task = t;
    }
    if (probe_flag) |p| {
        const parts = splitProbe(p) orelse return N.usage(cmd ++ ": --probe is <rank>-<slug>/<name>, not {s}", .{p});
        task = parts.task;
        probe = parts.name;
    }
    const tarball_items = f.all(a, "tarball") catch return 2;
    const others = a.alloc([]const u8, tarball_items.len) catch return 2;
    for (tarball_items, 0..) |it, i| others[i] = it.vals[0];

    // The file the project runs and type-checks, what it is held to, and the
    // name a type error of it carries. In SQL mode it is run_sql.ts, named
    // below --sql-display, and each case holds its own file and expectation.
    var file: []const u8 = run_file;
    var program: []const u8 = "";
    var want: []const u8 = "";
    var display: []const u8 = sql_display orelse "";
    if (sql_flag) |path| {
        program = std.fs.cwd().readFileAlloc(a, path, 1 << 24) catch |e| return N.usage("cannot read {s}: {s}", .{ path, @errorName(e) });
    } else {
        file = if (probe) |name| (std.fmt.allocPrint(a, "probe_{s}.ts", .{name}) catch return 2) else example_file;
        const held: []const u8 = if (probe) |name| (std.fmt.allocPrint(a, "probe_{s}.error.txt", .{name}) catch return 2) else expected_file;
        const folder = std.fs.path.join(a, &.{ tree, task }) catch return 2;
        const program_path = std.fs.path.join(a, &.{ folder, file }) catch return 2;
        const held_path = std.fs.path.join(a, &.{ folder, held }) catch return 2;
        program = std.fs.cwd().readFileAlloc(a, program_path, 1 << 24) catch |e| return N.usage("cannot read {s}: {s}", .{ program_path, @errorName(e) });
        want = std.fs.cwd().readFileAlloc(a, held_path, 1 << 24) catch |e| return N.usage("cannot read {s}: {s}", .{ held_path, @errorName(e) });
        display = std.fmt.allocPrint(a, "{s}/{s}", .{ display_tree, task }) catch return 2;
    }

    const cwd = std.fs.cwd().realpathAlloc(a, ".") catch return N.usage("cannot resolve the working directory", .{});
    const scratch = U.scratchRoot(a, cwd, std.posix.getenv("BUCK_SCRATCH_PATH")) catch return 2;
    const run_dir = std.fs.path.join(a, &.{ scratch, "run" }) catch return 2;
    for ([_][]const u8{ "home", "tmp" }) |sub| {
        std.fs.cwd().makePath(std.fs.path.join(a, &.{ scratch, sub }) catch return 2) catch return 2;
    }
    defer std.fs.cwd().deleteTree(scratch) catch {};

    const node_abs = U.abs(a, cwd, node) catch return 2;
    const libs_abs = U.abs(a, cwd, libs) catch return 2;
    const npm_abs = U.abs(a, cwd, npm) catch return 2;
    const tsc_abs = U.abs(a, cwd, tsc) catch return 2;
    var inst = switch (N.installProject(a, scratch, node_abs, libs_abs, npm_abs, null, install, others)) {
        .installed => |i| i,
        .failed => |fl| {
            if (fl.own) {
                N.printInstallFailure(fl);
                return fl.code;
            }
            const line = std.fmt.allocPrint(a, "install: {s}", .{fl.reason}) catch return 2;
            return finish(a, out, expected_failure, .{ .line = line, .detail = fl.detail });
        },
    };
    defer inst.proj.close();
    U.writeAll(inst.proj, file, program) catch |e| return N.usage("cannot write {s}/{s}: {s}", .{ inst.project, file, @errorName(e) });

    // The type check, from the project, as an editor would see the file.
    const tsc_argv = tscArgv(a, inst.node_exe, tsc_abs, file) catch return 2;
    const checked = U.runCapture(a, tsc_argv, &inst.env, inst.project) catch |e| return N.usage("cannot run tsc: {s}", .{@errorName(e)});
    if (typeVerdict(a, display, file, checked.code, checked.stdout, checked.stderr) catch return 2) |v| {
        return finish(a, out, expected_failure, v);
    }

    const url = fileUrl(a, std.fs.path.join(a, &.{ inst.project, file }) catch return 2) catch return 2;
    const result_path = std.fs.path.join(a, &.{ scratch, "result.json" }) catch return 2;

    if (sql_flag != null) {
        var runs = SqlRuns{ .a = a, .scratch = scratch, .node_exe = inst.node_exe, .env = &inst.env, .url = url, .result_path = result_path };
        switch (runSqlTree(a, tree, display_tree, &runs)) {
            .code => |c| return c,
            .verdict => |v| return finish(a, out, expected_failure, v),
        }
    }

    // The run, from a new empty folder.
    std.fs.cwd().makePath(run_dir) catch |e| return N.usage("cannot create {s}: {s}", .{ run_dir, @errorName(e) });
    const run_argv = runArgv(a, inst.node_exe, url, result_path) catch return 2;
    const ran = U.runCapture(a, run_argv, &inst.env, run_dir) catch |e| return N.usage("cannot run node: {s}", .{@errorName(e)});
    const result: ?Result = blk: {
        const json = std.fs.cwd().readFileAlloc(a, result_path, 1 << 24) catch break :blk null;
        break :blk parseResult(a, json) catch null;
    };
    const run = Run{ .code = ran.code, .stdout = ran.stdout, .result = result };
    const found = if (probe) |name|
        (probeVerdict(a, display, name, run, probeWant(want)) catch return 2)
    else
        (exampleVerdict(a, display, url, run, want) catch return 2);
    if (found) |v| return finish(a, out, expected_failure, .{ .line = v.line, .detail = joined(a, ran.stderr, v.detail) });
    return finish(a, out, expected_failure, null);
}
