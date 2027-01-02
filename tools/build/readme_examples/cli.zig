//! The commands of the README examples tool (main.zig): their flags, the
//! files they read and write, what they print and their exit status.
//!
//!     tool generate --readme <README.md> --display <name> --package <import name>
//!                   --links allow|refuse --out-dir <dir> --examples <file>
//!         Writes, into --out-dir (made if absent), each example's program
//!         `readme_<package>_<line>.mojo` and the runner `readme_<package>.mojo`
//!         that runs them all (program.zig), and to --examples the README line
//!         of each example's opening fence, one per line, in README order.
//!         With no example, --examples is empty and the runner prints that it
//!         ran nothing. --links refuse: refuse a relative link (a README that
//!         ships in its package). Every flag is required.
//!     tool expect-failure --text <text> --out <file> -- <command>...
//!         Runs <command> (its first word found on PATH unless it holds a
//!         `/`), and passes only when it exits non-zero with <text> in its
//!         stdout or stderr (expect_failure.zig): writes
//!         `FAILED AS EXPECTED: <text>` to --out (exit 0). Otherwise prints
//!         why and the end of its output (exit 1). The build runs it on a
//!         README example that must fail (tools/build/mojo/readme.bzl,
//!         mojo_readme_example_failure).
//!     tool map --package <import name> --display <name> --report <file>
//!         Prints the report with each `readme_<package>_<line>.mojo:<n>` (an
//!         example's program) rewritten to `<display>:<n>`.
//!     tool link --readme <README.md> --display <name> --out <file>
//!         Writes to --out the arguments of the README's link block
//!         (link.zig), one `run\t<word>` or `build\t<word>` line each; an
//!         empty file when the README holds no block.
//!     tool link-check --readme <README.md> --display <name> --expect <file> --out <file>
//!         When the block's arguments, in `link`'s form, are the bytes of
//!         --expect, writes them to --out (exit 0); otherwise prints both and
//!         writes nothing (exit 1). The build
//!         runs it on each packaged README against the arguments the packer
//!         wrote (tools/build/package/conda.bzl).
//!     tool release-check --out <file> [--expect-refusal <text>]
//!                        (--member <conda name> <display> <README> | --no-readme <conda name> <display>)...
//!         The README gate of a release set (tools/build/package/release_set.bzl):
//!         refuses each member that ships no README (`--no-readme`), and each
//!         whose README holds no example as `generate --links refuse` reads
//!         it (a ```mojo or ```mojo module fence; examples.zig), or is refused
//!         by that read. Each refusal is one line naming the member. Passing, writes to --out `<conda name> <examples>` per
//!         member. With --expect-refusal (the build's own tests of this
//!         check), exit 0 and write the refusal to --out only when the
//!         members are refused and the refusal contains <text>; otherwise
//!         exit 1. --out is required, and at least one member.
//!     tool tasks-check --profile <name> --catalogue <catalogue.json>
//!                      --catalogue-display <name> --root <dir> --out <file>
//!         The check of the common-task pages (tasks.zig): the catalogue,
//!         and each subdirectory of --root as a task directory of the tree of
//!         the profile --profile names (profiles.zig: sql, python,
//!         typescript or mojo; files at the top of --root are not read).
//!         Refusals name the catalogue --catalogue-display and the task files
//!         under the profile's tree (`python/docs/tasks`). Passing, writes to
//!         --out the report of tasks.zig: `<directory> <form status>` per
//!         task directory, in name order, a line per entry with its status in
//!         each form, and a line of counts per profile (exit 0); refused,
//!         prints each refusal on its own line and writes nothing (exit 1).
//!         The build runs it on docs/tasks/catalogue.json and each tree
//!         (`:pages` of python/docs/tasks/BUCK, python/docs/sql_tasks/BUCK,
//!         node/docs/tasks/BUCK and src/komira/docs/tasks/BUCK).
//!     tool run-sql-task --program <komira-sql> --libkomira <libkomira>
//!                       --tree <dir> --display <tree name> --scratch <dir> --out <file>
//!                       (--task <rank>-<slug> | --probe <rank>-<slug>/<name>)
//!                       [--expect-failure <line>]
//!         One example or probe of the SQL task tree, run by the SQL shell
//!         from a new empty folder under --scratch and judged (sql_task.zig):
//!         an example must exit 0 printing its expected_output.txt, a probe
//!         must be refused (exit 1) writing its probe_<name>.error.txt to
//!         stderr, each byte for byte. Passing, writes `passed` to --out
//!         (exit 0); refused, prints the detail and the verdict's line (exit
//!         1). With --expect-failure, it passes only when the verdict is that
//!         line, and writes `FAILED AS EXPECTED: <line>`. The build runs it
//!         for each example and probe of python/docs/sql_tasks
//!         (src/sql_shell/task_examples.bzl).
//!     tool run-task-example --tree <dir> --display <name> (--task <rank>-<slug> | --probe <rank>-<slug>/<name>)
//!                           --compile <file> --run <file> --work <dir> --out <file>
//!                           [--lib-dir <dir>]... [--expect-failure <line>]
//!         One example of the Mojo task tree, or one of its probes, compiled
//!         with the words of --compile, run through the gate of --run from
//!         an empty folder, and held to its expected_output.txt (a probe: to
//!         the one line of its probe_<name>.error.txt). The verdict, a
//!         refusal naming the file and line, is the last line printed (exit
//!         1); passing, writes --out (exit 0). With --expect-failure, passes
//!         only when the verdict is that line (task_example.zig, which
//!         lists the verdicts; tools/build/mojo/task_examples.bzl).
//!
//! A flag is `--name value` or `--name=value`.
//! Everything goes to stdout.
//! Exit status: 0; 1 when the README is refused (each reason on its own line,
//! naming `<display>:<line>`); 2 on bad usage or a file it cannot read or
//! write.

const std = @import("std");
const examples = @import("examples.zig");
const program = @import("program.zig");
const link = @import("link.zig");
const tasks = @import("tasks.zig");
const profiles = @import("profiles.zig");
const expect_failure = @import("expect_failure.zig");
const sql_task = @import("sql_task.zig");
const task_example = @import("task_example.zig");
const Allocator = std.mem.Allocator;

/// What the process does: its exit status and the bytes it prints (main.zig
/// writes them to stdout and exits, nothing more).
pub const Outcome = struct { code: u8, stdout: []const u8 };

const USAGE = "usage: tool generate --readme F --display NAME --package NAME --links allow|refuse --out-dir D --examples F\n" ++
    "       tool expect-failure --text TEXT --out F -- COMMAND...\n" ++
    "       tool map --package NAME --display NAME --report F\n" ++
    "       tool link --readme F --display NAME --out F\n" ++
    "       tool link-check --readme F --display NAME --expect F --out F\n" ++
    "       tool release-check --out F [--expect-refusal TEXT] (--member NAME DISPLAY F | --no-readme NAME DISPLAY)...\n" ++
    "       tool run-sql-task --program F --libkomira F --tree D --display NAME --scratch D --out F (--task NAME | --probe NAME/NAME) [--expect-failure LINE]\n" ++
    "       tool run-task-example --tree D --display NAME (--task T | --probe T/NAME) --compile F --run F --work D --out F [--lib-dir D]... [--expect-failure LINE]\n" ++
    "       tool tasks-check --profile NAME --catalogue F --catalogue-display NAME --root D --out F\n";

fn usage(alloc: Allocator, why: []const u8) Outcome {
    const text = std.mem.concat(alloc, u8, &.{ "readme-examples: ", why, "\n", USAGE }) catch oom();
    return .{ .code = 2, .stdout = text };
}

fn oom() noreturn {
    @panic("out of memory");
}

fn fmt(alloc: Allocator, comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(alloc, f, args) catch oom();
}

fn Flags(comptime n: usize) type {
    return union(enum) { values: [n][]const u8, refused: Outcome };
}

/// The value of each flag in `names` (from argv[2]), every one required and
/// non-empty, none twice; or the usage outcome that refuses them.
fn flags(alloc: Allocator, argv: []const []const u8, comptime names: []const []const u8) Flags(names.len) {
    var values: [names.len][]const u8 = .{""} ** names.len;
    var seen: [names.len]bool = .{false} ** names.len;
    var i: usize = 2;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        var name = a;
        var value: []const u8 = "";
        if (std.mem.indexOfScalar(u8, a, '=')) |eq| {
            name = a[0..eq];
            value = a[eq + 1 ..];
        } else if (i + 1 < argv.len) {
            value = argv[i + 1];
            i += 1;
        } else {
            return .{ .refused = usage(alloc, fmt(alloc, "{s} needs a value", .{a})) };
        }
        const found: ?usize = blk: {
            inline for (names, 0..) |n, k| {
                if (std.mem.startsWith(u8, name, "--") and std.mem.eql(u8, name[2..], n)) break :blk k;
            }
            break :blk null;
        };
        const k = found orelse return .{ .refused = usage(alloc, fmt(alloc, "unknown flag {s}", .{name})) };
        if (seen[k]) return .{ .refused = usage(alloc, fmt(alloc, "{s} given twice", .{name})) };
        seen[k] = true;
        values[k] = value;
    }
    inline for (names, 0..) |n, k| {
        if (!seen[k] or values[k].len == 0) return .{ .refused = usage(alloc, "--" ++ n ++ " is required") };
    }
    return .{ .values = values };
}

fn writeFile(dir: std.fs.Dir, path: []const u8, data: []const u8) !void {
    const f = try dir.createFile(path, .{});
    defer f.close();
    try f.writeAll(data);
}

fn generate(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Outcome {
    const v = switch (flags(alloc, argv, &.{ "readme", "display", "package", "links", "out-dir", "examples" })) {
        .values => |v| v,
        .refused => |o| return o,
    };
    const links = v[3];
    if (!std.mem.eql(u8, links, "allow") and !std.mem.eql(u8, links, "refuse")) {
        return usage(alloc, fmt(alloc, "--links is allow or refuse, not {s}", .{links}));
    }
    const text = dir.readFileAlloc(alloc, v[0], std.math.maxInt(usize)) catch |e| {
        return .{ .code = 2, .stdout = fmt(alloc, "readme-examples: cannot read {s}: {s}\n", .{ v[0], @errorName(e) }) };
    };
    const exs = switch (examples.extract(alloc, text, v[1], std.mem.eql(u8, links, "refuse")) catch oom()) {
        .examples => |e| e,
        .refused => |why| return .{ .code = 1, .stdout = fmt(alloc, "{s}\n", .{why}) },
    };
    var why: []const u8 = "";
    const programs = program.generatePrograms(alloc, exs, v[2], v[1], &why) catch |e| switch (e) {
        error.Refused => return .{ .code = 1, .stdout = fmt(alloc, "{s}\n", .{why}) },
        error.OutOfMemory => oom(),
    };
    var lines = std.ArrayList(u8).empty;
    for (exs) |ex| lines.writer(alloc).print("{d}\n", .{ex.line}) catch oom();
    writeAll(alloc, dir, v[4], programs, v[5], lines.items) catch |e| {
        return .{ .code = 2, .stdout = fmt(alloc, "readme-examples: cannot write: {s}\n", .{@errorName(e)}) };
    };
    return .{ .code = 0, .stdout = "" };
}

fn writeAll(alloc: Allocator, dir: std.fs.Dir, out_dir: []const u8, programs: []const program.Program, examples_path: []const u8, lines: []const u8) !void {
    try dir.makePath(out_dir);
    for (programs) |p| try writeFile(dir, fmt(alloc, "{s}/{s}", .{ out_dir, p.name }), p.text);
    try writeFile(dir, examples_path, lines);
}

fn map(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Outcome {
    const v = switch (flags(alloc, argv, &.{ "package", "display", "report" })) {
        .values => |v| v,
        .refused => |o| return o,
    };
    const report = dir.readFileAlloc(alloc, v[2], std.math.maxInt(usize)) catch |e| {
        return .{ .code = 2, .stdout = fmt(alloc, "readme-examples: cannot read {s}: {s}\n", .{ v[2], @errorName(e) }) };
    };
    return .{ .code = 0, .stdout = program.mapReport(alloc, report, v[0], v[1]) catch oom() };
}

fn readReadme(alloc: Allocator, dir: std.fs.Dir, path: []const u8) union(enum) { text: []const u8, failed: Outcome } {
    const text = dir.readFileAlloc(alloc, path, std.math.maxInt(usize)) catch |e| {
        return .{ .failed = .{ .code = 2, .stdout = fmt(alloc, "readme-examples: cannot read {s}: {s}\n", .{ path, @errorName(e) }) } };
    };
    return .{ .text = text };
}

/// The README's link block as `run\t<word>`/`build\t<word>` lines (empty
/// without a block), or the refusal outcome.
fn linkArgs(alloc: Allocator, dir: std.fs.Dir, readme: []const u8, display: []const u8) union(enum) { args: []const u8, failed: Outcome } {
    const text = switch (readReadme(alloc, dir, readme)) {
        .text => |x| x,
        .failed => |o| return .{ .failed = o },
    };
    return switch (link.parse(alloc, text, display) catch oom()) {
        .none => .{ .args = "" },
        .commands => |c| .{ .args = link.argsText(alloc, c) catch oom() },
        .refused => |why| .{ .failed = .{ .code = 1, .stdout = fmt(alloc, "{s}\n", .{why}) } },
    };
}

fn linkCmd(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Outcome {
    const v = switch (flags(alloc, argv, &.{ "readme", "display", "out" })) {
        .values => |v| v,
        .refused => |o| return o,
    };
    const args = switch (linkArgs(alloc, dir, v[0], v[1])) {
        .args => |x| x,
        .failed => |o| return o,
    };
    writeFile(dir, v[2], args) catch |e| {
        return .{ .code = 2, .stdout = fmt(alloc, "readme-examples: cannot write {s}: {s}\n", .{ v[2], @errorName(e) }) };
    };
    return .{ .code = 0, .stdout = "" };
}

fn linkCheck(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Outcome {
    const v = switch (flags(alloc, argv, &.{ "readme", "display", "expect", "out" })) {
        .values => |v| v,
        .refused => |o| return o,
    };
    const args = switch (linkArgs(alloc, dir, v[0], v[1])) {
        .args => |x| x,
        .failed => |o| return o,
    };
    const want = switch (readReadme(alloc, dir, v[2])) {
        .text => |x| x,
        .failed => |o| return o,
    };
    if (std.mem.eql(u8, args, want)) {
        writeFile(dir, v[3], args) catch |e| {
            return .{ .code = 2, .stdout = fmt(alloc, "readme-examples: cannot write {s}: {s}\n", .{ v[3], @errorName(e) }) };
        };
        return .{ .code = 0, .stdout = "" };
    }
    return .{ .code = 1, .stdout = fmt(alloc, "{s}: its link block parses to\n{s}which is not what was written:\n{s}", .{ v[1], args, want }) };
}

const Member = struct { name: []const u8, display: []const u8, readme: ?[]const u8 };

/// Why the release refuses release member `m` (one line per
/// reason, each naming the member), or null when it holds an example; adds
/// `<name> <examples>` to `passed` then.
fn releaseRefusal(alloc: Allocator, dir: std.fs.Dir, m: Member, passed: *std.ArrayList(u8)) union(enum) { why: ?[]const u8, failed: Outcome } {
    const path = m.readme orelse return .{ .why = fmt(alloc, "release member {s}: no README is packaged, so the release would refuse it:" ++
        " \"{s} ships no share/doc/{s}/README.md: a release needs a README; add {s}\"", .{ m.name, m.name, m.name, m.display }) };
    const text = switch (readReadme(alloc, dir, path)) {
        .text => |x| x,
        .failed => |o| return .{ .failed = o },
    };
    switch (examples.extract(alloc, text, m.display, true) catch oom()) {
        .refused => |why| {
            var out = std.ArrayList(u8).empty;
            var it = std.mem.splitScalar(u8, why, '\n');
            var first = true;
            while (it.next()) |line| {
                if (!first) out.append(alloc, '\n') catch oom();
                first = false;
                out.writer(alloc).print("release member {s}: the release would refuse its README: {s}", .{ m.name, line }) catch oom();
            }
            return .{ .why = out.items };
        },
        .examples => |exs| {
            if (exs.len == 0) return .{ .why = fmt(alloc, "release member {s}: {s} holds no ```mojo or ```mojo module example, so the release would refuse it:" ++
                " \"{s} holds no ```mojo example, so the validation would run nothing; add one\"", .{ m.name, m.display, m.display }) };
            passed.writer(alloc).print("{s} {d}\n", .{ m.name, exs.len }) catch oom();
            return .{ .why = null };
        },
    }
}

fn releaseCheck(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Outcome {
    var out: ?[]const u8 = null;
    var expect: ?[]const u8 = null;
    var members = std.ArrayList(Member).empty;
    var i: usize = 2;
    while (i < argv.len) {
        const a = argv[i];
        const is_out = std.mem.eql(u8, a, "--out");
        if (is_out or std.mem.eql(u8, a, "--expect-refusal")) {
            if (i + 1 >= argv.len or argv[i + 1].len == 0) return usage(alloc, fmt(alloc, "{s} needs a value", .{a}));
            const slot = if (is_out) &out else &expect;
            if (slot.* != null) return usage(alloc, fmt(alloc, "{s} given twice", .{a}));
            slot.* = argv[i + 1];
            i += 2;
            continue;
        }
        const n: usize = if (std.mem.eql(u8, a, "--member")) 3 else if (std.mem.eql(u8, a, "--no-readme")) 2 else {
            return usage(alloc, fmt(alloc, "unknown argument {s}", .{a}));
        };
        if (i + n >= argv.len) return usage(alloc, fmt(alloc, "{s} needs {d} values", .{ a, n }));
        for (argv[i + 1 .. i + 1 + n]) |v| {
            if (v.len == 0) return usage(alloc, fmt(alloc, "{s} has an empty value", .{a}));
        }
        members.append(alloc, .{ .name = argv[i + 1], .display = argv[i + 2], .readme = if (n == 3) argv[i + 3] else null }) catch oom();
        i += 1 + n;
    }
    const out_path = out orelse return usage(alloc, "--out is required");
    if (members.items.len == 0) return usage(alloc, "no --member or --no-readme");
    var refusals = std.ArrayList(u8).empty;
    var passed = std.ArrayList(u8).empty;
    for (members.items) |m| {
        switch (releaseRefusal(alloc, dir, m, &passed)) {
            .failed => |o| return o,
            .why => |w| if (w) |why| refusals.writer(alloc).print("{s}\n", .{why}) catch oom(),
        }
    }
    var written = passed.items;
    if (expect) |want| {
        if (refusals.items.len == 0) return .{ .code = 1, .stdout = fmt(alloc, "release-check: expected a refusal containing '{s}'; every member passed\n", .{want}) };
        if (std.mem.indexOf(u8, refusals.items, want) == null) {
            return .{ .code = 1, .stdout = fmt(alloc, "release-check: expected a refusal containing '{s}', refused with:\n{s}", .{ want, refusals.items }) };
        }
        written = refusals.items;
    } else if (refusals.items.len > 0) {
        return .{ .code = 1, .stdout = refusals.items };
    }
    writeFile(dir, out_path, written) catch |e| {
        return .{ .code = 2, .stdout = fmt(alloc, "readme-examples: cannot write {s}: {s}\n", .{ out_path, @errorName(e) }) };
    };
    return .{ .code = 0, .stdout = "" };
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn fileLess(_: void, a: tasks.File, b: tasks.File) bool {
    return std.mem.lessThan(u8, a.name, b.name);
}

/// The task directories under `root`, in name order, each with its files
/// in name order (a subdirectory with no bytes).
fn readTasks(alloc: Allocator, dir: std.fs.Dir, root: []const u8) ![]const tasks.Task {
    var top = try dir.openDir(root, .{ .iterate = true });
    defer top.close();
    var names = std.ArrayList([]const u8).empty;
    var it = top.iterate();
    while (try it.next()) |e| {
        if (e.kind == .directory) try names.append(alloc, try alloc.dupe(u8, e.name));
    }
    std.mem.sort([]const u8, names.items, {}, lessThan);
    var out = std.ArrayList(tasks.Task).empty;
    for (names.items) |name| {
        var sub = try top.openDir(name, .{ .iterate = true });
        defer sub.close();
        var files = std.ArrayList(tasks.File).empty;
        var fit = sub.iterate();
        while (try fit.next()) |e| {
            const data: ?[]const u8 = if (e.kind == .directory) null else try sub.readFileAlloc(alloc, e.name, std.math.maxInt(usize));
            try files.append(alloc, .{ .name = try alloc.dupe(u8, e.name), .data = data });
        }
        std.mem.sort(tasks.File, files.items, {}, fileLess);
        try out.append(alloc, .{ .name = name, .files = files.items });
    }
    return out.items;
}

/// The profile named `name`, or the usage outcome that refuses it.
fn profileNamed(alloc: Allocator, name: []const u8) union(enum) { profile: *const profiles.Profile, refused: Outcome } {
    if (profiles.named(name)) |p| return .{ .profile = p };
    const names = profiles.list(alloc) catch oom();
    return .{ .refused = usage(alloc, fmt(alloc, "--profile is {s}, not {s}", .{ names, name })) };
}

fn tasksCheck(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Outcome {
    const v = switch (flags(alloc, argv, &.{ "profile", "catalogue", "catalogue-display", "root", "out" })) {
        .values => |v| v,
        .refused => |o| return o,
    };
    const profile = switch (profileNamed(alloc, v[0])) {
        .profile => |p| p,
        .refused => |o| return o,
    };
    const tree = profile.tree;
    const catalogue = dir.readFileAlloc(alloc, v[1], std.math.maxInt(usize)) catch |e| {
        return .{ .code = 2, .stdout = fmt(alloc, "readme-examples: cannot read {s}: {s}\n", .{ v[1], @errorName(e) }) };
    };
    const found = readTasks(alloc, dir, v[3]) catch |e| {
        return .{ .code = 2, .stdout = fmt(alloc, "readme-examples: cannot read the task directories of {s}: {s}\n", .{ v[3], @errorName(e) }) };
    };
    const result = tasks.check(alloc, profile, tree, v[2], catalogue, found) catch oom();
    if (result.refusals.len > 0) {
        const text = std.mem.join(alloc, "\n", result.refusals) catch oom();
        return .{ .code = 1, .stdout = fmt(alloc, "{s}\n", .{text}) };
    }
    writeFile(dir, v[4], result.report) catch |e| {
        return .{ .code = 2, .stdout = fmt(alloc, "readme-examples: cannot write {s}: {s}\n", .{ v[4], @errorName(e) }) };
    };
    return .{ .code = 0, .stdout = "" };
}

fn expectFailureCmd(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Outcome {
    var sep: ?usize = null;
    for (argv[2..], 2..) |a, i| {
        if (std.mem.eql(u8, a, "--")) {
            sep = i;
            break;
        }
    }
    const at = sep orelse return usage(alloc, "expect-failure needs `--` and the command after its flags");
    const v = switch (flags(alloc, argv[0..at], &.{ "text", "out" })) {
        .values => |v| v,
        .refused => |o| return o,
    };
    const cmd = argv[at + 1 ..];
    if (cmd.len == 0) return usage(alloc, "expect-failure: no command after `--`");
    const r = std.process.Child.run(.{
        .allocator = alloc,
        .argv = cmd,
        .cwd_dir = dir,
        .max_output_bytes = 1 << 26,
    }) catch |e| {
        return .{ .code = 2, .stdout = fmt(alloc, "readme-examples: cannot run {s}: {s}\n", .{ cmd[0], @errorName(e) }) };
    };
    const end = expect_failure.endOf(r.term);
    const combined = std.mem.concat(alloc, u8, &.{ r.stdout, r.stderr }) catch oom();
    if (expect_failure.judge(alloc, end, combined, v[0]) catch oom()) |why| {
        return .{ .code = 1, .stdout = fmt(alloc, "expect-failure: {s}\n", .{why}) };
    }
    writeFile(dir, v[1], fmt(alloc, "FAILED AS EXPECTED: {s}\n", .{v[0]})) catch |e| {
        return .{ .code = 2, .stdout = fmt(alloc, "readme-examples: cannot write {s}: {s}\n", .{ v[1], @errorName(e) }) };
    };
    return .{ .code = 0, .stdout = "" };
}

// The flags of run-sql-task: the six it needs, `task` or `probe`, and the
// optional `expect-failure`.
const SQL_TASK_FLAGS = [_][]const u8{ "program", "libkomira", "tree", "display", "scratch", "out", "task", "probe", "expect-failure" };
const SQL_TASK_REQUIRED = 6;

/// The value of each run-sql-task flag (SQL_TASK_FLAGS, "" when not given),
/// or the usage outcome that refuses them: an unknown flag, one given twice
/// or with no value, a required one missing, both or neither of `--task` and
/// `--probe`, or a name that is not one.
fn sqlTaskFlags(alloc: Allocator, argv: []const []const u8) union(enum) { values: [SQL_TASK_FLAGS.len][]const u8, refused: Outcome } {
    var values: [SQL_TASK_FLAGS.len][]const u8 = .{""} ** SQL_TASK_FLAGS.len;
    var seen: [SQL_TASK_FLAGS.len]bool = .{false} ** SQL_TASK_FLAGS.len;
    var i: usize = 2;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        var name = a;
        var value: []const u8 = "";
        if (std.mem.indexOfScalar(u8, a, '=')) |eq| {
            name = a[0..eq];
            value = a[eq + 1 ..];
        } else if (i + 1 < argv.len) {
            value = argv[i + 1];
            i += 1;
        } else {
            return .{ .refused = usage(alloc, fmt(alloc, "{s} needs a value", .{a})) };
        }
        const k = for (SQL_TASK_FLAGS, 0..) |n, k| {
            if (std.mem.startsWith(u8, name, "--") and std.mem.eql(u8, name[2..], n)) break k;
        } else return .{ .refused = usage(alloc, fmt(alloc, "unknown flag {s}", .{name})) };
        if (seen[k]) return .{ .refused = usage(alloc, fmt(alloc, "{s} given twice", .{name})) };
        if (value.len == 0) return .{ .refused = usage(alloc, fmt(alloc, "{s} needs a value", .{name})) };
        seen[k] = true;
        values[k] = value;
    }
    for (SQL_TASK_FLAGS[0..SQL_TASK_REQUIRED], 0..) |n, k| {
        if (!seen[k]) return .{ .refused = usage(alloc, fmt(alloc, "--{s} is required", .{n})) };
    }
    if (seen[6] == seen[7]) return .{ .refused = usage(alloc, "run-sql-task takes one of --task and --probe") };
    if (seen[6] and !sql_task.isName(values[6])) return .{ .refused = usage(alloc, fmt(alloc, "--task {s} is not a task folder's name", .{values[6]})) };
    if (seen[7] and sql_task.splitProbe(values[7]) == null) return .{ .refused = usage(alloc, fmt(alloc, "--probe {s} is not <task>/<name>", .{values[7]})) };
    return .{ .values = values };
}

fn ioFailure(alloc: Allocator, what: []const u8, path: []const u8, e: anyerror) Outcome {
    return .{ .code = 2, .stdout = fmt(alloc, "readme-examples: cannot {s} {s}: {s}\n", .{ what, path, @errorName(e) }) };
}

/// run-sql-task (sql_task.zig): copies the case's program as example.sql
/// into a new empty folder under --scratch, runs the SQL shell on it there,
/// and judges what it did.
fn runSqlTask(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Outcome {
    const v = switch (sqlTaskFlags(alloc, argv)) {
        .values => |v| v,
        .refused => |o| return o,
    };
    const probe = sql_task.splitProbe(v[7]);
    const task = if (probe) |p| p.task else v[6];
    const display = fmt(alloc, "{s}/{s}", .{ v[3], task });
    const source = if (probe) |p| fmt(alloc, "{s}/{s}/probe_{s}.sql", .{ v[2], task, p.name }) else fmt(alloc, "{s}/{s}/{s}", .{ v[2], task, sql_task.example_file });
    const want_path = if (probe) |p| fmt(alloc, "{s}/{s}/probe_{s}.error.txt", .{ v[2], task, p.name }) else fmt(alloc, "{s}/{s}/{s}", .{ v[2], task, sql_task.expected_file });
    const want = dir.readFileAlloc(alloc, want_path, 1 << 26) catch |e| return ioFailure(alloc, "read", want_path, e);
    // The program and the library by absolute path: the program runs from
    // the case's own folder.
    const program_path = dir.realpathAlloc(alloc, v[0]) catch |e| return ioFailure(alloc, "find", v[0], e);
    const libkomira = dir.realpathAlloc(alloc, v[1]) catch |e| return ioFailure(alloc, "find", v[1], e);
    const run_path = fmt(alloc, "{s}/run", .{v[4]});
    const tmp_path = fmt(alloc, "{s}/tmp", .{v[4]});
    dir.makePath(run_path) catch |e| return ioFailure(alloc, "make", run_path, e);
    dir.makePath(tmp_path) catch |e| return ioFailure(alloc, "make", tmp_path, e);
    var run_dir = dir.openDir(run_path, .{}) catch |e| return ioFailure(alloc, "open", run_path, e);
    defer run_dir.close();
    dir.copyFile(source, run_dir, sql_task.example_file, .{}) catch |e| return ioFailure(alloc, "copy", source, e);
    var env = std.process.EnvMap.init(alloc);
    env.put("TMPDIR", dir.realpathAlloc(alloc, tmp_path) catch |e| return ioFailure(alloc, "find", tmp_path, e)) catch oom();
    env.put("LC_ALL", "C") catch oom();
    env.put("TZ", "UTC0") catch oom();
    const r = std.process.Child.run(.{
        .allocator = alloc,
        .argv = &.{ program_path, "--libkomira", libkomira, "-f", sql_task.example_file },
        .cwd_dir = run_dir,
        .env_map = &env,
        .max_output_bytes = 1 << 26,
    }) catch |e| return ioFailure(alloc, "run", v[0], e);
    const run_ = sql_task.Run{ .end = expect_failure.endOf(r.term), .stdout = r.stdout, .stderr = r.stderr };
    const verdict = (if (probe) |p|
        sql_task.probeVerdict(alloc, display, p.name, run_, want)
    else
        sql_task.exampleVerdict(alloc, display, run_, want)) catch oom();
    const expected: ?[]const u8 = if (v[8].len > 0) v[8] else null;
    if (!sql_task.passes(expected, verdict)) {
        return .{ .code = 1, .stdout = sql_task.report(alloc, expected, verdict) catch oom() };
    }
    const done = if (expected) |e| fmt(alloc, "FAILED AS EXPECTED: {s}\n", .{e}) else "passed\n";
    writeFile(dir, v[5], done) catch |e| return ioFailure(alloc, "write", v[5], e);
    return .{ .code = 0, .stdout = "" };
}

/// What the tool does with `argv`, paths read relative to `dir`.
pub fn run(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Outcome {
    if (argv.len < 2) return usage(alloc, "no subcommand");
    if (std.mem.eql(u8, argv[1], "generate")) return generate(alloc, dir, argv);
    if (std.mem.eql(u8, argv[1], "map")) return map(alloc, dir, argv);
    if (std.mem.eql(u8, argv[1], "link")) return linkCmd(alloc, dir, argv);
    if (std.mem.eql(u8, argv[1], "link-check")) return linkCheck(alloc, dir, argv);
    if (std.mem.eql(u8, argv[1], "release-check")) return releaseCheck(alloc, dir, argv);
    if (std.mem.eql(u8, argv[1], "tasks-check")) return tasksCheck(alloc, dir, argv);
    if (std.mem.eql(u8, argv[1], "expect-failure")) return expectFailureCmd(alloc, dir, argv);
    if (std.mem.eql(u8, argv[1], "run-sql-task")) return runSqlTask(alloc, dir, argv);
    if (std.mem.eql(u8, argv[1], "run-task-example")) {
        const o = task_example.command(alloc, dir, argv[2..]);
        return .{ .code = o.code, .stdout = o.stdout };
    }
    return usage(alloc, fmt(alloc, "unknown subcommand {s}", .{argv[1]}));
}
