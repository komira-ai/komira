//! Stand-ins for the programs the steps of the README e2e (`readme_e2e prepare`, `example`, `scenario`) run, for the scenarios
//! (scenario.zig) and for the one target that runs the real compiler over a
//! real package before the pinned mopm has `--overlay` (tools/build/tests,
//! functional/readme_e2e).
//!
//!     fake mopm add NAMESPACE/NAME@=VERSION --overlay DIR --registry URL
//!         What `mopm add --overlay` does for a staged set that holds the whole
//!         closure: reads the registry's configuration (URL must be a loopback
//!         one, offline.zig), reads DIR/plan.json and the packages it names, and
//!         writes `mopm.lock` (version 3) in the current directory, one entry per
//!         file of each package of the closure (a package with a build for each of
//!         two subdirs is locked twice, as mopm locks it), named by its full name. A name without a namespace is
//!         refused, as mopm 0.0.113 refuses it. A package the set lacks (or holds as `skip`) is
//!         asked of the registry, as the real one does, and the registry's refusal fails the
//!         command. A package the set uploads is asked of the registry too, as mopm 0.0.138 asks
//!         it: a 404 or a refusal leaves the set's package as it is, and a record the registry
//!         holds is more than this stand-in takes. Both options are required: the e2e names its
//!         registry itself.
//!     fake mopm_swallow add ...
//!         The same, but a refusal of the registry is ignored: the package is left
//!         out of the lock and the command exits 0.
//!     fake mopm_keyed_by_build add ...
//!         The same, but a build is keyed in the lock by the Mojo version its file names and not by
//!         the project's, as a lock does that holds only builds for another compiler.
//!     fake mopm_registry add ...
//!         The same, but the lock holds the sha256 and size the plan gives, as a
//!         lock made from a registry's index would: the file is not read for them.
//!     fake mopm_plan add ...
//!         The same, but the lock is made from the plan alone: no file is read, so a
//!         member's file the staged set lacks is still locked (with the plan's sha256
//!         and size and no dependencies), as a lock made from a registry's index
//!         would name a file this set does not carry.
//!     fake mopm_usage add ...
//!         A mopm that predates `--overlay` as the pinned release answers it: its usage
//!         text, exit 2 (recorded from mopm 0.0.25).
//!     fake mopm_old add ...
//!         A mopm that predates `--overlay`: refuses the option as unknown.
//!     fake mopm build --print-cmd --prefix DIR PROGRAM -o EXE
//!         What `mopm build --print-cmd` writes for an installed closure that ships natives: the
//!         `mojo build` command line, with `-Xlinker <archive>` for the archive each
//!         `lib/mojo/<name>.mopm.json` of DIR declares, and `-L<DIR>/lib -l<name>` for each shared
//!         library of mode `link` (mopm's link planner: a library of mode `load` is the package's to
//!         open, and is left off the line). A library that is not on disk is refused
//!         with mopm's wording (`refused (missing_file)`), exit 1. A stand-in of the printing only:
//!         the plan itself is mopm's (a target runs the real one).
//!     fake mopm_nolink build ...
//!         The same, for a mopm whose plan leaves every native library out of the command.
//!     fake compile build [options] -I<dir>... [-Xlinker ARCHIVE]... PROGRAM -o EXE
//!         Refuses a program containing COMPILE_ERROR, and one that imports a
//!         module no `-I` directory holds as `<module>.mojoc`; otherwise EXE is
//!         a copy of the program. A line `# NATIVE_CALL <symbol>` in the program is a call to a
//!         native symbol: refused (`undefined symbol`) unless a linked archive holds the symbol's
//!         name. Not a Mojo compiler: the real one is the toolchain's, and a target runs it over
//!         a real package.
//!     fake gate mojo ... --label L --test T --marker M [--stdout FILE] [--lib-dir DIR]...
//!         Fails a test whose file contains RUN_ERROR; otherwise writes
//!         `PASS <label>` to the marker. The test must sit in `bin/` beside a
//!         `share/` directory, the root `gate mojo` runs it from. The program is its source
//!         (the fake compiler copies it) and "runs" by its comment lines: `# PRINT <text>` prints
//!         <text> and a line feed to stdout (the file of --stdout when given, and else the
//!         gate's own stdout), and `# NEEDS_LIB <file>` is a program that opens the shared library
//!         <file> by its bare name: it fails (`cannot open shared object file`) unless one of the
//!         --lib-dir directories holds it, as the dynamic loader would not find it. A --lib-dir
//!         that is not a directory is refused, as the real gate refuses one it cannot use. A line
//!         `# NO_STDOUT` is a program that exits 0 and leaves the file of --stdout unwritten.

const std = @import("std");
const Allocator = std.mem.Allocator;
const conda = @import("conda.zig");
const plan_mod = @import("plan.zig");
const offline = @import("offline.zig");

fn die(comptime fmt: []const u8, args: anytype) noreturn {
    var buf: [2048]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch "fake: error\n";
    std.fs.File.stderr().writeAll(text) catch {};
    std.process.exit(1);
}

fn fileOrDie(a: Allocator, dir: std.fs.Dir, path: []const u8) []u8 {
    return dir.readFileAlloc(a, path, 1 << 29) catch |e| die("mopm: cannot read {s}: {s}", .{ path, @errorName(e) });
}

/// `mojo<version>_0` out of `mojo-<namespace>.<name>-<version>-<build>.conda`, for the full name `full`.
fn buildOf(filename: []const u8, full: []const u8, version: []const u8) []const u8 {
    const n = plan_mod.splitName(full) orelse die("mopm: {s} has no namespace", .{full});
    const head_len = "mojo-".len + n.namespace.len + 1 + n.name.len + 1 + version.len + 1;
    return filename[head_len .. filename.len - ".conda".len];
}

const Mode = enum { read_files, plan_hashes, plan_only, swallow, keyed_by_build };

/// What mopm does for a package the overlay lacks: asks the registry for its index. A refusal
/// (any answer but 200 and 404) is mopm's error, as the real one reports it; `swallow` mode
/// is a mopm that ignores it. Returns when the refusal was ignored.
fn askRegistry(a: Allocator, registry: []const u8, name: []const u8, mode: Mode) void {
    const target = offline.indexTarget(a, name) catch die("mopm: out of memory", .{});
    const answer = offline.get(a, registry, target) catch |e| die("mopm: cannot read {s}{s}: {s}", .{ registry, target, @errorName(e) });
    if (answer.status == 404) die("mopm: no package {s} in the overlay or the registry", .{name});
    if (answer.status == 200) die("mopm: this stand-in has no package {s} to take from the registry", .{name});
    if (mode == .swallow) return;
    die("mopm: {s}{s} answered HTTP {d}: {s}", .{ registry, target, answer.status, answer.body });
}

/// What mopm 0.0.138 does for a package the overlay holds: asks the registry for its index, to add the
/// staged builds to a version the registry already holds. A 404 (the registry holds none of it) and a
/// refusal both leave the staged package alone, as the real one does (its core/overlay.zig, `Index`).
fn askRegistryStaged(a: Allocator, registry: []const u8, name: []const u8) void {
    const target = offline.indexTarget(a, name) catch die("mopm: out of memory", .{});
    const answer = offline.get(a, registry, target) catch |e| die("mopm: cannot read {s}{s}: {s}", .{ registry, target, @errorName(e) });
    if (answer.status == 200) die("mopm: this stand-in has no registry record of {s} to add the staged builds to", .{name});
}

fn mopmAdd(a: Allocator, args: []const []const u8, mode: Mode) void {
    const from_plan = mode == .plan_hashes or mode == .plan_only;
    // add NAME@=VERSION --overlay DIR --registry URL: the e2e names an offline registry itself
    // (offline.zig) and never leaves mopm its default one.
    if (args.len != 6 or !std.mem.eql(u8, args[0], "add") or !std.mem.eql(u8, args[2], "--overlay") or !std.mem.eql(u8, args[4], "--registry")) {
        die("mopm: usage: add NAME@=VERSION --overlay DIR --registry URL", .{});
    }
    const registry = args[5];
    if (!std.mem.startsWith(u8, registry, "http://127.0.0.1:")) die("mopm: the registry {s} is not a loopback URL: the e2e must be offline", .{registry});
    const at = std.mem.indexOf(u8, args[1], "@=") orelse die("mopm: {s} is not name@=version", .{args[1]});
    const want_name = args[1][0..at];
    if (plan_mod.splitName(want_name) == null) die("mopm: package name '{s}' has no namespace: write <namespace>/{s}", .{ want_name, want_name });
    const want_version = args[1][at + 2 ..];
    var why: []const u8 = "";
    var staged = std.fs.cwd().openDir(args[3], .{}) catch |e| die("mopm: cannot open the overlay {s}: {s}", .{ args[3], @errorName(e) });
    defer staged.close();
    // A registry that is not the production one is asked for its configuration, once, for the
    // channel the lock names (the real mopm does the same).
    const config = offline.get(a, registry, "/index/config.json") catch |e| die("mopm: cannot read the configuration of {s}: {s}", .{ registry, @errorName(e) });
    if (config.status != 200) die("mopm: {s}/index/config.json answered HTTP {d}", .{ registry, config.status });
    const plan = plan_mod.parsePlan(a, fileOrDie(a, staged, "plan.json"), &why) catch die("mopm: {s}", .{why});
    const manifest = fileOrDie(a, std.fs.cwd(), "mopm.toml");
    if (std.mem.indexOf(u8, manifest, "[toolchain]") == null) die("mopm: mopm.toml has no [toolchain] mojo", .{});
    const project_mojo = projectMojo(manifest) orelse die("mopm: mopm.toml has no [toolchain] mojo", .{});

    var locked: std.ArrayList(plan_mod.Locked) = .empty;
    var todo: std.ArrayList([]const u8) = .empty;
    todo.append(a, want_name) catch die("mopm: out of memory", .{});
    while (todo.pop()) |name| {
        var seen = false;
        for (locked.items) |l| seen = seen or std.mem.eql(u8, l.name, name);
        if (seen) continue;
        const held = plan.member(name);
        if (held == null or !std.mem.eql(u8, held.?.action, "upload")) {
            askRegistry(a, registry, name, mode);
            continue;
        }
        const m = held.?;
        askRegistryStaged(a, registry, name);
        if (std.mem.eql(u8, name, want_name) and !std.mem.eql(u8, m.version, want_version)) {
            die("mopm: no {s} {s} (the overlay holds {s})", .{ name, want_version, m.version });
        }
        // one locked entry per file of the member, as mopm locks a release built for several platforms (a
        // package once per subdir); its dependencies are read from the first file, and each is followed once
        for (m.files, 0..) |f, file_index| {
            const rel = std.fs.path.join(a, &.{ f.subdir, f.filename }) catch die("mopm: out of memory", .{});
            const bytes: []const u8 = if (mode == .plan_only) "" else fileOrDie(a, staged, rel);
            var deps: std.ArrayList([]const u8) = .empty;
            var native: []const std.json.Value = &.{};
            if (mode != .plan_only) {
                const files = conda.read(a, bytes, &why) catch die("mopm: {s}: {s}", .{ rel, why });
                const meta_path = std.fmt.allocPrint(a, "lib/mojo/{s}.mopm.json", .{plan_mod.importName(name)}) catch die("mopm: out of memory", .{});
                const meta_bytes = conda.find(files, meta_path) orelse die("mopm: {s} holds no {s}", .{ rel, meta_path });
                const meta = plan_mod.parseMetadata(a, meta_bytes, &why) catch die("mopm: {s}", .{why});
                native = meta.native;
                for (meta.deps) |d| {
                    deps.append(a, d.name) catch die("mopm: out of memory", .{});
                    if (file_index == 0) todo.append(a, d.name) catch die("mopm: out of memory", .{});
                }
            }
            const build = buildOf(f.filename, name, m.version);
            const mojo_of = if (std.mem.startsWith(u8, build, "mojo") and build.len > "mojo_0".len) build["mojo".len .. build.len - "_0".len] else "";
            const namespace = plan_mod.splitName(name).?.namespace;
            var artifacts: std.json.ArrayHashMap(plan_mod.Artifact) = .{};
            // A lock keys a build by the Mojo version of the project; `keyed_by_build` is a lock that keys it by
            // the version the file's build names, which is another compiler's when the staged set was built for one.
            artifacts.map.put(a, if (mode == .keyed_by_build) mojo_of else project_mojo, .{
                .build = build,
                .url = std.fmt.allocPrint(a, "https://conda.mopm.dev/{s}/{s}/{s}", .{ namespace, f.subdir, f.filename }) catch die("mopm: out of memory", .{}),
                .sha256 = if (from_plan) f.sha256 else a.dupe(u8, &plan_mod.sha256Hex(bytes)) catch die("mopm: out of memory", .{}),
                .size = if (from_plan) f.size else bytes.len,
            }) catch die("mopm: out of memory", .{});
            locked.append(a, .{
                .name = name,
                .version = m.version,
                .subdir = f.subdir,
                .channel = std.fmt.allocPrint(a, "https://conda.mopm.dev/{s}/", .{namespace}) catch die("mopm: out of memory", .{}),
                .artifacts = artifacts,
                .deps = deps.items,
                .native = native,
            }) catch die("mopm: out of memory", .{});
        }
    }
    std.mem.sort(plan_mod.Locked, locked.items, {}, struct {
        fn less(_: void, x: plan_mod.Locked, y: plan_mod.Locked) bool {
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.less);
    const mojo = if (locked.items.len > 0 and locked.items[0].artifacts.map.count() > 0) locked.items[0].artifacts.map.keys()[0] else "";
    const text = plan_mod.renderLock(a, mojo, locked.items) catch die("mopm: cannot write the lock", .{});
    std.fs.cwd().writeFile(.{ .sub_path = "mopm.lock", .data = text }) catch |e| die("mopm: cannot write mopm.lock: {s}", .{@errorName(e)});
}

/// The `mojo = "<version>"` of a manifest's `[toolchain]`.
fn projectMojo(manifest: []const u8) ?[]const u8 {
    const key = "mojo = \"";
    const at = std.mem.indexOf(u8, manifest, key) orelse return null;
    const rest = manifest[at + key.len ..];
    const end = std.mem.indexOfScalar(u8, rest, '"') orelse return null;
    return rest[0..end];
}

const MetaFile = struct {
    native: []const struct {
        kind: []const u8 = "shared",
        mode: []const u8 = "link",
        soname: []const u8 = "",
        file: []const u8 = "",
        static_file: []const u8 = "",
    } = &.{},
};

/// `mopm build --print-cmd --prefix DIR PROGRAM -o EXE`, as far as static natives go.
fn mopmBuild(a: Allocator, args: []const []const u8, links: bool) void {
    if (args.len != 7 or !std.mem.eql(u8, args[1], "--print-cmd") or !std.mem.eql(u8, args[2], "--prefix") or !std.mem.eql(u8, args[5], "-o")) {
        die("mopm build: usage: build --print-cmd --prefix DIR PROGRAM -o EXE", .{});
    }
    const prefix = args[3];
    const metadata_dir = std.fmt.allocPrint(a, "{s}/lib/mojo", .{prefix}) catch die("mopm: out of memory", .{});
    var dir = std.fs.cwd().openDir(metadata_dir, .{ .iterate = true }) catch |e|
        die("mopm build: {s} has no lib/mojo: not a Mojo environment ({s})", .{ prefix, @errorName(e) });
    defer dir.close();
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next() catch die("mopm build: cannot read {s}", .{metadata_dir})) |e| {
        if (std.mem.endsWith(u8, e.name, ".mopm.json")) names.append(a, a.dupe(u8, e.name) catch die("mopm: out of memory", .{})) catch die("mopm: out of memory", .{});
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    var archives: std.ArrayList([]const u8) = .empty;
    var shared: std.ArrayList([]const u8) = .empty;
    var refused = false;
    for (names.items) |n| {
        const text = fileOrDie(a, dir, n);
        const meta = std.json.parseFromSliceLeaky(MetaFile, a, text, .{ .ignore_unknown_fields = true }) catch |e| die("mopm build: {s}: {s}", .{ n, @errorName(e) });
        for (meta.native) |nat| {
            if (!std.mem.eql(u8, nat.kind, "static")) {
                // A shared library the package opens itself is not on the link line.
                if (std.mem.eql(u8, nat.mode, "load")) continue;
                const so_path = std.fmt.allocPrint(a, "{s}/{s}", .{ metadata_dir, nat.file }) catch die("mopm: out of memory", .{});
                std.fs.cwd().access(so_path, .{}) catch {
                    std.fs.File.stderr().writeAll(std.fmt.allocPrint(a, "mopm build: refused (missing_file): {s} is named by the installed metadata but is not on disk\n", .{so_path}) catch "") catch {};
                    refused = true;
                    continue;
                };
                const stem_end = std.mem.indexOfScalar(u8, nat.soname["lib".len..], '.') orelse nat.soname.len - "lib".len;
                if (links) shared.append(a, a.dupe(u8, nat.soname["lib".len..][0..stem_end]) catch die("mopm: out of memory", .{})) catch die("mopm: out of memory", .{});
                continue;
            }
            const path = std.fmt.allocPrint(a, "{s}/{s}", .{ metadata_dir, nat.static_file }) catch die("mopm: out of memory", .{});
            std.fs.cwd().access(path, .{}) catch {
                std.fs.File.stderr().writeAll(std.fmt.allocPrint(a, "mopm build: refused (missing_file): {s} is named by the installed metadata but is not on disk\n", .{path}) catch "") catch {};
                refused = true;
                continue;
            };
            if (links) archives.append(a, path) catch die("mopm: out of memory", .{});
        }
    }
    if (refused) std.process.exit(1);
    var line: std.ArrayList(u8) = .empty;
    const put = struct {
        fn word(l: *std.ArrayList(u8), al: Allocator, w: []const u8) void {
            l.append(al, ' ') catch {};
            l.appendSlice(al, w) catch {};
        }
    }.word;
    line.appendSlice(a, std.fmt.allocPrint(a, "MODULAR_HOME={s}/share/max {s}/bin/mojo build", .{ prefix, prefix }) catch "") catch {};
    if (shared.items.len != 0) put(&line, a, std.fmt.allocPrint(a, "-L{s}/lib", .{prefix}) catch "");
    for (shared.items) |stem| put(&line, a, std.fmt.allocPrint(a, "-l{s}", .{stem}) catch "");
    if (archives.items.len != 0) {
        for ([_][]const u8{ "-Xlinker", "--push-state", "-Xlinker", "--no-as-needed" }) |w| put(&line, a, w);
        for (archives.items) |p| {
            put(&line, a, "-Xlinker");
            put(&line, a, p);
        }
        for ([_][]const u8{ "-Xlinker", "--pop-state" }) |w| put(&line, a, w);
    }
    for ([_][]const u8{ "-Xlinker", "-rpath", "-Xlinker" }) |w| put(&line, a, w);
    put(&line, a, std.fmt.allocPrint(a, "{s}/lib", .{prefix}) catch "");
    put(&line, a, "-o");
    put(&line, a, args[6]);
    put(&line, a, args[4]);
    line.append(a, '\n') catch {};
    std.fs.File.stdout().writeAll(line.items) catch die("mopm build: cannot write", .{});
}

fn compile(a: Allocator, args: []const []const u8) void {
    var includes: std.ArrayList([]const u8) = .empty;
    var archives: std.ArrayList([]const u8) = .empty;
    var program: ?[]const u8 = null;
    var exe: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const w = args[i];
        if (std.mem.startsWith(u8, w, "-I")) {
            includes.append(a, w[2..]) catch die("error: out of memory", .{});
        } else if (std.mem.eql(u8, w, "-Xlinker")) {
            i += 1;
            if (i >= args.len) die("error: -Xlinker takes an argument", .{});
            if (args[i].len != 0 and args[i][0] != '-') archives.append(a, args[i]) catch die("error: out of memory", .{});
        } else if (std.mem.eql(u8, w, "-o")) {
            i += 1;
            if (i >= args.len) die("error: -o takes a path", .{});
            exe = args[i];
        } else if (std.mem.endsWith(u8, w, ".mojo")) {
            program = w;
        }
    }
    const src_path = program orelse die("error: no program", .{});
    const out_path = exe orelse die("error: no -o", .{});
    const src = fileOrDie(a, std.fs.cwd(), src_path);
    if (std.mem.indexOf(u8, src, "COMPILE_ERROR") != null) die("{s}:1:1: error: use of unknown declaration 'COMPILE_ERROR'", .{src_path});
    var lines = std.mem.splitScalar(u8, src, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimLeft(u8, raw, " \t");
        if (std.mem.startsWith(u8, line, "# NATIVE_CALL ")) {
            const symbol = std.mem.trim(u8, line["# NATIVE_CALL ".len..], " \r");
            var defined = false;
            for (archives.items) |arch| {
                const bytes = std.fs.cwd().readFileAlloc(a, arch, 1 << 26) catch continue;
                if (std.mem.indexOf(u8, bytes, symbol) != null) defined = true;
            }
            if (!defined) die("{s}: error: undefined symbol: {s}\nclang: error: linker command failed", .{ src_path, symbol });
            continue;
        }
        if (!std.mem.startsWith(u8, line, "from ")) continue;
        var words = std.mem.tokenizeScalar(u8, line["from ".len..], ' ');
        const module = words.next() orelse continue;
        const root = if (std.mem.indexOfScalar(u8, module, '.')) |dot| module[0..dot] else module;
        if (std.mem.eql(u8, root, "std")) continue;
        var found = false;
        for (includes.items) |dir| {
            const p = std.fmt.allocPrint(a, "{s}/{s}.mojoc", .{ dir, root }) catch die("error: out of memory", .{});
            if (std.fs.cwd().access(p, .{})) |_| found = true else |_| {}
        }
        if (!found) die("{s}: error: unable to locate module '{s}'", .{ src_path, root });
    }
    const h = std.fs.cwd().createFile(out_path, .{ .mode = 0o755 }) catch |e| die("error: cannot write {s}: {s}", .{ out_path, @errorName(e) });
    defer h.close();
    h.writeAll(src) catch |e| die("error: cannot write {s}: {s}", .{ out_path, @errorName(e) });
}

fn gate(a: Allocator, args: []const []const u8) void {
    var label: ?[]const u8 = null;
    var test_path: ?[]const u8 = null;
    var marker: ?[]const u8 = null;
    var stdout_file: ?[]const u8 = null;
    var lib_dirs: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i + 1 < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--label")) label = args[i + 1];
        if (std.mem.eql(u8, args[i], "--test")) test_path = args[i + 1];
        if (std.mem.eql(u8, args[i], "--marker")) marker = args[i + 1];
        if (std.mem.eql(u8, args[i], "--stdout")) stdout_file = args[i + 1];
        if (std.mem.eql(u8, args[i], "--lib-dir")) lib_dirs.append(a, args[i + 1]) catch die("gate: out of memory", .{});
    }
    for (lib_dirs.items) |d| {
        var dir = std.fs.cwd().openDir(d, .{}) catch die("gate: --lib-dir {s} is not a directory", .{d});
        dir.close();
    }
    const t = test_path orelse die("gate: no --test", .{});
    const l = label orelse die("gate: no --label", .{});
    const m = marker orelse die("gate: no --marker", .{});
    const bin = std.fs.path.dirname(t) orelse die("gate: --test {s} is in no directory", .{t});
    const share = std.fs.path.join(a, &.{ bin, "..", "share" }) catch die("gate: out of memory", .{});
    std.fs.cwd().access(share, .{}) catch die("gate: {s} has no share/ beside its bin/", .{t});
    const body = fileOrDie(a, std.fs.cwd(), t);
    if (std.mem.indexOf(u8, body, "RUN_ERROR") != null) die("FAIL {s}: the test raised RUN_ERROR", .{l});
    var printed: std.ArrayList(u8) = .empty;
    var writes_stdout = true;
    var src_lines = std.mem.splitScalar(u8, body, '\n');
    while (src_lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (std.mem.eql(u8, line, "# PRINT") or std.mem.startsWith(u8, line, "# PRINT ")) {
            printed.appendSlice(a, if (line.len > "# PRINT ".len) line["# PRINT ".len..] else "") catch die("gate: out of memory", .{});
            printed.append(a, '\n') catch die("gate: out of memory", .{});
        } else if (std.mem.eql(u8, line, "# NO_STDOUT")) {
            writes_stdout = false;
        } else if (std.mem.startsWith(u8, line, "# NEEDS_LIB ")) {
            const file = std.mem.trim(u8, line["# NEEDS_LIB ".len..], " ");
            var found = false;
            for (lib_dirs.items) |d| {
                const p = std.fs.path.join(a, &.{ d, file }) catch die("gate: out of memory", .{});
                if (std.fs.cwd().access(p, .{})) |_| found = true else |_| {}
            }
            if (!found) die("FAIL {s}: error while loading shared libraries: {s}: cannot open shared object file: no such file in any --lib-dir ({d} given)", .{ l, file, lib_dirs.items.len });
        }
    }
    if (stdout_file) |f| {
        if (writes_stdout) std.fs.cwd().writeFile(.{ .sub_path = f, .data = printed.items }) catch |e| die("gate: cannot write {s}: {s}", .{ f, @errorName(e) });
    } else {
        std.fs.File.stdout().writeAll(printed.items) catch {};
    }
    const text = std.fmt.allocPrint(a, "PASS {s}\n", .{l}) catch die("gate: out of memory", .{});
    std.fs.cwd().writeFile(.{ .sub_path = m, .data = text }) catch |e| die("gate: cannot write {s}: {s}", .{ m, @errorName(e) });
}

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    if (argv.len < 2) die("fake: usage: fake mopm|mopm_old|compile|gate ...", .{});
    const rest = argv[2..];
    if (std.mem.eql(u8, argv[1], "mopm")) {
        if (rest.len > 0 and std.mem.eql(u8, rest[0], "build")) return mopmBuild(a, rest, true);
        return mopmAdd(a, rest, .read_files);
    }
    if (std.mem.eql(u8, argv[1], "mopm_nolink")) {
        if (rest.len > 0 and std.mem.eql(u8, rest[0], "build")) return mopmBuild(a, rest, false);
        return mopmAdd(a, rest, .read_files);
    }
    if (std.mem.eql(u8, argv[1], "mopm_registry")) return mopmAdd(a, rest, .plan_hashes);
    if (std.mem.eql(u8, argv[1], "mopm_plan")) return mopmAdd(a, rest, .plan_only);
    if (std.mem.eql(u8, argv[1], "mopm_swallow")) return mopmAdd(a, rest, .swallow);
    if (std.mem.eql(u8, argv[1], "mopm_keyed_by_build")) return mopmAdd(a, rest, .keyed_by_build);
    if (std.mem.eql(u8, argv[1], "mopm_old")) die("mopm: unknown option '--overlay'", .{});
    if (std.mem.eql(u8, argv[1], "mopm_usage")) {
        std.fs.File.stderr().writeAll("usage: mopm lock   [--registry <prod|gamma|beta|url>]\n       mopm update [<package>...] [--registry <prod|gamma|beta|url>]\n       mopm tree\n       mopm sync   [--locked] [--registry <prod|gamma|beta|url>] [--pixi <path>]\n       mopm add    <package>[@<requirement>] [--dev] [--path <dir>] [--registry <prod|gamma|beta|url>]\n") catch {};
        std.process.exit(2);
    }
    if (std.mem.eql(u8, argv[1], "compile")) return compile(a, rest);
    if (std.mem.eql(u8, argv[1], "gate")) return gate(a, rest);
    die("fake: unknown program {s}", .{argv[1]});
}
