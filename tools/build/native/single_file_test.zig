//! Unit tests of single_file.zig (run by `:single_file_unit`): the verdict on
//! values, the size ceiling at, under and one byte over the limit, the
//! arguments, the directory listing and the NEEDED entries read from the built
//! shared object of native_elf_test.zig.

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

test "withSize: a size at the limit or under it adds nothing, one byte over adds the line last" {
    const before = [_][]const u8{"libkomira.so: NEEDED libstray.so.1, which is neither glibc nor the Mojo runtime"};
    try expectLines(&before, try sf.withSize(A, &before, "libkomira.so", 1000, 1000));
    try expectLines(&before, try sf.withSize(A, &before, "libkomira.so", 999, 1000));
    try expectLines(&before, try sf.withSize(A, &before, "libkomira.so", 0, 0));
    try expectLines(&.{
        "libkomira.so: NEEDED libstray.so.1, which is neither glibc nor the Mojo runtime",
        "libkomira.so: 1001 bytes, over the limit of 1000",
    }, try sf.withSize(A, &before, "libkomira.so", 1001, 1000));
    try expectLines(&.{"libkomira.so: 1 bytes, over the limit of 0"}, try sf.withSize(A, &.{}, "libkomira.so", 1, 0));
}

test "withSize: no size to judge or no limit leaves the refusals as they are" {
    try expectLines(&.{}, try sf.withSize(A, &.{}, "libkomira.so", null, 10));
    try expectLines(&.{}, try sf.withSize(A, &.{}, "libkomira.so", 10, null));
    try expectLines(&.{}, try sf.withSize(A, &.{}, "libkomira.so", null, null));
}

test "limitFor: none, a number, and the size less a number, which may not pass the size" {
    try t.expectEqual(@as(?u64, null), try sf.limitFor(.none, 500));
    try t.expectEqual(@as(?u64, 30), try sf.limitFor(.{ .max = 30 }, 500));
    try t.expectEqual(@as(?u64, 499), try sf.limitFor(.{ .below_size = 1 }, 500));
    try t.expectEqual(@as(?u64, 500), try sf.limitFor(.{ .below_size = 0 }, 500));
    try t.expectEqual(@as(?u64, 0), try sf.limitFor(.{ .below_size = 500 }, 500));
    try t.expectError(error.OverSize, sf.limitFor(.{ .below_size = 501 }, 500));
}

test "a library one byte over the limit it is given by its own size is refused, at the limit it is not" {
    const size: u64 = 4096;
    const over = (try sf.limitFor(.{ .below_size = 1 }, size)).?;
    try expectLines(&.{"libkomira.so: 4096 bytes, over the limit of 4095"}, try sf.withSize(A, &.{}, "libkomira.so", size, over));
    const at = (try sf.limitFor(.{ .below_size = 0 }, size)).?;
    try expectLines(&.{}, try sf.withSize(A, &.{}, "libkomira.so", size, at));
}

test "fillExpect: {size} and {limit} are the numbers, each when known, and other lines stay as they are" {
    const want = [_][]const u8{ "a: {size} bytes, over the limit of {limit}", "plain", "{size}{size}" };
    try expectLines(&.{ "a: 4096 bytes, over the limit of 4095", "plain", "40964096" }, try sf.fillExpect(A, &want, 4096, 4095));
    try expectLines(&.{ "a: 4096 bytes, over the limit of {limit}", "plain", "40964096" }, try sf.fillExpect(A, &want, 4096, null));
    try expectLines(&.{ "a: {size} bytes, over the limit of 7", "plain", "{size}{size}" }, try sf.fillExpect(A, &want, null, 7));
    try expectLines(&.{}, try sf.fillExpect(A, &.{}, 1, 1));
}

test "the expected size line, filled from the size the fixture has, is the line withSize gives" {
    const size: u64 = 123456;
    const limit = try sf.limitFor(.{ .below_size = 1 }, size);
    const got = try sf.withSize(A, &.{}, "spike_native.so", size, limit);
    const expect = try sf.fillExpect(A, &.{"spike_native.so: {size} bytes, over the limit of {limit}"}, size, limit);
    try t.expect(sf.green(got, expect));
    try t.expect(!sf.green(got, try sf.fillExpect(A, &.{"spike_native.so: {size} bytes, over the limit of {size}"}, size, limit)));
}

test "parseArgs: --max-bytes and --max-bytes-below-size, each alone, and none" {
    const base = [_][]const u8{ "--result", "r", "--dir", "d", "--lib", "l.so" };
    const none = try sf.parseArgs(A, &base);
    try t.expectEqual(@as(sf.Limit, .none), none.limit);
    const max = try sf.parseArgs(A, &(base ++ [_][]const u8{ "--max-bytes", "30000000" }));
    try t.expectEqual(sf.Limit{ .max = 30000000 }, max.limit);
    const below = try sf.parseArgs(A, &(base ++ [_][]const u8{ "--max-bytes-below-size", "1" }));
    try t.expectEqual(sf.Limit{ .below_size = 1 }, below.limit);
    const zero = try sf.parseArgs(A, &(base ++ [_][]const u8{ "--max-bytes", "0" }));
    try t.expectEqual(sf.Limit{ .max = 0 }, zero.limit);
}

test "parseArgs: a limit that is no number, is negative, or is given twice is an error" {
    const base = [_][]const u8{ "--result", "r", "--dir", "d", "--lib", "l.so" };
    try t.expectError(error.BadNumber, sf.parseArgs(A, &(base ++ [_][]const u8{ "--max-bytes", "many" })));
    try t.expectError(error.BadNumber, sf.parseArgs(A, &(base ++ [_][]const u8{ "--max-bytes", "-1" })));
    try t.expectError(error.BadNumber, sf.parseArgs(A, &(base ++ [_][]const u8{ "--max-bytes-below-size", "" })));
    try t.expectError(error.BadNumber, sf.parseArgs(A, &(base ++ [_][]const u8{ "--max-bytes", "1.5" })));
    try t.expectError(error.TwoLimits, sf.parseArgs(A, &(base ++ [_][]const u8{ "--max-bytes", "1", "--max-bytes-below-size", "1" })));
    try t.expectError(error.TwoLimits, sf.parseArgs(A, &(base ++ [_][]const u8{ "--max-bytes", "1", "--max-bytes", "2" })));
    try t.expectError(error.Usage, sf.parseArgs(A, &(base ++ [_][]const u8{"--max-bytes"})));
}

test "libSize: the bytes of the library in the directory, null for one that is not there" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "libkomira.so", .data = "0123456789" });
    try tmp.dir.writeFile(.{ .sub_path = "empty.so", .data = "" });
    const dir = try tmp.dir.realpathAlloc(A, ".");
    try t.expectEqual(@as(?u64, 10), try sf.libSize(A, dir, "libkomira.so"));
    try t.expectEqual(@as(?u64, 0), try sf.libSize(A, dir, "empty.so"));
    try t.expectEqual(@as(?u64, null), try sf.libSize(A, dir, "missing.so"));
}
