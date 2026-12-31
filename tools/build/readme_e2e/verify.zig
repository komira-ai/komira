//! `readme_e2e verify`: one package of a staged set, tried as a user of it.
//!
//! The steps, each with the phase its failure is named by:
//!
//!   staged    the staged set's plan.json holds the package at the version
//!             (an `upload` member), names its README, and the README is there
//!   install   a fresh project (a mopm.toml of its own, nothing else) runs
//!             `mopm add <namespace>/<name>@=<version> --overlay <staged set> --registry
//!             <a loopback registry that refuses every request but its own
//!             configuration and the index of each member the set uploads>`
//!             (offline.zig), so a closure member the set lacks
//!             is a refusal and not a fetch; the lock
//!             it writes names the closure, each locked file is the staged
//!             file byte for byte (sha256 and size) and the plan's, and each of
//!             the host's subdir (or `noarch`) is unpacked into the project's
//!             prefix, `lib/mojo/<import name>.mojoc` (the import name is the part
//!             of the full name after the slash). A release built for several
//!             platforms locks a package once per subdir; the builds for another
//!             platform are checked against the plan like the host's, and never
//!             unpacked or linked, as `mopm sync` installs only the host's
//!   readme    the README the set holds is cut into one program per example
//!             (tools/build/readme_examples, as the README gate of
//!             tools/build/mojo does), with no relative link
//!   compile   each program is compiled against the prefix and nothing else
//!   run       each program is run through the gate that runs every welded test; when the
//!             closure ships a shared native library, the gate is given `--lib-dir <prefix>/lib`,
//!             where the library was unpacked, so a program that opens it by its bare name finds it
//!   scenario  each scenario the rule was given (a program and the text it must print) is compiled
//!             and run exactly as an example is, in an empty working directory, and what it printed
//!             is held to the expected file byte for byte (tools/build/readme_examples, `output`)
//!
//! Nothing of the package's source tree is an input: the packages, the README
//! and the lock all come from the staged set. `mopm sync` installs a lock with
//! pixi, which fetches the compiler from the network, so the closure is
//! unpacked here from the files the lock pins (sha256 and size checked first)
//! into the same `lib/mojo` layout that sync leaves in a prefix.
//!
//! The verdict is the last line of the log: `PASS ...` or `FAIL <phase>: ...`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const conda = @import("conda.zig");
const plan_mod = @import("plan.zig");
const offline = @import("offline.zig");
const native = @import("native.zig");
const compare_output = @import("output");
const builtin = @import("builtin");

/// The conda subdir of the host the e2e runs on, as mopm names it, or null when mopm installs no toolchain there.
pub fn hostSubdir(os: std.Target.Os.Tag, arch: std.Target.Cpu.Arch) ?[]const u8 {
    return switch (os) {
        .linux => switch (arch) {
            .x86_64 => "linux-64",
            .aarch64 => "linux-aarch64",
            else => null,
        },
        .macos => if (arch == .aarch64) "osx-arm64" else null,
        else => null,
    };
}

/// Whether a locked file of `subdir` is installed on `host`: the host's own builds and `noarch` ones.
pub fn installsOn(subdir: []const u8, host: []const u8) bool {
    return std.mem.eql(u8, subdir, host) or std.mem.eql(u8, subdir, "noarch");
}

/// A program of the package's user and the text it must print: both are files.
pub const Scenario = struct {
    name: []const u8,
    /// The Mojo source, compiled as an example is.
    program: []const u8,
    /// What the program prints to stdout, byte for byte.
    expected: []const u8,
};

pub const Options = struct {
    /// The full name, `<namespace>/<name>`.
    package: []const u8,
    version: []const u8,
    /// The compiler version the packages must be built for (`1.0.0`).
    mojo: []const u8,
    /// The staged set: a directory with plan.json and `<subdir>/<file>.conda`.
    staged: []const u8,
    /// Where the project, the prefix and the programs are made.
    work: []const u8,
    /// Each command is its words; the e2e adds the arguments.
    mopm: []const []const u8,
    readme_tool: []const []const u8,
    compile: []const []const u8,
    run: []const []const u8,
    /// The scenarios that follow the README examples.
    scenarios: []const Scenario = &.{},
};

const Verdict = error{ Failed, OutOfMemory };

const Ctx = struct {
    a: Allocator,
    opts: Options,
    log: *std.ArrayList(u8),

    fn say(self: *Ctx, comptime fmt: []const u8, args: anytype) void {
        const line = std.fmt.allocPrint(self.a, fmt ++ "\n", args) catch return;
        self.log.appendSlice(self.a, line) catch {};
    }

    fn fail(self: *Ctx, phase: []const u8, comptime fmt: []const u8, args: anytype) Verdict {
        const why = std.fmt.allocPrint(self.a, fmt, args) catch return error.OutOfMemory;
        self.say("FAIL {s}: {s}: {s}", .{ phase, self.opts.package, why });
        return error.Failed;
    }

    fn path(self: *Ctx, parts: []const []const u8) ![]u8 {
        return std.fs.path.join(self.a, parts);
    }
};

/// The last `n` lines of `text`, for a failure that prints a program's output.
pub fn tail(a: Allocator, text: []const u8, n: usize) ![]const u8 {
    const trimmed = std.mem.trimRight(u8, text, "\n ");
    var start: usize = trimmed.len;
    var seen: usize = 0;
    while (start > 0) : (start -= 1) {
        if (trimmed[start - 1] == '\n') {
            seen += 1;
            if (seen == n) break;
        }
    }
    const body = trimmed[start..];
    if (start == 0) return a.dupe(u8, body);
    return std.fmt.allocPrint(a, "(last {d} lines)\n{s}", .{ n, body });
}

const Ran = struct { code: ?u8, output: []const u8 };

fn runProcess(c: *Ctx, argv: []const []const u8, cwd: ?[]const u8, env: ?*const std.process.EnvMap) !Ran {
    const r = std.process.Child.run(.{
        .allocator = c.a,
        .argv = argv,
        .cwd = cwd,
        .env_map = env,
        .max_output_bytes = 8 << 20,
    }) catch |e| return .{ .code = null, .output = try std.fmt.allocPrint(c.a, "cannot run {s}: {s}", .{ argv[0], @errorName(e) }) };
    const code: ?u8 = switch (r.term) {
        .Exited => |x| x,
        else => null,
    };
    return .{ .code = code, .output = try std.mem.concat(c.a, u8, &.{ r.stdout, r.stderr }) };
}

fn readFile(c: *Ctx, dir: []const u8, rel: []const u8, max: usize) ![]u8 {
    const p = try c.path(&.{ dir, rel });
    return std.fs.cwd().readFileAlloc(c.a, p, max);
}

/// `words` with each word that names an existing relative file made absolute,
/// for a command run from a directory other than this one's.
fn absolutize(a: Allocator, words: []const []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (words) |w| {
        if (!std.fs.path.isAbsolute(w) and std.mem.indexOfScalar(u8, w, '/') != null) {
            if (std.fs.cwd().realpathAlloc(a, w)) |abs| {
                try out.append(a, abs);
                continue;
            } else |_| {}
        }
        try out.append(a, w);
    }
    return out.items;
}

fn concatArgs(a: Allocator, head: []const []const u8, tail_words: []const []const u8) ![]const []const u8 {
    return std.mem.concat(a, []const u8, &.{ head, tail_words });
}

/// `words` with `--source-root=<root>` put before the first `--`, where the
/// compile wrapper (tools/build/mojo/tools/mojo_compile.zig) takes its options.
/// The wrapper then has the compiler strip the root from the paths it records, so
/// a program's binary holds no working directory (an assertion in an example
/// names its file). A command with no `--` is not one of the wrapper's: unchanged.
pub fn withSourceRoot(a: Allocator, words: []const []const u8, root: []const u8) ![]const []const u8 {
    for (words, 0..) |w, i| {
        if (!std.mem.eql(u8, w, "--")) continue;
        const option = try std.fmt.allocPrint(a, "--source-root={s}", .{root});
        return std.mem.concat(a, []const u8, &.{ words[0..i], &.{option}, words[i..] });
    }
    return words;
}

/// `output` with each `readme_<package>_<line>.mojo:<n>` of an example's program
/// rewritten to the README line (the examples tool's `map`, as the README gate
/// reports); `output` itself when that cannot be done.
fn mapped(c: *Ctx, output: []const u8, display: []const u8, report: []const u8) []const u8 {
    std.fs.cwd().makePath(std.fs.path.dirname(report) orelse ".") catch return output;
    std.fs.cwd().writeFile(.{ .sub_path = report, .data = output }) catch return output;
    const argv = concatArgs(c.a, c.opts.readme_tool, &.{ "map", "--package", plan_mod.importName(c.opts.package), "--display", display, "--report", report }) catch return output;
    const r = runProcess(c, argv, null, null) catch return output;
    if (r.code != 0) return output;
    return r.output;
}

/// The linker words `mopm build` gives the installed closure, after checking that they name every
/// library `natives` says the packages ship. Fails the `link` phase when mopm refuses the environment
/// (a library the metadata names is not on disk, two packages own one library, ...), prints something
/// that is not a `mojo build` command, or leaves a shipped library out.
fn linkPlan(c: *Ctx, natives: []const native.Native, project_abs: []const u8, prefix: []const u8, env: *const std.process.EnvMap) ![]const []const u8 {
    const prefix_abs = std.fs.cwd().realpathAlloc(c.a, prefix) catch |e|
        return c.fail("link", "cannot resolve {s}: {s}", .{ prefix, @errorName(e) });
    const ask = try concatArgs(c.a, try absolutize(c.a, c.opts.mopm), &.{ "build", "--print-cmd", "--prefix", prefix_abs, "program.mojo", "-o", "program" });
    const asked = try runProcess(c, ask, project_abs, env);
    if (asked.code != 0) {
        const how: []const u8 = if (asked.code) |x| try std.fmt.allocPrint(c.a, "exited {d}", .{x}) else "did not exit";
        return c.fail("link", "`mopm build --print-cmd --prefix <installed closure>` {s}; the closure ships {d} native librar(ies) and mopm cannot plan their link:\n{s}", .{ how, natives.len, try tail(c.a, asked.output, 20) });
    }
    const words = native.shellWords(c.a, asked.output) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unterminated => return c.fail("link", "`mopm build --print-cmd` printed a line with an unterminated quote:\n{s}", .{try tail(c.a, asked.output, 5)}),
    };
    const args = native.linkWords(words) orelse
        return c.fail("link", "`mopm build --print-cmd` printed no `mojo build ... -o` command:\n{s}", .{try tail(c.a, asked.output, 5)});
    const left_out = try native.unlinked(c.a, natives, args);
    if (left_out.len != 0) {
        return c.fail("link", "{s}\nmopm's link words: {s}", .{ try std.mem.join(c.a, "\n", left_out), try std.mem.join(c.a, " ", args) });
    }
    c.say("link: mopm links {d} native librar(ies) with {d} argument(s)", .{ natives.len, args.len });
    return native.forZigLinker(c.a, args);
}

/// One scenario: its program compiled against the prefix like an example (the same compile command,
/// the same link words), run through the same gate in an empty working directory with its stdout
/// kept in a file, and that file held byte for byte to the expected one.
fn runScenario(c: *Ctx, sc: Scenario, include: []const u8, link_words: []const []const u8, lib_words: []const []const u8) !void {
    const work = c.opts.work;
    const cwd = std.fs.cwd();
    const src_dir = try c.path(&.{ work, "scenarios", "src" });
    try cwd.makePath(src_dir);
    const program = try c.path(&.{ src_dir, try std.fmt.allocPrint(c.a, "{s}.mojo", .{sc.name}) });
    cwd.copyFile(sc.program, cwd, program, .{}) catch |e|
        return c.fail("scenario", "cannot read the program {s} of scenario {s}: {s}", .{ sc.program, sc.name, @errorName(e) });
    const want = cwd.readFileAlloc(c.a, sc.expected, 1 << 24) catch |e|
        return c.fail("scenario", "cannot read the expected output {s} of scenario {s}: {s}", .{ sc.expected, sc.name, @errorName(e) });
    // The test root `gate mojo` runs: bin/<test> and share/, the empty working directory of the test.
    const test_root = try c.path(&.{ work, "scenarios", "root", sc.name });
    const root_bin = try c.path(&.{ test_root, "bin" });
    try cwd.makePath(root_bin);
    try cwd.makePath(try c.path(&.{ test_root, "share" }));
    const stem = try std.fmt.allocPrint(c.a, "scenario_{s}", .{sc.name});
    const staged_exe = try c.path(&.{ root_bin, stem });
    const build = try concatArgs(c.a, try withSourceRoot(c.a, c.opts.compile, src_dir), try std.mem.concat(c.a, []const u8, &.{ &.{include}, link_words, &.{ program, "-o", staged_exe } }));
    const built = try runProcess(c, build, null, null);
    if (built.code != 0) {
        return c.fail("scenario", "scenario {s} does not compile against the installed package:\n{s}", .{ sc.name, try tail(c.a, built.output, 30) });
    }
    const markers = try c.path(&.{ work, "scenarios", "markers" });
    try cwd.makePath(markers);
    const stdout_dir = try c.path(&.{ work, "scenarios", "stdout" });
    try cwd.makePath(stdout_dir);
    const stdout_file = try c.path(&.{ stdout_dir, sc.name });
    const label = try std.fmt.allocPrint(c.a, "{s}:scenario:{s}", .{ c.opts.package, sc.name });
    const ran = try concatArgs(c.a, c.opts.run, try std.mem.concat(c.a, []const u8, &.{
        &.{ "--label", label, "--test", staged_exe, "--marker", try c.path(&.{ markers, sc.name }), "--stdout", stdout_file },
        lib_words,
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
    c.say("scenario {s}: compiled, ran, and printed the expected {d} byte(s)", .{ sc.name, want.len });
}

const project_manifest =
    \\[package]
    \\name = "example/readme_e2e_user"
    \\version = "0.0.0"
    \\
    \\[toolchain]
    \\mojo = "{s}"
    \\
    \\[dependencies]
    \\
;

/// Runs every phase. True when the package passed; the log holds the verdict.
pub fn verify(a: Allocator, opts: Options, log: *std.ArrayList(u8)) !bool {
    var c = Ctx{ .a = a, .opts = opts, .log = log };
    run(&c) catch |e| switch (e) {
        error.Failed => return false,
        else => return e,
    };
    return true;
}

fn run(c: *Ctx) !void {
    const opts = c.opts;
    var why: []const u8 = "";

    // ---- staged -------------------------------------------------------------
    const plan_text = readFile(c, opts.staged, "plan.json", 8 << 20) catch |e|
        return c.fail("staged", "cannot read plan.json of the staged set {s}: {s}", .{ opts.staged, @errorName(e) });
    const plan = plan_mod.parsePlan(c.a, plan_text, &why) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Invalid => return c.fail("staged", "{s}", .{why}),
    };
    const member = plan.member(opts.package) orelse
        return c.fail("staged", "the staged set has no member {s}; it holds {d} member(s)", .{ opts.package, plan.members.len });
    if (!std.mem.eql(u8, member.action, "upload")) {
        return c.fail("staged", "the staged set's member is `{s}`, not `upload`, so its bytes are not in the set", .{member.action});
    }
    if (!std.mem.eql(u8, member.version, opts.version)) {
        return c.fail("staged", "the staged set holds {s} {s}, and the release is {s}", .{ opts.package, member.version, opts.version });
    }
    const readme_rel = member.readme orelse
        return c.fail("staged", "the staged set names no README for the package", .{});
    if (!plan_mod.relativePath(readme_rel)) return c.fail("staged", "the README path {s} is not a path below the set", .{readme_rel});
    const readme = readFile(c, opts.staged, readme_rel, 1 << 20) catch |e|
        return c.fail("staged", "cannot read the README {s}: {s}", .{ readme_rel, @errorName(e) });
    c.say("staged: {s} {s}, README {s} ({d} bytes)", .{ opts.package, opts.version, readme_rel, readme.len });

    // ---- install ------------------------------------------------------------
    const cwd = std.fs.cwd();
    cwd.makePath(opts.work) catch |e| return c.fail("install", "cannot make {s}: {s}", .{ opts.work, @errorName(e) });
    const project = try c.path(&.{ opts.work, "project" });
    const home = try c.path(&.{ opts.work, "home" });
    cwd.makePath(project) catch |e| return c.fail("install", "cannot make {s}: {s}", .{ project, @errorName(e) });
    cwd.makePath(home) catch |e| return c.fail("install", "cannot make {s}: {s}", .{ home, @errorName(e) });
    const manifest = try std.fmt.allocPrint(c.a, project_manifest, .{opts.mojo});
    const manifest_path = try c.path(&.{ project, "mopm.toml" });
    cwd.writeFile(.{ .sub_path = manifest_path, .data = manifest }) catch |e|
        return c.fail("install", "cannot write {s}: {s}", .{ manifest_path, @errorName(e) });

    const staged_abs = cwd.realpathAlloc(c.a, opts.staged) catch |e|
        return c.fail("install", "cannot resolve {s}: {s}", .{ opts.staged, @errorName(e) });
    const home_abs = try cwd.realpathAlloc(c.a, home);
    const project_abs = try cwd.realpathAlloc(c.a, project);
    var env = std.process.EnvMap.init(c.a);
    try env.put("HOME", home_abs);
    try env.put("XDG_CONFIG_HOME", home_abs);

    const spec = try std.fmt.allocPrint(c.a, "{s}@={s}", .{ opts.package, opts.version });
    // Offline by enforcement: mopm's registry is a loopback server that serves its configuration,
    // answers the index request of each member the set uploads with 404 (mopm asks it of a staged
    // package too, and takes the package from the set when the registry holds none of it) and refuses
    // every other request (offline.zig), so what the staged set lacks cannot be fetched.
    var uploaded: std.ArrayList([]const u8) = .empty;
    for (plan.members) |m| {
        if (std.mem.eql(u8, m.action, "upload")) try uploaded.append(c.a, m.name);
    }
    const registry = offline.Registry.start(uploaded.items) catch |e|
        return c.fail("install", "cannot start the offline registry: {s}", .{@errorName(e)});
    const registry_url = try registry.url(c.a);
    const add = try concatArgs(c.a, try absolutize(c.a, opts.mopm), &.{ "add", spec, "--overlay", staged_abs, "--registry", registry_url });
    const added = try runProcess(c, add, project_abs, &env);
    registry.stop();
    const asked = try registry.refused(c.a);
    if (asked.len != 0) {
        const how: []const u8 = if (added.code) |x| try std.fmt.allocPrint(c.a, "exited {d}", .{x}) else "did not exit";
        return c.fail("install", "`mopm add {s}` {s}, and the offline registry refused {d} request(s) beyond its configuration ({s}): the staged set must hold the whole closure, and mopm may fetch nothing\n{s}", .{
            spec,
            how,
            asked.len,
            try std.mem.join(c.a, ", ", asked),
            try tail(c.a, added.output, 20),
        });
    }
    if (added.code != 0) {
        const hint = if (std.ascii.indexOfIgnoreCase(added.output, "overlay") != null or std.ascii.indexOfIgnoreCase(added.output, "usage:") != null)
            "\nthe pinned mopm may predate `--overlay` (it needs a mopm release that has it); bump the pin"
        else
            "";
        const how: []const u8 = if (added.code) |x| try std.fmt.allocPrint(c.a, "exited {d}", .{x}) else "did not exit";
        return c.fail("install", "`mopm add {s} --overlay <staged set>` {s}:\n{s}{s}", .{
            spec,
            how,
            try tail(c.a, added.output, 20),
            hint,
        });
    }
    const lock_text = readFile(c, project, "mopm.lock", 8 << 20) catch |e|
        return c.fail("install", "`mopm add` wrote no mopm.lock: {s}", .{@errorName(e)});
    const lock = plan_mod.parseLock(c.a, lock_text, &why) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Invalid => return c.fail("install", "{s}", .{why}),
    };
    const root = lock.find(opts.package) orelse
        return c.fail("install", "the lock does not name {s}", .{opts.package});
    if (!std.mem.eql(u8, root.version, opts.version)) {
        return c.fail("install", "the lock names {s} {s}, not {s}", .{ opts.package, root.version, opts.version });
    }

    const prefix = try c.path(&.{ opts.work, "prefix" });
    cwd.makePath(prefix) catch |e| return c.fail("install", "cannot make {s}: {s}", .{ prefix, @errorName(e) });
    var prefix_dir = try cwd.openDir(prefix, .{});
    defer prefix_dir.close();
    const want_build = try std.fmt.allocPrint(c.a, "mojo{s}_0", .{opts.mojo});
    const host = hostSubdir(builtin.os.tag, builtin.cpu.arch) orelse
        return c.fail("install", "mopm installs no Mojo toolchain on this host ({s}-{s})", .{ @tagName(builtin.cpu.arch), @tagName(builtin.os.tag) });
    var installed: usize = 0;
    var natives: std.ArrayList(native.Native) = .empty;
    for (lock.packages) |p| {
        if (p.isPath()) return c.fail("install", "the lock holds the path dependency {s}, which no staged file carries", .{p.name});
        const art = p.artifact(opts.mojo) orelse
            return c.fail("install", "{s} {s} has no build for the release's compiler {s}", .{ p.name, p.version, opts.mojo });
        if (!std.mem.eql(u8, art.build, want_build)) {
            return c.fail("install", "{s} {s} is built as {s}, and the release's compiler is {s}", .{ p.name, p.version, art.build, opts.mojo });
        }
        const staged_member = plan.member(p.name) orelse
            return c.fail("install", "the lock needs {s} {s}, which the staged set does not hold", .{ p.name, p.version });
        var planned = false;
        for (staged_member.files) |f| {
            if (std.mem.eql(u8, f.filename, art.filename()) and std.mem.eql(u8, f.subdir, p.subdir) and std.mem.eql(u8, f.sha256, art.sha256) and f.size == art.size) planned = true;
        }
        if (!planned) {
            return c.fail("install", "the lock's {s} ({s} in {s}, sha256 {s}) is not a file of the staged plan", .{ p.name, art.filename(), p.subdir, art.sha256 });
        }
        const rel = try c.path(&.{ p.subdir, art.filename() });
        const bytes = readFile(c, opts.staged, rel, 1 << 29) catch |e|
            return c.fail("install", "{s} is in the plan and not in the staged set: {s}", .{ rel, @errorName(e) });
        const got = plan_mod.sha256Hex(bytes);
        if (!std.mem.eql(u8, &got, art.sha256) or bytes.len != art.size) {
            return c.fail("install", "{s} is not the file the lock pins (sha256 {s}, {d} bytes; the lock says {s}, {d})", .{ rel, &got, bytes.len, art.sha256, art.size });
        }
        // another platform's build: checked above, and not installed here
        if (!installsOn(p.subdir, host)) continue;
        const files = conda.read(c.a, bytes, &why) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Corrupt => return c.fail("install", "{s}: {s}", .{ rel, why }),
        };
        const import = plan_mod.importName(p.name);
        const mojoc = try std.fmt.allocPrint(c.a, "lib/mojo/{s}.mojoc", .{import});
        const lib = conda.find(files, mojoc) orelse return c.fail("install", "{s} holds no {s}", .{ rel, mojoc });
        if (lib.len == 0) return c.fail("install", "{s}: {s} is empty", .{ rel, mojoc });
        // What the package says it ships: its metadata (what `mopm build` plans from) and its lock entry.
        var native_why: []const u8 = "";
        const natives_before = natives.items.len;
        const on_macos = std.mem.startsWith(u8, host, "osx");
        native.collect(c.a, p.name, p.native, on_macos, &natives, &native_why) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Invalid => return c.fail("install", "mopm.lock: {s}", .{native_why}),
        };
        const meta_path = try std.fmt.allocPrint(c.a, "lib/mojo/{s}.mopm.json", .{import});
        if (conda.find(files, meta_path)) |meta_bytes| {
            const meta = plan_mod.parseMetadata(c.a, meta_bytes, &native_why) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Invalid => return c.fail("install", "{s}: {s}", .{ rel, native_why }),
            };
            native.collect(c.a, p.name, meta.native, on_macos, &natives, &native_why) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Invalid => return c.fail("install", "{s}: {s}", .{ rel, native_why }),
            };
        }
        // A shared library the package declares is a file of the package, unpacked to `lib/<soname>`: the
        // one mopm pins in the lock and the program opens by its bare name.
        for (natives.items[natives_before..]) |n| {
            if (!n.isShared()) continue;
            const lib_path = try std.fmt.allocPrint(c.a, "lib/{s}", .{n.soname});
            if (conda.find(files, lib_path) == null) {
                return c.fail("install", "{s} declares the shared native library {s} and {s} holds no {s}", .{ p.name, n.soname, rel, lib_path });
            }
        }
        conda.extract(prefix_dir, files) catch |e| return c.fail("install", "cannot unpack {s} into {s}: {s}", .{ rel, prefix, @errorName(e) });
        installed += 1;
    }
    if (installed == 0) return c.fail("install", "the lock pins no file for {s} (or noarch): nothing would be installed on this host", .{host});
    c.say("install: {d} package(s) locked and unpacked into {s}", .{ installed, prefix });

    // ---- link ---------------------------------------------------------------
    // The libraries the closure ships are linked the way `mopm build` links them: its command, asked
    // for with --print-cmd, names them; the compile below takes those words.
    const link_words: []const []const u8 = if (natives.items.len == 0) &.{} else try linkPlan(c, natives.items, project_abs, prefix, &env);
    // Where a program finds the shared libraries the closure ships when it is run.
    const lib_words: []const []const u8 = if (natives.items.len == 0) &.{} else blk: {
        const prefix_abs = cwd.realpathAlloc(c.a, prefix) catch |e|
            return c.fail("link", "cannot resolve {s}: {s}", .{ prefix, @errorName(e) });
        break :blk try native.libDirWords(c.a, natives.items, prefix_abs);
    };

    // ---- readme -------------------------------------------------------------
    const readme_dir = try c.path(&.{ opts.work, "readme" });
    cwd.makePath(readme_dir) catch |e| return c.fail("readme", "cannot make {s}: {s}", .{ readme_dir, @errorName(e) });
    const readme_file = try c.path(&.{ readme_dir, "README.md" });
    cwd.writeFile(.{ .sub_path = readme_file, .data = readme }) catch |e|
        return c.fail("readme", "cannot write {s}: {s}", .{ readme_file, @errorName(e) });
    try cwd.makePath(try c.path(&.{ opts.work, "examples" }));
    const programs = try c.path(&.{ opts.work, "examples", "src" });
    const examples_file = try c.path(&.{ opts.work, "examples", "list" });
    // The programs are named by the import name, the README by the full name.
    const import_name = plan_mod.importName(opts.package);
    const display = try std.fmt.allocPrint(c.a, "{s}/README.md", .{opts.package});
    const gen = try concatArgs(c.a, opts.readme_tool, &.{
        "generate",  "--readme",    readme_file,
        "--display", display,       "--package",
        import_name, "--links",    "refuse",
        "--out-dir", programs,      "--examples",
        examples_file,
    });
    const generated = try runProcess(c, gen, null, null);
    if (generated.code != 0) {
        return c.fail("readme", "the README is refused:\n{s}", .{try tail(c.a, generated.output, 20)});
    }
    const list = try cwd.readFileAlloc(c.a, examples_file, 1 << 20);
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, list, "\n");
    while (it.next()) |l| {
        const t = std.mem.trim(u8, l, " \r");
        if (t.len != 0) try lines.append(c.a, t);
    }
    if (lines.items.len == 0) {
        return c.fail("readme", "the README holds no ```mojo example, so nothing would be compiled or run", .{});
    }
    c.say("readme: {d} example(s)", .{lines.items.len});

    // ---- compile and run, one example at a time -----------------------------
    const include = try std.fmt.allocPrint(c.a, "-I{s}/lib/mojo", .{prefix});
    const bin_dir = try c.path(&.{ opts.work, "bin" });
    try cwd.makePath(bin_dir);
    for (lines.items) |line| {
        const stem = try std.fmt.allocPrint(c.a, "readme_{s}_{s}", .{ import_name, line });
        const program = try c.path(&.{ programs, try std.fmt.allocPrint(c.a, "{s}.mojo", .{stem}) });
        const exe = try c.path(&.{ bin_dir, stem });
        const build = try concatArgs(c.a, try withSourceRoot(c.a, opts.compile, programs), try std.mem.concat(c.a, []const u8, &.{ &.{include}, link_words, &.{ program, "-o", exe } }));
        const built = try runProcess(c, build, null, null);
        if (built.code != 0) {
            const report = try c.path(&.{ opts.work, "reports", try std.fmt.allocPrint(c.a, "{s}.compile.txt", .{line}) });
            return c.fail("compile", "README.md:{s} does not compile against the installed package:\n{s}", .{ line, try tail(c.a, mapped(c, built.output, display, report), 30) });
        }
        // The test root `gate mojo` runs: bin/<test> and share/, the working
        // directory of the test.
        const test_root = try c.path(&.{ opts.work, "root", line });
        const root_bin = try c.path(&.{ test_root, "bin" });
        try cwd.makePath(root_bin);
        try cwd.makePath(try c.path(&.{ test_root, "share" }));
        const staged_exe = try c.path(&.{ root_bin, stem });
        cwd.copyFile(exe, cwd, staged_exe, .{}) catch |e|
            return c.fail("run", "cannot stage {s}: {s}", .{ exe, @errorName(e) });
        const markers = try c.path(&.{ opts.work, "markers" });
        try cwd.makePath(markers);
        const marker = try c.path(&.{ markers, line });
        const label = try std.fmt.allocPrint(c.a, "{s}:README.md:{s}", .{ opts.package, line });
        const ran = try concatArgs(c.a, opts.run, try std.mem.concat(c.a, []const u8, &.{ &.{ "--label", label, "--test", staged_exe, "--marker", marker }, lib_words }));
        const result = try runProcess(c, ran, null, null);
        if (result.code != 0) {
            const report = try c.path(&.{ opts.work, "reports", try std.fmt.allocPrint(c.a, "{s}.run.txt", .{line}) });
            return c.fail("run", "README.md:{s} fails when run:\n{s}", .{ line, try tail(c.a, mapped(c, result.output, display, report), 30) });
        }
        c.say("example README.md:{s}: compiled and passed", .{line});
    }

    // ---- scenario -----------------------------------------------------------
    for (opts.scenarios) |sc| try runScenario(c, sc, include, link_words, lib_words);

    if (opts.scenarios.len == 0) {
        c.say("PASS {s} {s}: {d} README example(s) compiled and ran against the installed package", .{ opts.package, opts.version, lines.items.len });
    } else {
        c.say("PASS {s} {s}: {d} README example(s) compiled and ran against the installed package, and {d} scenario(s) printed what was expected", .{ opts.package, opts.version, lines.items.len, opts.scenarios.len });
    }
}
