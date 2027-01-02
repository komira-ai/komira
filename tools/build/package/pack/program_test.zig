//! program.zig: the program conda package, the program archive and
//! archive-install, on small ELF files made here. Each refusal is asserted by
//! its exact text.

const std = @import("std");
const json = std.json;
const t = std.testing;
const program = @import("program.zig");
const pack_common = @import("common.zig");
const pack_conda = @import("conda.zig");
const pack_conda_lib = @import("conda_lib.zig");
const Alloc = std.mem.Allocator;

// ---- fixtures ------------------------------------------------------------

const ElfSpec = struct {
    needed: []const []const u8 = &.{},
    runpath: ?[]const u8 = null,
    versions: []const []const u8 = &.{},
};

fn pushInt(alloc: Alloc, list: *std.ArrayList(u8), comptime T: type, v: T) !void {
    var b: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &b, v, .little);
    try list.appendSlice(alloc, &b);
}

fn addStr(alloc: Alloc, strtab: *std.ArrayList(u8), text: []const u8) !u32 {
    const at: u32 = @intCast(strtab.items.len);
    try strtab.appendSlice(alloc, text);
    try strtab.append(alloc, 0);
    return at;
}

fn put(comptime T: type, b: []u8, at: usize, v: T) void {
    std.mem.writeInt(T, b[at..][0..@sizeOf(T)], v, .little);
}

/// A minimal ELF64 shared object: a dynamic section (NEEDED, RUNPATH), its
/// string table and, when `versions` is given, a version-needs section.
fn elf(alloc: Alloc, s: ElfSpec) ![]u8 {
    var strtab = std.ArrayList(u8).empty;
    try strtab.append(alloc, 0);
    var needed_at = std.ArrayList(u32).empty;
    for (s.needed) |n| try needed_at.append(alloc, try addStr(alloc, &strtab, n));
    const runpath_at = if (s.runpath) |r| try addStr(alloc, &strtab, r) else 0;
    const libc_at = try addStr(alloc, &strtab, "libc.so.6");
    var version_at = std.ArrayList(u32).empty;
    for (s.versions) |v| try version_at.append(alloc, try addStr(alloc, &strtab, v));

    var dyn = std.ArrayList(u8).empty;
    for (needed_at.items) |at| {
        try pushInt(alloc, &dyn, u64, pack_conda_lib.DT_NEEDED);
        try pushInt(alloc, &dyn, u64, at);
    }
    if (s.runpath != null) {
        try pushInt(alloc, &dyn, u64, pack_conda_lib.DT_RUNPATH);
        try pushInt(alloc, &dyn, u64, runpath_at);
    }
    try pushInt(alloc, &dyn, u64, pack_conda_lib.DT_NULL);
    try pushInt(alloc, &dyn, u64, 0);

    var vn = std.ArrayList(u8).empty;
    if (s.versions.len != 0) {
        try pushInt(alloc, &vn, u16, 1);
        try pushInt(alloc, &vn, u16, @intCast(s.versions.len));
        try pushInt(alloc, &vn, u32, libc_at);
        try pushInt(alloc, &vn, u32, 16);
        try pushInt(alloc, &vn, u32, 0);
        for (version_at.items, 0..) |at, i| {
            try pushInt(alloc, &vn, u32, 0);
            try pushInt(alloc, &vn, u32, 0);
            try pushInt(alloc, &vn, u32, at);
            try pushInt(alloc, &vn, u32, if (i + 1 < version_at.items.len) 16 else 0);
        }
    }

    const dyn_off: u64 = 64;
    const str_off = dyn_off + dyn.items.len;
    const vn_off = str_off + strtab.items.len;
    const sh_off = vn_off + vn.items.len;
    const shnum: u16 = if (s.versions.len != 0) 4 else 3;
    var out = std.ArrayList(u8).empty;
    var eh = [_]u8{0} ** 64;
    @memcpy(eh[0..4], "\x7fELF");
    eh[4] = 2;
    eh[5] = 1;
    put(u64, &eh, 0x28, sh_off);
    put(u16, &eh, 0x3A, 64);
    put(u16, &eh, 0x3C, shnum);
    try out.appendSlice(alloc, &eh);
    try out.appendSlice(alloc, dyn.items);
    try out.appendSlice(alloc, strtab.items);
    try out.appendSlice(alloc, vn.items);
    try out.appendNTimes(alloc, 0, 64);
    const Section = struct { kind: u32, off: u64, size: u64 };
    const sections = [_]Section{
        .{ .kind = pack_conda_lib.SHT_DYNAMIC, .off = dyn_off, .size = dyn.items.len },
        .{ .kind = 3, .off = str_off, .size = strtab.items.len },
        .{ .kind = 0x6ffffffe, .off = vn_off, .size = vn.items.len },
    };
    for (sections[0 .. shnum - 1]) |sec| {
        var sh = [_]u8{0} ** 64;
        put(u32, &sh, 4, sec.kind);
        put(u64, &sh, 0x18, sec.off);
        put(u64, &sh, 0x20, sec.size);
        put(u32, &sh, 0x28, 2);
        try out.appendSlice(alloc, &sh);
    }
    return out.toOwnedSlice(alloc);
}

/// The byte offset of section header `i` of `b`.
fn sectionAt(b: []const u8, i: usize) usize {
    return @as(usize, @intCast(std.mem.readInt(u64, b[0x28..0x30], .little))) + i * 64;
}

const runpath = "$ORIGIN/lib:$ORIGIN/../lib/komira-sql";

fn exeBytes(alloc: Alloc) ![]u8 {
    return elf(alloc, .{
        .needed = &.{ "libc.so.6", "libstdc++.so.6" },
        .runpath = runpath,
        .versions = &.{ "GLIBC_2.2.5", "GCC_3.0", "GLIBC_PRIVATE", "GLIBC_2.34", "GLIBC_2.17", "GLIBC_1.2.3.4" },
    });
}

fn kgenBytes(alloc: Alloc) ![]u8 {
    return elf(alloc, .{ .needed = &.{"libc.so.6"} });
}

fn stdcxxBytes(alloc: Alloc) ![]u8 {
    return elf(alloc, .{ .needed = &.{ "libc.so.6", "libm.so.6" } });
}

fn komiraBytes(alloc: Alloc) ![]u8 {
    return elf(alloc, .{ .needed = &.{ "libKGENCompilerRTShared.so", "libc.so.6" }, .versions = &.{"GLIBC_2.17"} });
}

const readme_path = "share/doc/komira-sql/README.md";

fn goodSpec(alloc: Alloc) !program.Spec {
    const files = try alloc.dupe(program.File, &.{
        .{ .name = "libKGENCompilerRTShared.so", .data = try kgenBytes(alloc), .runtime = true },
        .{ .name = "libkomira.so", .data = try komiraBytes(alloc) },
        .{ .name = "libstdc++.so.6", .data = try stdcxxBytes(alloc), .runtime = true },
        .{ .name = "notes.txt", .data = "not an ELF file" },
    });
    return .{
        .name = "komira-sql",
        .exe = try exeBytes(alloc),
        .files = files,
        .docs = try alloc.dupe(pack_conda.DocFile, &.{.{ .path = readme_path, .data = "readme" }}),
        .glibc_floor = "2.34",
    };
}

fn withFile(alloc: Alloc, s: program.Spec, name: []const u8, data: []const u8) !program.Spec {
    var out = s;
    const files = try alloc.dupe(program.File, s.files);
    for (files) |*f| {
        if (std.mem.eql(u8, f.name, name)) f.data = data;
    }
    out.files = files;
    return out;
}

fn addedFile(alloc: Alloc, s: program.Spec, name: []const u8, data: []const u8) !program.Spec {
    var out = s;
    const files = try alloc.alloc(program.File, s.files.len + 1);
    @memcpy(files[0..s.files.len], s.files);
    files[s.files.len] = .{ .name = name, .data = data };
    out.files = files;
    return out;
}

fn expectRefused(want: []const u8, r: anytype) !void {
    try t.expectError(error.Refused, r);
    try t.expectEqualStrings(want, pack_conda_lib.why);
}

// ---- the checks ----------------------------------------------------------

test "program names: lowercase letters, digits and dashes, starting with a letter" {
    try t.expect(program.validProgram("komira-sql"));
    try t.expect(program.validProgram("a1"));
    try t.expect(!program.validProgram(""));
    try t.expect(!program.validProgram("1a"));
    try t.expect(!program.validProgram("Komira"));
    try t.expect(!program.validProgram("komira_sql"));
    try t.expect(!program.validProgram("komira.sql"));
}

test "a program whose run path, NEEDED files and glibc versions are in order gives its __glibc requirement" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    try t.expectEqualStrings("__glibc >=2.34", try program.check(alloc, try goodSpec(alloc)));
}

test "a program name outside [a-z][a-z0-9-]*, an empty executable and a bad floor are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const good = try goodSpec(alloc);
    var s = good;
    s.name = "Komira";
    try expectRefused("program name `Komira` is not lowercase letters, digits and -, starting with a letter", program.check(alloc, s));
    s = good;
    s.exe = "";
    try expectRefused("bin/komira-sql: the executable is empty", program.check(alloc, s));
    s = good;
    s.glibc_floor = "2";
    try expectRefused("glibc floor `2` is not <major>.<minor>", program.check(alloc, s));
}

test "a file name given twice, or that is not a plain name, is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const good = try goodSpec(alloc);
    try expectRefused("lib/komira-sql/libkomira.so given twice", program.check(alloc, try addedFile(alloc, good, "libkomira.so", "x")));
    try expectRefused("lib/komira-sql/.hidden: not a plain file name (letters, digits and _.-+, not starting with a dot)", program.check(alloc, try addedFile(alloc, good, ".hidden", "x")));
    try expectRefused("lib/komira-sql/a/b: not a plain file name (letters, digits and _.-+, not starting with a dot)", program.check(alloc, try addedFile(alloc, good, "a/b", "x")));
    try expectRefused("lib/komira-sql/: not a plain file name (letters, digits and _.-+, not starting with a dot)", program.check(alloc, try addedFile(alloc, good, "", "x")));
}

test "an executable without the run path entry for its lib directory is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var s = try goodSpec(alloc);
    const want = "bin/komira-sql: DT_RUNPATH has no entry $ORIGIN/../lib/komira-sql; the program would not find lib/komira-sql/ from bin/";
    s.exe = try elf(alloc, .{ .needed = &.{"libc.so.6"}, .runpath = "$ORIGIN/lib" });
    try expectRefused(want, program.check(alloc, s));
    s.exe = try elf(alloc, .{ .needed = &.{"libc.so.6"}, .runpath = "$ORIGIN/../lib/komira-sql-other" });
    try expectRefused(want, program.check(alloc, s));
    s.exe = try elf(alloc, .{ .needed = &.{"libc.so.6"} });
    try expectRefused(want, program.check(alloc, s));
    s.exe = try elf(alloc, .{ .runpath = "$ORIGIN/../lib/komira-sql" });
    try t.expectEqualStrings("__glibc >=2.34", try program.check(alloc, s));
}

test "an executable that is not an ELF file is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var s = try goodSpec(alloc);
    s.exe = "#!/bin/sh\n";
    try expectRefused("bin/komira-sql: not a 64-bit little-endian ELF file", program.check(alloc, s));
}

test "a NEEDED file that is neither packed nor the C library's is refused, in the executable and in a library" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const good = try goodSpec(alloc);
    var s = good;
    s.exe = try elf(alloc, .{ .needed = &.{ "libc.so.6", "libz.so.1" }, .runpath = runpath });
    try expectRefused("bin/komira-sql: NEEDED libz.so.1 is neither a file packed in lib/komira-sql/ nor one of the C library's", program.check(alloc, s));
    s = try withFile(alloc, good, "libkomira.so", try elf(alloc, .{ .needed = &.{ "libKGENCompilerRTShared.so", "libssl.so.3" } }));
    try expectRefused("lib/komira-sql/libkomira.so: NEEDED libssl.so.3 is neither a file packed in lib/komira-sql/ nor one of the C library's", program.check(alloc, s));
    // Every C library file is accepted without being packed.
    var names: [program.c_libraries.len][]const u8 = undefined;
    for (program.c_libraries, 0..) |c, i| names[i] = c;
    s = good;
    s.exe = try elf(alloc, .{ .needed = &names, .runpath = runpath });
    _ = try program.check(alloc, s);
}

test "a packed file that starts like an ELF file and is not one is refused by name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const s = try addedFile(alloc, try goodSpec(alloc), "libbad.so", "\x7fELF but nothing else");
    try expectRefused("lib/komira-sql/libbad.so: not a 64-bit little-endian ELF file", program.check(alloc, s));
}

/// `b` with byte `at` set to `v`.
fn flipped(alloc: Alloc, b: []const u8, at: usize, v: u8) ![]u8 {
    const out = try alloc.dupe(u8, b);
    out[at] = v;
    return out;
}

test "a 32-bit or big-endian ELF file is refused, as the executable, as a library and by the version reader" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const good = try goodSpec(alloc);
    const want = "not a 64-bit little-endian ELF file";
    // e_ident[4] (EI_CLASS) 1 is ELFCLASS32; e_ident[5] (EI_DATA) 2 is ELFDATA2MSB.
    for ([_][2]u8{ .{ 4, 1 }, .{ 5, 2 } }) |flip| {
        var s = good;
        s.exe = try flipped(alloc, good.exe, flip[0], flip[1]);
        try expectRefused("bin/komira-sql: " ++ want, program.check(alloc, s));
        const lib = try flipped(alloc, try komiraBytes(alloc), flip[0], flip[1]);
        try expectRefused("lib/komira-sql/libkomira.so: " ++ want, program.check(alloc, try withFile(alloc, good, "libkomira.so", lib)));
        try expectRefused(want, program.versionNeeds(alloc, lib));
    }
    // Shorter than e_ident's class and byte-order bytes.
    try expectRefused(want, program.versionNeeds(alloc, "\x7fELF\x02"));
}

test "a glibc floor or a needed glibc version with a part above the largest u32 is refused by name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const good = try goodSpec(alloc);
    var s = good;
    s.glibc_floor = "2.99999999999";
    try expectRefused("glibc floor `2.99999999999`: 99999999999 is above 4294967295, the largest version part", program.check(alloc, s));
    s.glibc_floor = "4294967296.0";
    try expectRefused("glibc floor `4294967296.0`: 4294967296 is above 4294967295, the largest version part", program.check(alloc, s));
    // The largest u32 itself is a version part.
    s.glibc_floor = "4294967295.0";
    try t.expectEqualStrings("__glibc >=4294967295.0", try program.check(alloc, s));
    s = good;
    s.exe = try elf(alloc, .{ .needed = &.{"libc.so.6"}, .runpath = runpath, .versions = &.{ "GLIBC_2.17", "GLIBC_2.4294967296" } });
    try expectRefused("bin/komira-sql: needs GLIBC_2.4294967296, whose part 4294967296 is above 4294967295, the largest version part", program.check(alloc, s));
    const rt = try elf(alloc, .{ .needed = &.{"libc.so.6"}, .versions = &.{"GLIBC_99999999999.1"} });
    try expectRefused("lib/komira-sql/libstdc++.so.6: needs GLIBC_99999999999.1, whose part 99999999999 is above 4294967295, the largest version part", program.check(alloc, try withFile(alloc, good, "libstdc++.so.6", rt)));
}

test "a section table, dynamic section or version needs past the largest 64-bit offset is refused, not overflowed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const good = try goodSpec(alloc);
    const max = std.math.maxInt(u64);
    // e_shoff three bytes below the top: the first section header's fields
    // are past it.
    var b = try alloc.dupe(u8, good.exe);
    put(u64, b, 0x28, max - 2);
    const shoff_want = "ELF: section header at 18446744073709551613 + 64 is past 18446744073709551615, the largest 64-bit offset";
    try expectRefused(shoff_want, program.versionNeeds(alloc, b));
    var s = good;
    s.exe = b;
    try expectRefused("bin/komira-sql: " ++ shoff_want, program.check(alloc, s));
    // The version needs section starting one byte below the top.
    const base = try elf(alloc, .{ .needed = &.{"libc.so.6"}, .versions = &.{"GLIBC_2.17"} });
    b = try alloc.dupe(u8, base);
    put(u64, b, sectionAt(b, 3) + 0x18, max - 1);
    try expectRefused("ELF: version need at 18446744073709551614 + 16 is past 18446744073709551615, the largest 64-bit offset", program.versionNeeds(alloc, b));
    // The dynamic section starting three bytes below the top.
    b = try alloc.dupe(u8, good.exe);
    put(u64, b, sectionAt(b, 1) + 0x18, max - 2);
    s.exe = b;
    try expectRefused("bin/komira-sql: ELF: dynamic entry at 18446744073709551613 + 16 is past 18446744073709551615, the largest 64-bit offset", program.check(alloc, s));
}

test "a glibc symbol version above the floor is refused, in the executable and in a library of komira's own" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const good = try goodSpec(alloc);
    var s = good;
    s.exe = try elf(alloc, .{ .needed = &.{"libc.so.6"}, .runpath = runpath, .versions = &.{ "GLIBC_2.2.5", "GLIBC_2.38" } });
    try expectRefused("bin/komira-sql: needs GLIBC_2.38, above the glibc floor 2.34", program.check(alloc, s));
    s = try withFile(alloc, good, "libkomira.so", try elf(alloc, .{ .needed = &.{"libc.so.6"}, .versions = &.{ "GLIBC_2.34", "GLIBC_2.35.1" } }));
    try expectRefused("lib/komira-sql/libkomira.so: needs GLIBC_2.35.1, above the glibc floor 2.34", program.check(alloc, s));
    // A floor above every version the files need is accepted, and is the
    // requirement.
    s = good;
    s.glibc_floor = "2.35";
    try t.expectEqualStrings("__glibc >=2.35", try program.check(alloc, s));
}

test "a runtime library needing a later glibc raises the requirement to that version, and one below the floor leaves the floor" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const good = try goodSpec(alloc);
    try t.expectEqualStrings("__glibc >=2.34", try program.check(alloc, good));
    var s = try withFile(alloc, good, "libKGENCompilerRTShared.so", try elf(alloc, .{ .needed = &.{"libc.so.6"}, .versions = &.{ "GLIBC_2.2.5", "GLIBC_2.35" } }));
    try t.expectEqualStrings("__glibc >=2.35", try program.check(alloc, s));
    // The highest of two runtime libraries, each above the floor.
    s = try withFile(alloc, s, "libstdc++.so.6", try elf(alloc, .{ .needed = &.{"libc.so.6"}, .versions = &.{"GLIBC_2.38"} }));
    try t.expectEqualStrings("__glibc >=2.38", try program.check(alloc, s));
    s = try withFile(alloc, good, "libKGENCompilerRTShared.so", try elf(alloc, .{ .needed = &.{"libc.so.6"}, .versions = &.{"GLIBC_2.17"} }));
    try t.expectEqualStrings("__glibc >=2.34", try program.check(alloc, s));
    // A library of komira's own is still held to the floor beside them.
    s = try withFile(alloc, s, "libkomira.so", try elf(alloc, .{ .needed = &.{"libc.so.6"}, .versions = &.{"GLIBC_2.35"} }));
    try expectRefused("lib/komira-sql/libkomira.so: needs GLIBC_2.35, above the glibc floor 2.34", program.check(alloc, s));
}

test "version needs: names read back, and a table pointing outside the file refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const names = try program.versionNeeds(alloc, try exeBytes(alloc));
    try t.expectEqual(@as(usize, 6), names.len);
    try t.expectEqualStrings("GLIBC_2.2.5", names[0]);
    try t.expectEqualStrings("GLIBC_1.2.3.4", names[5]);
    try t.expectEqual(@as(usize, 0), (try program.versionNeeds(alloc, try kgenBytes(alloc))).len);

    const vn = 3;
    const base = try elf(alloc, .{ .needed = &.{"libc.so.6"}, .versions = &.{"GLIBC_2.17"} });
    var b = try alloc.dupe(u8, base);
    put(u32, b, sectionAt(b, vn) + 0x28, 9);
    try expectRefused("ELF: the version needs link no section", program.versionNeeds(alloc, b));
    b = try alloc.dupe(u8, base);
    put(u64, b, sectionAt(b, 2) + 0x20, 1 << 40);
    try expectRefused("ELF: the version string table points past the end of the file", program.versionNeeds(alloc, b));
    // The name of the first version entry points outside the table.
    b = try alloc.dupe(u8, base);
    const entry: usize = @intCast(std.mem.readInt(u64, b[sectionAt(b, vn) + 0x18 ..][0..8], .little));
    put(u32, b, entry + 16 + 8, 1 << 20);
    try expectRefused("ELF: a version name points outside the string table", program.versionNeeds(alloc, b));
    // The string table ends before the last name's NUL.
    b = try alloc.dupe(u8, base);
    const strsize = sectionAt(b, 2) + 0x20;
    put(u64, b, strsize, std.mem.readInt(u64, b[strsize..][0..8], .little) - 1);
    try expectRefused("ELF: a version name has no terminating NUL", program.versionNeeds(alloc, b));
    // A section table cut off.
    try expectRefused("ELF: a header or table points past the end of the file", program.versionNeeds(alloc, base[0..40]));
}

test "the PAX path of an extended header is found among its records" {
    try t.expectEqualStrings("a/b", program.paxPath("20 mtime=1800000000\n12 path=a/b\n").?);
    try t.expectEqual(@as(?[]const u8, null), program.paxPath("13 mtime=1.5\n"));
    try t.expectEqual(@as(?[]const u8, null), program.paxPath("nospace"));
    try t.expectEqual(@as(?[]const u8, null), program.paxPath("x path=a\n"));
    try t.expectEqual(@as(?[]const u8, null), program.paxPath("0 path=a\n"));
    try t.expectEqual(@as(?[]const u8, null), program.paxPath("99 path=a\n"));
    // A length that ends before its own space and newline, or past the largest usize.
    try t.expectEqual(@as(?[]const u8, null), program.paxPath("1 x\n"));
    try t.expectEqual(@as(?[]const u8, null), program.paxPath("2 x\n"));
    try t.expectEqual(@as(?[]const u8, null), program.paxPath("9 mtime=\n18446744073709551615 path=a\n"));
}

// ---- the runtime directory -----------------------------------------------

fn tmpPath(alloc: Alloc, tmp: *std.testing.TmpDir, sub: []const u8) ![]u8 {
    const root = try tmp.dir.realpathAlloc(alloc, ".");
    return std.fmt.allocPrint(alloc, "{s}/{s}", .{ root, sub });
}

test "a runtime directory is read as its regular files, sorted by name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("rt");
    try tmp.dir.writeFile(.{ .sub_path = "rt/zlib.so", .data = "z" });
    try tmp.dir.writeFile(.{ .sub_path = "rt/alib.so", .data = "a" });
    const files = try program.readRuntimeDir(alloc, try tmpPath(alloc, &tmp, "rt"));
    try t.expectEqual(@as(usize, 2), files.len);
    try t.expectEqualStrings("alib.so", files[0].name);
    try t.expectEqualStrings("a", files[0].data);
    try t.expectEqualStrings("zlib.so", files[1].name);
}

test "a runtime directory holding a directory or a link, or missing, is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("dirs/sub");
    try tmp.dir.makePath("links");
    try tmp.dir.writeFile(.{ .sub_path = "links/real", .data = "x" });
    try tmp.dir.symLink("real", "links/alias", .{});
    const dirs = try tmpPath(alloc, &tmp, "dirs");
    const links = try tmpPath(alloc, &tmp, "links");
    const missing = try tmpPath(alloc, &tmp, "missing");
    try expectRefused(try std.fmt.allocPrint(alloc, "runtime directory {s}: `sub` is not a regular file (directory)", .{dirs}), program.readRuntimeDir(alloc, dirs));
    try expectRefused(try std.fmt.allocPrint(alloc, "runtime directory {s}: `alias` is not a regular file (sym_link)", .{links}), program.readRuntimeDir(alloc, links));
    try expectRefused(try std.fmt.allocPrint(alloc, "cannot open runtime directory {s}: FileNotFound", .{missing}), program.readRuntimeDir(alloc, missing));
}

// ---- the commands --------------------------------------------------------

const commit = "0123456789abcdef0123456789abcdef01234567";
const long_doc = "long-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx";

/// The inputs of the commands as files in a scratch directory.
fn writeInputs(alloc: Alloc, tmp: *std.testing.TmpDir) !void {
    try tmp.dir.makePath("runtime");
    try tmp.dir.writeFile(.{ .sub_path = "exe", .data = try exeBytes(alloc) });
    try tmp.dir.writeFile(.{ .sub_path = "runtime/libKGENCompilerRTShared.so", .data = try kgenBytes(alloc) });
    try tmp.dir.writeFile(.{ .sub_path = "runtime/libstdc++.so.6", .data = try stdcxxBytes(alloc) });
    try tmp.dir.writeFile(.{ .sub_path = "libkomira.so", .data = try komiraBytes(alloc) });
    try tmp.dir.writeFile(.{ .sub_path = "README.md", .data = "readme text" });
    try tmp.dir.writeFile(.{ .sub_path = "LICENSE", .data = "licence text" });
}

fn argsOf(alloc: Alloc, words: []const []const u8) !pack_common.Args {
    const argv = try alloc.alloc([:0]u8, words.len);
    for (words, argv) |w, *slot| slot.* = try alloc.dupeZ(u8, w);
    return pack_common.parseArgs(alloc, argv);
}

const Flags = struct {
    root: []const u8,
    stamp: []const u8 = "7",
    with_commit: bool = true,
};

fn condaWords(alloc: Alloc, f: Flags, out: []const u8) ![]const []const u8 {
    var w = std.ArrayList([]const u8).empty;
    try w.appendSlice(alloc, &.{ "komira_pack", "program-conda", "--name", "komira_sql" });
    try w.appendSlice(alloc, &.{ "--program", try std.fmt.allocPrint(alloc, "komira-sql={s}/exe", .{f.root}) });
    try w.appendSlice(alloc, &.{ "--runtime-dir", try std.fmt.allocPrint(alloc, "{s}/runtime", .{f.root}) });
    try w.appendSlice(alloc, &.{ "--lib", try std.fmt.allocPrint(alloc, "libkomira.so={s}/libkomira.so", .{f.root}) });
    try w.appendSlice(alloc, &.{ "--stamp", f.stamp, "--timestamp-ms", "1800000000000" });
    if (f.with_commit) try w.appendSlice(alloc, &.{ "--commit", commit });
    try w.appendSlice(alloc, &.{ "--subdir", "linux-64", "--mojo-pin", "26.1.0", "--glibc-floor", "2.34" });
    try w.appendSlice(alloc, &.{ "--license", "Apache-2.0", "--summary", "The SQL shell", "--home", "https://example.org/komira" });
    try w.appendSlice(alloc, &.{ "--extra-file", try std.fmt.allocPrint(alloc, "info/licenses/LICENSE={s}/LICENSE", .{f.root}) });
    try w.appendSlice(alloc, &.{ "--label", "main" });
    try w.appendSlice(alloc, &.{ "--doc-file", try std.fmt.allocPrint(alloc, "README.md={s}/README.md", .{f.root}) });
    try w.appendSlice(alloc, &.{ "--out-dir", out });
    return w.toOwnedSlice(alloc);
}

fn archiveWords(alloc: Alloc, f: Flags, out: []const u8) ![]const []const u8 {
    var w = std.ArrayList([]const u8).empty;
    try w.appendSlice(alloc, &.{ "komira_pack", "program-archive" });
    try w.appendSlice(alloc, &.{ "--program", try std.fmt.allocPrint(alloc, "komira-sql={s}/exe", .{f.root}) });
    try w.appendSlice(alloc, &.{ "--runtime-dir", try std.fmt.allocPrint(alloc, "{s}/runtime", .{f.root}) });
    try w.appendSlice(alloc, &.{ "--lib", try std.fmt.allocPrint(alloc, "libkomira.so={s}/libkomira.so", .{f.root}) });
    try w.appendSlice(alloc, &.{ "--stamp", f.stamp, "--timestamp-ms", "1800000000000" });
    if (f.with_commit) try w.appendSlice(alloc, &.{ "--commit", commit });
    try w.appendSlice(alloc, &.{ "--mojo-pin", "26.1.0", "--platform", "linux-x86_64", "--glibc-floor", "2.34", "--label", "main" });
    try w.appendSlice(alloc, &.{ "--license-file", try std.fmt.allocPrint(alloc, "{s}/LICENSE", .{f.root}) });
    try w.appendSlice(alloc, &.{ "--doc-file", try std.fmt.allocPrint(alloc, "README.md={s}/README.md", .{f.root}) });
    try w.appendSlice(alloc, &.{ "--doc-file", try std.fmt.allocPrint(alloc, "{s}={s}/README.md", .{ long_doc, f.root }) });
    try w.appendSlice(alloc, &.{ "--out-dir", out });
    return w.toOwnedSlice(alloc);
}

fn listDir(alloc: Alloc, dir: std.fs.Dir) ![]const []const u8 {
    var names = std.ArrayList([]const u8).empty;
    var it = dir.iterate();
    while (try it.next()) |e| try names.append(alloc, try alloc.dupe(u8, e.name));
    const out = try names.toOwnedSlice(alloc);
    std.mem.sort([]const u8, out, {}, pack_common.lessStr);
    return out;
}

fn parse(alloc: Alloc, bytes: []const u8) !json.Value {
    return json.parseFromSliceLeaky(json.Value, alloc, bytes, .{});
}

fn strings(alloc: Alloc, v: json.Value) ![]const []const u8 {
    var list = std.ArrayList([]const u8).empty;
    for (v.array.items) |s| try list.append(alloc, s.string);
    return list.toOwnedSlice(alloc);
}

fn expectStrings(want: []const []const u8, got: []const []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

/// The `path` of every row of `rows`, and the row with `path == which`.
fn rowPaths(alloc: Alloc, rows: json.Value, key: []const u8) ![]const []const u8 {
    var list = std.ArrayList([]const u8).empty;
    for (rows.array.items) |r| try list.append(alloc, r.object.get(key).?.string);
    return list.toOwnedSlice(alloc);
}

fn sha(alloc: Alloc, data: []const u8) ![]const u8 {
    return alloc.dupe(u8, &pack_common.sha256Hex(data));
}

test "program-conda writes the program, its libraries and its documents, requiring the platform guard and glibc only" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try writeInputs(alloc, &tmp);
    const root = try tmpPath(alloc, &tmp, "");
    const f = Flags{ .root = root[0 .. root.len - 1] };
    try program.cmdProgramConda(alloc, try argsOf(alloc, try condaWords(alloc, f, try tmpPath(alloc, &tmp, "out"))));

    var out = try tmp.dir.openDir("out", .{ .iterate = true });
    defer out.close();
    const stem = "komira_sql-26.1.0-h01234567_7";
    try expectStrings(&.{ "komira_sql-26.1.0-h01234567_7.conda", "manifest.json", "metadata.json" }, try listDir(alloc, out));
    const conda = try out.readFileAlloc(alloc, stem ++ ".conda", 1 << 26);

    const want_manifest = try std.fmt.allocPrint(alloc, "{{\"format\":\"kci.artifact_manifest\",\"schema_version\":1,\"artifact_type\":\"CONDA\",\"name\":\"komira_sql\",\"version\":\"26.1.0\",\"platform\":\"linux-x86_64\",\"subdir\":\"linux-64\",\"file\":\"{s}.conda\",\"sha256\":\"{s}\",\"metadata\":\"metadata.json\"}}\n", .{ stem, try sha(alloc, conda) });
    try t.expectEqualStrings(want_manifest, try out.readFileAlloc(alloc, "manifest.json", 1 << 20));

    const members = try pack_conda.readZip(alloc, conda, "package");
    try t.expectEqual(@as(usize, 3), members.len);
    try t.expectEqualStrings("metadata.json", members[0].name);
    try t.expectEqualStrings("pkg-" ++ stem ++ ".tar.zst", members[1].name);
    try t.expectEqualStrings("info-" ++ stem ++ ".tar.zst", members[2].name);
    const pkg = try pack_conda.readTar(alloc, pack_conda.zstdDecode(alloc, members[1].data, "pkg"), "pkg");
    const want_pkg = [_]struct { []const u8, u32 }{
        .{ "bin/komira-sql", 0o755 },
        .{ "lib/komira-sql/libKGENCompilerRTShared.so", 0o755 },
        .{ "lib/komira-sql/libkomira.so", 0o755 },
        .{ "lib/komira-sql/libstdc++.so.6", 0o755 },
        .{ "share/doc/komira_sql/README.md", 0o644 },
    };
    try t.expectEqual(want_pkg.len, pkg.len);
    for (want_pkg, pkg) |w, g| {
        try t.expectEqualStrings(w[0], g.name);
        try t.expectEqual(w[1], g.mode);
    }
    try t.expectEqualSlices(u8, try exeBytes(alloc), pkg[0].data);
    try t.expectEqualStrings("readme text", pkg[4].data);

    const info = try pack_conda.readTar(alloc, pack_conda.zstdDecode(alloc, members[2].data, "info"), "info");
    const index = try parse(alloc, pack_conda.findTar(info, "info/index.json").?.data);
    try expectStrings(&.{ "__linux", "__glibc >=2.34" }, try strings(alloc, index.object.get("depends").?));
    try t.expectEqualStrings("x86_64", index.object.get("arch").?.string);
    try t.expectEqualStrings("linux", index.object.get("platform").?.string);
    try t.expectEqualStrings("komira_sql", index.object.get("name").?.string);
    try t.expectEqualStrings("26.1.0", index.object.get("version").?.string);
    try t.expectEqualStrings("h01234567_7", index.object.get("build").?.string);
    try t.expectEqualStrings("Apache-2.0", index.object.get("license").?.string);
    const paths = try parse(alloc, pack_conda.findTar(info, "info/paths.json").?.data);
    try expectStrings(&.{ "bin/komira-sql", "lib/komira-sql/libKGENCompilerRTShared.so", "lib/komira-sql/libkomira.so", "lib/komira-sql/libstdc++.so.6", "share/doc/komira_sql/README.md" }, try rowPaths(alloc, paths.object.get("paths").?, "_path"));
    try t.expectEqualStrings("licence text", pack_conda.findTar(info, "info/licenses/LICENSE").?.data);
    try t.expect(pack_conda.findTar(info, "info/about.json") != null);

    const meta = try parse(alloc, try out.readFileAlloc(alloc, "metadata.json", 1 << 20));
    const m = meta.object;
    try t.expectEqualStrings("kci.conda_metadata", m.get("format").?.string);
    try t.expectEqual(@as(i64, 1), m.get("schema_version").?.integer);
    try t.expectEqualStrings("program", m.get("kind").?.string);
    try t.expectEqualStrings("bin/komira-sql", m.get("program").?.string);
    try t.expectEqualStrings("main", m.get("label").?.string);
    try t.expectEqualStrings("26.1.0", m.get("mojo_pin").?.string);
    try t.expectEqualStrings(commit, m.get("source_commit").?.string);
    try t.expect(m.get("stamped").?.bool);
    try t.expectEqual(@as(i64, 1800000000000), m.get("timestamp_ms").?.integer);
    try t.expectEqual(@as(i64, 7), m.get("build_number").?.integer);
    try t.expectEqual(@as(i64, @intCast(conda.len)), m.get("size").?.integer);
    try t.expectEqualStrings(stem ++ ".conda", m.get("file_name").?.string);
    try expectStrings(&.{ "__linux", "__glibc >=2.34" }, try strings(alloc, m.get("depends").?));
    const program_files = m.get("program_files").?;
    try expectStrings(&.{ "bin/komira-sql", "lib/komira-sql/libKGENCompilerRTShared.so", "lib/komira-sql/libkomira.so", "lib/komira-sql/libstdc++.so.6" }, try rowPaths(alloc, program_files, "path"));
    try t.expectEqualStrings(try sha(alloc, try exeBytes(alloc)), program_files.array.items[0].object.get("sha256").?.string);
    try t.expectEqualStrings(try sha(alloc, try komiraBytes(alloc)), program_files.array.items[2].object.get("sha256").?.string);
    const docs = m.get("doc_files").?;
    try expectStrings(&.{"share/doc/komira_sql/README.md"}, try rowPaths(alloc, docs, "path"));
    try t.expectEqualStrings(try sha(alloc, "readme text"), docs.array.items[0].object.get("sha256").?.string);

    // The same inputs give the same bytes.
    try program.cmdProgramConda(alloc, try argsOf(alloc, try condaWords(alloc, f, try tmpPath(alloc, &tmp, "again"))));
    try t.expectEqualSlices(u8, conda, try tmp.dir.readFileAlloc(alloc, "again/" ++ stem ++ ".conda", 1 << 26));
}

test "an unstamped program package has build h00000000_0 and stamped false" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try writeInputs(alloc, &tmp);
    const root = try tmpPath(alloc, &tmp, "");
    const f = Flags{ .root = root[0 .. root.len - 1], .stamp = "0", .with_commit = false };
    try program.cmdProgramConda(alloc, try argsOf(alloc, try condaWords(alloc, f, try tmpPath(alloc, &tmp, "out"))));
    const meta = try parse(alloc, try tmp.dir.readFileAlloc(alloc, "out/metadata.json", 1 << 20));
    try t.expectEqualStrings("h00000000_0", meta.object.get("build").?.string);
    try t.expect(!meta.object.get("stamped").?.bool);
    try t.expectEqualStrings("", meta.object.get("source_commit").?.string);
    try t.expectEqualStrings("komira_sql-26.1.0-h00000000_0.conda", meta.object.get("file_name").?.string);
}

const Wanted = struct { path: []const u8, mode: u32 };

test "program-archive writes the tarball, its manifest and its metadata, and archive-install unpacks them" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try writeInputs(alloc, &tmp);
    const root = try tmpPath(alloc, &tmp, "");
    const f = Flags{ .root = root[0 .. root.len - 1] };
    try program.cmdProgramArchive(alloc, try argsOf(alloc, try archiveWords(alloc, f, try tmpPath(alloc, &tmp, "out"))));

    var out = try tmp.dir.openDir("out", .{ .iterate = true });
    defer out.close();
    const file_name = "komira-sql-26.1.0-h01234567_7-linux-x86_64.tar.gz";
    try expectStrings(&.{ file_name, "manifest.json", "metadata.json" }, try listDir(alloc, out));
    const gz = try out.readFileAlloc(alloc, file_name, 1 << 26);

    const want_manifest = try std.fmt.allocPrint(alloc, "{{\"format\":\"kci.artifact_manifest\",\"schema_version\":1,\"artifact_type\":\"ARCHIVE\",\"name\":\"komira-sql\",\"version\":\"26.1.0\",\"platform\":\"linux-x86_64\",\"subdir\":\"linux-64\",\"file\":\"{s}\",\"sha256\":\"{s}\",\"metadata\":\"metadata.json\"}}\n", .{ file_name, try sha(alloc, gz) });
    try t.expectEqualStrings(want_manifest, try out.readFileAlloc(alloc, "manifest.json", 1 << 20));

    const members = try program.readMembers(alloc, try program.gunzip(alloc, gz, file_name, std.math.maxInt(u64)));
    const long_path = "komira-sql/share/doc/komira-sql/" ++ long_doc;
    try t.expect(long_path.len > 100);
    const wanted = [_]Wanted{
        .{ .path = "komira-sql/", .mode = 0o755 },
        .{ .path = "komira-sql/bin/", .mode = 0o755 },
        .{ .path = "komira-sql/bin/komira-sql", .mode = 0o755 },
        .{ .path = "komira-sql/lib/", .mode = 0o755 },
        .{ .path = "komira-sql/lib/komira-sql/", .mode = 0o755 },
        .{ .path = "komira-sql/lib/komira-sql/libKGENCompilerRTShared.so", .mode = 0o755 },
        .{ .path = "komira-sql/lib/komira-sql/libkomira.so", .mode = 0o755 },
        .{ .path = "komira-sql/lib/komira-sql/libstdc++.so.6", .mode = 0o755 },
        .{ .path = "komira-sql/share/", .mode = 0o755 },
        .{ .path = "komira-sql/share/doc/", .mode = 0o755 },
        .{ .path = "komira-sql/share/doc/komira-sql/", .mode = 0o755 },
        .{ .path = "komira-sql/share/doc/komira-sql/LICENSE", .mode = 0o644 },
        .{ .path = "komira-sql/share/doc/komira-sql/README.md", .mode = 0o644 },
        .{ .path = long_path, .mode = 0o644 },
    };
    try t.expectEqual(wanted.len, members.len);
    for (wanted, members) |w, g| {
        try t.expectEqualStrings(w.path, g.path);
        try t.expectEqual(w.mode, g.mode);
    }
    try t.expectEqualStrings("licence text", members[11].data);

    const meta = try parse(alloc, try out.readFileAlloc(alloc, "metadata.json", 1 << 20));
    const m = meta.object;
    try t.expectEqualStrings("kci.archive_metadata", m.get("format").?.string);
    try t.expectEqual(@as(i64, 1), m.get("schema_version").?.integer);
    try t.expectEqualStrings("program", m.get("kind").?.string);
    try t.expectEqualStrings("komira-sql", m.get("name").?.string);
    try t.expectEqualStrings("26.1.0", m.get("version").?.string);
    try t.expectEqualStrings("h01234567_7", m.get("build").?.string);
    try t.expectEqual(@as(i64, 7), m.get("build_number").?.integer);
    try t.expectEqualStrings("linux-64", m.get("subdir").?.string);
    try t.expectEqualStrings(file_name, m.get("file_name").?.string);
    try t.expectEqual(@as(i64, @intCast(gz.len)), m.get("size").?.integer);
    try t.expect(m.get("stamped").?.bool);
    try t.expectEqualStrings(commit, m.get("source_commit").?.string);
    try t.expectEqual(@as(i64, 1800000000000), m.get("timestamp_ms").?.integer);
    try t.expectEqualStrings("main", m.get("label").?.string);
    try t.expectEqualStrings("26.1.0", m.get("mojo_pin").?.string);
    try t.expectEqualStrings("bin/komira-sql", m.get("program").?.string);
    const rows = m.get("files").?;
    try expectStrings(&.{
        "bin/komira-sql",
        "lib/komira-sql/libKGENCompilerRTShared.so",
        "lib/komira-sql/libkomira.so",
        "lib/komira-sql/libstdc++.so.6",
        "share/doc/komira-sql/LICENSE",
        "share/doc/komira-sql/README.md",
        "share/doc/komira-sql/" ++ long_doc,
    }, try rowPaths(alloc, rows, "path"));
    try t.expectEqualStrings(try sha(alloc, "licence text"), rows.array.items[4].object.get("sha256").?.string);

    // archive-install: bytes and modes as packed, under the prefix, the top directory stripped.
    try program.cmdArchiveInstall(alloc, try argsOf(alloc, &.{ "komira_pack", "archive-install", "--dir", try tmpPath(alloc, &tmp, "out"), "--prefix", try tmpPath(alloc, &tmp, "prefix/nested") }));
    var prefix = try tmp.dir.openDir("prefix/nested", .{});
    defer prefix.close();
    try t.expectEqualSlices(u8, try exeBytes(alloc), try prefix.readFileAlloc(alloc, "bin/komira-sql", 1 << 20));
    try t.expectEqualSlices(u8, try komiraBytes(alloc), try prefix.readFileAlloc(alloc, "lib/komira-sql/libkomira.so", 1 << 20));
    try t.expectEqualStrings("licence text", try prefix.readFileAlloc(alloc, "share/doc/komira-sql/LICENSE", 1 << 20));
    try t.expectEqualStrings("readme text", try prefix.readFileAlloc(alloc, "share/doc/komira-sql/" ++ long_doc, 1 << 20));
    const modes = [_]Wanted{
        .{ .path = "bin/komira-sql", .mode = 0o755 },
        .{ .path = "lib/komira-sql/libstdc++.so.6", .mode = 0o755 },
        .{ .path = "share/doc/komira-sql/README.md", .mode = 0o644 },
    };
    for (modes) |w| {
        const st = try prefix.statFile(w.path);
        try t.expectEqual(w.mode, @as(u32, @intCast(st.mode & 0o777)));
    }

    // Installing into the same prefix again writes a path twice: refused.
    var src = try tmp.dir.openDir("out", .{});
    defer src.close();
    try t.expectError(error.Refused, program.installArchive(alloc, src, prefix));
    try t.expectEqualStrings("cannot create bin/komira-sql: PathAlreadyExists", pack_conda_lib.why);
}

test "an archive is refused for another platform, an empty licence, a licence name used twice, and a program that fails its checks" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const good = try goodSpec(alloc);
    const st = program.Stamp{ .version = "26.1.0", .build = "h00000000_0", .number = 0, .timestamp = 1, .commit = "", .label = "main", .pin = "26.1.0" };
    try expectRefused("platform `linux-arm64`: this tool writes linux-x86_64 only", program.buildArchive(alloc, good, "licence", st, "linux-arm64"));
    try expectRefused("the licence file is empty", program.buildArchive(alloc, good, "", st, "linux-x86_64"));
    var s = good;
    s.docs = &.{.{ .path = "share/doc/komira-sql/LICENSE", .data = "other" }};
    try expectRefused("share/doc/komira-sql/LICENSE given twice", program.buildArchive(alloc, s, "licence", st, "linux-x86_64"));
    s = good;
    s.exe = "";
    try expectRefused("bin/komira-sql: the executable is empty", program.buildArchive(alloc, s, "licence", st, "linux-x86_64"));
    const a = try program.buildArchive(alloc, good, "licence", st, "linux-x86_64");
    try t.expectEqualStrings("komira-sql-26.1.0-h00000000_0-linux-x86_64.tar.gz", a.file_name);
    try t.expect(!st.stamped());
}

// ---- archive-install refusals -------------------------------------------

const Tampering = struct {
    artifact_type: []const u8 = "ARCHIVE",
    sha_of: ?[]const u8 = null,
    manifest_edit: ?[2][]const u8 = null,
    metadata: ?[]const u8 = null,
};

/// A program-archive directory holding `tar` as its archive of the program `p`,
/// its manifest and metadata.json (`files` rows for `rows`, each a path and
/// the bytes it holds, as written unless `t.metadata` is given).
fn archiveDir(alloc: Alloc, tmp: *std.testing.TmpDir, tar: []const u8, rows: []const [2][]const u8, tamper: Tampering) !std.fs.Dir {
    const gz = try pack_common.gzip(alloc, tar);
    return archiveDirOf(alloc, tmp, gz, rows, tamper);
}

fn archiveDirOf(alloc: Alloc, tmp: *std.testing.TmpDir, gz: []const u8, rows: []const [2][]const u8, tamper: Tampering) !std.fs.Dir {
    try tmp.dir.makePath("src");
    var src = try tmp.dir.openDir("src", .{});
    errdefer src.close();
    var manifest: []const u8 = try pack_conda.artifactManifest(alloc, tamper.artifact_type, "p", "1", "linux-64", "p.tar.gz", tamper.sha_of orelse &pack_common.sha256Hex(gz));
    if (tamper.manifest_edit) |e| manifest = try std.mem.replaceOwned(u8, alloc, manifest, e[0], e[1]);
    try pack_common.writeFile(src, "p.tar.gz", gz);
    try pack_common.writeFile(src, "manifest.json", manifest);
    var files = pack_common.newArray(alloc);
    for (rows) |r| {
        var row = pack_common.newObject(alloc);
        try row.object.put("path", pack_common.str(r[0]));
        try row.object.put("sha256", pack_common.str(try sha(alloc, r[1])));
        try row.object.put("size", .{ .integer = @intCast(r[1].len) });
        try files.array.append(row);
    }
    var m = pack_common.newObject(alloc);
    try m.object.put("files", files);
    try pack_common.writeFile(src, "metadata.json", tamper.metadata orelse try pack_conda.jsonLine(alloc, m));
    return src;
}

fn tarOf(alloc: Alloc, entries: []const pack_common.Entry) ![]u8 {
    return pack_common.writeTar(alloc, try alloc.dupe(pack_common.Entry, entries));
}

fn installRefused(alloc: Alloc, tmp: *std.testing.TmpDir, src: std.fs.Dir, want: []const u8) !void {
    var s = src;
    defer s.close();
    try tmp.dir.makePath("dest");
    var root = try tmp.dir.openDir("dest", .{});
    defer root.close();
    try expectRefused(want, program.installArchive(alloc, s, root));
}

const good_tar_entries = [_]pack_common.Entry{
    .{ .path = "p/", .mode = 0o755, .data = "" },
    .{ .path = "p/bin/", .mode = 0o755, .data = "" },
    .{ .path = "p/bin/x", .mode = 0o755, .data = "program" },
};

test "archive-install accepts an archive whose rows name exactly its files" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var src = try archiveDir(alloc, &tmp, try tarOf(alloc, &good_tar_entries), &.{.{ "bin/x", "program" }}, .{});
    defer src.close();
    try tmp.dir.makePath("dest");
    var root = try tmp.dir.openDir("dest", .{});
    defer root.close();
    try program.installArchive(alloc, src, root);
    try t.expectEqualStrings("program", try root.readFileAlloc(alloc, "bin/x", 100));
}

test "archive-install refuses a manifest that is not an ARCHIVE manifest of this format" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const tar = try tarOf(alloc, &good_tar_entries);
    const rows = [_][2][]const u8{.{ "bin/x", "program" }};
    const cases = [_]struct { Tampering, []const u8 }{
        .{ .{ .artifact_type = "CONDA" }, "manifest.json: artifact_type is CONDA, not ARCHIVE" },
        .{ .{ .manifest_edit = .{ "\"schema_version\":1", "\"schema_version\":2" } }, "manifest.json: schema_version is not 1" },
        .{ .{ .manifest_edit = .{ "\"schema_version\":1", "\"schema_version\":\"1\"" } }, "manifest.json: schema_version is not 1" },
        .{ .{ .manifest_edit = .{ "kci.artifact_manifest", "other" } }, "manifest.json: format is not kci.artifact_manifest" },
        .{ .{ .manifest_edit = .{ "\"name\":\"p\",", "" } }, "manifest.json has no `name`" },
        .{ .{ .manifest_edit = .{ "\"name\":\"p\"", "\"name\":4" } }, "manifest.json: `name` is not a string" },
        .{ .{ .manifest_edit = .{ "p.tar.gz", "../p.tar.gz" } }, "manifest.json names `../p.tar.gz`, which is not a plain file name" },
        .{ .{ .manifest_edit = .{ "p.tar.gz", "q.tar.gz" } }, "cannot read q.tar.gz: FileNotFound" },
        .{ .{ .manifest_edit = .{ "{", "[" } }, "manifest.json is not valid JSON" },
    };
    for (cases) |c| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try installRefused(alloc, &tmp, try archiveDir(alloc, &tmp, tar, &rows, c[0]), c[1]);
    }
}

test "archive-install refuses a manifest that is missing, not an object or whose hash is not the file's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const tar = try tarOf(alloc, &good_tar_entries);
    const gz = try pack_common.gzip(alloc, tar);
    const actual = pack_common.sha256Hex(gz);
    const wrong = "0" ** 64;
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        const want = try std.fmt.allocPrint(alloc, "p.tar.gz: sha256 is {s}, the manifest's is {s}", .{ &actual, wrong });
        try installRefused(alloc, &tmp, try archiveDirOf(alloc, &tmp, gz, &.{.{ "bin/x", "program" }}, .{ .sha_of = wrong }), want);
    }
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        const src = try archiveDirOf(alloc, &tmp, gz, &.{}, .{});
        try src.deleteFile("manifest.json");
        try installRefused(alloc, &tmp, src, "cannot read manifest.json: FileNotFound");
    }
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        const src = try archiveDirOf(alloc, &tmp, gz, &.{}, .{});
        try pack_common.writeFile(src, "manifest.json", "[]");
        try installRefused(alloc, &tmp, src, "manifest.json is not a JSON object");
    }
}

test "archive-install refuses a gzip stream that is not one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try installRefused(alloc, &tmp, try archiveDirOf(alloc, &tmp, "not gzip at all, just text", &.{}, .{}), "p.tar.gz: not a valid gzip stream");
}

test "archive-install refuses members outside the top directory, with an absolute path or a dot component" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "other/x", "archive member other/x is not under the top directory p/" },
        .{ "px/x", "archive member px/x is not under the top directory p/" },
        .{ "p/../x", "archive member p/../x has an empty, `.` or `..` path component" },
        .{ "../p/x", "archive member ../p/x has an empty, `.` or `..` path component" },
        .{ "p/./x", "archive member p/./x has an empty, `.` or `..` path component" },
        .{ "p//x", "archive member p//x has an empty, `.` or `..` path component" },
        .{ "/p/x", "archive member /p/x is an absolute path" },
    };
    for (cases) |c| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        const tar = try tarOf(alloc, &.{.{ .path = c[0], .mode = 0o644, .data = "x" }});
        // A row for the member's one byte, so the archive is within the size its rows give.
        try installRefused(alloc, &tmp, try archiveDir(alloc, &tmp, tar, &.{.{ "x", "x" }}, .{}), c[1]);
    }
}

test "archive-install refuses a symbolic link, a hard link and any other entry type" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const symlink = try tarOf(alloc, &.{.{ .path = "p/l", .mode = 0o777, .data = "", .link = "x" }});
    const plain_file = try tarOf(alloc, &.{.{ .path = "p/l", .mode = 0o644, .data = "" }});
    const hard = try alloc.dupe(u8, plain_file);
    hard[156] = '1';
    const device = try alloc.dupe(u8, plain_file);
    device[156] = '3';
    const cases = [_]struct { []const u8, []const u8 }{
        .{ symlink, "archive member p/l is a symbolic link; only regular files and directories are installed" },
        .{ hard, "archive member p/l is a hard link; only regular files and directories are installed" },
        .{ device, "archive member p/l has entry type `3`; only regular files and directories are installed" },
    };
    for (cases) |c| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try installRefused(alloc, &tmp, try archiveDir(alloc, &tmp, c[0], &.{}, .{}), c[1]);
    }
}

test "archive-install refuses a path written twice, a header that is not octal and an archive cut short" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const one_file = try tarOf(alloc, &.{.{ .path = "p/x", .mode = 0o644, .data = "x" }});
    const twice = try std.mem.concat(alloc, u8, &.{ one_file[0 .. one_file.len - 1024], one_file });
    const bad_size = try alloc.dupe(u8, one_file);
    bad_size[124] = 'z';
    const big = try tarOf(alloc, &.{.{ .path = "p/x", .mode = 0o644, .data = "y" ** 1000 }});
    // Rows for the members' bytes, so each archive is within the size its rows give.
    const one_row = [_][2][]const u8{.{ "x", "x" }};
    const two_rows = [_][2][]const u8{ .{ "x", "x" }, .{ "x", "x" } };
    const cases = [_]struct { []const u8, []const [2][]const u8, []const u8 }{
        .{ twice, &two_rows, "archive member p/x is written twice" },
        .{ bad_size, &one_row, "p/x: a tar header field is not octal" },
        .{ big[0..600], &one_row, "p/x: the archive is cut short" },
    };
    for (cases) |c| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try installRefused(alloc, &tmp, try archiveDir(alloc, &tmp, c[0], c[1], .{}), c[2]);
    }
}

test "archive-install holds the install to the rows: a file no row names, a row with no file, a row with another hash" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const tar = try tarOf(alloc, &.{
        .{ .path = "p/bin/x", .mode = 0o755, .data = "program" },
        .{ .path = "p/extra", .mode = 0o644, .data = "e" },
    });
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try installRefused(alloc, &tmp, try archiveDir(alloc, &tmp, tar, &.{.{ "bin/x", "program" }}, .{}), "extra is in the archive, and no row of metadata.json names it");
    }
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try installRefused(alloc, &tmp, try archiveDir(alloc, &tmp, tar, &.{ .{ "bin/x", "program" }, .{ "extra", "e" }, .{ "bin/missing", "m" } }, .{}), "metadata.json names bin/missing, which the archive does not hold");
    }
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        const want = try std.fmt.allocPrint(alloc, "bin/x: sha256 is {s}, metadata.json says {s}", .{ &pack_common.sha256Hex("program"), &pack_common.sha256Hex("other") });
        try installRefused(alloc, &tmp, try archiveDir(alloc, &tmp, tar, &.{ .{ "bin/x", "other" }, .{ "extra", "e" } }, .{}), want);
    }
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try installRefused(alloc, &tmp, try archiveDir(alloc, &tmp, tar, &.{ .{ "../escape", "e" }, .{ "bin/x", "program" } }, .{}), "archive member ../escape has an empty, `.` or `..` path component");
    }
}

test "archive-install refuses metadata that is not a files list" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const tar = try tarOf(alloc, &good_tar_entries);
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "{\"files\":4}\n", "metadata.json: `files` is not a list" },
        .{ "{}\n", "metadata.json has no `files`" },
        .{ "{\"files\":[{\"sha256\":\"x\"}]}\n", "a files row has no `path`" },
        .{ "{\"files\":[{\"path\":3,\"sha256\":\"x\"}]}\n", "a files row: `path` is not a string" },
        .{ "nonsense", "metadata.json is not valid JSON" },
    };
    for (cases) |c| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try installRefused(alloc, &tmp, try archiveDir(alloc, &tmp, tar, &.{}, .{ .metadata = c[0] }), c[1]);
    }
}

test "archive-install refuses a manifest whose metadata is not a plain name, or whose sha256 is missing or not a string" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const tar = try tarOf(alloc, &good_tar_entries);
    const rows = [_][2][]const u8{.{ "bin/x", "program" }};
    const cases = [_]struct { Tampering, []const u8 }{
        .{ .{ .manifest_edit = .{ "\"metadata\":\"metadata.json\"", "\"metadata\":\"../metadata.json\"" } }, "manifest.json names `../metadata.json`, which is not a plain file name" },
        .{ .{ .manifest_edit = .{ "\"metadata\":\"metadata.json\"", "\"metadata\":\".metadata.json\"" } }, "manifest.json names `.metadata.json`, which is not a plain file name" },
        .{ .{ .sha_of = "abc", .manifest_edit = .{ "\"sha256\":\"abc\",", "" } }, "manifest.json has no `sha256`" },
        .{ .{ .sha_of = "abc", .manifest_edit = .{ "\"sha256\":\"abc\"", "\"sha256\":7" } }, "manifest.json: `sha256` is not a string" },
        .{ .{ .manifest_edit = .{ "\"metadata\":\"metadata.json\"", "\"metadata\":[]" } }, "manifest.json: `metadata` is not a string" },
    };
    for (cases) |c| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try installRefused(alloc, &tmp, try archiveDir(alloc, &tmp, tar, &rows, c[0]), c[1]);
    }
}

/// The checksum field of the ustar header `h`, and the sum of its bytes with
/// that field counted as spaces.
fn headerSums(h: []const u8) ![2]u64 {
    var sum: u64 = 0;
    for (h, 0..) |b, i| sum += if (i >= 148 and i < 156) ' ' else b;
    return .{ try std.fmt.parseInt(u64, std.mem.sliceTo(h[148..155], 0), 8), sum };
}

test "archive-install refuses a member or PAX header whose checksum is not its bytes' sum" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const one_file = try tarOf(alloc, &.{.{ .path = "p/x", .mode = 0o644, .data = "x" }});
    // The first byte of the uid field, `0`, made `1` with the checksum left as it was.
    const member = try flipped(alloc, one_file, 108, '1');
    const member_sums = try headerSums(member[0..512]);
    try t.expectEqual(member_sums[0] + 1, member_sums[1]);
    const long = "p/" ++ "d" ** 120;
    const pax = try flipped(alloc, try tarOf(alloc, &.{.{ .path = long, .mode = 0o644, .data = "x" }}), 108, '1');
    const pax_sums = try headerSums(pax[0..512]);
    const not_octal = try flipped(alloc, one_file, 148, '9');
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ member, "x", try std.fmt.allocPrint(alloc, "p/x: the tar header's checksum is {o}, the sum of its bytes {o}", .{ member_sums[0], member_sums[1] }) },
        .{ pax, "d" ** 120, try std.fmt.allocPrint(alloc, "././@PaxHeader: the tar header's checksum is {o}, the sum of its bytes {o}", .{ pax_sums[0], pax_sums[1] }) },
        .{ not_octal, "x", "p/x: a tar header field is not octal" },
    };
    for (cases) |c| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try installRefused(alloc, &tmp, try archiveDir(alloc, &tmp, c[0], &.{.{ c[1], "x" }}, .{}), c[2]);
    }
}

test "archive-install refuses an archive that unpacks to more than the ustar size of its rows, and accepts one at that size" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const rows = [_][2][]const u8{.{ "bin/x", "program" }};
    // p/, p/bin/ and p/bin/x (7 bytes) are three headers and one data block,
    // then the end marker: 6 blocks of 512 bytes.
    const too_large = "p.tar.gz: unpacks to more than 3072 bytes, the ustar size of the files its metadata lists";
    const good = try tarOf(alloc, &good_tar_entries);
    try t.expectEqual(@as(usize, 3072), good.len);
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        var src = try archiveDir(alloc, &tmp, good, &rows, .{});
        defer src.close();
        try tmp.dir.makePath("dest");
        var root = try tmp.dir.openDir("dest", .{});
        defer root.close();
        try program.installArchive(alloc, src, root);
        try t.expectEqualStrings("program", try root.readFileAlloc(alloc, "bin/x", 100));
    }
    {
        // One byte past it.
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        const longer = try std.mem.concat(alloc, u8, &.{ good, "\x00" });
        try installRefused(alloc, &tmp, try archiveDir(alloc, &tmp, longer, &rows, .{}), too_large);
    }
    {
        // A megabyte of zeros, a small gzip stream, where the rows give 7 bytes.
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        const zeros = try alloc.alloc(u8, 1 << 20);
        @memset(zeros, 0);
        const bomb = try tarOf(alloc, &.{
            .{ .path = "p/", .mode = 0o755, .data = "" },
            .{ .path = "p/bin/", .mode = 0o755, .data = "" },
            .{ .path = "p/bin/x", .mode = 0o755, .data = zeros },
        });
        try installRefused(alloc, &tmp, try archiveDir(alloc, &tmp, bomb, &rows, .{}), too_large);
    }
}

test "archive-install refuses a files row without a sha256, or whose size is not a count, not the file's, or past the largest u64 in sum" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const tar = try tarOf(alloc, &good_tar_entries);
    const program_sha = try sha(alloc, "program");
    const row = "{{\"path\":\"bin/x\",\"sha256\":\"{s}\"{s}}}";
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "{\"files\":[{\"path\":\"bin/x\",\"size\":7}]}\n", "a files row has no `sha256`" },
        .{ "{\"files\":[{\"path\":\"bin/x\",\"sha256\":7,\"size\":7}]}\n", "a files row: `sha256` is not a string" },
        .{ try std.fmt.allocPrint(alloc, "{{\"files\":[" ++ row ++ "]}}\n", .{ program_sha, ",\"size\":-1" }), "a files row: `size` of bin/x is not a non-negative integer" },
        .{ try std.fmt.allocPrint(alloc, "{{\"files\":[" ++ row ++ "]}}\n", .{ program_sha, ",\"size\":\"7\"" }), "a files row: `size` of bin/x is not a non-negative integer" },
        .{ try std.fmt.allocPrint(alloc, "{{\"files\":[" ++ row ++ "]}}\n", .{ program_sha, ",\"size\":9" }), "bin/x: size is 7, metadata.json says 9" },
        .{ try std.fmt.allocPrint(alloc, "{{\"files\":[" ++ row ++ "," ++ row ++ "]}}\n", .{ program_sha, ",\"size\":9223372036854775807", program_sha, ",\"size\":9223372036854775807" }), "metadata.json: the sizes of its files rows add up past 18446744073709551615" },
    };
    for (cases) |c| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try installRefused(alloc, &tmp, try archiveDir(alloc, &tmp, tar, &.{}, .{ .metadata = c[0] }), c[1]);
    }
}

test "program-archive gives each file's size in its rows, and archive-install takes its archive at exactly their ustar size" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const good = try goodSpec(alloc);
    const st = program.Stamp{ .version = "26.1.0", .build = "h00000000_0", .number = 0, .timestamp = 1, .commit = "", .label = "main", .pin = "26.1.0" };
    const a = try program.buildArchive(alloc, good, "licence", st, "linux-x86_64");
    const rows = (try parse(alloc, a.metadata)).object.get("files").?;
    const wanted = [_]struct { []const u8, usize }{
        .{ "bin/komira-sql", good.exe.len },
        .{ "lib/komira-sql/libKGENCompilerRTShared.so", good.files[0].data.len },
        .{ "lib/komira-sql/libkomira.so", good.files[1].data.len },
        .{ "lib/komira-sql/libstdc++.so.6", good.files[2].data.len },
        .{ "lib/komira-sql/notes.txt", good.files[3].data.len },
        .{ "share/doc/komira-sql/LICENSE", "licence".len },
        .{ readme_path, "readme".len },
    };
    try t.expectEqual(wanted.len, rows.array.items.len);
    for (wanted, rows.array.items) |w, r| {
        try t.expectEqualStrings(w[0], r.object.get("path").?.string);
        const size = r.object.get("size") orelse return error.TestExpectedSize;
        try t.expectEqual(@as(i64, @intCast(w[1])), size.integer);
    }
    try tmp.dir.makePath("out");
    var out = try tmp.dir.openDir("out", .{});
    defer out.close();
    try pack_common.writeFile(out, a.file_name, a.tar_gz);
    try pack_common.writeFile(out, "manifest.json", a.manifest);
    try pack_common.writeFile(out, "metadata.json", a.metadata);
    try tmp.dir.makePath("dest");
    var root = try tmp.dir.openDir("dest", .{});
    defer root.close();
    try program.installArchive(alloc, out, root);
    try t.expectEqualStrings("licence", try root.readFileAlloc(alloc, "share/doc/komira-sql/LICENSE", 100));
}

/// The names in `sub` of `tmp`, sorted.
fn namesIn(alloc: Alloc, tmp: *std.testing.TmpDir, sub: []const u8) ![]const []const u8 {
    var d = try tmp.dir.openDir(sub, .{ .iterate = true });
    defer d.close();
    return listDir(alloc, d);
}

test "archive-install writes nothing when the archive fails a check against its rows" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const tar = try tarOf(alloc, &.{
        .{ .path = "p/bin/x", .mode = 0o755, .data = "program" },
        .{ .path = "p/extra", .mode = 0o644, .data = "e" },
    });
    const cases = [_]struct { []const [2][]const u8, []const u8 }{
        .{ &.{.{ "bin/x", "program" }}, "extra is in the archive, and no row of metadata.json names it" },
        .{ &.{ .{ "bin/x", "program" }, .{ "extra", "e" }, .{ "bin/missing", "m" } }, "metadata.json names bin/missing, which the archive does not hold" },
        .{ &.{ .{ "bin/x", "program" }, .{ "extra", "f" } }, try std.fmt.allocPrint(alloc, "extra: sha256 is {s}, metadata.json says {s}", .{ &pack_common.sha256Hex("e"), &pack_common.sha256Hex("f") }) },
    };
    for (cases) |c| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try installRefused(alloc, &tmp, try archiveDir(alloc, &tmp, tar, c[0], .{}), c[1]);
        try expectStrings(&.{}, try namesIn(alloc, &tmp, "dest"));
    }
}

fn installWords(alloc: Alloc, tmp: *std.testing.TmpDir, prefix: []const u8) !pack_common.Args {
    return argsOf(alloc, &.{ "komira_pack", "archive-install", "--dir", try tmpPath(alloc, tmp, "src"), "--prefix", try tmpPath(alloc, tmp, prefix) });
}

fn absent(tmp: *std.testing.TmpDir, sub: []const u8) !void {
    try t.expectError(error.FileNotFound, tmp.dir.access(sub, .{}));
}

test "archive-install leaves no prefix and no staging directory when it refuses an archive or fails part way" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        var src = try archiveDir(alloc, &tmp, try tarOf(alloc, &good_tar_entries), &.{.{ "bin/x", "other" }}, .{});
        src.close();
        const want = try std.fmt.allocPrint(alloc, "bin/x: sha256 is {s}, metadata.json says {s}", .{ &pack_common.sha256Hex("program"), &pack_common.sha256Hex("other") });
        try expectRefused(want, program.archiveInstall(alloc, try installWords(alloc, &tmp, "prefix")));
        try absent(&tmp, "prefix");
        try absent(&tmp, "prefix.partial");
    }
    {
        // Every check passes; the second file's name is longer than a file
        // name may be, so its write fails after the first file is written.
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        const name = "n" ** 300;
        var src = try archiveDir(alloc, &tmp, try tarOf(alloc, &.{
            .{ .path = "p/a", .mode = 0o644, .data = "a" },
            .{ .path = "p/" ++ name, .mode = 0o644, .data = "n" },
        }), &.{ .{ "a", "a" }, .{ name, "n" } }, .{});
        src.close();
        try expectRefused("cannot create " ++ name ++ ": NameTooLong", program.archiveInstall(alloc, try installWords(alloc, &tmp, "prefix")));
        try absent(&tmp, "prefix");
        try absent(&tmp, "prefix.partial");
    }
}

test "archive-install installs into a prefix that is absent or empty, and refuses one that is not or a staging directory left behind" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var src = try archiveDir(alloc, &tmp, try tarOf(alloc, &good_tar_entries), &.{.{ "bin/x", "program" }}, .{});
    src.close();
    try t.expectEqualStrings(try tmpPath(alloc, &tmp, "absent/nested"), try program.archiveInstall(alloc, try installWords(alloc, &tmp, "absent/nested/")));
    try t.expectEqualStrings("program", try tmp.dir.readFileAlloc(alloc, "absent/nested/bin/x", 100));
    try absent(&tmp, "absent/nested.partial");

    try tmp.dir.makePath("empty");
    _ = try program.archiveInstall(alloc, try installWords(alloc, &tmp, "empty"));
    try t.expectEqualStrings("program", try tmp.dir.readFileAlloc(alloc, "empty/bin/x", 100));
    try absent(&tmp, "empty.partial");

    try tmp.dir.makePath("full");
    try tmp.dir.writeFile(.{ .sub_path = "full/keep", .data = "kept" });
    try expectRefused(try std.fmt.allocPrint(alloc, "--prefix {s} exists and is not an empty directory", .{try tmpPath(alloc, &tmp, "full")}), program.archiveInstall(alloc, try installWords(alloc, &tmp, "full")));
    try expectStrings(&.{"keep"}, try namesIn(alloc, &tmp, "full"));
    try absent(&tmp, "full.partial");

    try tmp.dir.makePath("left.partial");
    try tmp.dir.writeFile(.{ .sub_path = "left.partial/junk", .data = "j" });
    try expectRefused(try std.fmt.allocPrint(alloc, "cannot create the staging directory {s}: PathAlreadyExists", .{try tmpPath(alloc, &tmp, "left.partial")}), program.archiveInstall(alloc, try installWords(alloc, &tmp, "left")));
    try expectStrings(&.{"junk"}, try namesIn(alloc, &tmp, "left.partial"));
    try absent(&tmp, "left");
}

/// `words` with the value after `flag` replaced by `value`.
fn withFlag(alloc: Alloc, words: []const []const u8, flag: []const u8, value: []const u8) ![]const []const u8 {
    const out = try alloc.dupe([]const u8, words);
    for (out[0 .. out.len - 1], 0..) |w, i| {
        if (!std.mem.eql(u8, w, flag)) continue;
        out[i + 1] = value;
        return out;
    }
    return error.TestUnexpectedResult;
}

test "program-conda and program-archive refuse a flag value of the wrong shape by name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try writeInputs(alloc, &tmp);
    const root = try tmpPath(alloc, &tmp, "");
    const f = Flags{ .root = root[0 .. root.len - 1] };
    const out = try tmpPath(alloc, &tmp, "out");
    const missing = try tmpPath(alloc, &tmp, "missing");
    const shared = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "--program", "komira-sql", "--program `komira-sql` is not <name>=<file>" },
        .{ "--lib", "libkomira.so", "--lib `libkomira.so` is not <file name>=<file>" },
        .{ "--mojo-pin", "v26.1.0", "mojo pin `v26.1.0` is not an exact version" },
        .{ "--stamp", "07", "--stamp `07` is not a decimal number without leading zeros" },
        .{ "--timestamp-ms", "soon", "--timestamp-ms `soon` is not an integer" },
        .{ "--runtime-dir", missing, try std.fmt.allocPrint(alloc, "cannot open runtime directory {s}: FileNotFound", .{missing}) },
    };
    const conda = try condaWords(alloc, f, out);
    const archive = try archiveWords(alloc, f, out);
    for (shared) |c| {
        try expectRefused(c[2], program.programConda(alloc, try argsOf(alloc, try withFlag(alloc, conda, c[0], c[1]))));
        try expectRefused(c[2], program.programArchive(alloc, try argsOf(alloc, try withFlag(alloc, archive, c[0], c[1]))));
    }
    try expectRefused("name `Komira` is not lowercase letters, digits and _, starting with a letter", program.programConda(alloc, try argsOf(alloc, try withFlag(alloc, conda, "--name", "Komira"))));
    try expectRefused("glibc floor `2.99999999999`: 99999999999 is above 4294967295, the largest version part", program.programConda(alloc, try argsOf(alloc, try withFlag(alloc, conda, "--glibc-floor", "2.99999999999"))));
    try expectRefused("platform `linux-arm64`: this tool writes linux-x86_64 only", program.programArchive(alloc, try argsOf(alloc, try withFlag(alloc, archive, "--platform", "linux-arm64"))));
    // Nothing was written.
    try absent(&tmp, "out");
}

test "archive-install installs an archive whose rows carry no size, the rows of an earlier packer, held to their sha256" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const tar = try tarOf(alloc, &good_tar_entries);
    const rows = "{{\"files\":[{{\"path\":\"bin/x\",\"sha256\":\"{s}\"}}]}}\n";
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        var src = try archiveDir(alloc, &tmp, tar, &.{}, .{ .metadata = try std.fmt.allocPrint(alloc, rows, .{try sha(alloc, "program")}) });
        defer src.close();
        try tmp.dir.makePath("dest");
        var root = try tmp.dir.openDir("dest", .{});
        defer root.close();
        try program.installArchive(alloc, src, root);
        try t.expectEqualStrings("program", try root.readFileAlloc(alloc, "bin/x", 100));
    }
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        const want = try std.fmt.allocPrint(alloc, "bin/x: sha256 is {s}, metadata.json says {s}", .{ &pack_common.sha256Hex("program"), &pack_common.sha256Hex("other") });
        try installRefused(alloc, &tmp, try archiveDir(alloc, &tmp, tar, &.{}, .{ .metadata = try std.fmt.allocPrint(alloc, rows, .{try sha(alloc, "other")}) }), want);
    }
}

test "archive-install refuses a prefix that names no directory, cannot be made or is a file, and a --dir it cannot open" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var src = try archiveDir(alloc, &tmp, try tarOf(alloc, &good_tar_entries), &.{.{ "bin/x", "program" }}, .{});
    src.close();
    try tmp.dir.writeFile(.{ .sub_path = "file", .data = "f" });
    try expectRefused("--prefix `/` names no directory to create", program.archiveInstall(alloc, try argsOf(alloc, &.{ "komira_pack", "archive-install", "--dir", try tmpPath(alloc, &tmp, "src"), "--prefix", "/" })));
    try expectRefused(try std.fmt.allocPrint(alloc, "cannot create {s}: NotDir", .{try tmpPath(alloc, &tmp, "file")}), program.archiveInstall(alloc, try installWords(alloc, &tmp, "file/prefix")));
    try expectRefused(try std.fmt.allocPrint(alloc, "cannot rename {s}.partial to {s}: NotDir", .{ try tmpPath(alloc, &tmp, "file"), try tmpPath(alloc, &tmp, "file") }), program.archiveInstall(alloc, try installWords(alloc, &tmp, "file")));
    try t.expectEqualStrings("f", try tmp.dir.readFileAlloc(alloc, "file", 10));
    try absent(&tmp, "file.partial");
    try expectRefused("cannot open --dir: FileNotFound", program.archiveInstall(alloc, try argsOf(alloc, &.{ "komira_pack", "archive-install", "--dir", try tmpPath(alloc, &tmp, "missing"), "--prefix", try tmpPath(alloc, &tmp, "prefix") })));
    try absent(&tmp, "prefix");
}
