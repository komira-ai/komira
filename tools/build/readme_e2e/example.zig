//! The steps of the README e2e that follow `prepare` (verify.zig), each over the directory it prepared and
//! each a build action of its own (defs.bzl), so the examples of a README compile and run at once:
//!
//!   example   one README example: its program (`examples/src/readme_<import name>_<line>.mojo` of the
//!             prepared directory) is compiled against the installed prefix and nothing else, with the
//!             linker words of `link.args` (phase `compile`), and run through the gate that runs every
//!             welded test, given the words of `run.args` (phase `run`)
//!   scenario  one scenario the rule was given (a program and the text it must print): compiled and run
//!             exactly as an example is, in an empty working directory, and what it printed is held to
//!             the expected file byte for byte (tools/build/readme_examples, `output`) (phase `scenario`)
//!   join      the verdict of the package: one passed example for each line of the README's list and
//!             one passed scenario for each scenario given, and nothing else (phase `join`)
//!
//! The verdict of each step is the last line of its log, as `prepare`'s is.

const std = @import("std");
const Allocator = std.mem.Allocator;
const verify = @import("verify.zig");
const plan_mod = @import("plan.zig");
const compare_output = @import("output");

const Ctx = verify.Ctx;
const tail = verify.tail;
const concatArgs = verify.concatArgs;
const runProcess = verify.runProcess;
const withSourceRoot = verify.withSourceRoot;

/// What a later step reads from the directory `prepare` wrote.
const Prepared = struct {
    /// `-I<prefix>/lib/mojo`: the installed closure, and nothing else, for the compile.
    include: []const u8,
    /// The examples' programs.
    programs: []const u8,
    link_words: []const []const u8,
    lib_words: []const []const u8,
};

/// The prepared directory `dir`, its `@prefix@` words given this step's path of its prefix. A file of it
/// that is not there fails the step at `phase`.
fn load(c: *Ctx, phase: []const u8, dir: []const u8) !Prepared {
    const cwd = std.fs.cwd();
    const prefix = try c.path(&.{ dir, "prefix" });
    const prefix_abs = cwd.realpathAlloc(c.a, prefix) catch |e|
        return c.fail(phase, "the prepared directory {s} holds no prefix: {s}", .{ dir, @errorName(e) });
    var words: [2][]const []const u8 = undefined;
    for ([_][]const u8{ "link.args", "run.args" }, &words) |name, *w| {
        const p = try c.path(&.{ dir, name });
        const text = cwd.readFileAlloc(c.a, p, 1 << 20) catch |e|
            return c.fail(phase, "the prepared directory {s} holds no {s}: {s}", .{ dir, name, @errorName(e) });
        w.* = try verify.rebased(c.a, text, prefix_abs);
    }
    return .{
        .include = try std.fmt.allocPrint(c.a, "-I{s}/lib/mojo", .{prefix}),
        .programs = try c.path(&.{ dir, "examples", "src" }),
        .link_words = words[0],
        .lib_words = words[1],
    };
}

fn finish(step: anytype, c: *Ctx, o: anytype) !bool {
    step(c, o) catch |e| switch (e) {
        error.Failed => return false,
        else => return e,
    };
    return true;
}

pub const ExampleOptions = struct {
    /// The full name, `<namespace>/<name>`.
    package: []const u8,
    /// The directory `prepare` wrote.
    prepared: []const u8,
    /// The README line of the example's opening fence, as the list holds it.
    line: []const u8,
    /// Where the program is built and run.
    work: []const u8,
    /// Each command is its words; the step adds the arguments.
    readme_tool: []const []const u8,
    compile: []const []const u8,
    run: []const []const u8,
};

/// Compiles and runs one README example. True when it passed; the log holds the verdict.
pub fn example(a: Allocator, o: ExampleOptions, log: *std.ArrayList(u8)) !bool {
    var c = Ctx{ .a = a, .package = o.package, .log = log };
    return finish(exampleSteps, &c, o);
}

fn exampleSteps(c: *Ctx, o: ExampleOptions) !void {
    const cwd = std.fs.cwd();
    const p = try load(c, "compile", o.prepared);
    const import_name = plan_mod.importName(o.package);
    const display = try std.fmt.allocPrint(c.a, "{s}/README.md", .{o.package});
    const stem = try std.fmt.allocPrint(c.a, "readme_{s}_{s}", .{ import_name, o.line });
    const program = try c.path(&.{ p.programs, try std.fmt.allocPrint(c.a, "{s}.mojo", .{stem}) });
    const bin_dir = try c.path(&.{ o.work, "bin" });
    try cwd.makePath(bin_dir);
    const exe = try c.path(&.{ bin_dir, stem });
    const build = try concatArgs(c.a, try withSourceRoot(c.a, o.compile, p.programs), try std.mem.concat(c.a, []const u8, &.{ &.{p.include}, p.link_words, &.{ program, "-o", exe } }));
    const built = try runProcess(c, build, null, null);
    if (built.code != 0) {
        const report = try c.path(&.{ o.work, "reports", try std.fmt.allocPrint(c.a, "{s}.compile.txt", .{o.line}) });
        return c.fail("compile", "README.md:{s} does not compile against the installed package:\n{s}", .{ o.line, try tail(c.a, verify.mapped(c, o.readme_tool, built.output, display, report), 30) });
    }
    // The test root `gate mojo` runs: bin/<test> and share/, the working
    // directory of the test.
    const test_root = try c.path(&.{ o.work, "root", o.line });
    const root_bin = try c.path(&.{ test_root, "bin" });
    try cwd.makePath(root_bin);
    try cwd.makePath(try c.path(&.{ test_root, "share" }));
    const staged_exe = try c.path(&.{ root_bin, stem });
    cwd.copyFile(exe, cwd, staged_exe, .{}) catch |e|
        return c.fail("run", "cannot stage {s}: {s}", .{ exe, @errorName(e) });
    const markers = try c.path(&.{ o.work, "markers" });
    try cwd.makePath(markers);
    const marker = try c.path(&.{ markers, o.line });
    const label = try std.fmt.allocPrint(c.a, "{s}:README.md:{s}", .{ o.package, o.line });
    const ran = try concatArgs(c.a, o.run, try std.mem.concat(c.a, []const u8, &.{ &.{ "--label", label, "--test", staged_exe, "--marker", marker }, p.lib_words }));
    const result = try runProcess(c, ran, null, null);
    if (result.code != 0) {
        const report = try c.path(&.{ o.work, "reports", try std.fmt.allocPrint(c.a, "{s}.run.txt", .{o.line}) });
        return c.fail("run", "README.md:{s} fails when run:\n{s}", .{ o.line, try tail(c.a, verify.mapped(c, o.readme_tool, result.output, display, report), 30) });
    }
    c.say("{s}", .{try examplePassed(c.a, o.line)});
}

/// The verdict of an example that passed: its marker's text, without the line feed.
pub fn examplePassed(a: Allocator, line: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "example README.md:{s}: compiled and passed", .{line});
}

/// A program of the package's user and the text it must print: both are files.
pub const Scenario = struct {
    name: []const u8,
    /// The Mojo source, compiled as an example is.
    program: []const u8,
    /// What the program prints to stdout, byte for byte.
    expected: []const u8,
};

pub const ScenarioOptions = struct {
    package: []const u8,
    prepared: []const u8,
    scenario: Scenario,
    work: []const u8,
    compile: []const []const u8,
    run: []const []const u8,
};

/// Compiles and runs one scenario and holds what it printed to the expected file. True when it passed.
pub fn scenario(a: Allocator, o: ScenarioOptions, log: *std.ArrayList(u8)) !bool {
    var c = Ctx{ .a = a, .package = o.package, .log = log };
    return finish(scenarioSteps, &c, o);
}

/// The scenario's program compiled against the prefix like an example (the same compile command, the
/// same link words), run through the same gate in an empty working directory with its stdout kept in a
/// file, and that file held byte for byte to the expected one.
fn scenarioSteps(c: *Ctx, o: ScenarioOptions) !void {
    const sc = o.scenario;
    const cwd = std.fs.cwd();
    const p = try load(c, "scenario", o.prepared);
    const src_dir = try c.path(&.{ o.work, "scenarios", "src" });
    try cwd.makePath(src_dir);
    const program = try c.path(&.{ src_dir, try std.fmt.allocPrint(c.a, "{s}.mojo", .{sc.name}) });
    cwd.copyFile(sc.program, cwd, program, .{}) catch |e|
        return c.fail("scenario", "cannot read the program {s} of scenario {s}: {s}", .{ sc.program, sc.name, @errorName(e) });
    const want = cwd.readFileAlloc(c.a, sc.expected, 1 << 24) catch |e|
        return c.fail("scenario", "cannot read the expected output {s} of scenario {s}: {s}", .{ sc.expected, sc.name, @errorName(e) });
    // The test root `gate mojo` runs: bin/<test> and share/, the empty working directory of the test.
    const test_root = try c.path(&.{ o.work, "scenarios", "root", sc.name });
    const root_bin = try c.path(&.{ test_root, "bin" });
    try cwd.makePath(root_bin);
    try cwd.makePath(try c.path(&.{ test_root, "share" }));
    const stem = try std.fmt.allocPrint(c.a, "scenario_{s}", .{sc.name});
    const staged_exe = try c.path(&.{ root_bin, stem });
    const build = try concatArgs(c.a, try withSourceRoot(c.a, o.compile, src_dir), try std.mem.concat(c.a, []const u8, &.{ &.{p.include}, p.link_words, &.{ program, "-o", staged_exe } }));
    const built = try runProcess(c, build, null, null);
    if (built.code != 0) {
        return c.fail("scenario", "scenario {s} does not compile against the installed package:\n{s}", .{ sc.name, try tail(c.a, built.output, 30) });
    }
    const markers = try c.path(&.{ o.work, "scenarios", "markers" });
    try cwd.makePath(markers);
    const stdout_dir = try c.path(&.{ o.work, "scenarios", "stdout" });
    try cwd.makePath(stdout_dir);
    const stdout_file = try c.path(&.{ stdout_dir, sc.name });
    const label = try std.fmt.allocPrint(c.a, "{s}:scenario:{s}", .{ o.package, sc.name });
    const ran = try concatArgs(c.a, o.run, try std.mem.concat(c.a, []const u8, &.{
        &.{ "--label", label, "--test", staged_exe, "--marker", try c.path(&.{ markers, sc.name }), "--stdout", stdout_file },
        p.lib_words,
    }));
    const result = try runProcess(c, ran, null, null);
    if (result.code != 0) {
        return c.fail("scenario", "scenario {s} fails when run:\n{s}", .{ sc.name, try tail(c.a, result.output, 30) });
    }
    const got = cwd.readFileAlloc(c.a, stdout_file, 1 << 24) catch |e|
        return c.fail("scenario", "scenario {s} left no stdout file {s}: {s}", .{ sc.name, stdout_file, @errorName(e) });
    const display = try std.fmt.allocPrint(c.a, "scenario {s} stdout", .{sc.name});
    if (try compare_output.compare(c.a, display, want, got)) |refusal| {
        return c.fail("scenario", "scenario {s} did not print what {s} holds:\n{s}", .{ sc.name, sc.expected, refusal });
    }
    c.say("{s}{d} byte(s)", .{ try scenarioPassedPrefix(c.a, sc.name), want.len });
}

/// The verdict of a scenario that passed, up to the number of bytes it printed.
pub fn scenarioPassedPrefix(a: Allocator, name: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "scenario {s}: compiled, ran, and printed the expected ", .{name});
}

/// A step's marker: the example's README line or the scenario's name, and the file the step wrote.
pub const Passed = struct { key: []const u8, file: []const u8 };

pub const JoinOptions = struct {
    package: []const u8,
    version: []const u8,
    /// The README line of each example, one per line, as `prepare` wrote them.
    examples: []const u8,
    /// The marker of each example step.
    passed_examples: []const Passed = &.{},
    /// The marker of each scenario step.
    passed_scenarios: []const Passed = &.{},
};

/// The package's verdict from the markers of its steps. True when every example of the list and every
/// scenario given passed, and no marker is for an example the list does not hold.
pub fn join(a: Allocator, o: JoinOptions, log: *std.ArrayList(u8)) !bool {
    var c = Ctx{ .a = a, .package = o.package, .log = log };
    return finish(joinSteps, &c, o);
}

fn markerText(c: *Ctx, m: Passed, what: []const u8) ![]const u8 {
    const text = std.fs.cwd().readFileAlloc(c.a, m.file, 1 << 16) catch |e|
        return c.fail("join", "cannot read the marker {s} of {s}: {s}", .{ m.file, what, @errorName(e) });
    return std.mem.trimRight(u8, text, "\n");
}

fn joinSteps(c: *Ctx, o: JoinOptions) !void {
    const list = std.fs.cwd().readFileAlloc(c.a, o.examples, 1 << 20) catch |e|
        return c.fail("join", "cannot read the list of examples {s}: {s}", .{ o.examples, @errorName(e) });
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, list, '\n');
    while (it.next()) |l| {
        const t = std.mem.trim(u8, l, " \r");
        if (t.len != 0) try lines.append(c.a, t);
    }
    if (lines.items.len == 0) {
        return c.fail("readme", "the README holds no ```mojo example, so nothing would be compiled or run", .{});
    }
    for (lines.items) |line| {
        const what = try std.fmt.allocPrint(c.a, "README.md:{s}", .{line});
        const m = for (o.passed_examples) |x| {
            if (std.mem.eql(u8, x.key, line)) break x;
        } else return c.fail("join", "{s} has no marker: the example was not compiled and run", .{what});
        const text = try markerText(c, m, what);
        if (!std.mem.eql(u8, text, try examplePassed(c.a, line))) {
            return c.fail("join", "the marker {s} of {s} says `{s}`, not that the example passed", .{ m.file, what, text });
        }
    }
    for (o.passed_examples) |m| {
        for (lines.items) |line| {
            if (std.mem.eql(u8, m.key, line)) break;
        } else return c.fail("join", "the marker {s} is for README.md:{s}, which is not an example of the README", .{ m.file, m.key });
    }
    for (o.passed_scenarios) |m| {
        const what = try std.fmt.allocPrint(c.a, "scenario {s}", .{m.key});
        const text = try markerText(c, m, what);
        if (!std.mem.startsWith(u8, text, try scenarioPassedPrefix(c.a, m.key))) {
            return c.fail("join", "the marker {s} of {s} says `{s}`, not that the scenario passed", .{ m.file, what, text });
        }
    }
    if (o.passed_scenarios.len == 0) {
        c.say("PASS {s} {s}: {d} README example(s) compiled and ran against the installed package", .{ o.package, o.version, lines.items.len });
    } else {
        c.say("PASS {s} {s}: {d} README example(s) compiled and ran against the installed package, and {d} scenario(s) printed what was expected", .{ o.package, o.version, lines.items.len, o.passed_scenarios.len });
    }
}
