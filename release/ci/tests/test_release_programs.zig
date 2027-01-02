//! The release set's programs: the names the set is held to (release_lib/
//! artifacts.zig: the libraries, then the programs, then the metapackage), and
//! the program members release_lib/set_json.zig accepts (a CONDA package of
//! kind program, an ARCHIVE of kind program), and `release_json names` as the
//! program runs it (artifacts.names: its flags, exit status and --out). Part
//! of //release/ci/tests:test_release.
const std = @import("std");
const lib = @import("release_lib");
const t = std.testing;

const artifacts = lib.artifacts;
const set_json = lib.set_json;

const PLAT = "linux-x86_64";
const REV = "0123456789abcdef0123456789abcdef01234567";
const PKG_SHA = "59381d868da89adeb813a6c459beab8c673f845e8fb7b6e2996da04efad399d7"; // sha256 of "PACKAGE-BYTES"

// ---- the names ----------------------------------------------------------------

fn block(comptime name: []const u8) []const u8 {
    return "artifacts {\n  name: \"" ++ name ++ "\"\n  build_system: \"buck2\"\n}\n\n";
}

const META =
    \\artifacts {
    \\  name: "all"
    \\  build_system: "komira_pack"
    \\  args: "conda-meta"
    \\  args: "--name"
    \\  args: "all"
    \\  args: "--member-manifest"
    \\  args: "{release_dir}/lib_a/manifest.json"
    \\  args: "--member-manifest"
    \\  args: "{release_dir}/lib_b/manifest.json"
    \\  args: "--license"
    \\  args: "Apache-2.0"
    \\  args: "--summary"
    \\  args: "Every library."
    \\  args: "--home"
    \\  args: "https://example.org/komira"
    \\  args: "--extra-file"
    \\  args: "info/licenses/LICENSE=LICENSE"
    \\  args: "--label"
    \\  args: "release {revision_id}"
    \\  args: "--out-dir"
    \\  args: "{out_dir}"
    \\}
    \\
;

const EXPECT = artifacts.Expect{
    .members = &.{ "lib_a", "lib_b" },
    .programs = &.{ "prog_a", "prog_b" },
    .metapackage = "all",
    .license = "Apache-2.0",
    .summary = "Every library.",
    .home = "https://example.org/komira",
    .extra_file = "info/licenses/LICENSE=LICENSE",
    .label_prefix = "release ",
};

fn file(comptime names: []const []const u8) []const u8 {
    comptime var text: []const u8 = "schema_version: 1\n\n";
    inline for (names) |n| text = text ++ block(n);
    return text ++ META;
}

test "programs after the libraries and before the metapackage, in the given order, agree" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const text = comptime file(&.{ "lib_a", "lib_b", "prog_a", "prog_b" });
    try t.expect((try artifacts.disagreement(ar.allocator(), text, EXPECT)) == null);
}

// ---- release_json names, as the program runs it ---------------------------------

/// The arguments the release set's build action gives `release_json names`
/// for EXPECT, with `extra` before the `--` and `libs` after it.
fn namesArgv(a: std.mem.Allocator, extra: []const []const u8, libs: []const []const u8) ![]const []const u8 {
    var v = std.ArrayList([]const u8).empty;
    try v.appendSlice(a, &.{ "--artifacts", "artifacts.textproto", "--out", "names.txt", "--metapackage", "all", "--license", "Apache-2.0", "--summary", "Every library.", "--home", "https://example.org/komira", "--extra-file", "info/licenses/LICENSE=LICENSE", "--label-prefix", "release " });
    try v.appendSlice(a, extra);
    try v.append(a, "--");
    try v.appendSlice(a, libs);
    return v.toOwnedSlice(a);
}

fn namesIn(a: std.mem.Allocator, dir: std.fs.Dir, text: []const u8, argv: []const []const u8) !artifacts.NamesResult {
    try dir.writeFile(.{ .sub_path = "artifacts.textproto", .data = text });
    return artifacts.names(a, dir, argv);
}

test "release_json names with repeated --program writes the count of libraries, programs and metapackage and exits 0" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const argv = try namesArgv(a, &.{ "--program", "prog_a", "--program", "prog_b" }, &.{ "lib_a", "lib_b" });
    const r = try namesIn(a, tmp.dir, comptime file(&.{ "lib_a", "lib_b", "prog_a", "prog_b" }), argv);
    try t.expectEqual(@as(u8, 0), r.exitCode());
    try t.expectEqualStrings("5 artifacts\n", r.wrote);
    try t.expectEqualStrings("5 artifacts\n", try tmp.dir.readFileAlloc(a, "names.txt", 1 << 10));
    // --program may come anywhere before `--`, between the other flags.
    var moved = std.ArrayList([]const u8).empty;
    try moved.appendSlice(a, &.{ "--program", "prog_a" });
    try moved.appendSlice(a, try namesArgv(a, &.{ "--program", "prog_b" }, &.{ "lib_a", "lib_b" }));
    const r2 = try namesIn(a, tmp.dir, comptime file(&.{ "lib_a", "lib_b", "prog_a", "prog_b" }), moved.items);
    try t.expectEqualStrings("5 artifacts\n", r2.wrote);
    // With no --program, a file with no programs: the libraries and the metapackage.
    const r3 = try namesIn(a, tmp.dir, comptime file(&.{ "lib_a", "lib_b" }), try namesArgv(a, &.{}, &.{ "lib_a", "lib_b" }));
    try t.expectEqualStrings("3 artifacts\n", r3.wrote);
}

test "release_json names refuses, with exit 1 and no --out, programs given in another order than the file's" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const argv = try namesArgv(a, &.{ "--program", "prog_b", "--program", "prog_a" }, &.{ "lib_a", "lib_b" });
    const r = try namesIn(a, tmp.dir, comptime file(&.{ "lib_a", "lib_b", "prog_a", "prog_b" }), argv);
    try t.expectEqual(@as(u8, 1), r.exitCode());
    try t.expectEqualStrings("the release set is not the artifacts file's: artifact 3 of the artifacts file is 'prog_a', and the release set's is 'prog_b' (the file's order is the release order: the libraries, the programs, the metapackage last)", r.refused);
    try t.expectError(error.FileNotFound, tmp.dir.access("names.txt", .{}));
    // A program written after `--` is a library there, and is refused as one.
    const r2 = try namesIn(a, tmp.dir, comptime file(&.{ "lib_a", "lib_b", "prog_a", "prog_b" }), try namesArgv(a, &.{ "--program", "prog_a" }, &.{ "lib_a", "lib_b", "prog_b" }));
    try t.expectEqual(@as(u8, 1), r2.exitCode());
    try t.expectEqualStrings("the release set is not the artifacts file's: artifact 3 of the artifacts file is 'prog_a', and the release set's is 'prog_b' (the file's order is the release order: the libraries, the programs, the metapackage last)", r2.refused);
    // An artifacts file that is not there.
    try tmp.dir.deleteFile("artifacts.textproto");
    const r3 = try artifacts.names(a, tmp.dir, argv);
    try t.expectEqual(@as(u8, 1), r3.exitCode());
    try t.expectEqualStrings("cannot read artifacts.textproto: FileNotFound", r3.refused);
}

test "release_json names: a --program with no value, an unknown, repeated or missing flag is a usage error, exit 2" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const text = comptime file(&.{ "lib_a", "lib_b", "prog_a", "prog_b" });
    const cases = [_]struct { extra: []const []const u8, want: []const u8 }{
        .{ .extra = &.{"--program"}, .want = "--program needs a value" },
        .{ .extra = &.{ "--programs", "prog_a" }, .want = "UnknownFlag: --programs" },
        .{ .extra = &.{ "--home", "https://example.org/other" }, .want = "DuplicateFlag: --home" },
        .{ .extra = &.{"--summary"}, .want = "MissingValue: --summary" },
    };
    for (cases) |c| {
        const r = try namesIn(a, tmp.dir, text, try namesArgv(a, c.extra, &.{ "lib_a", "lib_b" }));
        try t.expectEqual(@as(u8, 2), r.exitCode());
        try t.expectEqualStrings(c.want, r.usage);
    }
    // Every flag but --program is required.
    const r = try namesIn(a, tmp.dir, text, &.{ "--artifacts", "artifacts.textproto", "--out", "names.txt", "--", "lib_a" });
    try t.expectEqual(@as(u8, 2), r.exitCode());
    try t.expectEqualStrings("--metapackage is required", r.usage);
    try t.expectError(error.FileNotFound, tmp.dir.access("names.txt", .{}));
}

test "a program the file lacks is named" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const text = comptime file(&.{ "lib_a", "lib_b", "prog_a" });
    const why = (try artifacts.disagreement(ar.allocator(), text, EXPECT)).?;
    try t.expectEqualStrings("artifact 4 of the artifacts file is 'all', and the release set's is 'prog_b' (the file's order is the release order: the libraries, the programs, the metapackage last)", why);
}

test "a program the release set lacks is named as the file's extra" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const text = comptime file(&.{ "lib_a", "lib_b", "prog_a", "prog_b", "prog_c" });
    const why = (try artifacts.disagreement(ar.allocator(), text, EXPECT)).?;
    try t.expectEqualStrings("artifact 5 of the artifacts file is 'prog_c', and the release set's is 'all' (the file's order is the release order: the libraries, the programs, the metapackage last)", why);
}

test "the file's extra program after the last one the release set builds is named" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const text = comptime file(&.{ "lib_a", "lib_b", "prog_a" });
    const e = artifacts.Expect{
        .members = EXPECT.members,
        .programs = &.{},
        .metapackage = EXPECT.metapackage,
        .license = EXPECT.license,
        .summary = EXPECT.summary,
        .home = EXPECT.home,
        .extra_file = EXPECT.extra_file,
        .label_prefix = EXPECT.label_prefix,
    };
    const why = (try artifacts.disagreement(ar.allocator(), text, e)).?;
    try t.expectEqualStrings("artifact 3 of the artifacts file is 'prog_a', and the release set's is 'all' (the file's order is the release order: the libraries, the programs, the metapackage last)", why);
}

test "a program listed before a library is named" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const text = comptime file(&.{ "lib_a", "prog_a", "lib_b", "prog_b" });
    const why = (try artifacts.disagreement(ar.allocator(), text, EXPECT)).?;
    try t.expectEqualStrings("artifact 2 of the artifacts file is 'prog_a', and the release set's is 'lib_b' (the file's order is the release order: the libraries, the programs, the metapackage last)", why);
}

test "a file with no programs names the metapackage where the first program is expected" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const text = comptime file(&.{ "lib_a", "lib_b" });
    const why = (try artifacts.disagreement(ar.allocator(), text, EXPECT)).?;
    try t.expectEqualStrings("artifact 3 of the artifacts file is 'all', and the release set's is 'prog_a' (the file's order is the release order: the libraries, the programs, the metapackage last)", why);
}

test "the metapackage's arguments take the libraries' manifests and not the programs'" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const args = try artifacts.metapackageArgs(a, EXPECT);
    var manifests: usize = 0;
    for (args, 0..) |arg, i| {
        if (!std.mem.eql(u8, arg, "--member-manifest")) continue;
        manifests += 1;
        try t.expect(i + 1 < args.len);
        try t.expect(std.mem.indexOf(u8, args[i + 1], "prog_") == null);
    }
    try t.expectEqual(@as(usize, 2), manifests);
    // a file whose metapackage also takes a program's manifest disagrees
    const with = try std.mem.replaceOwned(u8, a, comptime file(&.{ "lib_a", "lib_b", "prog_a", "prog_b" }), "  args: \"--license\"", "  args: \"--member-manifest\"\n  args: \"{release_dir}/prog_a/manifest.json\"\n  args: \"--license\"");
    const why = (try artifacts.disagreement(a, with, EXPECT)).?;
    try t.expectEqualStrings("argument 8 of the metapackage 'all' in the artifacts file is '--member-manifest', and the release set gives '--license'", why);
}

// ---- program members ----------------------------------------------------------

const Layout = struct {
    artifact_type: []const u8 = "ARCHIVE",
    md_format: []const u8 = "kci.archive_metadata",
    kind: []const u8 = "program",
    platform: []const u8 = PLAT,
    subdir: []const u8 = "linux-64",
};

const DIR = "komira-tool";
const FILE_NAME = "komira-tool-1.0.0-h01234567_7-linux-x86_64.tar.gz";

fn writeMember(a: std.mem.Allocator, root: std.fs.Dir, l: Layout) !void {
    try root.makePath(DIR);
    var d = try root.openDir(DIR, .{});
    defer d.close();
    try d.writeFile(.{ .sub_path = "manifest.json", .data = try std.fmt.allocPrint(a,
        \\{{"format":"kci.artifact_manifest","schema_version":1,"artifact_type":"{s}","name":"{s}","version":"1.0.0","platform":"{s}","subdir":"{s}","file":"{s}","sha256":"{s}","metadata":"metadata.json"}}
    , .{ l.artifact_type, DIR, l.platform, l.subdir, FILE_NAME, PKG_SHA }) });
    try d.writeFile(.{ .sub_path = FILE_NAME, .data = "PACKAGE-BYTES" });
    try d.writeFile(.{ .sub_path = "metadata.json", .data = try std.fmt.allocPrint(a,
        \\{{"build":"h01234567_7","format":"{s}","schema_version":1,"kind":"{s}","name":"{s}","version":"1.0.0","subdir":"{s}","file_name":"{s}","size":13,"stamped":true}}
    , .{ l.md_format, l.kind, DIR, l.subdir, FILE_NAME }) });
}

fn verify(ctx: *set_json.Ctx, tmp: *std.testing.TmpDir, l: Layout) !set_json.Member {
    try writeMember(ctx.a, tmp.dir, l);
    return set_json.verifyMember(ctx, tmp.dir, DIR, PLAT);
}

fn refused(l: Layout, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ctx = set_json.Ctx{ .a = arena.allocator() };
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try t.expectError(error.Refused, verify(&ctx, &tmp, l));
    try t.expectEqualStrings(want, ctx.why);
}

test "an ARCHIVE of kind program for the release platform is a member, and release.json lists it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ctx = set_json.Ctx{ .a = arena.allocator() };
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const m = try verify(&ctx, &tmp, .{});
    try t.expectEqualStrings("ARCHIVE", m.artifact_type);
    try t.expectEqualStrings("program", m.kind);
    try t.expectEqualStrings(PLAT, m.platform);
    try t.expectEqualStrings("linux-64", m.subdir);
    const id = set_json.Identity{ .revision = REV, .platform = PLAT, .run_id = "gh-1", .attempt = 1 };
    const json = try set_json.renderReleaseJson(&ctx, id, &.{m});
    const row = "{\"artifact_type\":\"ARCHIVE\",\"build\":\"h01234567_7\",\"dir\":\"komira-tool\",\"kind\":\"program\",\"name\":\"komira-tool\",\"platform\":\"linux-x86_64\",\"sha256\":\"" ++ PKG_SHA ++ "\",\"subdir\":\"linux-64\",\"version\":\"1.0.0\"}";
    try t.expect(std.mem.indexOf(u8, json, "\"members\":[" ++ row ++ "]") != null);
}

test "a CONDA package of kind program is a member" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ctx = set_json.Ctx{ .a = arena.allocator() };
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const m = try verify(&ctx, &tmp, .{ .artifact_type = "CONDA", .md_format = "kci.conda_metadata" });
    try t.expectEqualStrings("CONDA", m.artifact_type);
    try t.expectEqualStrings("program", m.kind);
}

test "an ARCHIVE whose metadata is in the conda format is refused" {
    try refused(.{ .md_format = "kci.conda_metadata" }, "artifact 'komira-tool': metadata.json is format 'kci.conda_metadata', not kci.archive_metadata");
}

test "a CONDA package whose metadata is in the archive format is refused" {
    try refused(.{ .artifact_type = "CONDA" }, "artifact 'komira-tool': metadata.json is format 'kci.archive_metadata', not kci.conda_metadata");
}

test "an ARCHIVE of kind library or metapackage is refused" {
    try refused(.{ .kind = "library" }, "artifact 'komira-tool': metadata.json: kind 'library' is not program (an ARCHIVE member is a program)");
    try refused(.{ .kind = "metapackage" }, "artifact 'komira-tool': metadata.json: kind 'metapackage' is not program (an ARCHIVE member is a program)");
}

test "an ARCHIVE for noarch or another platform is refused" {
    try refused(.{ .platform = "noarch", .subdir = "noarch" }, "artifact 'komira-tool': platform 'noarch' is not the release's 'linux-x86_64' (an ARCHIVE is built per platform)");
    try refused(.{ .platform = "linux-arm64", .subdir = "linux-aarch64" }, "artifact 'komira-tool': platform 'linux-arm64' is not the release's 'linux-x86_64' (an ARCHIVE is built per platform)");
}

test "an ARCHIVE whose subdir is not its platform's conda subdir is refused" {
    try refused(.{ .subdir = "osx-arm64" }, "artifact 'komira-tool': subdir 'osx-arm64' is not platform linux-x86_64's conda subdir 'linux-64'");
}

test "an artifact_type other than CONDA and ARCHIVE is refused, naming both" {
    try refused(.{ .artifact_type = "OCI" }, "artifact 'komira-tool': artifact_type 'OCI': this set has CONDA and ARCHIVE members only");
    try refused(.{ .artifact_type = "archive" }, "artifact 'komira-tool': artifact_type 'archive': this set has CONDA and ARCHIVE members only");
}

test "a CONDA package of an unknown kind is refused, naming the three kinds" {
    try refused(.{ .artifact_type = "CONDA", .md_format = "kci.conda_metadata", .kind = "wheel" }, "artifact 'komira-tool': metadata.json: kind 'wheel' is none of library, metapackage and program");
}
