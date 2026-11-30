// Why Zig: build tools are Zig (tools/build/README.md). The verb runs the
// TypeScript task examples (task_example.zig) against the package as a user
// installs it, beside the install test (node_act.zig) whose checks it shares.
//! node_act registry-install: the package installed by its name from a
//! registry into an empty folder, as anyone installs it, and every task
//! example of the TypeScript tree run against it.
//!
//!   node_act registry-install --node <dir> --libs <dir> --npm <dir> --tsc <dir>
//!       --out <file> --tree <dir> --display <tree name> --package <name>
//!       --tarball <tgz>... [--absent <name>]... [--expect-failure <line>]
//!
//! The tarballs are served by a loopback registry (npm_registry.zig): the
//! package, its platform packages and its peer's closure, each at the one
//! version its tarball holds, and a name of --absent answered 404 as the
//! public registry answers a package it does not hold. In a new empty folder
//! the pinned npm runs `npm install <package>`, the command a user types, with
//! `--registry` naming the loopback one and its cache and config files in the
//! scratch directory, so no npmrc of the worker is read, and then `npm pkg set
//! type=module`, the second command a user types, since the examples are ES
//! modules with top-level await and the install writes a package.json with no
//! `type`; it runs every script a
//! user's npm would run, and the install is refused if package-lock.json marks
//! any package as having an install script. The registry refuses and
//! remembers any request outside the set, so a package fetched from anywhere
//! else fails the run even when npm went on without it.
//!
//! Then every task folder of <tree> (sorted by name) is run as
//! run-task-example runs one: its example.ts copied to `<folder>/<task>/`,
//! type-checked there by the tsc of <tsc>, run by the pinned node from a new
//! empty folder, and its output held to expected_output.txt byte for byte.
//!
//! The verdict is a refusal line or none, as run-task-example's:
//!
//!   install: npm install <package> exited <code>
//!   install: npm pkg set type=module exited <code>
//!   install: the registry was asked for what the set does not hold: <requests>
//!   install: npm reports an install script in <packages>, ...
//!   install: npm installed <package> <version>, and the registry serves <version>
//!   <display>: no task folder holds example.ts
//!   <a task example's refusal (task_example.zig)>
//!
//! Every failing example's detail and line are printed; the verdict is the
//! first's. Without --expect-failure the run exits 0 and writes <out> when
//! there is no refusal; with it, the run passes only when the refusal is that
//! line.

const std = @import("std");
const U = @import("act_util");
const N = @import("node_act.zig");
const R = @import("npm_registry.zig");
const T = @import("task_example.zig");

/// The arguments of the install: npm's CLI run by `node_exe`, `install
/// <package>`, the command a user types, with the registry at `registry`, no
/// audit, funding or update notice (each would ask the registry for what a
/// package install does not need), and its cache and both config files in
/// `scratch`.
pub fn installArgv(a: std.mem.Allocator, node_exe: []const u8, npm_dir: []const u8, scratch: []const u8, registry: []const u8, package: []const u8) ![]const []const u8 {
    var argv = std.ArrayList([]const u8).empty;
    try argv.append(a, node_exe);
    try argv.append(a, try std.fs.path.join(a, &.{ npm_dir, "bin", "npm-cli.js" }));
    try argv.appendSlice(a, &.{ "install", package });
    try argv.append(a, try std.fmt.allocPrint(a, "--registry={s}/", .{registry}));
    try argv.appendSlice(a, &.{ "--no-audit", "--no-fund", "--no-update-notifier", "--loglevel=warn" });
    try argv.append(a, try std.fmt.allocPrint(a, "--cache={s}/npm-cache", .{scratch}));
    try argv.append(a, try std.fmt.allocPrint(a, "--userconfig={s}/npmrc", .{scratch}));
    try argv.append(a, try std.fmt.allocPrint(a, "--globalconfig={s}/npmrc-global", .{scratch}));
    return argv.toOwnedSlice(a);
}

/// The arguments of the second command a user types: `npm pkg set
/// type=module`, which makes the folder's package.json (written by the
/// install, with no `type`) an ES module package, as the examples' imports and
/// top-level await need. npm's files are those of the install.
pub fn moduleArgv(a: std.mem.Allocator, node_exe: []const u8, npm_dir: []const u8, scratch: []const u8) ![]const []const u8 {
    var argv = std.ArrayList([]const u8).empty;
    try argv.append(a, node_exe);
    try argv.append(a, try std.fs.path.join(a, &.{ npm_dir, "bin", "npm-cli.js" }));
    try argv.appendSlice(a, &.{ "pkg", "set", "type=module", "--loglevel=warn" });
    try argv.append(a, try std.fmt.allocPrint(a, "--cache={s}/npm-cache", .{scratch}));
    try argv.append(a, try std.fmt.allocPrint(a, "--userconfig={s}/npmrc", .{scratch}));
    try argv.append(a, try std.fmt.allocPrint(a, "--globalconfig={s}/npmrc-global", .{scratch}));
    return argv.toOwnedSlice(a);
}

/// What the install left, which `installVerdict` judges.
pub const Install = struct {
    /// npm's exit status
    code: u8,
    /// the requests the registry refused, in order
    refused: []const []const u8,
    /// the packages package-lock.json marks with an install script
    scripts: []const []const u8,
    /// the version of <package> npm wrote to node_modules, null when none
    installed: ?[]const u8,
};

/// `requests` with each repeat left out, in the order first asked: npm asks
/// again for what it was refused, as often as its retries allow.
pub fn distinct(a: std.mem.Allocator, requests: []const []const u8) std.mem.Allocator.Error![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    outer: for (requests) |r| {
        for (out.items) |seen| if (std.mem.eql(u8, seen, r)) continue :outer;
        try out.append(a, r);
    }
    return out.toOwnedSlice(a);
}

/// The refusal of the install of `package`, whose version in the set is
/// `want`, or null. A refused request comes first, each named once: a
/// package npm could not fetch is why it exited non-zero, and one it went on
/// without is a failure too.
pub fn installVerdict(a: std.mem.Allocator, package: []const u8, want: []const u8, got: Install) std.mem.Allocator.Error!?[]const u8 {
    if (got.refused.len > 0) return try std.fmt.allocPrint(a, "install: the registry was asked for what the set does not hold: {s}", .{try std.mem.join(a, ", ", try distinct(a, got.refused))});
    if (got.code != 0) return try std.fmt.allocPrint(a, "install: npm install {s} exited {d}", .{ package, got.code });
    if (got.scripts.len > 0) return try std.fmt.allocPrint(a, "install: npm reports an install script in {s}, and npm install is the only step: a package runs nothing at install", .{try std.mem.join(a, " ", got.scripts)});
    const v = got.installed orelse return try std.fmt.allocPrint(a, "install: npm installed no {s}, and the registry serves {s}", .{ package, want });
    if (!std.mem.eql(u8, v, want)) return try std.fmt.allocPrint(a, "install: npm installed {s} {s}, and the registry serves {s}", .{ package, v, want });
    return null;
}

/// The version of the set's package named `name`; null when the set holds
/// none.
pub fn versionIn(packages: []const R.Package, name: []const u8) ?[]const u8 {
    for (packages) |p| if (std.mem.eql(u8, p.name, name)) return p.version;
    return null;
}

/// The folders of `tree` that hold an example.ts, sorted by name.
pub fn taskNames(a: std.mem.Allocator, tree: std.fs.Dir) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    var it = tree.iterate();
    while (try it.next()) |e| {
        if (e.kind != .directory) continue;
        const path = try std.fs.path.join(a, &.{ e.name, T.example_file });
        tree.access(path, .{}) catch continue;
        try out.append(a, try a.dupe(u8, e.name));
    }
    const items = try out.toOwnedSlice(a);
    std.mem.sort([]const u8, items, {}, U.lessBytes);
    return items;
}

/// The text of the pass marker: the command and what it ran.
pub fn passText(a: std.mem.Allocator, package: []const u8, version: []const u8, tasks: []const []const u8) std.mem.Allocator.Error![]const u8 {
    var out = std.ArrayList(u8).empty;
    try out.print(a, "PASS: npm install {s} installed {s}, and each example printed its expected output:\n", .{ package, version });
    for (tasks) |t| try out.print(a, "  {s}\n", .{t});
    return out.toOwnedSlice(a);
}

/// The end of the run: on a pass `pass_text` is written to `out`; on a
/// refusal its detail and line are printed (task_example.decide).
fn finish(a: std.mem.Allocator, out: []const u8, expected: ?[]const u8, verdict: ?T.Verdict, pass_text: []const u8) u8 {
    const decision = T.decide(a, expected, if (verdict) |v| v.line else null) catch return 2;
    switch (decision) {
        .pass => |text| {
            const written = if (verdict == null) pass_text else text;
            U.writeAll(std.fs.cwd(), out, written) catch |e| return N.usage("cannot write {s}: {s}", .{ out, @errorName(e) });
            return 0;
        },
        .fail => |line| {
            if (verdict) |v| std.debug.print("{s}", .{v.detail});
            std.debug.print("{s}\n", .{line});
            return 1;
        },
    }
}

/// One task's example run against the installed project `app`: a refusal or
/// null. `scratch` holds the run's folder and the wrapper's result.
fn runTask(a: std.mem.Allocator, env: *const std.process.EnvMap, node_exe: []const u8, tsc_abs: []const u8, app: []const u8, scratch: []const u8, tree: []const u8, display_tree: []const u8, task: []const u8) !?T.Verdict {
    const display = try std.fmt.allocPrint(a, "{s}/{s}", .{ display_tree, task });
    const folder = try std.fs.path.join(a, &.{ tree, task });
    const program = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ folder, T.example_file }), 1 << 24);
    const want = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ folder, T.expected_file }), 1 << 24);

    // The example beside the installed node_modules, one folder per task.
    const at = try std.fs.path.join(a, &.{ app, task });
    try std.fs.cwd().makePath(at);
    try U.writeAll(std.fs.cwd(), try std.fs.path.join(a, &.{ at, T.example_file }), program);

    // The type check, from the task's folder, as an editor would see the file.
    const checked = try U.runCapture(a, try T.tscArgv(a, node_exe, tsc_abs, T.example_file), env, at);
    if (try T.typeVerdict(a, display, T.example_file, checked.code, checked.stdout, checked.stderr)) |v| return v;

    // The run, from a new empty folder.
    const run_dir = try std.fs.path.join(a, &.{ scratch, "run", task });
    try std.fs.cwd().makePath(run_dir);
    const url = try T.fileUrl(a, try std.fs.path.join(a, &.{ at, T.example_file }));
    const result_path = try std.fs.path.join(a, &.{ scratch, "results", try std.fmt.allocPrint(a, "{s}.json", .{task}) });
    const ran = try U.runCapture(a, try T.runArgv(a, node_exe, url, result_path), env, run_dir);
    const result: ?T.Result = blk: {
        const json = std.fs.cwd().readFileAlloc(a, result_path, 1 << 24) catch break :blk null;
        break :blk T.parseResult(a, json) catch null;
    };
    const v = (try T.exampleVerdict(a, display, url, .{ .code = ran.code, .stdout = ran.stdout, .result = result }, want)) orelse return null;
    return .{ .line = v.line, .detail = try std.fmt.allocPrint(a, "{s}{s}", .{ ran.stderr, v.detail }) };
}

pub fn cmdRegistryInstall(a: std.mem.Allocator, args: []const []const u8) u8 {
    const cmd = "registry-install";
    const spec = [_]U.Spec{
        .{ .name = "node" },    .{ .name = "libs" },    .{ .name = "npm" },     .{ .name = "tsc" },
        .{ .name = "out" },     .{ .name = "tree" },    .{ .name = "display" }, .{ .name = "package" },
        .{ .name = "tarball" }, .{ .name = "absent" },  .{ .name = "expect-failure" },
    };
    var bad: []const u8 = "";
    const f = U.parseFlags(a, args, &spec, &bad) catch |e| return N.usage(cmd ++ ": {s}: {s}", .{ @errorName(e), bad });
    const node = f.need("node") catch return N.usage(cmd ++ " needs --node", .{});
    const libs = f.need("libs") catch return N.usage(cmd ++ " needs --libs", .{});
    const npm = f.need("npm") catch return N.usage(cmd ++ " needs --npm", .{});
    const tsc = f.need("tsc") catch return N.usage(cmd ++ " needs --tsc", .{});
    const out = f.need("out") catch return N.usage(cmd ++ " needs --out", .{});
    const tree = f.need("tree") catch return N.usage(cmd ++ " needs --tree", .{});
    const display_tree = f.need("display") catch return N.usage(cmd ++ " needs --display", .{});
    const package = f.need("package") catch return N.usage(cmd ++ " needs --package", .{});
    const expected_failure = f.one("expect-failure");
    const tarball_items = f.all(a, "tarball") catch return 2;
    if (tarball_items.len == 0) return N.usage(cmd ++ " needs --tarball", .{});
    const absent_items = f.all(a, "absent") catch return 2;
    const absent = a.alloc([]const u8, absent_items.len) catch return 2;
    for (absent_items, 0..) |it, i| absent[i] = it.vals[0];

    // The set: one package per tarball, no two of one name or one file name.
    var packages = std.ArrayList(R.Package).empty;
    for (tarball_items) |it| {
        const p = it.vals[0];
        const bytes = std.fs.cwd().readFileAlloc(a, p, 1 << 31) catch |e| return N.usage("cannot read {s}: {s}", .{ p, @errorName(e) });
        const pkg = R.readPackage(a, std.fs.path.basename(p), bytes) catch |e| return N.usage("{s} is not an npm tarball whose package.json names its package and version ({s})", .{ p, @errorName(e) });
        if (R.clash(a, packages.items, pkg) catch return 2) |why| return N.usage("{s}", .{why});
        packages.append(a, pkg) catch return 2;
    }
    const want = versionIn(packages.items, package) orelse return N.usage(cmd ++ ": no --tarball is the package {s}", .{package});

    var tree_dir = std.fs.cwd().openDir(tree, .{ .iterate = true }) catch |e| return N.usage("cannot open {s}: {s}", .{ tree, @errorName(e) });
    defer tree_dir.close();
    const tasks = taskNames(a, tree_dir) catch |e| return N.usage("cannot list {s}: {s}", .{ tree, @errorName(e) });
    const pass_text = passText(a, package, want, tasks) catch return 2;

    const cwd = std.fs.cwd().realpathAlloc(a, ".") catch return N.usage("cannot resolve the working directory", .{});
    const scratch = U.scratchRoot(a, cwd, std.posix.getenv("BUCK_SCRATCH_PATH")) catch return 2;
    for ([_][]const u8{ "home", "tmp", "app", "results" }) |sub| {
        std.fs.cwd().makePath(std.fs.path.join(a, &.{ scratch, sub }) catch return 2) catch |e| return N.usage("cannot create {s}/{s}: {s}", .{ scratch, sub, @errorName(e) });
    }
    defer std.fs.cwd().deleteTree(scratch) catch {};
    // Empty config files, so that no npmrc of the worker is read.
    for ([_][]const u8{ "npmrc", "npmrc-global" }) |rc| {
        const rc_path = std.fs.path.join(a, &.{ scratch, rc }) catch return 2;
        U.writeAll(std.fs.cwd(), rc_path, "") catch |e| return N.usage("cannot write {s}: {s}", .{ rc_path, @errorName(e) });
    }
    const app = std.fs.path.join(a, &.{ scratch, "app" }) catch return 2;
    const node_abs = U.abs(a, cwd, node) catch return 2;
    const libs_abs = U.abs(a, cwd, libs) catch return 2;
    const npm_abs = U.abs(a, cwd, npm) catch return 2;
    const tsc_abs = U.abs(a, cwd, tsc) catch return 2;
    const env = N.testEnv(a, scratch, libs_abs) catch return 2;
    const node_exe = std.fmt.allocPrint(a, "{s}/bin/node", .{node_abs}) catch return 2;

    // The install, by name, from the loopback registry.
    const registry = R.Registry.start(packages.items, absent) catch |e| return N.usage("cannot start the registry: {s}", .{@errorName(e)});
    const argv = installArgv(a, node_exe, npm_abs, scratch, registry.base, package) catch {
        registry.stop();
        return 2;
    };
    const installed = U.runCapture(a, argv, &env, app) catch |e| {
        registry.stop();
        return N.usage("cannot run npm: {s}", .{@errorName(e)});
    };
    registry.stop();
    const refused = registry.refused(a) catch return 2;
    const shown = std.fmt.allocPrint(a, "{s}{s}", .{ installed.stdout, installed.stderr }) catch return 2;
    var app_dir = std.fs.cwd().openDir(app, .{}) catch |e| return N.usage("cannot open {s}: {s}", .{ app, @errorName(e) });
    defer app_dir.close();
    const scripts: []const []const u8 = blk: {
        if (installed.code != 0) break :blk &.{};
        const lock = app_dir.readFileAlloc(a, "package-lock.json", 1 << 30) catch break :blk &.{};
        break :blk N.installScripts(a, lock) catch &.{};
    };
    const version: ?[]const u8 = blk: {
        const path = std.fs.path.join(a, &.{ "node_modules", package, "package.json" }) catch return 2;
        const text = app_dir.readFileAlloc(a, path, 1 << 24) catch break :blk null;
        break :blk R.manifestVersion(a, text) catch null;
    };
    const install_line = installVerdict(a, package, want, .{ .code = installed.code, .refused = refused, .scripts = scripts, .installed = version }) catch return 2;
    if (install_line) |line| return finish(a, out, expected_failure, .{ .line = line, .detail = shown }, pass_text);

    // The second command: the folder an ES module package.
    const module_argv = moduleArgv(a, node_exe, npm_abs, scratch) catch return 2;
    const moduled = U.runCapture(a, module_argv, &env, app) catch |e| return N.usage("cannot run npm: {s}", .{@errorName(e)});
    if (moduled.code != 0) {
        const line = std.fmt.allocPrint(a, "install: npm pkg set type=module exited {d}", .{moduled.code}) catch return 2;
        const detail = std.fmt.allocPrint(a, "{s}{s}", .{ moduled.stdout, moduled.stderr }) catch return 2;
        return finish(a, out, expected_failure, .{ .line = line, .detail = detail }, pass_text);
    }

    if (tasks.len == 0) {
        const line = std.fmt.allocPrint(a, "{s}: no task folder holds {s}", .{ display_tree, T.example_file }) catch return 2;
        return finish(a, out, expected_failure, .{ .line = line }, pass_text);
    }

    // Every example; each failure printed, the first the verdict.
    var first: ?T.Verdict = null;
    for (tasks) |task| {
        const v = runTask(a, &env, node_exe, tsc_abs, app, scratch, tree, display_tree, task) catch |e| return N.usage("cannot run the example of {s}: {s}", .{ task, @errorName(e) });
        if (v) |found| {
            if (first == null) {
                first = found;
            } else {
                std.debug.print("{s}{s}\n", .{ found.detail, found.line });
            }
        }
    }
    return finish(a, out, expected_failure, first, pass_text);
}
