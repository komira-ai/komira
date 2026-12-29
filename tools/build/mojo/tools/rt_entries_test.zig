//! Unit tests of rt_entries.zig. The logic is tested directly on name lists and
//! table text; the readers and the command line are tested through ELF objects,
//! archives and shared objects built here byte by byte (`image`, `archive`:
//! native_elf_test.zig's builders are in another module, so these are a small
//! copy of the parts these cases need: a symbol table, a dynamic section).
const std = @import("std");
const R = @import("rt_entries.zig");
const objects = @import("native_objects");
const t = std.testing;

const Buf = std.ArrayList(u8);

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

fn put(a: std.mem.Allocator, b: *Buf, comptime T: type, v: T) !void {
    var x: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &x, v, .little);
    try b.appendSlice(a, &x);
}

const Spec = struct { name: []const u8, bind: u8 = 1, defined: bool = true };

const Section = struct { type: u32, offset: usize, size: usize, link: u32 };

fn shdr(a: std.mem.Allocator, b: *Buf, s: Section) !void {
    try put(a, b, u32, 0);
    try put(a, b, u32, s.type);
    try put(a, b, u64, 0);
    try put(a, b, u64, 0);
    try put(a, b, u64, s.offset);
    try put(a, b, u64, s.size);
    try put(a, b, u32, s.link);
    try put(a, b, u32, 0);
    try put(a, b, u64, 8);
    try put(a, b, u64, 0);
}

/// A relocatable object (.symtab) or a shared object (.dynamic, .dynsym) whose
/// symbol table holds `specs`.
fn image(a: std.mem.Allocator, shared: bool, specs: []const Spec) ![]const u8 {
    var strs = Buf.empty;
    try strs.append(a, 0);
    var syms = Buf.empty;
    try syms.appendNTimes(a, 0, 24);
    for (specs) |s| {
        try put(a, &syms, u32, @intCast(strs.items.len));
        try strs.appendSlice(a, s.name);
        try strs.append(a, 0);
        try syms.append(a, s.bind << 4 | 2);
        try syms.append(a, 0);
        try put(a, &syms, u16, if (s.defined) 1 else 0);
        try put(a, &syms, u64, 0);
        try put(a, &syms, u64, 0);
    }
    var body = Buf.empty;
    var secs = std.ArrayList(Section).empty;
    try secs.append(a, .{ .type = 0, .offset = 0, .size = 0, .link = 0 });
    const strndx: u32 = if (shared) 3 else 2;
    if (shared) try secs.append(a, .{ .type = 6, .offset = 64, .size = 16, .link = strndx });
    if (shared) try body.appendNTimes(a, 0, 16); // DT_NULL
    try secs.append(a, .{ .type = if (shared) 11 else 2, .offset = 64 + body.items.len, .size = syms.items.len, .link = strndx });
    try body.appendSlice(a, syms.items);
    try secs.append(a, .{ .type = 3, .offset = 64 + body.items.len, .size = strs.items.len, .link = 0 });
    try body.appendSlice(a, strs.items);
    while (body.items.len % 8 != 0) try body.append(a, 0);

    var out = Buf.empty;
    try out.appendSlice(a, "\x7fELF\x02\x01\x01");
    try out.appendNTimes(a, 0, 9);
    try put(a, &out, u16, if (shared) 3 else 1);
    try out.appendNTimes(a, 0, 22);
    try put(a, &out, u64, 64 + body.items.len);
    try out.appendNTimes(a, 0, 10);
    try put(a, &out, u16, 64);
    try put(a, &out, u16, @intCast(secs.items.len));
    try out.appendNTimes(a, 0, 2);
    try out.appendSlice(a, body.items);
    for (secs.items) |s| try shdr(a, &out, s);
    return out.items;
}

fn archive(a: std.mem.Allocator, members: []const []const u8) ![]const u8 {
    var out = Buf.empty;
    try out.appendSlice(a, "!<arch>\n");
    for (members, 0..) |m, i| {
        const name = try std.fmt.allocPrint(a, "m{d}.o/", .{i});
        const hdr = try std.fmt.allocPrint(a, "{s: <16}{s: <12}{s: <6}{s: <6}{s: <8}{d: <10}`\n", .{ name, "0", "0", "0", "644", m.len });
        try out.appendSlice(a, hdr);
        try out.appendSlice(a, m);
        if (m.len & 1 == 1) try out.append(a, '\n');
    }
    return out.items;
}

fn names(comptime list: []const []const u8) []const []const u8 {
    return list;
}

fn expectLines(want: []const u8, got: []const []const u8) !void {
    var out = Buf.empty;
    defer out.deinit(t.allocator);
    for (got) |l| {
        try out.appendSlice(t.allocator, l);
        try out.append(t.allocator, '\n');
    }
    try t.expectEqualStrings(want, out.items);
}

const table_text =
    "# the entries\n" ++
    "\n" ++
    "tag\tmojo/v1.1.0\n" ++
    "KGEN_CompilerRT_AlignedAlloc\tstatic\tMojo/lib/CompilerRT/Memory.cpp:37\n" ++
    "KGEN_CompilerRT_AsyncRT_Execute\truntime\tMojo/lib/CompilerRT/AsyncRT.cpp:127\n" ++
    "KGEN_CompilerRT_Free\tstatic\tMojo/lib/CompilerRT/Memory.cpp:60\n" ++
    "\n";

fn table(a: std.mem.Allocator, text: []const u8) !R.Table {
    return switch (try R.parseTable(a, text)) {
        .ok => |x| x,
        .err => |m| {
            std.debug.print("{s}\n", .{m});
            return error.TestUnexpectedResult;
        },
    };
}

fn expectParseError(want: []const u8, text: []const u8) !void {
    var ar = arena();
    defer ar.deinit();
    switch (try R.parseTable(ar.allocator(), text)) {
        .ok => return error.TestUnexpectedResult,
        .err => |m| try t.expectEqualStrings(want, m),
    }
}

test "parseTable reads the tag and the rows, skipping comments and blank lines" {
    var ar = arena();
    defer ar.deinit();
    const tb = try table(ar.allocator(), table_text);
    try t.expectEqualStrings("mojo/v1.1.0", tb.tag);
    try t.expectEqual(@as(usize, 3), tb.rows.len);
    try t.expectEqualStrings("KGEN_CompilerRT_AsyncRT_Execute", tb.rows[1].name);
    try t.expectEqual(R.Kind.runtime, tb.rows[1].kind);
    try t.expectEqualStrings("Mojo/lib/CompilerRT/AsyncRT.cpp", tb.rows[1].path);
    try t.expectEqual(@as(u32, 127), tb.rows[1].line);
    const c = R.counts(tb);
    try t.expectEqual(@as(usize, 2), c.static);
    try t.expectEqual(@as(usize, 1), c.runtime);
}

test "parseTable refuses each malformed table with its line" {
    try expectParseError("entries.tsv:0: no tag line", "# nothing\n");
    try expectParseError("entries.tsv:2: a second tag line", "tag\ta\ntag\tb\n");
    try expectParseError("entries.tsv:1: the tag line has 3 fields, want 2", "tag\ta\tb\n");
    try expectParseError("entries.tsv:1: the tag is empty", "tag\t\n");
    try expectParseError("entries.tsv:2: kind dynamic is neither static nor runtime", "tag\ta\nKGEN_CompilerRT_A\tdynamic\tx.cpp:1\n");
    try expectParseError("entries.tsv:3: KGEN_CompilerRT_A is not sorted after KGEN_CompilerRT_B", "tag\ta\nKGEN_CompilerRT_B\tstatic\tx.cpp:1\nKGEN_CompilerRT_A\tstatic\tx.cpp:1\n");
    try expectParseError("entries.tsv:3: duplicate name KGEN_CompilerRT_A", "tag\ta\nKGEN_CompilerRT_A\tstatic\tx.cpp:1\nKGEN_CompilerRT_A\tstatic\tx.cpp:2\n");
    try expectParseError("entries.tsv:2: location x.cpp:0 is not <path>:<line> with a positive line number", "tag\ta\nKGEN_CompilerRT_A\tstatic\tx.cpp:0\n");
    try expectParseError("entries.tsv:2: location x.cpp:zz is not <path>:<line> with a positive line number", "tag\ta\nKGEN_CompilerRT_A\tstatic\tx.cpp:zz\n");
    try expectParseError("entries.tsv:2: location x.cpp is not <path>:<line>", "tag\ta\nKGEN_CompilerRT_A\tstatic\tx.cpp\n");
    try expectParseError("entries.tsv:2: a row has 2 fields, want 3", "tag\ta\nKGEN_CompilerRT_A\tstatic\n");
    try expectParseError("entries.tsv:2: a row has 4 fields, want 3", "tag\ta\nKGEN_CompilerRT_A\tstatic\tx.cpp:1\textra\n");
    try expectParseError("entries.tsv:2: name malloc does not start with KGEN_CompilerRT_", "tag\ta\nmalloc\tstatic\tx.cpp:1\n");
}

test "missingNames: a name the static runtime defines is satisfied" {
    var ar = arena();
    defer ar.deinit();
    const m = try R.missingNames(ar.allocator(), names(&.{ "KGEN_CompilerRT_Free", "KGEN_CompilerRT_Free" }), names(&.{ "KGEN_CompilerRT_Free", "KGEN_CompilerRT_Other" }), names(&.{"KGEN_CompilerRT_Free"}));
    try t.expectEqual(@as(usize, 0), m.missing.len);
    try t.expectEqual(@as(usize, 1), m.imported);
}

test "missingNames: a name the runtime does not define is ignored, even when undefined" {
    var ar = arena();
    defer ar.deinit();
    const m = try R.missingNames(ar.allocator(), names(&.{ "malloc", "KGEN_CompilerRT_Free" }), names(&.{"KGEN_CompilerRT_Free"}), names(&.{"KGEN_CompilerRT_Free"}));
    try t.expectEqual(@as(usize, 0), m.missing.len);
    try t.expectEqual(@as(usize, 1), m.imported);
}

test "missingNames: sorted and distinct" {
    var ar = arena();
    defer ar.deinit();
    const imp = names(&.{ "KGEN_CompilerRT_B", "KGEN_CompilerRT_A", "KGEN_CompilerRT_B" });
    const m = try R.missingNames(ar.allocator(), imp, imp, names(&.{}));
    try expectLines("KGEN_CompilerRT_A\nKGEN_CompilerRT_B\n", m.missing);
    try t.expectEqual(@as(usize, 2), m.imported);
}

test "missingReport: a name with a row names the file and the tag; one without says so" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const tb = try table(a, table_text);
    const got = try R.missingReport(a, "//p:prog", tb, names(&.{ "KGEN_CompilerRT_AsyncRT_Execute", "KGEN_CompilerRT_Zed" }));
    try t.expectEqualStrings(
        "static: //p:prog imports KGEN_CompilerRT_AsyncRT_Execute from the Mojo runtime; the static runtime (third_party/mojo_compiler_rt) does not define it (Mojo/lib/CompilerRT/AsyncRT.cpp at mojo/v1.1.0)\n" ++
            "static: //p:prog imports KGEN_CompilerRT_Zed from the Mojo runtime; the static runtime (third_party/mojo_compiler_rt) does not define it (no row in third_party/mojo_compiler_rt/entries.tsv)\n",
        got,
    );
    try t.expectEqualStrings(
        "rt_entries: //p:prog: every Mojo runtime entry point it imports is defined by the static runtime (3 imported)\n",
        try R.okLine(a, "//p:prog", 3),
    );
}

test "importedNames and definedNames read the symbol flags" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const syms = [_]objects.Sym{
        .{ .name = "und", .defined = false, .bind = .global, .vis = .default },
        .{ .name = "undweak", .defined = false, .bind = .weak, .vis = .default },
        .{ .name = "undlocal", .defined = false, .bind = .local, .vis = .default },
        .{ .name = "def", .defined = true, .bind = .global, .vis = .default },
        .{ .name = "defweak", .defined = true, .bind = .weak, .vis = .default },
        .{ .name = "deflocal", .defined = true, .bind = .local, .vis = .default },
    };
    try expectLines("und\nundweak\n", try R.importedNames(a, &syms));
    try expectLines("def\ndefweak\n", try R.definedNames(a, &syms));
}

test "goldenDiffs: agreeing inputs have no difference" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const tb = try table(a, table_text);
    const d = try R.goldenDiffs(
        a,
        tb,
        names(&.{ "KGEN_CompilerRT_AlignedAlloc", "KGEN_CompilerRT_Free", "memcpy" }),
        names(&.{ "KGEN_CompilerRT_AlignedAlloc", "KGEN_CompilerRT_AsyncRT_Execute", "KGEN_CompilerRT_Free", "printf" }),
        names(&.{ "KGEN_CompilerRT_Free", "KGEN_CompilerRT_AlignedAlloc", "KGEN_CompilerRT_Free", "malloc" }),
    );
    try t.expectEqual(@as(usize, 0), d.len);
}

test "goldenDiffs: each direction of each comparison, sorted" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const tb = try table(a, table_text);
    // The archive lacks Free and has Extra; the objects lack AlignedAlloc and
    // import Other; the runtime has Newer (no row) and lacks AsyncRT_Execute.
    const d = try R.goldenDiffs(
        a,
        tb,
        names(&.{ "KGEN_CompilerRT_AlignedAlloc", "KGEN_CompilerRT_Extra" }),
        names(&.{ "KGEN_CompilerRT_Newer", "KGEN_CompilerRT_Free" }),
        names(&.{ "KGEN_CompilerRT_Free", "KGEN_CompilerRT_Other" }),
    );
    try expectLines(
        "golden: KGEN_CompilerRT_AlignedAlloc is a static row but no fixture object imports it\n" ++
            "golden: KGEN_CompilerRT_AsyncRT_Execute is a runtime row but no runtime library defines it\n" ++
            "golden: KGEN_CompilerRT_Free is a static row but the archive does not define it\n" ++
            "golden: a fixture object imports KGEN_CompilerRT_Other but it is no static row\n" ++
            "golden: the Mojo runtime defines KGEN_CompilerRT_Newer but entries.tsv has no row for it\n" ++
            "golden: the archive defines KGEN_CompilerRT_Extra but it is no static row\n",
        d,
    );
}

// ---- through the readers and the command line

const Fx = struct {
    tmp: std.testing.TmpDir,
    dir: []const u8,
    a: std.mem.Allocator,

    fn init(a: std.mem.Allocator) !Fx {
        const tmp = std.testing.tmpDir(.{});
        return .{ .tmp = tmp, .dir = try tmp.dir.realpathAlloc(a, "."), .a = a };
    }

    fn file(f: *Fx, name: []const u8, data: []const u8) ![]const u8 {
        try f.tmp.dir.writeFile(.{ .sub_path = name, .data = data });
        return std.fs.path.join(f.a, &.{ f.dir, name });
    }

    fn path(f: *Fx, name: []const u8) ![]const u8 {
        return std.fs.path.join(f.a, &.{ f.dir, name });
    }

    fn exists(f: *Fx, name: []const u8) bool {
        f.tmp.dir.access(name, .{}) catch return false;
        return true;
    }
};

const entries_tsv =
    "tag\tmojo/v1.1.0\n" ++
    "KGEN_CompilerRT_AlignedAlloc\tstatic\tMojo/lib/CompilerRT/Memory.cpp:37\n" ++
    "KGEN_CompilerRT_AsyncRT_Execute\truntime\tMojo/lib/CompilerRT/AsyncRT.cpp:127\n" ++
    "\n";

const Files = struct { obj: []const u8, obj_exec: []const u8, lib: []const u8, rt: []const u8 };

/// `p.o` imports AlignedAlloc and malloc; `px.o` also imports AsyncRT_Execute;
/// `rt.a` defines AlignedAlloc; `librt.so` defines AlignedAlloc, AsyncRT_Execute
/// (weak) and has Hidden undefined.
fn fixtureFiles(f: *Fx) !Files {
    const a = f.a;
    const obj = try f.file("p.o", try image(a, false, &.{
        .{ .name = "KGEN_CompilerRT_AlignedAlloc", .defined = false },
        .{ .name = "malloc", .defined = false },
        .{ .name = "main" },
    }));
    const obj_exec = try f.file("px.o", try image(a, false, &.{
        .{ .name = "KGEN_CompilerRT_AlignedAlloc", .defined = false },
        .{ .name = "KGEN_CompilerRT_AsyncRT_Execute", .defined = false },
    }));
    const lib = try f.file("rt.a", try archive(a, &.{try image(a, false, &.{.{ .name = "KGEN_CompilerRT_AlignedAlloc" }})}));
    const rt = try f.file("librt.so", try image(a, true, &.{
        .{ .name = "KGEN_CompilerRT_AlignedAlloc" },
        .{ .name = "KGEN_CompilerRT_AsyncRT_Execute", .bind = 2 },
        .{ .name = "KGEN_CompilerRT_Hidden", .defined = false },
    }));
    return .{ .obj = obj, .obj_exec = obj_exec, .lib = lib, .rt = rt };
}

test "check: green when the archive defines what the object imports from the runtime" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var f = try Fx.init(a);
    defer f.tmp.cleanup();
    const x = try fixtureFiles(&f);
    const tsv = try f.file("e.tsv", entries_tsv);
    const g = try R.run(a, &.{ "check", "--program", "//p:prog", "--object", x.obj, "--archive", x.lib, "--entries", tsv, "--runtime", x.rt, "--out", try f.path("marker") });
    try t.expectEqualStrings("", g.stderr);
    try t.expectEqual(@as(u8, 0), g.code);
    try t.expectEqualStrings(
        "rt_entries: //p:prog: every Mojo runtime entry point it imports is defined by the static runtime (1 imported)\n",
        try f.tmp.dir.readFileAlloc(a, "marker", 1 << 20),
    );
}

test "check: an unwritable marker exits 2 naming it" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var f = try Fx.init(a);
    defer f.tmp.cleanup();
    const x = try fixtureFiles(&f);
    const tsv = try f.file("e.tsv", entries_tsv);
    const out = try f.path("no/such/dir/marker");
    const o = try R.run(a, &.{ "check", "--program", "p", "--object", x.obj, "--archive", x.lib, "--entries", tsv, "--runtime", x.rt, "--out", out });
    try t.expectEqual(@as(u8, 2), o.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "rt_entries: cannot write {s}: FileNotFound\n", .{out}), o.stderr);
}

test "check: red names the missing entry point, its source file and the tag; nothing written" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var f = try Fx.init(a);
    defer f.tmp.cleanup();
    const x = try fixtureFiles(&f);
    const out = try f.path("marker");
    const tsv = try f.file("e.tsv", entries_tsv);
    const o = try R.run(a, &.{ "check", "--program", "//p:prog", "--object", x.obj_exec, "--archive", x.lib, "--entries", tsv, "--runtime", x.rt, "--out", out });
    try t.expectEqual(@as(u8, 1), o.code);
    try t.expectEqualStrings(
        "static: //p:prog imports KGEN_CompilerRT_AsyncRT_Execute from the Mojo runtime; the static runtime (third_party/mojo_compiler_rt) does not define it (Mojo/lib/CompilerRT/AsyncRT.cpp at mojo/v1.1.0)\n",
        o.stderr,
    );
    try t.expect(!f.exists("marker"));
    // The same program against a table with no row for it.
    const bare = try f.file("bare.tsv", "tag\tmojo/v1.1.0\n");
    const n = try R.run(a, &.{ "check", "--program", "//p:prog", "--object", x.obj_exec, "--archive", x.lib, "--entries", bare, "--runtime", x.rt, "--out", out });
    try t.expectEqual(@as(u8, 1), n.code);
    try t.expectEqualStrings(
        "static: //p:prog imports KGEN_CompilerRT_AsyncRT_Execute from the Mojo runtime; the static runtime (third_party/mojo_compiler_rt) does not define it (no row in third_party/mojo_compiler_rt/entries.tsv)\n",
        n.stderr,
    );
    try t.expect(!f.exists("marker"));
}

test "check: a malformed table is refused with exit 1" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var f = try Fx.init(a);
    defer f.tmp.cleanup();
    const x = try fixtureFiles(&f);
    const tsv = try f.file("e.tsv", "KGEN_CompilerRT_A\tstatic\tx.cpp:1\n");
    const o = try R.run(a, &.{ "check", "--program", "//p:prog", "--object", x.obj, "--archive", x.lib, "--entries", tsv, "--runtime", x.rt, "--out", try f.path("marker") });
    try t.expectEqual(@as(u8, 1), o.code);
    try t.expectEqualStrings("rt_entries: entries.tsv:0: no tag line\n", o.stderr);
}

test "golden: green writes the counts" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var f = try Fx.init(a);
    defer f.tmp.cleanup();
    const x = try fixtureFiles(&f);
    const tsv = try f.file("e.tsv", entries_tsv);
    const g = try R.run(a, &.{ "golden", "--entries", tsv, "--archive", x.lib, "--runtime", x.rt, "--object", x.obj, "--out", try f.path("marker") });
    try t.expectEqualStrings("", g.stderr);
    try t.expectEqual(@as(u8, 0), g.code);
    try t.expectEqualStrings("rt_entries golden: 1 static rows, 1 runtime rows\n", try f.tmp.dir.readFileAlloc(a, "marker", 1 << 20));
}

test "golden: differences are listed sorted and nothing is written" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var f = try Fx.init(a);
    defer f.tmp.cleanup();
    const x = try fixtureFiles(&f);
    const bad = try f.file("bad.tsv", "tag\tmojo/v1.1.0\nKGEN_CompilerRT_AlignedAlloc\tstatic\tMemory.cpp:1\nKGEN_CompilerRT_Zed\tstatic\tMemory.cpp:2\n");
    const e = try R.run(a, &.{ "golden", "--entries", bad, "--archive", x.lib, "--runtime", x.rt, "--object", x.obj, "--out", try f.path("marker") });
    try t.expectEqual(@as(u8, 1), e.code);
    try t.expectEqualStrings(
        "golden: KGEN_CompilerRT_Zed is a static row but no fixture object imports it\n" ++
            "golden: KGEN_CompilerRT_Zed is a static row but the archive does not define it\n" ++
            "golden: the Mojo runtime defines KGEN_CompilerRT_AsyncRT_Execute but entries.tsv has no row for it\n",
        e.stderr,
    );
    try t.expect(!f.exists("marker"));
}

test "unreadable and non-ELF inputs exit 2 naming the file" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var f = try Fx.init(a);
    defer f.tmp.cleanup();
    const x = try fixtureFiles(&f);
    const tsv = try f.file("e.tsv", entries_tsv);
    const out = try f.path("marker");
    const junk = try f.file("junk.o", "this is not an ELF file at all, and it is long enough to have a header....................");
    const missing = try f.path("nope.o");
    const o1 = try R.run(a, &.{ "check", "--program", "p", "--object", junk, "--archive", x.lib, "--entries", tsv, "--runtime", x.rt, "--out", out });
    try t.expectEqual(@as(u8, 2), o1.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "rt_entries: {s}: not an ELF file\n", .{junk}), o1.stderr);
    const o2 = try R.run(a, &.{ "check", "--program", "p", "--object", missing, "--archive", x.lib, "--entries", tsv, "--runtime", x.rt, "--out", out });
    try t.expectEqual(@as(u8, 2), o2.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "rt_entries: cannot read {s}: FileNotFound\n", .{missing}), o2.stderr);
    const o3 = try R.run(a, &.{ "check", "--program", "p", "--object", x.obj, "--archive", junk, "--entries", tsv, "--runtime", x.rt, "--out", out });
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "rt_entries: {s}: not an ar archive\n", .{junk}), o3.stderr);
    const o4 = try R.run(a, &.{ "check", "--program", "p", "--object", x.obj, "--archive", x.lib, "--entries", tsv, "--runtime", junk, "--out", out });
    try t.expectEqual(@as(u8, 2), o4.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "rt_entries: {s}: not an ELF file\n", .{junk}), o4.stderr);
}

test "usage errors exit 2 with the usage lines" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const usage =
        "usage: rt_entries check --program <label> --object <file.o> --archive <lib.a> --entries <entries.tsv> --runtime <lib.so> [--runtime <lib.so>...] --out <marker>\n" ++
        "       rt_entries golden --entries <entries.tsv> --archive <lib.a> --runtime <lib.so>... --object <file.o>... --out <marker>\n";
    const bad = [_][]const []const u8{
        &.{},
        &.{"frobnicate"},
        &.{"check"},
        &.{ "check", "--program" },
        &.{ "check", "--bogus", "x" },
        &.{ "check", "--program", "p", "--program", "q", "--object", "o", "--archive", "a", "--entries", "e", "--runtime", "r", "--out", "m" },
        &.{ "check", "--program", "p", "--object", "o", "--object", "o2", "--archive", "a", "--entries", "e", "--runtime", "r", "--out", "m" },
        &.{ "golden", "--program", "p", "--object", "o", "--archive", "a", "--entries", "e", "--runtime", "r", "--out", "m" },
        &.{ "golden", "--archive", "a", "--entries", "e", "--runtime", "r", "--out", "m" },
    };
    for (bad) |argv| {
        const o = try R.run(a, argv);
        try t.expectEqual(@as(u8, 2), o.code);
        try t.expectEqualStrings(usage, o.stderr);
    }
}
