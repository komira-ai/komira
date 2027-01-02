//! komira_pack: a program as a release artifact, in two formats that hold the
//! same tree, and the install of the archive.
//!
//! The tree is `bin/<P>` (the executable, 0755), `lib/<P>/` (the files of the
//! runtime directory and each `--lib`, 0755) and the doc files (0644): each
//! `--doc-file` under `share/doc/<N>/`, where N is the conda package's name
//! for `program-conda` (its licence goes to `info/licenses/` as an
//! `--extra-file`) and the program's name for `program-archive`, whose
//! `share/doc/<P>/` also holds the licence. The executable finds `lib/<P>/`
//! through a DT_RUNPATH entry `$ORIGIN/../lib/<P>`.
//!
//!   komira_pack program-conda --name N --program P=EXE --runtime-dir DIR
//!       [--lib NAME=FILE]... --stamp S --timestamp-ms T [--commit C]
//!       --subdir linux-64 --mojo-pin V --glibc-floor G --license L
//!       --summary S --home H --extra-file info/licenses/LICENSE=F
//!       --label LBL [--doc-file REL=FILE]... --out-dir D
//!   komira_pack program-archive --program P=EXE --runtime-dir DIR
//!       [--lib NAME=FILE]... --stamp S --timestamp-ms T [--commit C]
//!       --mojo-pin V --platform linux-x86_64 --glibc-floor G --label LBL
//!       --license-file F [--doc-file REL=FILE]... --out-dir D
//!   komira_pack archive-install --dir D --prefix P
//!
//! `program-conda` writes a conda package directory the way `conda` does, its
//! kind `program`. It requires the platform guard and `__glibc >=G` (or the
//! higher version a runtime library needs) and no compiler: the runtime is in
//! the package. `program-archive` writes
//! `<P>-<version>-<build>-<platform>.tar.gz` (a reproducible ustar under the
//! top directory `<P>/`), `manifest.json` (artifact type ARCHIVE) and
//! `metadata.json` (`files`: the sha256 of every regular file of the archive).
//! `archive-install` checks the manifest and the archive's hash, unpacks it
//! into a prefix with the top directory stripped, and holds the result to the
//! `files` rows of metadata.json.
//!
//! Refused before anything is written (`check`): a program name outside
//! [a-z][a-z0-9-]*, an empty executable, a file name given twice or not a
//! plain name, an executable whose DT_RUNPATH lacks `$ORIGIN/../lib/<P>`, a
//! DT_NEEDED that is neither a packed file nor one of the C library's own, a
//! glibc symbol version above the floor in the executable or a `--lib` (files
//! built for the floor), a runtime directory holding anything but regular
//! files. The runtime directory's libraries are the toolchain's and may need a
//! later glibc: the requirement is then the highest version they need, not
//! the floor.
//!
//! Every function that can refuse returns `error.Refused` with the reason in
//! conda_lib.why; the commands (`cmdProgramConda`, ...) print it, and their
//! refusing halves (`programConda`, ...) return it. A flag missing, given
//! twice or unknown ends the process (common.zig).

const std = @import("std");
const json = std.json;
const Alloc = std.mem.Allocator;
const pack_common = @import("common.zig");
const pack_conda = @import("conda.zig");
const pack_conda_lib = @import("conda_lib.zig");
const Args = pack_common.Args;
const DocFile = pack_conda.DocFile;
const Entry = pack_common.Entry;
const all = pack_common.all;
const allow = pack_common.allow;
const fail = pack_common.fail;
const need = pack_common.need;
const newArray = pack_common.newArray;
const newObject = pack_common.newObject;
const one = pack_common.one;
const readAll = pack_common.readAll;
const sha256Hex = pack_common.sha256Hex;
const str = pack_common.str;
const writeFile = pack_common.writeFile;

pub const Error = pack_conda_lib.Error;
const refuse = pack_conda_lib.refuse;

/// The C library's own files: a NEEDED the program may have without packing it.
pub const c_libraries = [_][]const u8{
    "ld-linux-x86-64.so.2",
    "libc.so.6",
    "libdl.so.2",
    "libm.so.6",
    "libpthread.so.0",
    "librt.so.1",
};

const max_file = 1 << 31;

/// A file of `lib/<P>/`: its name there, its bytes, and whether it came from
/// the runtime directory (the toolchain's runtime libraries) rather than a
/// `--lib` (a library of komira's own).
pub const File = struct { name: []const u8, data: []const u8, runtime: bool = false };

/// What a program package holds. `docs` carry their full path under
/// share/doc/ (`docFiles`).
pub const Spec = struct {
    name: []const u8,
    exe: []const u8,
    files: []const File,
    docs: []const DocFile,
    glibc_floor: []const u8,
};

/// A program name: a lowercase letter, then lowercase letters, digits and `-`.
pub fn validProgram(n: []const u8) bool {
    if (n.len == 0 or !std.ascii.isLower(n[0])) return false;
    for (n) |c| if (!(std.ascii.isLower(c) or std.ascii.isDigit(c) or c == '-')) return false;
    return true;
}

fn plainFileName(n: []const u8) bool {
    if (n.len == 0 or n[0] == '.') return false;
    for (n) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '.' or c == '-' or c == '+')) return false;
    return true;
}

// ---- the ELF reader: version needs ---------------------------------------

const SHT_GNU_VERNEED: u32 = 0x6ffffffe;

fn nameAt(strtab: []const u8, at: u32) Error![]const u8 {
    if (at >= strtab.len) {
        pack_conda_lib.why = "ELF: a version name points outside the string table";
        return error.Refused;
    }
    const rest = strtab[at..];
    const end = std.mem.indexOfScalar(u8, rest, 0) orelse {
        pack_conda_lib.why = "ELF: a version name has no terminating NUL";
        return error.Refused;
    };
    return rest[0..end];
}

/// The version names (`GLIBC_2.34`, ...) of the SHT_GNU_verneed section of a
/// 64-bit little-endian ELF file, in order; none when it has no such section.
pub fn versionNeeds(alloc: Alloc, elf: []const u8) Error![]const []const u8 {
    const rd = pack_conda_lib.rd;
    const shoff = try rd(u64, elf, 0x28);
    const shnum = try rd(u16, elf, 0x3C);
    var list = std.ArrayList([]const u8).empty;
    var i: u64 = 0;
    while (i < shnum) : (i += 1) {
        const sh = shoff + i * 64;
        if (try rd(u32, elf, sh + 4) != SHT_GNU_VERNEED) continue;
        const off = try rd(u64, elf, sh + 0x18);
        const link = try rd(u32, elf, sh + 0x28);
        if (link >= shnum) {
            pack_conda_lib.why = "ELF: the version needs link no section";
            return error.Refused;
        }
        const str_sh = shoff + @as(u64, link) * 64;
        const str_off = try rd(u64, elf, str_sh + 0x18);
        const str_size = try rd(u64, elf, str_sh + 0x20);
        if (str_off > elf.len or elf.len - str_off < str_size) {
            pack_conda_lib.why = "ELF: the version string table points past the end of the file";
            return error.Refused;
        }
        const strtab = elf[@intCast(str_off)..@intCast(str_off + str_size)];
        var at = off;
        while (true) {
            const count = try rd(u16, elf, at + 2);
            const aux = try rd(u32, elf, at + 8);
            const next = try rd(u32, elf, at + 12);
            var a = at + aux;
            var j: u16 = 0;
            while (j < count) : (j += 1) {
                try list.append(alloc, try nameAt(strtab, try rd(u32, elf, a + 8)));
                a += try rd(u32, elf, a + 12);
            }
            if (next == 0) break;
            at += next;
        }
    }
    return list.toOwnedSlice(alloc);
}

/// `2.34` or `GLIBC_2.2.5` (the prefix given) as up to three numbers; null
/// when it is not numbers separated by dots.
fn versionOf(text: []const u8) ?[3]u32 {
    var v = [_]u32{ 0, 0, 0 };
    var parts = std.mem.splitScalar(u8, text, '.');
    var n: usize = 0;
    while (parts.next()) |p| : (n += 1) {
        if (n == v.len) return null;
        v[n] = std.fmt.parseInt(u32, p, 10) catch return null;
    }
    return v;
}

/// The highest `GLIBC_x.y` among `names`, null when there is none.
fn highestGlibc(names: []const []const u8) ?[]const u8 {
    var best: ?[]const u8 = null;
    var best_v = [_]u32{ 0, 0, 0 };
    for (names) |n| {
        if (!std.mem.startsWith(u8, n, "GLIBC_")) continue;
        const v = versionOf(n["GLIBC_".len..]) orelse continue;
        if (best == null or std.mem.order(u32, &v, &best_v) == .gt) {
            best = n;
            best_v = v;
        }
    }
    return best;
}

// ---- the checks ----------------------------------------------------------

fn isElf(data: []const u8) bool {
    return std.mem.startsWith(u8, data, "\x7fELF");
}

fn isC(soname: []const u8) bool {
    for (c_libraries) |c| if (std.mem.eql(u8, c, soname)) return true;
    return false;
}

fn isPacked(files: []const File, soname: []const u8) bool {
    for (files) |f| if (std.mem.eql(u8, f.name, soname)) return true;
    return false;
}

/// The NEEDED entries of one packed ELF file must each be a packed file or a
/// C library file.
fn checkNeeded(alloc: Alloc, s: Spec, path: []const u8, data: []const u8) Error!void {
    const needs = pack_conda_lib.needed(alloc, data) catch |err| switch (err) {
        error.Refused => return refuse(alloc, "{s}: {s}", .{ path, pack_conda_lib.why }),
        else => return err,
    };
    for (needs) |n| {
        if (isPacked(s.files, n) or isC(n)) continue;
        return refuse(alloc, "{s}: NEEDED {s} is neither a file packed in lib/{s}/ nor one of the C library's", .{ path, n, s.name });
    }
}

/// The highest `GLIBC_x.y` one packed ELF file needs, null when none.
fn glibcNeeded(alloc: Alloc, path: []const u8, data: []const u8) Error!?[]const u8 {
    const names = versionNeeds(alloc, data) catch |err| switch (err) {
        error.Refused => return refuse(alloc, "{s}: {s}", .{ path, pack_conda_lib.why }),
        else => return err,
    };
    return highestGlibc(names);
}

/// A file of komira's own (the executable, a `--lib`) is held to the floor:
/// it is built for it, so one above it is a build defect.
fn checkGlibc(alloc: Alloc, path: []const u8, data: []const u8, floor: []const u8) Error!void {
    const top = try glibcNeeded(alloc, path, data) orelse return;
    const have = versionOf(top["GLIBC_".len..]).?;
    const limit = versionOf(floor).?;
    if (std.mem.order(u32, &have, &limit) == .gt)
        return refuse(alloc, "{s}: needs {s}, above the glibc floor {s}", .{ path, top, floor });
}

/// Refuses what is wrong with `s`, and returns its `__glibc` requirement,
/// which is not written without these checks having passed.
pub fn check(alloc: Alloc, s: Spec) Error![]const u8 {
    if (!validProgram(s.name)) return refuse(alloc, "program name `{s}` is not lowercase letters, digits and -, starting with a letter", .{s.name});
    if (s.exe.len == 0) return refuse(alloc, "bin/{s}: the executable is empty", .{s.name});
    for (s.files, 0..) |f, i| {
        if (!plainFileName(f.name)) return refuse(alloc, "lib/{s}/{s}: not a plain file name (letters, digits and _.-+, not starting with a dot)", .{ s.name, f.name });
        for (s.files[0..i]) |g| if (std.mem.eql(u8, f.name, g.name)) return refuse(alloc, "lib/{s}/{s} given twice", .{ s.name, f.name });
    }
    const requirement = try pack_conda_lib.glibcRequirement(alloc, s.glibc_floor);
    const exe_path = try std.fmt.allocPrint(alloc, "bin/{s}", .{s.name});
    const want = try std.fmt.allocPrint(alloc, "$ORIGIN/../lib/{s}", .{s.name});
    const runpaths = pack_conda_lib.dynamicStrings(alloc, s.exe, pack_conda_lib.DT_RUNPATH) catch |err| switch (err) {
        error.Refused => return refuse(alloc, "{s}: {s}", .{ exe_path, pack_conda_lib.why }),
        else => return err,
    };
    var found = false;
    for (runpaths) |value| {
        var entries = std.mem.splitScalar(u8, value, ':');
        while (entries.next()) |e| found = found or std.mem.eql(u8, e, want);
    }
    if (!found) return refuse(alloc, "{s}: DT_RUNPATH has no entry {s}; the program would not find lib/{s}/ from bin/", .{ exe_path, want, s.name });
    try checkNeeded(alloc, s, exe_path, s.exe);
    for (s.files) |f| {
        if (!isElf(f.data)) continue;
        try checkNeeded(alloc, s, try std.fmt.allocPrint(alloc, "lib/{s}/{s}", .{ s.name, f.name }), f.data);
    }
    try checkGlibc(alloc, exe_path, s.exe, s.glibc_floor);
    // The runtime libraries are the toolchain's, not built for the floor: the
    // package ships them, so the glibc it requires is the highest any of them
    // needs when that is above the floor.
    var top = versionOf(s.glibc_floor).?;
    var raised = false;
    for (s.files) |f| {
        if (!isElf(f.data)) continue;
        const path = try std.fmt.allocPrint(alloc, "lib/{s}/{s}", .{ s.name, f.name });
        if (!f.runtime) {
            try checkGlibc(alloc, path, f.data, s.glibc_floor);
            continue;
        }
        const needed = try glibcNeeded(alloc, path, f.data) orelse continue;
        const v = versionOf(needed["GLIBC_".len..]).?;
        if (std.mem.order(u32, &v, &top) == .gt) {
            top = v;
            raised = true;
        }
    }
    if (!raised) return requirement;
    return std.fmt.allocPrint(alloc, "__glibc >={d}.{d}", .{ top[0], top[1] });
}

// ---- the tree ------------------------------------------------------------

/// bin/<P>, lib/<P>/<name> and the docs, sorted by path.
fn payloadEntries(alloc: Alloc, s: Spec) ![]Entry {
    var list = std.ArrayList(Entry).empty;
    try list.append(alloc, .{ .path = try std.fmt.allocPrint(alloc, "bin/{s}", .{s.name}), .mode = 0o755, .data = s.exe });
    for (s.files) |f| try list.append(alloc, .{ .path = try std.fmt.allocPrint(alloc, "lib/{s}/{s}", .{ s.name, f.name }), .mode = 0o755, .data = f.data });
    for (s.docs) |d| try list.append(alloc, .{ .path = d.path, .mode = 0o644, .data = d.data });
    const entries = try list.toOwnedSlice(alloc);
    std.mem.sort(Entry, entries, {}, pack_common.lessEntry);
    return entries;
}

/// `{path, sha256}` rows of the regular files of `entries` under one of
/// `prefixes` (every file when there is none), in path order.
fn fileRows(alloc: Alloc, entries: []const Entry, prefixes: []const []const u8) !json.Value {
    var rows = newArray(alloc);
    for (entries) |e| {
        var under = prefixes.len == 0;
        for (prefixes) |p| under = under or std.mem.startsWith(u8, e.path, p);
        if (!under) continue;
        var row = newObject(alloc);
        try row.object.put("path", str(e.path));
        try row.object.put("sha256", str(try alloc.dupe(u8, &sha256Hex(e.data))));
        try rows.array.append(row);
    }
    return rows;
}

fn docRows(alloc: Alloc, docs: []const DocFile) !json.Value {
    var rows = newArray(alloc);
    for (docs) |d| {
        var row = newObject(alloc);
        try row.object.put("path", str(d.path));
        try row.object.put("sha256", str(try alloc.dupe(u8, &sha256Hex(d.data))));
        try rows.array.append(row);
    }
    return rows;
}

/// The regular files of a runtime directory, sorted by name. Anything else in
/// it (a directory, a link) is refused.
pub fn readRuntimeDir(alloc: Alloc, path: []const u8) Error![]File {
    var dir = std.fs.cwd().openDir(path, .{ .iterate = true }) catch |err|
        return refuse(alloc, "cannot open runtime directory {s}: {s}", .{ path, @errorName(err) });
    defer dir.close();
    var list = std.ArrayList(File).empty;
    var it = dir.iterate();
    while (it.next() catch |err| return refuse(alloc, "cannot read runtime directory {s}: {s}", .{ path, @errorName(err) })) |e| {
        if (e.kind != .file) return refuse(alloc, "runtime directory {s}: `{s}` is not a regular file ({s})", .{ path, e.name, @tagName(e.kind) });
        const name = try alloc.dupe(u8, e.name);
        const data = dir.readFileAlloc(alloc, e.name, max_file) catch |err|
            return refuse(alloc, "cannot read {s}/{s}: {s}", .{ path, e.name, @errorName(err) });
        try list.append(alloc, .{ .name = name, .data = data, .runtime = true });
    }
    const files = try list.toOwnedSlice(alloc);
    std.mem.sort(File, files, {}, lessFile);
    return files;
}

fn lessFile(_: void, x: File, y: File) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

// ---- the command line ----------------------------------------------------

fn asFailure(err: anyerror) anyerror {
    if (err == error.Refused) fail("{s}", .{pack_conda_lib.why});
    return err;
}

/// `<left>=<right>` split at the first `=`.
fn pair(alloc: Alloc, v: []const u8, flag: []const u8, shape: []const u8) Error![2][]const u8 {
    const eq = std.mem.indexOfScalar(u8, v, '=') orelse return refuse(alloc, "{s} `{s}` is not {s}", .{ flag, v, shape });
    return .{ v[0..eq], v[eq + 1 ..] };
}

pub const Stamp = struct {
    version: []const u8,
    build: []const u8,
    number: i64,
    timestamp: i64,
    commit: []const u8,
    label: []const u8,
    pin: []const u8,

    pub fn stamped(s: Stamp) bool {
        return s.number != 0;
    }
};

fn stampOf(alloc: Alloc, a: Args) !Stamp {
    const pin = pack_common.plain(need(one(a, "--mojo-pin"), "--mojo-pin"), "mojo pin", "");
    if (!pack_conda.decimal(std.mem.sliceTo(pin, '.'))) return refuse(alloc, "mojo pin `{s}` is not an exact version", .{pin});
    const stamp = need(one(a, "--stamp"), "--stamp");
    if (!pack_conda.decimal(stamp)) return refuse(alloc, "--stamp `{s}` is not a decimal number without leading zeros", .{stamp});
    // `decimal` holds at most nine digits, which an i64 holds.
    const number = std.fmt.parseInt(i64, stamp, 10) catch unreachable;
    const ts_text = need(one(a, "--timestamp-ms"), "--timestamp-ms");
    const timestamp = std.fmt.parseInt(i64, ts_text, 10) catch return refuse(alloc, "--timestamp-ms `{s}` is not an integer", .{ts_text});
    const commit = pack_conda.commitOf(a, stamp);
    return .{
        .version = pack_conda.compilerVersion(pin),
        .build = try pack_conda.buildString(alloc, commit, number),
        .number = number,
        .timestamp = timestamp,
        .commit = commit,
        .label = need(one(a, "--label"), "--label"),
        .pin = pin,
    };
}

/// The program, the runtime directory, the `--lib` files and the docs of the
/// command line. `doc_name` is the directory name under share/doc/.
fn specOf(alloc: Alloc, a: Args, doc_name: []const u8) !Spec {
    const prog = try pair(alloc, need(one(a, "--program"), "--program"), "--program", "<name>=<file>");
    var files = std.ArrayList(File).empty;
    try files.appendSlice(alloc, try readRuntimeDir(alloc, need(one(a, "--runtime-dir"), "--runtime-dir")));
    for (try all(alloc, a, "--lib")) |v| {
        const p = try pair(alloc, v, "--lib", "<file name>=<file>");
        try files.append(alloc, .{ .name = p[0], .data = readAll(alloc, p[1]) });
    }
    return .{
        .name = prog[0],
        .exe = readAll(alloc, prog[1]),
        .files = try files.toOwnedSlice(alloc),
        .docs = try pack_conda.docFiles(alloc, a, doc_name),
        .glibc_floor = need(one(a, "--glibc-floor"), "--glibc-floor"),
    };
}

/// `komira_pack program-conda`: a refusal (`programConda`) is its failure.
pub fn cmdProgramConda(alloc: Alloc, a: Args) !void {
    return programConda(alloc, a) catch |err| return asFailure(err);
}

/// `program-conda` of the command line `a`. What the command's own flags
/// hold wrong, and what `check` refuses, is returned as `error.Refused`; a
/// flag missing, given twice or unknown ends the process (common.zig).
pub fn programConda(alloc: Alloc, a: Args) !void {
    allow(a, &.{ "--program", "--runtime-dir", "--lib", "--stamp", "--timestamp-ms", "--commit", "--subdir", "--mojo-pin", "--glibc-floor", "--license", "--summary", "--home", "--extra-file", "--label", "--doc-file", "--out-dir" });
    const name = need(a.name, "--name");
    if (!pack_conda.validName(name)) return refuse(alloc, "name `{s}` is not lowercase letters, digits and _, starting with a letter", .{name});
    const subdir = need(one(a, "--subdir"), "--subdir");
    const guard = pack_conda.guardFor(subdir);
    const st = try stampOf(alloc, a);
    const spec = try specOf(alloc, a, name);
    const glibc = try check(alloc, spec);
    const depends = [_][]const u8{ guard, glibc };

    var index = newObject(alloc);
    try index.object.put("arch", str("x86_64"));
    try index.object.put("build", str(st.build));
    try index.object.put("build_number", .{ .integer = st.number });
    try index.object.put("depends", try pack_conda.strArray(alloc, &depends));
    try index.object.put("license", str(need(one(a, "--license"), "--license")));
    try index.object.put("name", str(name));
    try index.object.put("platform", str("linux"));
    try index.object.put("subdir", str(subdir));
    try index.object.put("timestamp", .{ .integer = st.timestamp });
    try index.object.put("version", str(st.version));

    const pkg_entries = try payloadEntries(alloc, spec);
    var path_rows = newArray(alloc);
    for (pkg_entries) |e| try path_rows.array.append(try pack_conda.pathRow(alloc, e.path, e.data));
    var paths = newObject(alloc);
    try paths.object.put("paths", path_rows);
    try paths.object.put("paths_version", .{ .integer = 1 });
    var info_entries = std.ArrayList(Entry).empty;
    try info_entries.append(alloc, .{ .path = "info/index.json", .mode = 0o644, .data = try pack_conda.jsonLine(alloc, index) });
    try info_entries.append(alloc, .{ .path = "info/paths.json", .mode = 0o644, .data = try pack_conda.jsonLine(alloc, paths) });
    try pack_conda.aboutAndLicense(alloc, a, &info_entries);

    const stem = try std.fmt.allocPrint(alloc, "{s}-{s}-{s}", .{ name, st.version, st.build });
    const conda = try pack_conda.assembleConda(alloc, stem, pkg_entries, info_entries.items);

    const exe_path = try std.fmt.allocPrint(alloc, "bin/{s}", .{spec.name});
    const lib_prefix = try std.fmt.allocPrint(alloc, "lib/{s}/", .{spec.name});
    var m = newObject(alloc);
    try m.object.put("depends", try pack_conda.strArray(alloc, &depends));
    try m.object.put("doc_files", try docRows(alloc, spec.docs));
    try m.object.put("kind", str("program"));
    try m.object.put("label", str(st.label));
    try m.object.put("mojo_pin", str(st.pin));
    try m.object.put("program", str(exe_path));
    try m.object.put("program_files", try fileRows(alloc, pkg_entries, &.{ "bin/", lib_prefix }));
    try m.object.put("source_commit", str(st.commit));
    try m.object.put("stamped", .{ .bool = st.stamped() });
    try m.object.put("timestamp_ms", .{ .integer = st.timestamp });
    try pack_conda.emitPackage(alloc, a, stem, conda, name, st.version, st.build, st.number, subdir, &m);
}

// ---- the archive ---------------------------------------------------------

pub const archive_type = "ARCHIVE";
const archive_subdir = "linux-64";

pub const Archive = struct {
    file_name: []const u8,
    tar_gz: []const u8,
    manifest: []const u8,
    metadata: []const u8,
};

/// Every entry of `rel` under the top directory `top`/, each directory
/// written before what it holds.
fn topEntries(alloc: Alloc, top: []const u8, rel: []const Entry) ![]Entry {
    var list = std.ArrayList(Entry).empty;
    var dirs = std.StringHashMap(void).init(alloc);
    try list.append(alloc, .{ .path = try std.fmt.allocPrint(alloc, "{s}/", .{top}), .mode = 0o755, .data = "" });
    for (rel) |e| {
        var at: usize = 0;
        while (std.mem.indexOfScalarPos(u8, e.path, at, '/')) |slash| {
            const d = try std.fmt.allocPrint(alloc, "{s}/{s}/", .{ top, e.path[0..slash] });
            at = slash + 1;
            if (!(try dirs.getOrPut(d)).found_existing) try list.append(alloc, .{ .path = d, .mode = 0o755, .data = "" });
        }
        try list.append(alloc, .{ .path = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ top, e.path }), .mode = e.mode, .data = e.data });
    }
    return list.toOwnedSlice(alloc);
}

/// The archive of `s`: its tree and the licence at share/doc/<P>/LICENSE.
pub fn buildArchive(alloc: Alloc, s: Spec, license: []const u8, st: Stamp, platform: []const u8) !Archive {
    if (!std.mem.eql(u8, platform, pack_conda.platformFor(archive_subdir)))
        return refuse(alloc, "platform `{s}`: this tool writes {s} only", .{ platform, pack_conda.platformFor(archive_subdir) });
    if (license.len == 0) return refuse(alloc, "the licence file is empty", .{});
    _ = try check(alloc, s);
    var list = std.ArrayList(Entry).empty;
    try list.appendSlice(alloc, try payloadEntries(alloc, s));
    try list.append(alloc, .{ .path = try std.fmt.allocPrint(alloc, "share/doc/{s}/LICENSE", .{s.name}), .mode = 0o644, .data = license });
    const rel = try list.toOwnedSlice(alloc);
    std.mem.sort(Entry, rel, {}, pack_common.lessEntry);
    for (rel[1..], 0..) |e, i| if (std.mem.eql(u8, e.path, rel[i].path)) return refuse(alloc, "{s} given twice", .{e.path});

    const tar = try pack_common.writeTar(alloc, try topEntries(alloc, s.name, rel));
    const tar_gz = try pack_common.gzip(alloc, tar);
    const file_name = try std.fmt.allocPrint(alloc, "{s}-{s}-{s}-{s}.tar.gz", .{ s.name, st.version, st.build, platform });
    const manifest = try pack_conda.artifactManifest(alloc, archive_type, s.name, st.version, archive_subdir, file_name, &sha256Hex(tar_gz));

    var m = newObject(alloc);
    try m.object.put("build", str(st.build));
    try m.object.put("build_number", .{ .integer = st.number });
    try m.object.put("file_name", str(file_name));
    try m.object.put("files", try fileRows(alloc, rel, &.{}));
    try m.object.put("format", str("kci.archive_metadata"));
    try m.object.put("kind", str("program"));
    try m.object.put("label", str(st.label));
    try m.object.put("mojo_pin", str(st.pin));
    try m.object.put("name", str(s.name));
    try m.object.put("program", str(try std.fmt.allocPrint(alloc, "bin/{s}", .{s.name})));
    try m.object.put("schema_version", .{ .integer = 1 });
    try m.object.put("size", .{ .integer = @intCast(tar_gz.len) });
    try m.object.put("source_commit", str(st.commit));
    try m.object.put("stamped", .{ .bool = st.stamped() });
    try m.object.put("subdir", str(archive_subdir));
    try m.object.put("timestamp_ms", .{ .integer = st.timestamp });
    try m.object.put("version", str(st.version));
    return .{ .file_name = file_name, .tar_gz = tar_gz, .manifest = manifest, .metadata = try pack_conda.jsonLine(alloc, m) };
}

/// `komira_pack program-archive`: a refusal (`programArchive`) is its failure.
pub fn cmdProgramArchive(alloc: Alloc, a: Args) !void {
    return programArchive(alloc, a) catch |err| return asFailure(err);
}

/// `program-archive` of the command line `a`, refusing as `programConda` does.
pub fn programArchive(alloc: Alloc, a: Args) !void {
    allow(a, &.{ "--program", "--runtime-dir", "--lib", "--stamp", "--timestamp-ms", "--commit", "--mojo-pin", "--platform", "--glibc-floor", "--label", "--license-file", "--doc-file", "--out-dir" });
    const st = try stampOf(alloc, a);
    const spec = try specOf(alloc, a, (try pair(alloc, need(one(a, "--program"), "--program"), "--program", "<name>=<file>"))[0]);
    const license = readAll(alloc, need(one(a, "--license-file"), "--license-file"));
    const out = try buildArchive(alloc, spec, license, st, need(one(a, "--platform"), "--platform"));
    var d = pack_conda.openOut(a);
    defer d.close();
    try writeFile(d, out.file_name, out.tar_gz);
    try writeFile(d, "manifest.json", out.manifest);
    try writeFile(d, pack_conda.conda_manifest_metadata, out.metadata);
}

// ---- archive-install -----------------------------------------------------

fn field(alloc: Alloc, obj: json.Value, key: []const u8, what: []const u8) Error!json.Value {
    if (obj != .object) return refuse(alloc, "{s} is not a JSON object", .{what});
    return obj.object.get(key) orelse refuse(alloc, "{s} has no `{s}`", .{ what, key });
}

fn stringField(alloc: Alloc, obj: json.Value, key: []const u8, what: []const u8) Error![]const u8 {
    const v = try field(alloc, obj, key, what);
    if (v != .string) return refuse(alloc, "{s}: `{s}` is not a string", .{ what, key });
    return v.string;
}

fn readJson(alloc: Alloc, dir: std.fs.Dir, name: []const u8) Error!json.Value {
    const bytes = dir.readFileAlloc(alloc, name, max_file) catch |err|
        return refuse(alloc, "cannot read {s}: {s}", .{ name, @errorName(err) });
    return json.parseFromSliceLeaky(json.Value, alloc, bytes, .{}) catch refuse(alloc, "{s} is not valid JSON", .{name});
}

pub fn gunzip(alloc: Alloc, gz: []const u8, what: []const u8) Error![]u8 {
    var in: std.Io.Reader = .fixed(gz);
    var dec = std.compress.flate.Decompress.init(&in, .gzip, &.{});
    var out = std.Io.Writer.Allocating.init(alloc);
    _ = dec.reader.streamRemaining(&out.writer) catch return refuse(alloc, "{s}: not a valid gzip stream", .{what});
    return out.toOwnedSlice();
}

pub const Member = struct { path: []const u8, mode: u32, dir: bool, data: []const u8 };

fn octalField(alloc: Alloc, field_bytes: []const u8, path: []const u8) Error!u64 {
    var v: u64 = 0;
    for (field_bytes) |c| {
        if (c == 0 or c == ' ') break;
        if (c < '0' or c > '7') return refuse(alloc, "{s}: a tar header field is not octal", .{path});
        v = v * 8 + (c - '0');
    }
    return v;
}

/// The path of a PAX extended header's `path=` record, null when it has none.
pub fn paxPath(data: []const u8) ?[]const u8 {
    var at: usize = 0;
    while (at < data.len) {
        const space = std.mem.indexOfScalarPos(u8, data, at, ' ') orelse return null;
        const len = std.fmt.parseInt(usize, data[at..space], 10) catch return null;
        if (len == 0 or at + len > data.len) return null;
        const rec = data[space + 1 .. at + len - 1];
        if (std.mem.startsWith(u8, rec, "path=")) return rec["path=".len..];
        at += len;
    }
    return null;
}

/// The regular files and directories of a ustar archive; a PAX `path` is
/// honoured. Any other entry type is refused.
pub fn readMembers(alloc: Alloc, tar: []const u8) Error![]Member {
    var list = std.ArrayList(Member).empty;
    var at: usize = 0;
    var long: ?[]const u8 = null;
    while (at + 512 <= tar.len) {
        const h = tar[at .. at + 512];
        if (std.mem.allEqual(u8, h, 0)) break;
        const short = h[0 .. std.mem.indexOfScalar(u8, h[0..100], 0) orelse 100];
        const path = long orelse short;
        const size: usize = @intCast(try octalField(alloc, h[124..136], path));
        at += 512;
        if (at + size > tar.len) return refuse(alloc, "{s}: the archive is cut short", .{path});
        const data = tar[at .. at + size];
        at += (size + 511) / 512 * 512;
        switch (h[156]) {
            'x' => {
                long = paxPath(data);
                continue;
            },
            '0', 0 => try list.append(alloc, .{ .path = path, .mode = @intCast(try octalField(alloc, h[100..108], path)), .dir = false, .data = data }),
            '5' => try list.append(alloc, .{ .path = path, .mode = 0o755, .dir = true, .data = "" }),
            '1' => return refuse(alloc, "archive member {s} is a hard link; only regular files and directories are installed", .{path}),
            '2' => return refuse(alloc, "archive member {s} is a symbolic link; only regular files and directories are installed", .{path}),
            else => return refuse(alloc, "archive member {s} has entry type `{c}`; only regular files and directories are installed", .{ path, h[156] }),
        }
        long = null;
    }
    return list.toOwnedSlice(alloc);
}

/// `path` (no trailing `/`) must be relative, without an empty, `.` or `..`
/// component.
fn safePath(alloc: Alloc, full: []const u8) Error!void {
    if (std.mem.startsWith(u8, full, "/")) return refuse(alloc, "archive member {s} is an absolute path", .{full});
    var parts = std.mem.splitScalar(u8, std.mem.trimRight(u8, full, "/"), '/');
    while (parts.next()) |c| {
        if (c.len == 0 or std.mem.eql(u8, c, ".") or std.mem.eql(u8, c, ".."))
            return refuse(alloc, "archive member {s} has an empty, `.` or `..` path component", .{full});
    }
}

/// Unpacks the program archive in `src` (manifest.json, the archive and
/// metadata.json) into `root`, top directory stripped, then holds the result to
/// the `files` rows of metadata.json: each row's file is there with that
/// sha256, and no regular file is there that no row names.
pub fn installArchive(alloc: Alloc, src: std.fs.Dir, root: std.fs.Dir) Error!void {
    const manifest = try readJson(alloc, src, "manifest.json");
    const what = "manifest.json";
    if (!std.mem.eql(u8, try stringField(alloc, manifest, "format", what), "kci.artifact_manifest"))
        return refuse(alloc, "manifest.json: format is not kci.artifact_manifest", .{});
    const version = try field(alloc, manifest, "schema_version", what);
    if (version != .integer or version.integer != 1) return refuse(alloc, "manifest.json: schema_version is not 1", .{});
    const kind = try stringField(alloc, manifest, "artifact_type", what);
    if (!std.mem.eql(u8, kind, archive_type)) return refuse(alloc, "manifest.json: artifact_type is {s}, not {s}", .{ kind, archive_type });
    const name = try stringField(alloc, manifest, "name", what);
    const file = try stringField(alloc, manifest, "file", what);
    const metadata_file = try stringField(alloc, manifest, "metadata", what);
    const want_sha = try stringField(alloc, manifest, "sha256", what);
    for ([_][]const u8{ file, metadata_file }) |n| {
        if (!plainFileName(n)) return refuse(alloc, "manifest.json names `{s}`, which is not a plain file name", .{n});
    }
    const gz = src.readFileAlloc(alloc, file, max_file) catch |err|
        return refuse(alloc, "cannot read {s}: {s}", .{ file, @errorName(err) });
    if (!std.mem.eql(u8, want_sha, &sha256Hex(gz)))
        return refuse(alloc, "{s}: sha256 is {s}, the manifest's is {s}", .{ file, &sha256Hex(gz), want_sha });
    const members = try readMembers(alloc, try gunzip(alloc, gz, file));

    const top = try std.fmt.allocPrint(alloc, "{s}/", .{name});
    var seen = std.StringHashMap(void).init(alloc);
    var written = std.ArrayList([]const u8).empty;
    for (members) |m| {
        try safePath(alloc, m.path);
        if (!std.mem.startsWith(u8, m.path, top)) return refuse(alloc, "archive member {s} is not under the top directory {s}", .{ m.path, top });
        const rel = std.mem.trimRight(u8, m.path[top.len..], "/");
        if (rel.len == 0) continue;
        if ((try seen.getOrPut(rel)).found_existing) return refuse(alloc, "archive member {s} is written twice", .{m.path});
        if (m.dir) {
            root.makePath(rel) catch |err| return refuse(alloc, "cannot create {s}: {s}", .{ rel, @errorName(err) });
            continue;
        }
        if (std.fs.path.dirname(rel)) |d| root.makePath(d) catch |err| return refuse(alloc, "cannot create {s}: {s}", .{ d, @errorName(err) });
        var f = root.createFile(rel, .{ .exclusive = true }) catch |err|
            return refuse(alloc, "cannot create {s}: {s}", .{ rel, @errorName(err) });
        defer f.close();
        f.writeAll(m.data) catch |err| return refuse(alloc, "cannot write {s}: {s}", .{ rel, @errorName(err) });
        f.chmod(@intCast(m.mode & 0o777)) catch |err| return refuse(alloc, "cannot set the mode of {s}: {s}", .{ rel, @errorName(err) });
        try written.append(alloc, rel);
    }

    const rows = try field(alloc, try readJson(alloc, src, metadata_file), "files", metadata_file);
    if (rows != .array) return refuse(alloc, "{s}: `files` is not a list", .{metadata_file});
    var named = std.StringHashMap(void).init(alloc);
    for (rows.array.items) |row| {
        const path = try stringField(alloc, row, "path", "a files row");
        const sha = try stringField(alloc, row, "sha256", "a files row");
        try safePath(alloc, path);
        try named.put(path, {});
        const data = root.readFileAlloc(alloc, path, max_file) catch |err| switch (err) {
            error.FileNotFound => return refuse(alloc, "{s} names {s}, which the archive does not hold", .{ metadata_file, path }),
            else => return refuse(alloc, "cannot read {s}: {s}", .{ path, @errorName(err) }),
        };
        if (!std.mem.eql(u8, sha, &sha256Hex(data)))
            return refuse(alloc, "{s}: sha256 is {s}, {s} says {s}", .{ path, &sha256Hex(data), metadata_file, sha });
    }
    for (written.items) |p| {
        if (!named.contains(p)) return refuse(alloc, "{s} is in the archive, and no row of {s} names it", .{ p, metadata_file });
    }
}

/// `komira_pack archive-install`: a refusal (`archiveInstall`) is its failure.
pub fn cmdArchiveInstall(alloc: Alloc, a: Args) !void {
    const prefix = archiveInstall(alloc, a) catch |err| return asFailure(err);
    std.debug.print("komira_pack archive-install: into {s} ok\n", .{prefix});
}

/// `archive-install` of the command line `a`: the archive of `--dir`
/// installed (`installArchive`) into `--prefix`, refusing as `programConda`
/// does. Returns the prefix.
pub fn archiveInstall(alloc: Alloc, a: Args) ![]const u8 {
    allow(a, &.{"--dir"});
    const prefix = need(a.prefix, "--prefix");
    var src = std.fs.cwd().openDir(need(one(a, "--dir"), "--dir"), .{}) catch |err|
        return refuse(alloc, "cannot open --dir: {s}", .{@errorName(err)});
    defer src.close();
    try std.fs.cwd().makePath(prefix);
    var root = try std.fs.cwd().openDir(prefix, .{});
    defer root.close();
    try installArchive(alloc, src, root);
    return prefix;
}
