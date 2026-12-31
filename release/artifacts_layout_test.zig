//! The cases of //release:artifacts_layout_cases, a `zig_test` run as a build action.
//!
//! `mopm stage --artifacts <dir>` reads each member's library at `<dir>/<subdir>/<namespace>/<name>.mojoc`
//! and each `[native.<id>]` at `<dir>/<subdir>/<namespace>/<name>.native/lib<id>.a` (a shared one at `lib<id>.so`, `lib<id>.dylib` on osx-arm64); from mopm
//! 0.0.113 on it reads no other layout, and a library without the namespace directory is a member with
//! "no build artifact". These cases hold the files of the built //release:mopm_artifacts (linux-64),
//! and the paths //release:mopm_darwin_libs (osx-arm64, not built here) lists in its sub-target
//! `[layout]`, to the package list (release/readme_e2e/packages.bzl: `NAMESPACE`, `PACKAGES`) and the
//! declared natives (`native_ids.json`):
//!  - the built linux-64 directory is exactly one library per package and one archive per declared
//!    native, under the namespace; the osx-arm64 layout is exactly one library and one archive per
//!    declared native of each package not in `DARWIN_EXCLUDED` (darwin_libs.bzl), under the namespace
//!    (`mopm stage` refuses a member that declares a native with no archive for a subdir it has a library for);
//!  - a library or archive without the namespace directory, under another namespace or another subdir,
//!    a missing member, a missing archive, a path for no package, and an empty layout are each refused,
//!    naming the path.

const std = @import("std");
const t = std.testing;

/// What the layouts are held to: the namespace and package names of packages.bzl, and the declared native ids.
const Release = struct {
    namespace: []const u8,
    packages: []const []const u8,
    /// `{package: [id, ...]}` of native_ids.json; a package with no entry, or an empty list, has no native.
    natives: std.json.ObjectMap,
    /// `{package: [id, ...]}` of shared_native_ids.json: the natives of `natives` that are shared libraries.
    shared: std.json.ObjectMap,
    /// The packages darwin_libs.bzl leaves out of the macOS build (`DARWIN_EXCLUDED`).
    darwin_excluded: []const []const u8 = &.{},
};

/// `NAMESPACE` and the keys of `PACKAGES` of packages.bzl.
fn parsePackages(ar: std.mem.Allocator, bzl: []const u8) !struct { namespace: []const u8, packages: []const []const u8 } {
    var namespace: ?[]const u8 = null;
    var packages = std.ArrayList([]const u8){};
    var in_packages = false;
    var lines = std.mem.splitScalar(u8, bzl, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "NAMESPACE = \"")) {
            const rest = line["NAMESPACE = \"".len..];
            namespace = rest[0 .. std.mem.indexOfScalar(u8, rest, '"') orelse return error.BadNamespaceLine];
        } else if (std.mem.eql(u8, line, "PACKAGES = {")) {
            in_packages = true;
        } else if (in_packages and std.mem.eql(u8, line, "}")) {
            in_packages = false;
        } else if (in_packages and std.mem.startsWith(u8, line, "    \"")) {
            const rest = line[5..];
            try packages.append(ar, rest[0 .. std.mem.indexOfScalar(u8, rest, '"') orelse return error.BadPackageLine]);
        }
    }
    return .{ .namespace = namespace orelse return error.NoNamespace, .packages = packages.items };
}

/// The keys of `DARWIN_EXCLUDED` of darwin_libs.bzl: `DARWIN_EXCLUDED = {}`, or one `    "<name>": ...` line per entry.
fn parseDarwinExcluded(ar: std.mem.Allocator, bzl: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8){};
    var seen = false;
    var inside = false;
    var lines = std.mem.splitScalar(u8, bzl, '\n');
    while (lines.next()) |line| {
        if (std.mem.eql(u8, line, "DARWIN_EXCLUDED = {}")) {
            seen = true;
        } else if (std.mem.eql(u8, line, "DARWIN_EXCLUDED = {")) {
            seen = true;
            inside = true;
        } else if (inside and std.mem.eql(u8, line, "}")) {
            inside = false;
        } else if (inside and std.mem.startsWith(u8, line, "    \"")) {
            const rest = line[5..];
            try out.append(ar, rest[0 .. std.mem.indexOfScalar(u8, rest, '"') orelse return error.BadExcludedLine]);
        }
    }
    if (!seen or inside) return error.NoDarwinExcluded;
    return out.items;
}

fn parseList(ar: std.mem.Allocator, json: []const u8) ![]const []const u8 {
    const root = (try std.json.parseFromSlice(std.json.Value, ar, json, .{})).value;
    var out = std.ArrayList([]const u8){};
    for (root.array.items) |v| try out.append(ar, v.string);
    return out.items;
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

fn isShared(r: Release, package: []const u8, id: []const u8) bool {
    const ids = r.shared.get(package) orelse return false;
    for (ids.array.items) |v| if (std.mem.eql(u8, v.string, id)) return true;
    return false;
}

/// The file name mopm stage reads for a native of `subdir`: `lib<id>.a`, or for a shared one `lib<id>.so`
/// (linux-64) / `lib<id>.dylib` (osx-arm64).
fn nativeFile(ar: std.mem.Allocator, r: Release, subdir: []const u8, package: []const u8, id: []const u8) ![]const u8 {
    const suffix = if (!isShared(r, package, id)) ".a" else if (std.mem.eql(u8, subdir, "linux-64")) ".so" else ".dylib";
    return std.fmt.allocPrint(ar, "lib{s}{s}", .{ id, suffix });
}

/// The linux-64 directory mopm stage packs: every package's library and every declared native's archive.
fn linuxWant(ar: std.mem.Allocator, r: Release) ![]const []const u8 {
    var want = std.ArrayList([]const u8){};
    for (r.packages) |p| try want.append(ar, try std.fmt.allocPrint(ar, "linux-64/{s}/{s}.mojoc", .{ r.namespace, p }));
    var it = r.natives.iterator();
    while (it.next()) |entry| for (entry.value_ptr.array.items) |id|
        try want.append(ar, try std.fmt.allocPrint(ar, "linux-64/{s}/{s}.native/{s}", .{ r.namespace, entry.key_ptr.*, try nativeFile(ar, r, "linux-64", entry.key_ptr.*, id.string) }));
    return want.items;
}

/// Null when `got` (the directory's file paths) is exactly the release's linux-64 directory; otherwise the reason.
fn checkLinux(ar: std.mem.Allocator, got: []const []const u8, r: Release) !?[]const u8 {
    if (got.len == 0) return "the linux-64 layout lists no path: the check would be vacuous";
    const want = try linuxWant(ar, r);
    for (got) |path| if (!contains(want, path)) return try std.fmt.allocPrint(
        ar,
        "{s} is not a path mopm stage --artifacts reads for a member: linux-64/{s}/<name>.mojoc or linux-64/{s}/<name>.native/lib<id>.a (lib<id>.so for a shared native)",
        .{ path, r.namespace, r.namespace },
    );
    for (want) |path| if (!contains(got, path)) return try std.fmt.allocPrint(ar, "{s} is missing from the linux-64 layout", .{path});
    return null;
}

/// Null when `layout` (a JSON list of paths) is exactly `osx-arm64/<namespace>/<package>.mojoc` and
/// `osx-arm64/<namespace>/<package>.native/lib<id>.a` (`lib<id>.dylib` for a shared one) for each declared native, for every package not in
/// `darwin_excluded`; otherwise the reason.
fn checkDarwin(ar: std.mem.Allocator, layout: []const u8, r: Release) !?[]const u8 {
    const got = try parseList(ar, layout);
    if (got.len == 0) return "the osx-arm64 layout lists no path: the check would be vacuous";
    var want = std.ArrayList([]const u8){};
    for (r.packages) |p| if (!contains(r.darwin_excluded, p)) {
        try want.append(ar, try std.fmt.allocPrint(ar, "osx-arm64/{s}/{s}.mojoc", .{ r.namespace, p }));
        if (r.natives.get(p)) |ids| for (ids.array.items) |id|
            try want.append(ar, try std.fmt.allocPrint(ar, "osx-arm64/{s}/{s}.native/{s}", .{ r.namespace, p, try nativeFile(ar, r, "osx-arm64", p, id.string) }));
    };
    for (got) |path| if (!contains(want.items, path)) return try std.fmt.allocPrint(
        ar,
        "{s} is not osx-arm64/{s}/<name>.mojoc or osx-arm64/{s}/<name>.native/lib<id>.a (lib<id>.dylib for a shared native) for a package of packages.bzl built for macOS",
        .{ path, r.namespace, r.namespace },
    );
    for (want.items) |path| if (!contains(got, path)) return try std.fmt.allocPrint(ar, "{s} is missing from the osx-arm64 layout", .{path});
    return null;
}

fn workPath(ar: std.mem.Allocator, name: []const u8) ![]const u8 {
    return std.fs.path.join(ar, &.{ try std.process.getEnvVarOwned(ar, "KOMIRA_TEST_WORK"), name });
}

fn read(ar: std.mem.Allocator, name: []const u8) ![]const u8 {
    return std.fs.cwd().readFileAlloc(ar, try workPath(ar, name), 1 << 20);
}

/// The paths of the files under the directory `name`, relative to it, `/`-separated.
fn listFiles(ar: std.mem.Allocator, name: []const u8) ![]const []const u8 {
    var dir = try std.fs.cwd().openDir(try workPath(ar, name), .{ .iterate = true });
    defer dir.close();
    var walker = try dir.walk(ar);
    defer walker.deinit();
    var out = std.ArrayList([]const u8){};
    while (try walker.next()) |entry| {
        if (entry.kind == .directory) continue;
        try out.append(ar, try ar.dupe(u8, entry.path));
    }
    return out.items;
}

fn realRelease(ar: std.mem.Allocator) !Release {
    const p = try parsePackages(ar, try read(ar, "packages.bzl"));
    const natives = (try std.json.parseFromSlice(std.json.Value, ar, try read(ar, "native_ids.json"), .{})).value.object;
    const shared = (try std.json.parseFromSlice(std.json.Value, ar, try read(ar, "shared_native_ids.json"), .{})).value.object;
    const excluded = try parseDarwinExcluded(ar, try read(ar, "darwin_libs.bzl"));
    return .{ .namespace = p.namespace, .packages = p.packages, .natives = natives, .shared = shared, .darwin_excluded = excluded };
}

/// A two-package release with one native, for the refusal cases.
fn fixture(ar: std.mem.Allocator) !Release {
    const natives = (try std.json.parseFromSlice(std.json.Value, ar, "{\"libc\": [\"komira_libc_posix\"]}", .{})).value.object;
    const shared = (try std.json.parseFromSlice(std.json.Value, ar, "{}", .{})).value.object;
    return .{ .namespace = "komira-ai", .packages = &.{ "json", "libc" }, .natives = natives, .shared = shared };
}

/// A release whose libc ships one static native (`komira_libc_posix`) and one shared native (`komira`).
fn sharedFixture(ar: std.mem.Allocator) !Release {
    const natives = (try std.json.parseFromSlice(std.json.Value, ar, "{\"libc\": [\"komira\", \"komira_libc_posix\"]}", .{})).value.object;
    const shared = (try std.json.parseFromSlice(std.json.Value, ar, "{\"libc\": [\"komira\"]}", .{})).value.object;
    return .{ .namespace = "komira-ai", .packages = &.{ "json", "libc" }, .natives = natives, .shared = shared };
}

const shared_linux_ok: []const []const u8 = &.{ "linux-64/komira-ai/json.mojoc", "linux-64/komira-ai/libc.mojoc", "linux-64/komira-ai/libc.native/libkomira.so", "linux-64/komira-ai/libc.native/libkomira_libc_posix.a" };
const shared_darwin_ok = "[\"osx-arm64/komira-ai/json.mojoc\", \"osx-arm64/komira-ai/libc.mojoc\", \"osx-arm64/komira-ai/libc.native/libkomira.dylib\", \"osx-arm64/komira-ai/libc.native/libkomira_libc_posix.a\"]";

const fixture_linux_ok: []const []const u8 = &.{ "linux-64/komira-ai/json.mojoc", "linux-64/komira-ai/libc.mojoc", "linux-64/komira-ai/libc.native/libkomira_libc_posix.a" };

fn expectRefused(got: ?[]const u8, want: []const u8) !void {
    const reason = got orelse {
        std.debug.print("accepted; wanted a refusal with: {s}\n", .{want});
        return error.Accepted;
    };
    try t.expectEqualStrings(want, reason);
}

test "the built linux-64 directory is every package's library and every declared native's archive, under the namespace" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const r = try realRelease(ar);
    try t.expectEqualStrings("komira-ai", r.namespace);
    try t.expect(r.packages.len > 0);
    if (try checkLinux(ar, try listFiles(ar, "linux_artifacts"), r)) |why| {
        std.debug.print("{s}\n", .{why});
        return error.Refused;
    }
}

test "the real osx-arm64 layout is the library and the declared archives of every package built for macOS, under the namespace" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    if (try checkDarwin(ar, try read(ar, "darwin_layout.json"), try realRelease(ar))) |why| {
        std.debug.print("{s}\n", .{why});
        return error.Refused;
    }
}

test "the fixture's namespaced linux-64 layout is accepted, in any order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try t.expectEqual(@as(?[]const u8, null), try checkLinux(ar, fixture_linux_ok, try fixture(ar)));
    const reversed: []const []const u8 = &.{ "linux-64/komira-ai/libc.native/libkomira_libc_posix.a", "linux-64/komira-ai/libc.mojoc", "linux-64/komira-ai/json.mojoc" };
    try t.expectEqual(@as(?[]const u8, null), try checkLinux(ar, reversed, try fixture(ar)));
}

test "a library without the namespace directory is refused, naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const flat: []const []const u8 = &.{ "linux-64/json.mojoc", "linux-64/komira-ai/libc.mojoc", "linux-64/komira-ai/libc.native/libkomira_libc_posix.a" };
    try expectRefused(try checkLinux(ar, flat, try fixture(ar)), "linux-64/json.mojoc is not a path mopm stage --artifacts reads for a member: linux-64/komira-ai/<name>.mojoc or linux-64/komira-ai/<name>.native/lib<id>.a (lib<id>.so for a shared native)");
}

test "an archive without the namespace directory is refused, naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const flat: []const []const u8 = &.{ "linux-64/komira-ai/json.mojoc", "linux-64/komira-ai/libc.mojoc", "linux-64/libc.native/libkomira_libc_posix.a" };
    try expectRefused(try checkLinux(ar, flat, try fixture(ar)), "linux-64/libc.native/libkomira_libc_posix.a is not a path mopm stage --artifacts reads for a member: linux-64/komira-ai/<name>.mojoc or linux-64/komira-ai/<name>.native/lib<id>.a (lib<id>.so for a shared native)");
}

test "another namespace or another subdir is refused, naming the path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const other_ns: []const []const u8 = &.{ "linux-64/example/json.mojoc", "linux-64/komira-ai/libc.mojoc", "linux-64/komira-ai/libc.native/libkomira_libc_posix.a" };
    try expectRefused(try checkLinux(ar, other_ns, try fixture(ar)), "linux-64/example/json.mojoc is not a path mopm stage --artifacts reads for a member: linux-64/komira-ai/<name>.mojoc or linux-64/komira-ai/<name>.native/lib<id>.a (lib<id>.so for a shared native)");
    const other_subdir: []const []const u8 = &.{ "noarch/komira-ai/json.mojoc", "linux-64/komira-ai/libc.mojoc", "linux-64/komira-ai/libc.native/libkomira_libc_posix.a" };
    try expectRefused(try checkLinux(ar, other_subdir, try fixture(ar)), "noarch/komira-ai/json.mojoc is not a path mopm stage --artifacts reads for a member: linux-64/komira-ai/<name>.mojoc or linux-64/komira-ai/<name>.native/lib<id>.a (lib<id>.so for a shared native)");
}

test "a missing library or a missing declared archive is refused, naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const no_json: []const []const u8 = &.{ "linux-64/komira-ai/libc.mojoc", "linux-64/komira-ai/libc.native/libkomira_libc_posix.a" };
    try expectRefused(try checkLinux(ar, no_json, try fixture(ar)), "linux-64/komira-ai/json.mojoc is missing from the linux-64 layout");
    const no_archive: []const []const u8 = &.{ "linux-64/komira-ai/json.mojoc", "linux-64/komira-ai/libc.mojoc" };
    try expectRefused(try checkLinux(ar, no_archive, try fixture(ar)), "linux-64/komira-ai/libc.native/libkomira_libc_posix.a is missing from the linux-64 layout");
}

test "a library of no package is refused, naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const extra: []const []const u8 = &.{ "linux-64/komira-ai/json.mojoc", "linux-64/komira-ai/libc.mojoc", "linux-64/komira-ai/libc.native/libkomira_libc_posix.a", "linux-64/komira-ai/ghost.mojoc" };
    try expectRefused(try checkLinux(ar, extra, try fixture(ar)), "linux-64/komira-ai/ghost.mojoc is not a path mopm stage --artifacts reads for a member: linux-64/komira-ai/<name>.mojoc or linux-64/komira-ai/<name>.native/lib<id>.a (lib<id>.so for a shared native)");
}

test "an empty layout is refused, not passed vacuously" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try expectRefused(try checkLinux(ar, &.{}, try fixture(ar)), "the linux-64 layout lists no path: the check would be vacuous");
    try expectRefused(try checkDarwin(ar, "[]", try fixture(ar)), "the osx-arm64 layout lists no path: the check would be vacuous");
}

test "an osx-arm64 library without the namespace, of no package, not a library, missing or excluded is refused, naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const ok = "[\"osx-arm64/komira-ai/json.mojoc\", \"osx-arm64/komira-ai/libc.mojoc\", \"osx-arm64/komira-ai/libc.native/libkomira_libc_posix.a\"]";
    try t.expectEqual(@as(?[]const u8, null), try checkDarwin(ar, ok, try fixture(ar)));
    const want_tail = " is not osx-arm64/komira-ai/<name>.mojoc or osx-arm64/komira-ai/<name>.native/lib<id>.a (lib<id>.dylib for a shared native) for a package of packages.bzl built for macOS";
    try expectRefused(try checkDarwin(ar, "[\"osx-arm64/json.mojoc\", \"osx-arm64/komira-ai/libc.mojoc\"]", try fixture(ar)), "osx-arm64/json.mojoc" ++ want_tail);
    try expectRefused(try checkDarwin(ar, "[\"osx-arm64/komira-ai/ghost.mojoc\"]", try fixture(ar)), "osx-arm64/komira-ai/ghost.mojoc" ++ want_tail);
    try expectRefused(try checkDarwin(ar, "[\"osx-arm64/komira-ai/json.a\"]", try fixture(ar)), "osx-arm64/komira-ai/json.a" ++ want_tail);
    try expectRefused(try checkDarwin(ar, "[\"linux-64/komira-ai/json.mojoc\"]", try fixture(ar)), "linux-64/komira-ai/json.mojoc" ++ want_tail);
    try expectRefused(try checkDarwin(ar, "[\"osx-arm64/komira-ai/json.mojoc\"]", try fixture(ar)), "osx-arm64/komira-ai/libc.mojoc is missing from the osx-arm64 layout");
    var excluding = try fixture(ar);
    excluding.darwin_excluded = &.{"libc"};
    try t.expectEqual(@as(?[]const u8, null), try checkDarwin(ar, "[\"osx-arm64/komira-ai/json.mojoc\"]", excluding));
    try expectRefused(try checkDarwin(ar, ok, excluding), "osx-arm64/komira-ai/libc.mojoc" ++ want_tail);
}

test "an osx-arm64 layout without a declared archive, with an archive of no declared native, or one outside the namespace is refused, naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const want_tail = " is not osx-arm64/komira-ai/<name>.mojoc or osx-arm64/komira-ai/<name>.native/lib<id>.a (lib<id>.dylib for a shared native) for a package of packages.bzl built for macOS";
    // the archive mopm stage would refuse the member for: "has no archive for osx-arm64"
    try expectRefused(try checkDarwin(ar, "[\"osx-arm64/komira-ai/json.mojoc\", \"osx-arm64/komira-ai/libc.mojoc\"]", try fixture(ar)), "osx-arm64/komira-ai/libc.native/libkomira_libc_posix.a is missing from the osx-arm64 layout");
    try expectRefused(try checkDarwin(ar, "[\"osx-arm64/komira-ai/json.mojoc\", \"osx-arm64/komira-ai/libc.mojoc\", \"osx-arm64/komira-ai/libc.native/libkomira_libc_posix.a\", \"osx-arm64/komira-ai/json.native/libghost.a\"]", try fixture(ar)), "osx-arm64/komira-ai/json.native/libghost.a" ++ want_tail);
    try expectRefused(try checkDarwin(ar, "[\"osx-arm64/komira-ai/json.mojoc\", \"osx-arm64/komira-ai/libc.mojoc\", \"osx-arm64/libc.native/libkomira_libc_posix.a\"]", try fixture(ar)), "osx-arm64/libc.native/libkomira_libc_posix.a" ++ want_tail);
    // the linux-64 archive in the macOS layout is not the macOS one
    try expectRefused(try checkDarwin(ar, "[\"osx-arm64/komira-ai/json.mojoc\", \"osx-arm64/komira-ai/libc.mojoc\", \"linux-64/komira-ai/libc.native/libkomira_libc_posix.a\"]", try fixture(ar)), "linux-64/komira-ai/libc.native/libkomira_libc_posix.a" ++ want_tail);
    // an excluded package takes its archive with it
    var excluding = try fixture(ar);
    excluding.darwin_excluded = &.{"libc"};
    try expectRefused(try checkDarwin(ar, "[\"osx-arm64/komira-ai/json.mojoc\", \"osx-arm64/komira-ai/libc.native/libkomira_libc_posix.a\"]", excluding), "osx-arm64/komira-ai/libc.native/libkomira_libc_posix.a" ++ want_tail);
}

test "DARWIN_EXCLUDED is read empty, with entries, and refused when absent" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try t.expectEqual(@as(usize, 0), (try parseDarwinExcluded(ar, "DARWIN_EXCLUDED = {}\n")).len);
    const two = try parseDarwinExcluded(ar, "DARWIN_EXCLUDED = {\n    \"awslc\": \"vendored C\",\n    \"zlib\": \"vendored C\",\n}\n");
    try t.expectEqual(@as(usize, 2), two.len);
    try t.expectEqualStrings("awslc", two[0]);
    try t.expectEqualStrings("zlib", two[1]);
    try t.expectError(error.NoDarwinExcluded, parseDarwinExcluded(ar, "PACKAGES = {}\n"));
    try t.expectError(error.NoDarwinExcluded, parseDarwinExcluded(ar, "DARWIN_EXCLUDED = {\n    \"awslc\": \"x\",\n"));
}

test "packages.bzl without NAMESPACE is refused, so the real cases cannot pass on an empty namespace" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectError(error.NoNamespace, parsePackages(arena.allocator(), "PACKAGES = {\n    \"json\": \"0.1.0\",\n}\n"));
}

test "a shared native is lib<id>.so on linux-64 and lib<id>.dylib on osx-arm64, beside a static one as lib<id>.a" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try t.expectEqual(@as(?[]const u8, null), try checkLinux(ar, shared_linux_ok, try sharedFixture(ar)));
    try t.expectEqual(@as(?[]const u8, null), try checkDarwin(ar, shared_darwin_ok, try sharedFixture(ar)));
}

test "a shared native placed as an archive, or missing, is refused on both subdirs, naming the file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const linux_tail = " is not a path mopm stage --artifacts reads for a member: linux-64/komira-ai/<name>.mojoc or linux-64/komira-ai/<name>.native/lib<id>.a (lib<id>.so for a shared native)";
    const as_archive: []const []const u8 = &.{ "linux-64/komira-ai/json.mojoc", "linux-64/komira-ai/libc.mojoc", "linux-64/komira-ai/libc.native/libkomira.a", "linux-64/komira-ai/libc.native/libkomira_libc_posix.a" };
    try expectRefused(try checkLinux(ar, as_archive, try sharedFixture(ar)), "linux-64/komira-ai/libc.native/libkomira.a" ++ linux_tail);
    const as_dylib: []const []const u8 = &.{ "linux-64/komira-ai/json.mojoc", "linux-64/komira-ai/libc.mojoc", "linux-64/komira-ai/libc.native/libkomira.dylib", "linux-64/komira-ai/libc.native/libkomira_libc_posix.a" };
    try expectRefused(try checkLinux(ar, as_dylib, try sharedFixture(ar)), "linux-64/komira-ai/libc.native/libkomira.dylib" ++ linux_tail);
    const missing: []const []const u8 = &.{ "linux-64/komira-ai/json.mojoc", "linux-64/komira-ai/libc.mojoc", "linux-64/komira-ai/libc.native/libkomira_libc_posix.a" };
    try expectRefused(try checkLinux(ar, missing, try sharedFixture(ar)), "linux-64/komira-ai/libc.native/libkomira.so is missing from the linux-64 layout");

    const darwin_tail = " is not osx-arm64/komira-ai/<name>.mojoc or osx-arm64/komira-ai/<name>.native/lib<id>.a (lib<id>.dylib for a shared native) for a package of packages.bzl built for macOS";
    try expectRefused(try checkDarwin(ar, "[\"osx-arm64/komira-ai/json.mojoc\", \"osx-arm64/komira-ai/libc.mojoc\", \"osx-arm64/komira-ai/libc.native/libkomira.a\", \"osx-arm64/komira-ai/libc.native/libkomira_libc_posix.a\"]", try sharedFixture(ar)), "osx-arm64/komira-ai/libc.native/libkomira.a" ++ darwin_tail);
    try expectRefused(try checkDarwin(ar, "[\"osx-arm64/komira-ai/json.mojoc\", \"osx-arm64/komira-ai/libc.mojoc\", \"osx-arm64/komira-ai/libc.native/libkomira.so\", \"osx-arm64/komira-ai/libc.native/libkomira_libc_posix.a\"]", try sharedFixture(ar)), "osx-arm64/komira-ai/libc.native/libkomira.so" ++ darwin_tail);
    try expectRefused(try checkDarwin(ar, "[\"osx-arm64/komira-ai/json.mojoc\", \"osx-arm64/komira-ai/libc.mojoc\", \"osx-arm64/komira-ai/libc.native/libkomira_libc_posix.a\"]", try sharedFixture(ar)), "osx-arm64/komira-ai/libc.native/libkomira.dylib is missing from the osx-arm64 layout");
}

test "a static native placed as a shared library is refused, naming the file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const as_so: []const []const u8 = &.{ "linux-64/komira-ai/json.mojoc", "linux-64/komira-ai/libc.mojoc", "linux-64/komira-ai/libc.native/libkomira.so", "linux-64/komira-ai/libc.native/libkomira_libc_posix.so" };
    try expectRefused(try checkLinux(ar, as_so, try sharedFixture(ar)), "linux-64/komira-ai/libc.native/libkomira_libc_posix.so is not a path mopm stage --artifacts reads for a member: linux-64/komira-ai/<name>.mojoc or linux-64/komira-ai/<name>.native/lib<id>.a (lib<id>.so for a shared native)");
}

test "the real graph marks komira's libkomira as shared and its C archive as static" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try realRelease(arena.allocator());
    try t.expect(isShared(r, "komira", "komira"));
    try t.expect(!isShared(r, "komira", "komira_mojo_run"));
    try t.expect(!isShared(r, "libc", "komira_libc_posix"));
}
