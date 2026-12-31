//! Unit tests of threads_probe.zig. `judge` is tested on symbol lists; `run`
//! through relocatable objects built here byte by byte (`object`: a symbol
//! table and its string table, as rt_entries_test.zig builds them), written to
//! a test's own temporary directory.
const std = @import("std");
const P = @import("threads_probe.zig");
const objects = @import("native_objects");
const t = std.testing;

const Buf = std.ArrayList(u8);

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

fn def(name: []const u8) objects.Sym {
    return .{ .name = name, .defined = true, .bind = .local, .vis = .default };
}

fn und(name: []const u8) objects.Sym {
    return .{ .name = name, .defined = false, .bind = .global, .vis = .default };
}

const walk = "lowering::cut_walk::_walk";
const node = "lowering::cut_walk::_walk_node";
const range = "lowering::cut_walk::_walk_range";
const group = [_][]const u8{ walk, node, range };

test "isOf: the bare name, or the name before its signature or parameters" {
    try t.expect(P.isOf(walk, walk));
    try t.expect(P.isOf(walk ++ "(lowering::cut_state::_Cutter)", walk));
    try t.expect(P.isOf(walk ++ "[1]", walk));
    try t.expect(!P.isOf(node ++ "(x)", walk));
    try t.expect(!P.isOf(walk ++ "_x", walk));
    try t.expect(!P.isOf("lowering::cut_walk::_wal", walk));
}

test "stateOf: a definition wins over a reference; neither is absent" {
    const syms = [_]objects.Sym{ und(walk ++ "(a)"), def(walk ++ "(b)"), und(node ++ "(a)") };
    try t.expectEqual(P.State.defined, P.stateOf(&syms, walk));
    try t.expectEqual(P.State.referenced, P.stateOf(&syms, node));
    try t.expectEqual(P.State.absent, P.stateOf(&syms, range));
}

test "judge dropped: green on the fault, a reference and no definition" {
    var ar = arena();
    defer ar.deinit();
    const syms = [_]objects.Sym{ def("lowering::cut_walk::cut_plan(x)"), und(walk ++ "(x)") };
    const v = try P.judge(ar.allocator(), &syms, &group, .dropped);
    try t.expect(v.green);
    try t.expectEqualStrings(walk ++ "\treferenced\n" ++ node ++ "\tabsent\n" ++ range ++ "\tabsent\n", v.text);
}

test "judge dropped: red when every function is defined, saying how to raise the count" {
    var ar = arena();
    defer ar.deinit();
    const syms = [_]objects.Sym{ def(walk ++ "(x)"), def(node ++ "(x)"), def(range ++ "(x)") };
    const v = try P.judge(ar.allocator(), &syms, &group, .dropped);
    try t.expect(!v.green);
    try t.expectEqualStrings(
        walk ++ "\tdefined\n" ++ node ++ "\tdefined\n" ++ range ++ "\tdefined\n" ++
            "expected dropped: Mojo now defines this group when it compiles on every thread: set " ++
            "ABI_LIB_COMPILE_THREADS to 0 in tools/build/mojo/compile.bzl and this probe's `expect` to " ++
            "\"defined\"; the RTLD_NOW gates of the library then hold the new value.\n",
        v.text,
    );
}

test "judge dropped: red when only part of the group is defined" {
    var ar = arena();
    defer ar.deinit();
    const syms = [_]objects.Sym{ def(walk ++ "(x)"), und(node ++ "(x)") };
    const v = try P.judge(ar.allocator(), &syms, &group, .dropped);
    try t.expect(!v.green);
    try t.expectEqualStrings(
        walk ++ "\tdefined\n" ++ node ++ "\treferenced\n" ++ range ++ "\tabsent\n" ++
            "expected dropped: Some of the group is defined and some is not: the fault has changed " ++
            "shape. Keep ABI_LIB_COMPILE_THREADS at 1 and look at the object before changing this probe.\n",
        v.text,
    );
}

test "judge: a group the object neither defines nor references is red under both expectations" {
    var ar = arena();
    defer ar.deinit();
    const syms = [_]objects.Sym{ def("lowering::cut_walk::cut_plan(x)"), und("memcpy") };
    const stale = "The object neither defines nor references any of these functions: the names no longer " ++
        "name the group (renamed or moved?); name the functions the library's object calls.\n";
    const absent = walk ++ "\tabsent\n" ++ node ++ "\tabsent\n" ++ range ++ "\tabsent\n";
    const d = try P.judge(ar.allocator(), &syms, &group, .dropped);
    try t.expect(!d.green);
    try t.expectEqualStrings(absent ++ "expected dropped: " ++ stale, d.text);
    const e = try P.judge(ar.allocator(), &syms, &group, .defined);
    try t.expect(!e.green);
    try t.expectEqualStrings(absent ++ "expected defined: " ++ stale, e.text);
}

test "judge defined: green when every function is defined" {
    var ar = arena();
    defer ar.deinit();
    const syms = [_]objects.Sym{ def(walk ++ "(x)"), def(node ++ "(x)"), def(range ++ "(x)") };
    const v = try P.judge(ar.allocator(), &syms, &group, .defined);
    try t.expect(v.green);
    try t.expectEqualStrings(walk ++ "\tdefined\n" ++ node ++ "\tdefined\n" ++ range ++ "\tdefined\n", v.text);
}

test "judge defined: red on the fault, saying to keep the count at 1" {
    var ar = arena();
    defer ar.deinit();
    const syms = [_]objects.Sym{ und(walk ++ "(x)"), def(node ++ "(x)"), def(range ++ "(x)") };
    const v = try P.judge(ar.allocator(), &syms, &group, .defined);
    try t.expect(!v.green);
    try t.expectEqualStrings(
        walk ++ "\treferenced\n" ++ node ++ "\tdefined\n" ++ range ++ "\tdefined\n" ++
            "expected defined: Compiled on every thread, the object does not define the whole group: " ++
            "keep ABI_LIB_COMPILE_THREADS (tools/build/mojo/compile.bzl) at 1.\n",
        v.text,
    );
}

fn put(a: std.mem.Allocator, b: *Buf, comptime T: type, v: T) !void {
    var x: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &x, v, .little);
    try b.appendSlice(a, &x);
}

const Spec = struct { name: []const u8, defined: bool };

fn shdr(a: std.mem.Allocator, b: *Buf, typ: u32, offset: usize, size: usize, link: u32) !void {
    try put(a, b, u32, 0);
    try put(a, b, u32, typ);
    try put(a, b, u64, 0);
    try put(a, b, u64, 0);
    try put(a, b, u64, offset);
    try put(a, b, u64, size);
    try put(a, b, u32, link);
    try put(a, b, u32, 0);
    try put(a, b, u64, 8);
    try put(a, b, u64, 0);
}

/// A relocatable object whose .symtab holds `specs` (global functions).
fn object(a: std.mem.Allocator, specs: []const Spec) ![]const u8 {
    var strs = Buf.empty;
    try strs.append(a, 0);
    var syms = Buf.empty;
    try syms.appendNTimes(a, 0, 24);
    for (specs) |s| {
        try put(a, &syms, u32, @intCast(strs.items.len));
        try strs.appendSlice(a, s.name);
        try strs.append(a, 0);
        try syms.append(a, 1 << 4 | 2);
        try syms.append(a, 0);
        try put(a, &syms, u16, if (s.defined) 1 else 0);
        try put(a, &syms, u64, 0);
        try put(a, &syms, u64, 0);
    }
    var body = Buf.empty;
    try body.appendSlice(a, syms.items);
    const str_at = 64 + body.items.len;
    try body.appendSlice(a, strs.items);
    while (body.items.len % 8 != 0) try body.append(a, 0);

    var out = Buf.empty;
    try out.appendSlice(a, "\x7fELF\x02\x01\x01");
    try out.appendNTimes(a, 0, 9);
    try put(a, &out, u16, 1);
    try out.appendNTimes(a, 0, 22);
    try put(a, &out, u64, 64 + body.items.len);
    try out.appendNTimes(a, 0, 10);
    try put(a, &out, u16, 64);
    try put(a, &out, u16, 3);
    try out.appendNTimes(a, 0, 2);
    try out.appendSlice(a, body.items);
    try shdr(a, &out, 0, 0, 0, 0);
    try shdr(a, &out, 2, 64, syms.items.len, 2);
    try shdr(a, &out, 3, str_at, strs.items.len, 0);
    return out.items;
}

fn path(a: std.mem.Allocator, dir: std.testing.TmpDir, name: []const u8) ![]const u8 {
    return std.fs.path.join(a, &.{ try dir.dir.realpathAlloc(a, "."), name });
}

test "run: green writes the report" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var dir = std.testing.tmpDir(.{});
    defer dir.cleanup();
    try dir.dir.writeFile(.{ .sub_path = "lib.o", .data = try object(a, &.{ .{ .name = "cut_plan(x)", .defined = true }, .{ .name = walk ++ "(x)", .defined = false } }) });
    const out = try path(a, dir, "report.txt");
    const o = try P.run(a, &.{ "--object", try path(a, dir, "lib.o"), "--expect", "dropped", "--function", walk, "--function", node, "--out", out });
    try t.expectEqualStrings("", o.stderr);
    try t.expectEqual(@as(u8, 0), o.code);
    const report = try std.fs.cwd().readFileAlloc(a, out, 1 << 16);
    try t.expectEqualStrings(walk ++ "\treferenced\n" ++ node ++ "\tabsent\n", report);
}

test "run: red exits 1 with the states and writes nothing" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var dir = std.testing.tmpDir(.{});
    defer dir.cleanup();
    try dir.dir.writeFile(.{ .sub_path = "lib.o", .data = try object(a, &.{.{ .name = walk ++ "(x)", .defined = false }}) });
    const obj = try path(a, dir, "lib.o");
    const out = try path(a, dir, "report.txt");
    const o = try P.run(a, &.{ "--object", obj, "--expect", "defined", "--function", walk, "--out", out });
    try t.expectEqual(@as(u8, 1), o.code);
    const want = try std.fmt.allocPrint(a, "threads_probe: {s}:\n" ++ walk ++ "\treferenced\nexpected defined: Compiled on every thread, the object does not define the whole group: keep ABI_LIB_COMPILE_THREADS (tools/build/mojo/compile.bzl) at 1.\n", .{obj});
    try t.expectEqualStrings(want, o.stderr);
    try t.expectError(error.FileNotFound, dir.dir.access("report.txt", .{}));
}

test "run: an unreadable object, a file that is not ELF and an unwritable report exit 2" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var dir = std.testing.tmpDir(.{});
    defer dir.cleanup();
    const missing = try path(a, dir, "missing.o");
    const m = try P.run(a, &.{ "--object", missing, "--expect", "dropped", "--function", walk, "--out", try path(a, dir, "r") });
    try t.expectEqual(@as(u8, 2), m.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "threads_probe: cannot read {s}: FileNotFound\n", .{missing}), m.stderr);

    try dir.dir.writeFile(.{ .sub_path = "text.o", .data = "not an object" });
    const text = try path(a, dir, "text.o");
    const n = try P.run(a, &.{ "--object", text, "--expect", "dropped", "--function", walk, "--out", try path(a, dir, "r") });
    try t.expectEqual(@as(u8, 2), n.code);
    try t.expect(std.mem.startsWith(u8, n.stderr, try std.fmt.allocPrint(a, "threads_probe: {s}: ", .{text})));

    try dir.dir.writeFile(.{ .sub_path = "lib.o", .data = try object(a, &.{.{ .name = walk ++ "(x)", .defined = false }}) });
    const unwritable = try path(a, dir, "no/such/dir/report.txt");
    const w = try P.run(a, &.{ "--object", try path(a, dir, "lib.o"), "--expect", "dropped", "--function", walk, "--out", unwritable });
    try t.expectEqual(@as(u8, 2), w.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "threads_probe: cannot write {s}: FileNotFound\n", .{unwritable}), w.stderr);
}

test "run: usage errors exit 2 with the usage line" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const usage = "usage: threads_probe --object <file.o> --expect defined|dropped --function <name>... --out <report>\n";
    const cases = [_][]const []const u8{
        &.{},
        &.{ "--object", "x.o", "--expect", "dropped", "--out", "r" },
        &.{ "--object", "x.o", "--expect", "maybe", "--function", walk, "--out", "r" },
        &.{ "--object", "x.o", "--expect", "dropped", "--function", walk },
        &.{ "--expect", "dropped", "--function", walk, "--out", "r" },
        &.{ "--object", "x.o", "--function", walk, "--out", "r" },
        &.{ "--object", "x.o", "--expect", "dropped", "--function", walk, "--out" },
        &.{ "--object", "x.o", "--expect", "dropped", "--function", walk, "--out", "r", "--thread", "1" },
    };
    for (cases) |argv| {
        const o = try P.run(a, argv);
        try t.expectEqual(@as(u8, 2), o.code);
        try t.expectEqualStrings(usage, o.stderr);
    }
}
