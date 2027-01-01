//! The commands of `readme_e2e` (main.zig): flags, files and exit status.
//!
//! The README e2e of a package is `prepare`, then one `example` for each line of its list and one
//! `scenario` for each scenario, which do not depend on each other, then `join` over their markers
//! (defs.bzl runs each as a build action of its own).
//!
//!     readme_e2e prepare --package P --version V --mojo M --staged DIR --work DIR
//!                        --examples FILE --mopm CMD --readme-tool CMD
//!         Installs P from the staged set DIR into a fresh project below --work, and cuts the
//!         README the set holds into one program per example (verify.zig), whose README lines
//!         it writes to --examples, one per line. Each CMD is a file holding one word of a
//!         command per line; the e2e adds the arguments. Exit 0 when the package passed,
//!         1 when it did not.
//!     readme_e2e example --package P --prepared DIR --line N --work DIR --marker FILE
//!                        --readme-tool CMD --compile CMD --run CMD
//!         Compiles the example of README line N (digits) against the prefix prepare wrote to
//!         DIR, and runs it (example.zig).
//!     readme_e2e scenario --package P --prepared DIR --name NAME --program FILE --expected FILE
//!                         --work DIR --marker FILE --compile CMD --run CMD
//!         Compiles and runs the Mojo program FILE as an example is, and holds what it prints
//!         to stdout to the file --expected, byte for byte. NAME is letters, digits and
//!         underscores.
//!     readme_e2e join --package P --version V --examples FILE --marker FILE
//!                     (--example N MARKER)... (--scenario NAME MARKER)...
//!         The package's verdict: passes when each line of --examples has the marker of an
//!         example that passed, no marker is for a line it lacks, and each scenario's marker is
//!         one of a scenario that passed (example.zig). Neither N nor NAME is given twice.
//!
//! `example`, `scenario` and `join` write --marker, the verdict line, and only then, when the step
//! passed: exit 0; 1 when it did not.
//!     readme_e2e assemble --out DIR --mojo M (--member NAME VERSION CONDA README)...
//!         Writes the staged set of the packages (assemble.zig). Exit 0, or 1
//!         when a member is refused (nothing is written then).
//!     readme_e2e take --staged DIR --out DIR
//!         Copies every file of the staged set DIR to the same path below --out,
//!         unchanged (take.zig): the one action that uploads a set the build did
//!         not make. Exit 0, or 1 when an entry is refused or cannot be copied.
//!
//! A flag is `--name value`. Everything goes to stdout. Exit 2: bad usage, or a
//! file that cannot be read or written.

const std = @import("std");
const Allocator = std.mem.Allocator;
const verify = @import("verify.zig");
const example = @import("example.zig");
const assemble = @import("assemble.zig");
const take = @import("take.zig");

const USAGE =
    "usage: readme_e2e prepare --package P --version V --mojo M --staged DIR --work DIR --examples FILE --mopm CMD --readme-tool CMD\n" ++
    "       readme_e2e example --package P --prepared DIR --line N --work DIR --marker FILE --readme-tool CMD --compile CMD --run CMD\n" ++
    "       readme_e2e scenario --package P --prepared DIR --name NAME --program FILE --expected FILE --work DIR --marker FILE --compile CMD --run CMD\n" ++
    "       readme_e2e join --package P --version V --examples FILE --marker FILE (--example N MARKER)... (--scenario NAME MARKER)...\n" ++
    "       readme_e2e assemble --out DIR --mojo M (--member NAME VERSION CONDA README)...\n" ++
    "       readme_e2e take --staged DIR --out DIR\n";

fn usage(a: Allocator, out: *std.ArrayList(u8), comptime fmt: []const u8, args: anytype) !u8 {
    const text = try std.fmt.allocPrint(a, "readme_e2e: " ++ fmt ++ "\n" ++ USAGE, args);
    try out.appendSlice(a, text);
    return 2;
}

/// The words of a command file: one per non-empty line.
fn words(a: Allocator, path: []const u8) ![]const []const u8 {
    const text = try std.fs.cwd().readFileAlloc(a, path, 1 << 20);
    var list: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, text, '\n');
    while (it.next()) |w| try list.append(a, w);
    return list.items;
}

/// A scenario's name is a file name of the work directory: letters, digits and underscores.
fn scenarioName(name: []const u8) bool {
    if (name.len == 0) return false;
    for (name) |ch| {
        if (!std.ascii.isAlphanumeric(ch) and ch != '_') return false;
    }
    return true;
}

/// An example is named by the README line of its fence: digits.
fn lineNumber(line: []const u8) bool {
    if (line.len == 0) return false;
    for (line) |ch| {
        if (!std.ascii.isDigit(ch)) return false;
    }
    return true;
}

/// Runs the command in `args` (argv without the program name), writing what
/// the process prints to `out`; returns the exit status.
pub fn execute(a: Allocator, args: []const []const u8, out: *std.ArrayList(u8)) !u8 {
    if (args.len == 0) return usage(a, out, "no command", .{});
    if (std.mem.eql(u8, args[0], "prepare")) return prepareCommand(a, args[1..], out);
    if (std.mem.eql(u8, args[0], "example")) return exampleCommand(a, args[1..], out);
    if (std.mem.eql(u8, args[0], "scenario")) return scenarioCommand(a, args[1..], out);
    if (std.mem.eql(u8, args[0], "join")) return joinCommand(a, args[1..], out);
    if (std.mem.eql(u8, args[0], "assemble")) return assembleCommand(a, args[1..], out);
    if (std.mem.eql(u8, args[0], "take")) return takeCommand(a, args[1..], out);
    return usage(a, out, "unknown command {s}", .{args[0]});
}

/// The `--name value` flags of a command, each required and given once, and the repeated
/// `--<pair> KEY FILE` flags of `join`.
fn Flags(comptime names: []const []const u8) type {
    return struct {
        values: [names.len][]const u8 = undefined,
        pairs: std.ArrayList(Pair) = .empty,

        const Self = @This();
        const Pair = struct { flag: []const u8, item: example.Passed };

        /// Null after writing the usage to `out` (`code` holds its exit status).
        fn parse(a: Allocator, args: []const []const u8, pair_flags: []const []const u8, out: *std.ArrayList(u8), code: *u8) !?Self {
            var self = Self{};
            var seen: [names.len]bool = .{false} ** names.len;
            var i: usize = 0;
            outer: while (i < args.len) {
                for (pair_flags) |f| {
                    if (!std.mem.eql(u8, args[i], f)) continue;
                    if (i + 2 >= args.len) {
                        code.* = try usage(a, out, "{s} takes two values", .{f});
                        return null;
                    }
                    try self.pairs.append(a, .{ .flag = f, .item = .{ .key = args[i + 1], .file = args[i + 2] } });
                    i += 3;
                    continue :outer;
                }
                inline for (names, 0..) |f, k| {
                    if (std.mem.eql(u8, args[i], f)) {
                        if (i + 1 >= args.len) {
                            code.* = try usage(a, out, "{s} takes a value", .{f});
                            return null;
                        }
                        if (seen[k]) {
                            code.* = try usage(a, out, "{s} is given twice", .{f});
                            return null;
                        }
                        seen[k] = true;
                        self.values[k] = args[i + 1];
                        i += 2;
                        continue :outer;
                    }
                }
                code.* = try usage(a, out, "unknown argument {s}", .{args[i]});
                return null;
            }
            inline for (names, 0..) |f, k| {
                if (!seen[k] or self.values[k].len == 0) {
                    code.* = try usage(a, out, "{s} is required", .{f});
                    return null;
                }
            }
            return self;
        }

        fn get(self: Self, comptime name: []const u8) []const u8 {
            inline for (names, 0..) |f, k| {
                if (comptime std.mem.eql(u8, f, name)) return self.values[k];
            }
            @compileError("no flag " ++ name);
        }
    };
}

/// The words of the command file of `flag`, or null after writing the usage to `out`.
fn command(a: Allocator, path: []const u8, flag: []const u8, out: *std.ArrayList(u8), code: *u8) !?[]const []const u8 {
    const w = words(a, path) catch |e| {
        code.* = try usage(a, out, "cannot read {s}: {s}", .{ flag, @errorName(e) });
        return null;
    };
    if (w.len == 0) {
        code.* = try usage(a, out, "a command file holds no word", .{});
        return null;
    }
    return w;
}

/// Exit 0 after writing the verdict, the last line of `out`, to `marker`: the proof the build keeps,
/// written only when the step passed. Exit 1 when it did not.
fn verdict(a: Allocator, ok: bool, marker: []const u8, out: *std.ArrayList(u8)) !u8 {
    if (!ok) return 1;
    const last = std.mem.lastIndexOfScalar(u8, std.mem.trimRight(u8, out.items, "\n"), '\n');
    const line = std.mem.trimRight(u8, out.items[if (last) |l| l + 1 else 0..], "\n");
    const text = try std.fmt.allocPrint(a, "{s}\n", .{line});
    std.fs.cwd().writeFile(.{ .sub_path = marker, .data = text }) catch |e| return usage(a, out, "cannot write {s}: {s}", .{ marker, @errorName(e) });
    return 0;
}

fn prepareCommand(a: Allocator, args: []const []const u8, out: *std.ArrayList(u8)) !u8 {
    var code: u8 = 2;
    const f = (try Flags(&.{ "--package", "--version", "--mojo", "--staged", "--work", "--examples", "--mopm", "--readme-tool" }).parse(a, args, &.{}, out, &code)) orelse return code;
    const mopm = (try command(a, f.get("--mopm"), "--mopm", out, &code)) orelse return code;
    const readme_tool = (try command(a, f.get("--readme-tool"), "--readme-tool", out, &code)) orelse return code;
    const ok = try verify.prepare(a, .{
        .package = f.get("--package"),
        .version = f.get("--version"),
        .mojo = f.get("--mojo"),
        .staged = f.get("--staged"),
        .work = f.get("--work"),
        .examples = f.get("--examples"),
        .mopm = mopm,
        .readme_tool = readme_tool,
    }, out);
    return if (ok) 0 else 1;
}

fn exampleCommand(a: Allocator, args: []const []const u8, out: *std.ArrayList(u8)) !u8 {
    var code: u8 = 2;
    const f = (try Flags(&.{ "--package", "--prepared", "--line", "--work", "--marker", "--readme-tool", "--compile", "--run" }).parse(a, args, &.{}, out, &code)) orelse return code;
    if (!lineNumber(f.get("--line"))) return usage(a, out, "--line '{s}' is not a README line number", .{f.get("--line")});
    const readme_tool = (try command(a, f.get("--readme-tool"), "--readme-tool", out, &code)) orelse return code;
    const compile = (try command(a, f.get("--compile"), "--compile", out, &code)) orelse return code;
    const run = (try command(a, f.get("--run"), "--run", out, &code)) orelse return code;
    const ok = try example.example(a, .{
        .package = f.get("--package"),
        .prepared = f.get("--prepared"),
        .line = f.get("--line"),
        .work = f.get("--work"),
        .readme_tool = readme_tool,
        .compile = compile,
        .run = run,
    }, out);
    return verdict(a, ok, f.get("--marker"), out);
}

fn scenarioCommand(a: Allocator, args: []const []const u8, out: *std.ArrayList(u8)) !u8 {
    var code: u8 = 2;
    const f = (try Flags(&.{ "--package", "--prepared", "--name", "--program", "--expected", "--work", "--marker", "--compile", "--run" }).parse(a, args, &.{}, out, &code)) orelse return code;
    const name = f.get("--name");
    if (!scenarioName(name)) return usage(a, out, "--name '{s}' is not letters, digits and underscores", .{name});
    const compile = (try command(a, f.get("--compile"), "--compile", out, &code)) orelse return code;
    const run = (try command(a, f.get("--run"), "--run", out, &code)) orelse return code;
    const ok = try example.scenario(a, .{
        .package = f.get("--package"),
        .prepared = f.get("--prepared"),
        .scenario = .{ .name = name, .program = f.get("--program"), .expected = f.get("--expected") },
        .work = f.get("--work"),
        .compile = compile,
        .run = run,
    }, out);
    return verdict(a, ok, f.get("--marker"), out);
}

fn joinCommand(a: Allocator, args: []const []const u8, out: *std.ArrayList(u8)) !u8 {
    var code: u8 = 2;
    const f = (try Flags(&.{ "--package", "--version", "--examples", "--marker" }).parse(a, args, &.{ "--example", "--scenario" }, out, &code)) orelse return code;
    var examples: std.ArrayList(example.Passed) = .empty;
    var scenarios: std.ArrayList(example.Passed) = .empty;
    for (f.pairs.items) |p| {
        const is_example = std.mem.eql(u8, p.flag, "--example");
        const list = if (is_example) &examples else &scenarios;
        if (is_example and !lineNumber(p.item.key)) return usage(a, out, "--example '{s}' is not a README line number", .{p.item.key});
        if (!is_example and !scenarioName(p.item.key)) return usage(a, out, "--scenario name '{s}' is not letters, digits and underscores", .{p.item.key});
        if (p.item.file.len == 0) return usage(a, out, "{s} {s} names an empty file", .{ p.flag, p.item.key });
        for (list.items) |q| {
            if (std.mem.eql(u8, q.key, p.item.key)) return usage(a, out, "{s} {s} is given twice", .{ p.flag, p.item.key });
        }
        try list.append(a, p.item);
    }
    const ok = try example.join(a, .{
        .package = f.get("--package"),
        .version = f.get("--version"),
        .examples = f.get("--examples"),
        .passed_examples = examples.items,
        .passed_scenarios = scenarios.items,
    }, out);
    return verdict(a, ok, f.get("--marker"), out);
}

fn assembleCommand(a: Allocator, args: []const []const u8, out: *std.ArrayList(u8)) !u8 {
    var out_dir: ?[]const u8 = null;
    var mojo: ?[]const u8 = null;
    var members: std.ArrayList(assemble.Member) = .empty;
    var i: usize = 0;
    while (i < args.len) {
        const flag = args[i];
        if (std.mem.eql(u8, flag, "--member")) {
            if (i + 4 >= args.len) return usage(a, out, "--member takes NAME VERSION CONDA README", .{});
            try members.append(a, .{ .name = args[i + 1], .version = args[i + 2], .conda = args[i + 3], .readme = args[i + 4] });
            i += 5;
            continue;
        }
        if (i + 1 >= args.len) return usage(a, out, "{s} takes a value", .{flag});
        if (std.mem.eql(u8, flag, "--out")) {
            if (out_dir != null) return usage(a, out, "--out is given twice", .{});
            out_dir = args[i + 1];
        } else if (std.mem.eql(u8, flag, "--mojo")) {
            if (mojo != null) return usage(a, out, "--mojo is given twice", .{});
            mojo = args[i + 1];
        } else return usage(a, out, "unknown argument {s}", .{flag});
        i += 2;
    }
    const dir = out_dir orelse return usage(a, out, "--out is required", .{});
    const m = mojo orelse return usage(a, out, "--mojo is required", .{});
    if (members.items.len == 0) return usage(a, out, "at least one --member is required", .{});
    const ok = try assemble.assemble(a, .{ .out = dir, .mojo = m, .members = members.items }, out);
    return if (ok) 0 else 1;
}

fn takeCommand(a: Allocator, args: []const []const u8, out: *std.ArrayList(u8)) !u8 {
    var staged: ?[]const u8 = null;
    var out_dir: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const flag = args[i];
        const slot = if (std.mem.eql(u8, flag, "--staged")) &staged else if (std.mem.eql(u8, flag, "--out")) &out_dir else return usage(a, out, "unknown argument {s}", .{flag});
        if (i + 1 >= args.len) return usage(a, out, "{s} takes a value", .{flag});
        if (slot.* != null) return usage(a, out, "{s} is given twice", .{flag});
        if (args[i + 1].len == 0) return usage(a, out, "{s} is required", .{flag});
        slot.* = args[i + 1];
    }
    const s = staged orelse return usage(a, out, "--staged is required", .{});
    const o = out_dir orelse return usage(a, out, "--out is required", .{});
    const ok = try take.take(a, .{ .staged = s, .out = o }, out);
    return if (ok) 0 else 1;
}
