//! The harness of the scenarios (scenario.zig): the made-up packages, the files and commands of one
//! scenario's work directory, and the steps of the README e2e run over them as the rule runs them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const fix = @import("fixture.zig");

pub fn die(comptime fmt: []const u8, args: anytype) noreturn {
    var buf: [8192]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "scenario: " ++ fmt ++ "\n", args) catch "scenario: failed\n";
    std.fs.File.stderr().writeAll(text) catch {};
    std.process.exit(1);
}

pub const Result = struct { code: u8, out: []const u8 };

/// The namespace of every package of the scenarios (a test namespace: the staged set is an overlay,
/// which takes any namespace). A `Pkg.name` is the import name; the full name is `example/<name>`.
const namespace = "example";

pub fn fullName(a: Allocator, name: []const u8) []const u8 {
    return std.fmt.allocPrint(a, namespace ++ "/{s}", .{name}) catch die("out of memory", .{});
}

pub const Pkg = struct {
    /// The import name.
    name: []const u8,
    version: []const u8 = "1.2.3",
    /// The import names of the packages it needs.
    deps: []const []const u8 = &.{},
    readme: []const u8,
    /// The import name of the package the file holds, for a scenario that needs another one.
    payload_name: ?[]const u8 = null,
    /// Static native libraries the package declares (and, unless `ship` is false, holds).
    natives: []const fix.Static = &.{},
    /// Shared native libraries the package declares (and, unless `ship` is false, holds).
    shared: []const fix.Shared = &.{},
};

pub const Env = struct {
    a: Allocator,
    tool: []const u8,
    fake: []const u8,
    readme_tool: []const u8,
    work: []const u8,

    pub fn join(self: Env, parts: []const []const u8) []u8 {
        var all: std.ArrayList([]const u8) = .empty;
        all.append(self.a, self.work) catch die("out of memory", .{});
        all.appendSlice(self.a, parts) catch die("out of memory", .{});
        return std.fs.path.join(self.a, all.items) catch die("out of memory", .{});
    }

    pub fn put(self: Env, rel: []const u8, bytes: []const u8) void {
        const p = self.join(&.{rel});
        if (std.fs.path.dirname(p)) |d| std.fs.cwd().makePath(d) catch |e| die("cannot make {s}: {s}", .{ d, @errorName(e) });
        std.fs.cwd().writeFile(.{ .sub_path = p, .data = bytes }) catch |e| die("cannot write {s}: {s}", .{ p, @errorName(e) });
    }

    pub fn get(self: Env, rel: []const u8) ?[]u8 {
        return std.fs.cwd().readFileAlloc(self.a, self.join(&.{rel}), 1 << 26) catch null;
    }

    pub fn exists(self: Env, rel: []const u8) bool {
        std.fs.cwd().access(self.join(&.{rel}), .{}) catch return false;
        return true;
    }

    pub fn exec(self: Env, argv: []const []const u8) Result {
        const r = std.process.Child.run(.{ .allocator = self.a, .argv = argv, .max_output_bytes = 4 << 20 }) catch |e|
            die("cannot run {s}: {s}", .{ argv[0], @errorName(e) });
        const code: u8 = switch (r.term) {
            .Exited => |c| c,
            else => 255,
        };
        return .{ .code = code, .out = std.mem.concat(self.a, u8, &.{ r.stdout, r.stderr }) catch die("out of memory", .{}) };
    }

    /// The command file `name` holding `words`, one per line.
    pub fn cmd(self: Env, name: []const u8, words: []const []const u8) []const u8 {
        var text: std.ArrayList(u8) = .empty;
        for (words) |w| {
            text.appendSlice(self.a, w) catch die("out of memory", .{});
            text.append(self.a, '\n') catch die("out of memory", .{});
        }
        const rel = std.fmt.allocPrint(self.a, "cmds/{s}", .{name}) catch die("out of memory", .{});
        self.put(rel, text.items);
        return self.join(&.{rel});
    }

    /// Makes the packages' `.conda` files and READMEs, and the staged set of them
    /// in `set`, with the real `assemble`. Returns its result.
    pub fn stage(self: Env, pkgs: []const Pkg, mojo: []const u8) Result {
        var argv: std.ArrayList([]const u8) = .empty;
        const build = std.fmt.allocPrint(self.a, "mojo{s}_0", .{mojo}) catch die("out of memory", .{});
        argv.appendSlice(self.a, &.{ self.tool, "assemble", "--out", self.join(&.{"set"}), "--mojo", mojo }) catch die("out of memory", .{});
        for (pkgs) |p| {
            const inside = p.payload_name orelse p.name;
            const mojoc = std.fmt.allocPrint(self.a, "mojoc of {s}", .{inside}) catch die("out of memory", .{});
            const deps = self.a.alloc([]const u8, p.deps.len) catch die("out of memory", .{});
            for (p.deps, deps) |d, *out| out.* = fullName(self.a, d);
            const bytes = fix.packageShared(self.a, fullName(self.a, inside), p.version, build, mojoc, deps, p.natives, p.shared) catch die("cannot build the fixture {s}", .{p.name});
            const file = std.fmt.allocPrint(self.a, "in/{s}/linux-64/mojo-" ++ namespace ++ ".{s}-{s}-{s}.conda", .{ p.name, p.name, p.version, build }) catch die("out of memory", .{});
            self.put(file, bytes);
            const readme = std.fmt.allocPrint(self.a, "in/{s}/README.md", .{p.name}) catch die("out of memory", .{});
            self.put(readme, p.readme);
            argv.appendSlice(self.a, &.{ "--member", fullName(self.a, p.name), p.version, self.join(&.{file}), self.join(&.{readme}) }) catch die("out of memory", .{});
        }
        return self.exec(argv.items);
    }

    /// The README e2e of `package` (an import name) over `set`, with `mopm` as the stand-in's name.
    pub fn verify(self: Env, package: []const u8, version: []const u8, mojo: []const u8, mopm: []const u8) Result {
        return self.verifyWith(package, version, mojo, mopm, &.{});
    }

    fn append(self: Env, list: *std.ArrayList([]const u8), items: []const []const u8) void {
        list.appendSlice(self.a, items) catch die("out of memory", .{});
    }

    /// The same, with `extra` holding a `--scenario NAME PROGRAM EXPECTED` for each scenario of the run.
    /// The steps run as the rule runs them (defs.bzl): `prepare` into `prep`, which is then moved to
    /// `run`, so the later steps find the prepared directory at another path than the one it was written
    /// at, as a build action on another host does; one `example` for each line of the list and one
    /// `scenario` for each scenario, every one of them, each with a work directory of its own below
    /// `steps`; and `join` over their markers, writing `run.marker`, once every one passed. The result
    /// holds the output of every step that ran, and the exit status of `prepare` when it failed, else
    /// that of the first example or scenario that failed, else `join`'s.
    pub fn verifyWith(self: Env, package: []const u8, version: []const u8, mojo: []const u8, mopm: []const u8, extra: []const []const u8) Result {
        const fake = self.fake;
        const full = fullName(self.a, package);
        const readme = self.cmd("readme", &.{self.readme_tool});
        const compile = self.cmd("compile", &.{ fake, "compile", "build" });
        const run = self.cmd("run", &.{ fake, "gate", "mojo" });
        const examples = self.join(&.{"examples.list"});
        var log: std.ArrayList(u8) = .empty;
        const prepared = self.exec(&.{
            self.tool,      "prepare",
            "--package",    full,
            "--version",    version,
            "--mojo",       mojo,
            "--staged",     self.join(&.{"set"}),
            "--work",       self.join(&.{"prep"}),
            "--examples",   examples,
            "--mopm",       self.cmd("mopm", &.{ fake, mopm }),
            "--readme-tool", readme,
        });
        log.appendSlice(self.a, prepared.out) catch die("out of memory", .{});
        if (self.exists("prep")) std.fs.cwd().rename(self.join(&.{"prep"}), self.join(&.{"run"})) catch |e| die("cannot move prep to run: {s}", .{@errorName(e)});
        if (prepared.code != 0) return .{ .code = prepared.code, .out = log.items };
        var code: u8 = 0;
        var joined: std.ArrayList([]const u8) = .empty;
        self.append(&joined, &.{ self.tool, "join", "--package", full, "--version", version, "--examples", examples, "--marker", self.join(&.{"run.marker"}) });
        const list = std.fs.cwd().readFileAlloc(self.a, examples, 1 << 20) catch |e| die("cannot read {s}: {s}", .{ examples, @errorName(e) });
        var lines = std.mem.tokenizeScalar(u8, list, '\n');
        while (lines.next()) |line| {
            const step = lineText(self, "steps/example_{s}", .{line});
            const marker = self.join(&.{lineText(self, "{s}.passed", .{step})});
            const r = self.exec(&.{
                self.tool,      "example",
                "--package",    full,
                "--prepared",   self.join(&.{"run"}),
                "--line",       line,
                "--work",       self.join(&.{step}),
                "--marker",     marker,
                "--readme-tool", readme,
                "--compile",    compile,
                "--run",        run,
            });
            log.appendSlice(self.a, r.out) catch die("out of memory", .{});
            if (r.code != 0 and code == 0) code = r.code;
            self.append(&joined, &.{ "--example", line, marker });
        }
        var i: usize = 0;
        while (i + 3 < extra.len) : (i += 4) {
            const name = extra[i + 1];
            const step = lineText(self, "steps/{s}", .{name});
            const marker = self.join(&.{lineText(self, "{s}.passed", .{step})});
            const r = self.exec(&.{
                self.tool,    "scenario",
                "--package",  full,
                "--prepared", self.join(&.{"run"}),
                "--name",     name,
                "--program",  extra[i + 2],
                "--expected", extra[i + 3],
                "--work",     self.join(&.{step}),
                "--marker",   marker,
                "--compile",  compile,
                "--run",      run,
            });
            log.appendSlice(self.a, r.out) catch die("out of memory", .{});
            if (r.code != 0 and code == 0) code = r.code;
            self.append(&joined, &.{ "--scenario", name, marker });
        }
        if (code != 0) return .{ .code = code, .out = log.items };
        const j = self.exec(joined.items);
        log.appendSlice(self.a, j.out) catch die("out of memory", .{});
        return .{ .code = j.code, .out = log.items };
    }
};

pub fn lineText(env: Env, comptime fmt: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(env.a, fmt, args) catch die("out of memory", .{});
}
