//! Unit tests of single_file.zig (run by `:single_file_unit`): the verdict on
//! values, the arguments, the directory listing and the NEEDED entries read
//! from the built shared object of native_elf_test.zig.

const std = @import("std");
const elf = @import("native_elf.zig");
const fx = @import("native_elf_test.zig");
const sf = @import("single_file.zig");

const t = std.testing;
const A = std.heap.page_allocator;

const RUNTIME = [_][]const u8{ "libKGENCompilerRTShared.so", "libAsyncRTRuntimeGlobals.so", "libMSupportGlobals.so" };

fn expectLines(want: []const []const u8, got: []const []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "glibc: the four libraries and any ld-linux loader, nothing else" {
    try t.expect(sf.isGlibc("libc.so.6"));
    try t.expect(sf.isGlibc("libm.so.6"));
    try t.expect(sf.isGlibc("libdl.so.2"));
    try t.expect(sf.isGlibc("libpthread.so.0"));
    try t.expect(sf.isGlibc("ld-linux-x86-64.so.2"));
    try t.expect(sf.isGlibc("ld-linux-aarch64.so.1"));
    try t.expect(!sf.isGlibc("ld-linux-"));
    try t.expect(!sf.isGlibc("librt.so.1"));
    try t.expect(!sf.isGlibc("libc.so"));
    try t.expect(!sf.isGlibc("libstdc++.so.6"));
    try t.expect(!sf.isGlibc("libkomira_libc_native.so.1"));
}

test "judge: the one library NEEDED on glibc and the Mojo runtime is green" {
    const got = try sf.judge(A, "libkomira.so", &.{"libkomira.so"}, &.{
        "libKGENCompilerRTShared.so",
        "libm.so.6",
        "libpthread.so.0",
        "libc.so.6",
        "ld-linux-x86-64.so.2",
    }, "", &RUNTIME);
    try t.expectEqual(@as(usize, 0), got.len);
    try t.expect(sf.green(got, &.{}));
}

test "judge: a native owner NEEDED and staged beside the library is refused twice, file first" {
    const got = try sf.judge(A, "libkomira.so", &.{ "libkomira.so", "lib/libkomira_libc_native.so.1" }, &.{
        "libKGENCompilerRTShared.so",
        "libkomira_libc_native.so.1",
        "libc.so.6",
    }, "", &RUNTIME);
    try expectLines(&.{
        "lib/libkomira_libc_native.so.1: a file other than libkomira.so is in the directory",
        "libkomira.so: NEEDED libkomira_libc_native.so.1, which is neither glibc nor the Mojo runtime",
    }, got);
    try t.expect(!sf.green(got, &.{}));
}

test "judge: each extra file is refused, sorted, whatever the listing order" {
    const got = try sf.judge(A, "libkomira.so", &.{ "z.txt", "libkomira.so", "lib/libMSupportGlobals.so", "a" }, &.{"libc.so.6"}, "", &RUNTIME);
    try expectLines(&.{
        "a: a file other than libkomira.so is in the directory",
        "lib/libMSupportGlobals.so: a file other than libkomira.so is in the directory",
        "z.txt: a file other than libkomira.so is in the directory",
    }, got);
}

test "judge: a NEEDED outside the list is refused in its order, the C++ runtime among them" {
    const got = try sf.judge(A, "libkomira.so", &.{"libkomira.so"}, &.{
        "libstdc++.so.6",
        "libc.so.6",
        "libgcc_s.so.1",
        "librt.so.1",
    }, "", &RUNTIME);
    try expectLines(&.{
        "libkomira.so: NEEDED libstdc++.so.6, which is neither glibc nor the Mojo runtime",
        "libkomira.so: NEEDED libgcc_s.so.1, which is neither glibc nor the Mojo runtime",
        "libkomira.so: NEEDED librt.so.1, which is neither glibc nor the Mojo runtime",
    }, got);
}

test "judge: the Mojo runtime is allowed only when the rule names it" {
    const got = try sf.judge(A, "libkomira.so", &.{"libkomira.so"}, &.{"libKGENCompilerRTShared.so"}, "", &.{});
    try expectLines(&.{"libkomira.so: NEEDED libKGENCompilerRTShared.so, which is neither glibc nor the Mojo runtime"}, got);
}

test "judge: a missing library is refused with why, after the extra files" {
    const got = try sf.judge(A, "libkomira.so", &.{"lib/x.so"}, null, "cannot be read (FileNotFound)", &RUNTIME);
    try expectLines(&.{
        "lib/x.so: a file other than libkomira.so is in the directory",
        "libkomira.so: cannot be read (FileNotFound)",
    }, got);
}

test "judge: an empty directory refuses the missing library alone" {
    const got = try sf.judge(A, "libkomira.so", &.{}, null, "cannot be read (FileNotFound)", &RUNTIME);
    try expectLines(&.{"libkomira.so: cannot be read (FileNotFound)"}, got);
}

test "green: with --expect, only the exact lines in order" {
    const got = [_][]const u8{ "a", "b" };
    try t.expect(sf.green(&got, &.{ "a", "b" }));
    try t.expect(!sf.green(&got, &.{ "b", "a" }));
    try t.expect(!sf.green(&got, &.{"a"}));
    try t.expect(!sf.green(&got, &.{ "a", "b", "c" }));
    try t.expect(!sf.green(&got, &.{ "a", "B" }));
    try t.expect(!sf.green(&got, &.{}));
    try t.expect(!sf.green(&.{}, &.{"a"}));
}

test "parseArgs: every flag, repeated ones kept in order" {
    const a = try sf.parseArgs(A, &.{ "--result", "r", "--dir", "d", "--lib", "l.so", "--runtime", "x", "--runtime", "y", "--expect", "e1", "--expect", "e2" });
    try t.expectEqualStrings("r", a.result);
    try t.expectEqualStrings("d", a.dir);
    try t.expectEqualStrings("l.so", a.lib);
    try expectLines(&.{ "x", "y" }, a.runtime);
    try expectLines(&.{ "e1", "e2" }, a.expect);
}

test "parseArgs: a missing required flag, an unknown flag and a flag with no value are errors" {
    try t.expectError(error.NoResult, sf.parseArgs(A, &.{ "--dir", "d", "--lib", "l" }));
    try t.expectError(error.NoDir, sf.parseArgs(A, &.{ "--result", "r", "--lib", "l" }));
    try t.expectError(error.NoLib, sf.parseArgs(A, &.{ "--result", "r", "--dir", "d" }));
    try t.expectError(error.Usage, sf.parseArgs(A, &.{ "--result", "r", "--dir", "d", "--lib", "l", "--owner", "x" }));
    try t.expectError(error.Usage, sf.parseArgs(A, &.{ "--result", "r", "--dir", "d", "--lib" }));
}

test "listFiles: files and links at any depth, directories walked not listed" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "libkomira.so", .data = "x" });
    try tmp.dir.makePath("lib/deeper");
    try tmp.dir.makePath("empty");
    try tmp.dir.writeFile(.{ .sub_path = "lib/deeper/libkomira_fs_native.so.1", .data = "y" });
    try tmp.dir.symLink("libkomira.so", "lib/link.so", .{});
    const path = try tmp.dir.realpathAlloc(A, ".");
    const got = try A.dupe([]const u8, try sf.listFiles(A, path));
    std.mem.sort([]const u8, got, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
    try expectLines(&.{ "lib/deeper/libkomira_fs_native.so.1", "lib/link.so", "libkomira.so" }, got);
}

test "reader + judge: the NEEDED entries of a built shared object, its non-glibc one refused" {
    const so = try elf.readShared(A, fx.fixture(.{ .runpath = false, .rpath = false }));
    const got = try sf.judge(A, "libkomira_t.so.1", &.{"libkomira_t.so.1"}, so.needed, "", &RUNTIME);
    try expectLines(&.{"libkomira_t.so.1: NEEDED libstray.so.1, which is neither glibc nor the Mojo runtime"}, got);
    const clean = try elf.readShared(A, fx.fixture(.{ .runpath = false, .rpath = false, .stray = false }));
    try t.expectEqual(@as(usize, 0), (try sf.judge(A, "libkomira_t.so.1", &.{"libkomira_t.so.1"}, clean.needed, "", &RUNTIME)).len);
}

test "readNeeded: a missing file, a file that is not ELF, and the NEEDED entries of a built object" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "text.so", .data = "not an object" });
    try tmp.dir.writeFile(.{ .sub_path = "built.so", .data = fx.fixture(.{ .runpath = false, .rpath = false }) });
    const dir = try tmp.dir.realpathAlloc(A, ".");
    var why: []const u8 = "";
    try t.expect((try sf.readNeeded(A, dir, "missing.so", &why)) == null);
    try t.expectEqualStrings("cannot be read (FileNotFound)", why);
    why = "";
    try t.expect((try sf.readNeeded(A, dir, "text.so", &why)) == null);
    try t.expect(std.mem.startsWith(u8, why, "is not an ELF shared library ("));
    why = "";
    const needed = (try sf.readNeeded(A, dir, "built.so", &why)).?;
    try expectLines(&.{ "libpthread.so.0", "libstray.so.1", "libc.so.6" }, needed);
    try t.expectEqualStrings("", why);
}
