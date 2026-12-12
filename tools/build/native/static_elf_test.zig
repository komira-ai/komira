//! Unit tests of static_elf.zig (run by `:static_elf_unit`) on ELF images laid
//! out in memory (`image`): the verdict and its message on a static program
//! and on each shape that is not one, the reader's refusals of a file it
//! cannot read, the result JSON, and the command line.

const std = @import("std");
const elf = @import("native_elf.zig");
const se = @import("static_elf.zig");

const t = std.testing;
const A = std.heap.page_allocator;
const Buf = std.ArrayList(u8);

const base: u64 = 0x400000;

const Shape = struct {
    class: u8 = 2,
    etype: u16 = 2,
    machine: u16 = 62,
    /// One PT_LOAD over the whole file.
    load: bool = true,
    interp: ?[]const u8 = null,
    /// A PT_DYNAMIC with these DT_NEEDED names, a DT_STRTAB and a DT_NULL.
    dynamic: ?[]const []const u8 = null,
    /// More program headers, of these types, after the others.
    extra: []const u32 = &.{},
};

fn put(b: *Buf, comptime T: type, v: T) void {
    var x: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &x, v, .little);
    b.appendSlice(A, &x) catch unreachable;
}

fn phdr(b: *Buf, ptype: u32, offset: u64, vaddr: u64, size: u64) void {
    put(b, u32, ptype);
    put(b, u32, 5);
    put(b, u64, offset);
    put(b, u64, vaddr);
    put(b, u64, vaddr);
    put(b, u64, size);
    put(b, u64, size);
    put(b, u64, 8);
}

/// An ELF file of `s`'s shape: the header, the program headers, then the
/// interpreter path, the string table and the dynamic entries.
fn image(s: Shape) []const u8 {
    var n: u16 = 0;
    if (s.load) n += 1;
    if (s.interp != null) n += 1;
    if (s.dynamic != null) n += 1;
    n += @intCast(s.extra.len);
    const data_at: u64 = 64 + 56 * @as(u64, n);

    var data = Buf.empty;
    var interp_len: u64 = 0;
    if (s.interp) |p| {
        data.appendSlice(A, p) catch unreachable;
        data.append(A, 0) catch unreachable;
        interp_len = data.items.len;
    }
    var strtab_at: u64 = 0;
    var strtab_len: u64 = 0;
    var dyn_at: u64 = 0;
    var dyn_len: u64 = 0;
    if (s.dynamic) |names| {
        strtab_at = data_at + data.items.len;
        data.append(A, 0) catch unreachable;
        var offs = Buf.empty;
        for (names) |name| {
            put(&offs, u64, data.items.len - (strtab_at - data_at));
            data.appendSlice(A, name) catch unreachable;
            data.append(A, 0) catch unreachable;
        }
        strtab_len = data_at + data.items.len - strtab_at;
        dyn_at = data_at + data.items.len;
        var k: usize = 0;
        while (k < offs.items.len) : (k += 8) {
            put(&data, u64, 1); // DT_NEEDED
            data.appendSlice(A, offs.items[k..][0..8]) catch unreachable;
        }
        put(&data, u64, 5); // DT_STRTAB
        put(&data, u64, base + strtab_at);
        put(&data, u64, 10); // DT_STRSZ
        put(&data, u64, strtab_len);
        put(&data, u64, 0); // DT_NULL
        put(&data, u64, 0);
        dyn_len = data_at + data.items.len - dyn_at;
    }
    const total = data_at + data.items.len;

    var b = Buf.empty;
    b.appendSlice(A, "\x7fELF") catch unreachable;
    b.appendSlice(A, &.{ s.class, 1, 1, 0 }) catch unreachable;
    b.appendNTimes(A, 0, 8) catch unreachable;
    put(&b, u16, s.etype);
    put(&b, u16, s.machine);
    put(&b, u32, 1);
    put(&b, u64, base + 0x1000); // e_entry
    put(&b, u64, 64); // e_phoff
    put(&b, u64, 0); // e_shoff
    put(&b, u32, 0);
    put(&b, u16, 64);
    put(&b, u16, 56);
    put(&b, u16, n);
    put(&b, u16, 64);
    put(&b, u16, 0);
    put(&b, u16, 0);
    if (s.load) phdr(&b, 1, 0, base, total);
    if (s.interp != null) phdr(&b, 3, data_at, base + data_at, interp_len);
    if (s.dynamic != null) phdr(&b, 2, dyn_at, base + dyn_at, dyn_len);
    for (s.extra) |ty| phdr(&b, ty, 0, base, 0);
    b.appendSlice(A, data.items) catch unreachable;
    return b.items;
}

fn judge(m: se.Machine, bytes: []const u8) se.Verdict {
    return se.judge(A, "//app:prog", m, "prog", bytes) catch unreachable;
}

fn expectRefused(m: se.Machine, bytes: []const u8, want: []const u8) !void {
    const v = judge(m, bytes);
    try t.expect(!v.ok);
    try t.expectEqualStrings(want, v.message);
}

const head = "static_elf: //app:prog: prog is not a static program:\n";

test "a static x86_64 executable passes" {
    const v = judge(.x86_64, image(.{ .extra = &.{ 4, 0x6474e551 } }));
    try t.expect(v.ok);
    try t.expectEqualStrings(
        "static_elf: //app:prog: prog is one static ELF executable for x86_64: no PT_INTERP, no PT_DYNAMIC, no DT_NEEDED",
        v.message,
    );
}

test "a static aarch64 executable passes, with every other allowed header type" {
    const all = [_]u32{ 0, 4, 6, 7, 0x6474e550, 0x6474e551, 0x6474e552, 0x6474e553 };
    const v = judge(.aarch64, image(.{ .machine = 183, .extra = &all }));
    try t.expect(v.ok);
    try t.expectEqualStrings(
        "static_elf: //app:prog: prog is one static ELF executable for aarch64: no PT_INTERP, no PT_DYNAMIC, no DT_NEEDED",
        v.message,
    );
}

test "the file name in the message is the one handed in" {
    const v = try se.judge(A, "x", .x86_64, "hello", image(.{}));
    try t.expectEqualStrings(
        "static_elf: x: hello is one static ELF executable for x86_64: no PT_INTERP, no PT_DYNAMIC, no DT_NEEDED",
        v.message,
    );
}

test "an ordinary glibc program is refused for its interpreter and its needed libraries" {
    const needed = [_][]const u8{ "libKGENCompilerRTShared.so", "libpthread.so.0", "libc.so.6" };
    const bytes = image(.{ .etype = 3, .interp = "/lib64/ld-linux-x86-64.so.2", .dynamic = &needed });
    try expectRefused(.x86_64, bytes, head ++
        "  ELF type 3 (ET_DYN), want ET_EXEC\n" ++
        "  a program interpreter (PT_INTERP): /lib64/ld-linux-x86-64.so.2\n" ++
        "  a dynamic section (PT_DYNAMIC) needing libKGENCompilerRTShared.so, libpthread.so.0, libc.so.6");
}

test "a dynamically linked ET_EXEC is refused for the interpreter and the dynamic section only" {
    const needed = [_][]const u8{"libc.so.6"};
    const bytes = image(.{ .interp = "/lib/ld-linux-aarch64.so.1", .dynamic = &needed, .machine = 183 });
    try expectRefused(.aarch64, bytes, head ++
        "  a program interpreter (PT_INTERP): /lib/ld-linux-aarch64.so.1\n" ++
        "  a dynamic section (PT_DYNAMIC) needing libc.so.6");
}

test "a static-pie is refused: ET_DYN and a dynamic section that needs nothing" {
    const none = [_][]const u8{};
    try expectRefused(.x86_64, image(.{ .etype = 3, .dynamic = &none }), head ++
        "  ELF type 3 (ET_DYN), want ET_EXEC\n" ++
        "  a dynamic section (PT_DYNAMIC) needing nothing");
}

test "a relocatable object is refused for its type" {
    try expectRefused(.x86_64, image(.{ .etype = 1 }), head ++ "  ELF type 1 (ET_REL), want ET_EXEC");
}

test "an unknown ELF type is named other" {
    try expectRefused(.x86_64, image(.{ .etype = 4 }), head ++ "  ELF type 4 (other), want ET_EXEC");
}

test "the wrong machine is refused, for each machine" {
    try expectRefused(.x86_64, image(.{ .machine = 183 }), head ++ "  machine 183, want EM_X86_64 (62)");
    try expectRefused(.aarch64, image(.{ .machine = 62 }), head ++ "  machine 62, want EM_AARCH64 (183)");
}

test "a program with no loadable segment is refused" {
    try expectRefused(.x86_64, image(.{ .load = false }), head ++ "  no loadable segment (PT_LOAD)");
}

test "an unknown header type is refused with its index and type in hex" {
    try expectRefused(.x86_64, image(.{ .extra = &.{ 4, 5, 0x6474e554 } }), head ++
        "  program header 2 has type 0x5, which a static executable does not carry\n" ++
        "  program header 3 has type 0x6474e554, which a static executable does not carry");
}

test "every finding is listed, in order" {
    const none = [_][]const u8{};
    const bytes = image(.{
        .etype = 3,
        .machine = 183,
        .load = false,
        .interp = "/lib/ld.so",
        .dynamic = &none,
        .extra = &.{5},
    });
    try expectRefused(.x86_64, bytes, head ++
        "  ELF type 3 (ET_DYN), want ET_EXEC\n" ++
        "  machine 183, want EM_X86_64 (62)\n" ++
        "  a program interpreter (PT_INTERP): /lib/ld.so\n" ++
        "  a dynamic section (PT_DYNAMIC) needing nothing\n" ++
        "  no loadable segment (PT_LOAD)\n" ++
        "  program header 2 has type 0x5, which a static executable does not carry");
}

test "a file that is not ELF is refused alone" {
    try expectRefused(.x86_64, "#!/bin/sh\necho hi\n", head ++ "  not an ELF file");
    try expectRefused(.x86_64, "", head ++ "  not an ELF file");
}

test "a 32-bit ELF file is refused alone" {
    try expectRefused(.x86_64, image(.{ .class = 1 }), head ++ "  not a 64-bit little-endian ELF file");
}

test "a big-endian ELF file is refused alone" {
    var b = Buf.empty;
    b.appendSlice(A, image(.{})) catch unreachable;
    b.items[5] = 2;
    try expectRefused(.x86_64, b.items, head ++ "  not a 64-bit little-endian ELF file");
}

test "a file cut inside the ELF header is a reader error" {
    try expectRefused(.x86_64, image(.{})[0..40], head ++ "  unreadable ELF file: a header lies outside the file");
}

test "a file cut inside the program header table is a reader error" {
    try expectRefused(.x86_64, image(.{ .extra = &.{4} })[0 .. 64 + 56 + 20], head ++
        "  unreadable ELF file: a header lies outside the file");
}

test "an interpreter or a dynamic segment outside the file is a reader error" {
    const needed = [_][]const u8{"libc.so.6"};
    const full = image(.{ .interp = "/lib/ld.so", .dynamic = &needed });
    try expectRefused(.x86_64, full[0 .. full.len - 40], head ++
        "  unreadable ELF file: a segment lies outside the file");
    try expectRefused(.x86_64, full[0 .. 64 + 56 * 3 + 5], head ++
        "  unreadable ELF file: a segment lies outside the file");
}

test "a program header size that is not 56 is a reader error" {
    var b = Buf.empty;
    b.appendSlice(A, image(.{})) catch unreachable;
    b.items[54] = 32;
    try expectRefused(.x86_64, b.items, head ++ "  unreadable ELF file: program headers are not 56 bytes");
}

test "a DT_STRTAB outside every loadable segment is a reader error" {
    const needed = [_][]const u8{"libc.so.6"};
    try expectRefused(.x86_64, image(.{ .load = false, .dynamic = &needed }), head ++
        "  unreadable ELF file: DT_STRTAB lies in no loadable segment");
}

test "the reader returns the header, the program headers, the interpreter and the needed names" {
    const needed = [_][]const u8{ "liba.so", "libb.so" };
    const img = try elf.readProgramHeaders(A, image(.{ .interp = "/lib/ld.so", .dynamic = &needed }));
    try t.expectEqual(@as(u16, 2), img.etype);
    try t.expectEqual(@as(u16, 62), img.machine);
    try t.expectEqual(base + 0x1000, img.entry);
    try t.expectEqual(@as(usize, 3), img.phdrs.len);
    try t.expectEqual(@as(u32, 1), img.phdrs[0].ptype);
    try t.expectEqual(@as(u32, 5), img.phdrs[0].flags);
    try t.expectEqual(base, img.phdrs[0].vaddr);
    try t.expectEqual(@as(u64, 0), img.phdrs[0].offset);
    try t.expect(img.phdrs[0].filesz == img.phdrs[0].memsz);
    try t.expectEqualStrings("/lib/ld.so", img.interp.?);
    try t.expect(img.has_dynamic);
    try t.expectEqual(@as(usize, 2), img.needed.len);
    try t.expectEqualStrings("liba.so", img.needed[0]);
    try t.expectEqualStrings("libb.so", img.needed[1]);
}

test "the result JSON of a success" {
    const json = try se.resultJson(A, .{ .ok = true, .message = "fine" });
    try t.expectEqualStrings("{\"version\":1,\"data\":{\"status\":\"success\",\"message\":\"fine\"}}\n", json);
}

test "the result JSON of a failure escapes lines, quotes, backslashes and control bytes" {
    const json = try se.resultJson(A, .{ .ok = false, .message = "a\n  \"b\"\\c\td" });
    try t.expectEqualStrings(
        "{\"version\":1,\"data\":{\"status\":\"failure\",\"message\":\"a\\n  \\\"b\\\"\\\\c\\u0009d\"}}\n",
        json,
    );
}

test "the command line: four arguments, and the machine is one of two" {
    const a = try se.parseArgs(&.{ "//x:y", "aarch64", "in", "out.json" });
    try t.expectEqualStrings("//x:y", a.label);
    try t.expectEqual(se.Machine.aarch64, a.machine);
    try t.expectEqualStrings("in", a.file);
    try t.expectEqualStrings("out.json", a.result);
    try t.expectEqual(se.Machine.x86_64, (try se.parseArgs(&.{ "l", "x86_64", "f", "r" })).machine);
}

test "the command line refuses an unknown machine" {
    try t.expectError(error.UnknownMachine, se.parseArgs(&.{ "l", "riscv64", "f", "r" }));
    try t.expectError(error.UnknownMachine, se.parseArgs(&.{ "l", "X86_64", "f", "r" }));
}

test "the command line refuses a wrong number of arguments" {
    try t.expectError(error.Usage, se.parseArgs(&.{ "l", "x86_64", "f" }));
    try t.expectError(error.Usage, se.parseArgs(&.{ "l", "x86_64", "f", "r", "extra" }));
    try t.expectError(error.Usage, se.parseArgs(&.{}));
}
