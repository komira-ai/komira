//! The object reading of `native_so` (native_so.zig): the symbols of every
//! member of a static archive, and a shared object's dynamic section and
//! dynamic symbol table with each symbol's version; and, for `static_elf`
//! (static_elf.zig), the program headers of an ELF file of any type, its
//! interpreter and the `DT_NEEDED` names its dynamic segment lists, read
//! through the program headers alone (`readProgramHeaders`), as the loader
//! reads them: a linked program may carry no section headers.
//!
//! 64-bit little-endian ELF is read here; a Mach-O file (a `.dylib`, an
//! object, or an archive of Mach-O objects) is read by native_macho.zig into
//! the same values, chosen by the file's magic, so every entry point below
//! takes either format. Anything else (another class, a thin archive, a
//! member that is not a relocatable object, an archive mixing the two
//! formats, a header or a name pointing outside its file) is an error naming
//! the file, never a skipped member: a reader that skips what it cannot read
//! cannot fail a check.

const std = @import("std");
const macho = @import("native_macho.zig");

pub const Alloc = std.mem.Allocator;

pub const Error = error{BadObject};

/// Why the last `Error.BadObject` was returned (the caller prints it).
pub var why: []const u8 = "";

pub fn bad(msg: []const u8) Error {
    why = msg;
    return Error.BadObject;
}

pub const Bind = enum { local, global, weak, unique, other };
pub const Vis = enum { default, internal, hidden, protected };

pub const Sym = struct {
    name: []const u8,
    /// Defined in this object (any section, or common); false when undefined.
    defined: bool,
    bind: Bind,
    vis: Vis,
    /// The version an undefined dynamic symbol needs (`GLIBC_2.14`), or the
    /// version a defined one has; null for none.
    version: ?[]const u8 = null,
    /// Mach-O: the install name of the library an undefined symbol of a
    /// dynamic library binds to (its two-level ordinal), or one of
    /// native_macho.zig's `lib_*` names; null in ELF and in objects.
    lib: ?[]const u8 = null,

    /// A name another object of the process can see: defined, not local,
    /// default or protected visibility.
    pub fn exported(s: Sym) bool {
        return s.defined and s.bind != .local and (s.vis == .default or s.vis == .protected);
    }
};

/// One version a shared object needs from one of its NEEDED files.
pub const Need = struct { file: []const u8, version: []const u8 };

pub const Format = enum { elf, macho };

/// What both readers read of a shared library. Mach-O fills `soname` with
/// the install name (LC_ID_DYLIB), `needed` with the loaded dylibs and
/// `runpath` with the LC_RPATH entries, and leaves the ELF-only fields
/// empty; the last three fields are Mach-O's alone.
pub const Shared = struct {
    format: Format = .elf,
    soname: ?[]const u8 = null,
    needed: []const []const u8 = &.{},
    runpath: []const []const u8 = &.{},
    rpath: []const []const u8 = &.{},
    /// DT_FLAGS, when the dynamic section has one.
    flags: ?u64 = null,
    /// DT_FLAGS_1, when the dynamic section has one.
    flags_1: ?u64 = null,
    /// A DT_SYMBOLIC entry.
    symbolic_tag: bool = false,
    syms: []const Sym = &.{},
    verneed: []const Need = &.{},
    /// Mach-O: the load command of each `needed` entry (LC_LOAD_DYLIB, or a
    /// weak, re-export, upward or lazy load), in the same order.
    load_cmds: []const u32 = &.{},
    /// Mach-O: the header's flags (MH_TWOLEVEL, MH_FORCE_FLAT, ...).
    mh_flags: u32 = 0,
    /// Mach-O: LC_BUILD_VERSION's platform (LC_VERSION_MIN_MACOSX: macOS).
    platform: ?u32 = null,
    /// Mach-O: the minimum OS version, dotted (`11.0`).
    minos: ?[]const u8 = null,
};

pub const DF_SYMBOLIC: u64 = 0x2;
pub const DF_BIND_NOW: u64 = 0x8;

const SHT_SYMTAB: u32 = 2;
const SHT_DYNAMIC: u32 = 6;
const SHT_DYNSYM: u32 = 11;
const SHT_GNU_VERDEF: u32 = 0x6ffffffd;
const SHT_GNU_VERNEED: u32 = 0x6ffffffe;
const SHT_GNU_VERSYM: u32 = 0x6fffffff;
const SHN_UNDEF: u16 = 0;

const DT_NULL: u64 = 0;
const DT_NEEDED: u64 = 1;
const DT_STRTAB: u64 = 5;
const DT_STRSZ: u64 = 10;
const DT_SONAME: u64 = 14;
const DT_RPATH: u64 = 15;
const DT_SYMBOLIC: u64 = 16;
const DT_RUNPATH: u64 = 29;
const DT_FLAGS: u64 = 30;
const DT_FLAGS_1: u64 = 0x6ffffffb;

pub const ET_REL: u16 = 1;
pub const ET_EXEC: u16 = 2;
pub const ET_DYN: u16 = 3;

fn rd(comptime T: type, b: []const u8, at: usize) Error!T {
    if (at > b.len or b.len - at < @sizeOf(T)) return bad("a header lies outside the file");
    return std.mem.readInt(T, b[at..][0..@sizeOf(T)], .little);
}

fn cstr(tab: []const u8, at: u64) Error![]const u8 {
    if (at >= tab.len) return bad("a name lies outside its string table");
    const s = tab[@intCast(at)..];
    const end = std.mem.indexOfScalar(u8, s, 0) orelse return bad("a name is not terminated in its string table");
    return s[0..end];
}

const Section = struct { type: u32, offset: usize, size: usize, link: u32, info: u32 };

const Elf = struct {
    b: []const u8,
    sections: []Section,

    fn open(alloc: Alloc, b: []const u8, want: []const u16) !Elf {
        if (b.len < 64 or !std.mem.eql(u8, b[0..4], "\x7fELF")) return bad("not an ELF file");
        if (b[4] != 2 or b[5] != 1) return bad("not 64-bit little-endian ELF");
        const e_type = try rd(u16, b, 16);
        if (std.mem.indexOfScalar(u16, want, e_type) == null) return bad("an ELF file of the wrong type (e_type)");
        const shoff: usize = @intCast(try rd(u64, b, 40));
        const shentsize = try rd(u16, b, 58);
        const shnum = try rd(u16, b, 60);
        if (shnum > 0 and shentsize != 64) return bad("section headers are not 64 bytes");
        const secs = try alloc.alloc(Section, shnum);
        for (secs, 0..) |*s, i| {
            const h = shoff + i * 64;
            s.* = .{
                .type = try rd(u32, b, h + 4),
                .offset = @intCast(try rd(u64, b, h + 24)),
                .size = @intCast(try rd(u64, b, h + 32)),
                .link = try rd(u32, b, h + 40),
                .info = try rd(u32, b, h + 44),
            };
        }
        return .{ .b = b, .sections = secs };
    }

    fn data(e: Elf, s: Section) Error![]const u8 {
        if (s.offset > e.b.len or e.b.len - s.offset < s.size) return bad("a section lies outside the file");
        return e.b[s.offset .. s.offset + s.size];
    }

    fn find(e: Elf, t: u32) ?Section {
        for (e.sections) |s| if (s.type == t) return s;
        return null;
    }

    fn strtab(e: Elf, s: Section) Error![]const u8 {
        if (s.link >= e.sections.len) return bad("a section links no string table");
        return e.data(e.sections[s.link]);
    }
};

fn bindOf(info: u8) Bind {
    return switch (info >> 4) {
        0 => .local,
        1 => .global,
        2 => .weak,
        10 => .unique,
        else => .other,
    };
}

fn visOf(other: u8) Vis {
    return switch (other & 3) {
        0 => .default,
        1 => .internal,
        2 => .hidden,
        else => .protected,
    };
}

/// The symbols of one symbol table section (index 0 skipped).
fn readSyms(alloc: Alloc, e: Elf, s: Section, skip_local: bool) ![]Sym {
    const raw = try e.data(s);
    const names = try e.strtab(s);
    if (raw.len % 24 != 0) return bad("a symbol table's size is not a multiple of 24");
    var out = std.ArrayList(Sym).empty;
    var k: usize = 24;
    while (k < raw.len) : (k += 24) {
        const info = raw[k + 4];
        const bind = bindOf(info);
        if (skip_local and bind == .local) continue;
        const shndx = try rd(u16, raw, k + 6);
        try out.append(alloc, .{
            .name = try cstr(names, try rd(u32, raw, k)),
            .defined = shndx != SHN_UNDEF,
            .bind = bind,
            .vis = visOf(raw[k + 5]),
        });
    }
    return out.toOwnedSlice(alloc);
}

/// A member's name: the header's, or, for a BSD long name (`#1/<n>`), the
/// first n bytes of the member, NUL-padded. Returns the name and how many of
/// the member's bytes it took.
fn memberName(h: []const u8, body: []const u8) Error!struct { []const u8, usize } {
    const name = std.mem.trimRight(u8, h[0..16], " ");
    if (!std.mem.startsWith(u8, name, "#1/")) return .{ name, 0 };
    const n = std.fmt.parseInt(usize, name[3..], 10) catch return bad("a BSD member name length is not a number");
    if (n > body.len) return bad("a BSD member name lies outside its member");
    return .{ std.mem.trimRight(u8, body[0..n], "\x00"), n };
}

/// Every non-local symbol of every member of a static archive (`!<arch>`),
/// in the System V layout (ELF members) or the BSD one (`#1/` long names,
/// `__.SYMDEF` symbol tables; Mach-O members). All members are one format.
pub fn readArchive(alloc: Alloc, b: []const u8) ![]Sym {
    if (b.len >= 8 and std.mem.eql(u8, b[0..8], "!<thin>\n")) return bad("a thin archive (its members are not in it)");
    if (b.len < 8 or !std.mem.eql(u8, b[0..8], "!<arch>\n")) return bad("not an ar archive");
    var out = std.ArrayList(Sym).empty;
    var at: usize = 8;
    var members: usize = 0;
    var first: Format = .elf;
    while (at < b.len) {
        if (b.len - at < 60) return bad("a member header lies outside the archive");
        const h = b[at .. at + 60];
        if (h[58] != '`' or h[59] != '\n') return bad("a member header has no terminator");
        const size_txt = std.mem.trimRight(u8, h[48..58], " ");
        const size = std.fmt.parseInt(usize, size_txt, 10) catch return bad("a member size is not a number");
        const start = at + 60;
        if (start > b.len or b.len - start < size) return bad("a member lies outside the archive");
        const name, const skip = try memberName(h, b[start .. start + size]);
        const special = std.mem.eql(u8, name, "/") or std.mem.eql(u8, name, "/SYM64/") or std.mem.eql(u8, name, "//") or
            std.mem.startsWith(u8, name, "__.SYMDEF");
        if (!special) {
            const body = b[start + skip .. start + size];
            const fmt: Format = if (macho.isMachO(body)) .macho else .elf;
            if (members > 0 and fmt != first) return bad("an archive mixing ELF and Mach-O members");
            first = fmt;
            if (fmt == .macho) {
                try out.appendSlice(alloc, try macho.readObject(alloc, body));
            } else {
                const e = try Elf.open(alloc, body, &.{ET_REL});
                if (e.find(SHT_SYMTAB)) |s| try out.appendSlice(alloc, try readSyms(alloc, e, s, true));
            }
            members += 1;
        }
        at = start + size + (size & 1);
    }
    if (members == 0) return bad("an archive with no members");
    return out.toOwnedSlice(alloc);
}

/// Every symbol of an object's or a linked program's static symbol table
/// (.symtab), locals included. A README program compiled to an object
/// (`mojo build --emit object`) has each C function it reaches as an
/// undefined symbol there. A file without a .symtab (a stripped program;
/// the programs `mojo build` links are) is an error, never an empty list:
/// a check that reads nothing cannot fail.
pub fn readProgram(alloc: Alloc, b: []const u8) ![]Sym {
    if (macho.isMachO(b)) return macho.readProgram(alloc, b);
    const e = try Elf.open(alloc, b, &.{ ET_REL, ET_EXEC, ET_DYN });
    const s = e.find(SHT_SYMTAB) orelse return bad("no .symtab (a stripped program): its symbols cannot be read");
    return readSyms(alloc, e, s, false);
}

/// A shared object's (or a dynamically linked program's) dynamic section,
/// its .dynsym (local symbols left out), and the versions it needs.
pub fn readShared(alloc: Alloc, b: []const u8) !Shared {
    if (macho.isMachO(b)) return macho.readShared(alloc, b);
    const e = try Elf.open(alloc, b, &.{ ET_DYN, ET_EXEC });
    var out = Shared{};
    const dyn = e.find(SHT_DYNAMIC) orelse return bad("no dynamic section");
    const draw = try e.data(dyn);
    const dstr = try e.strtab(dyn);
    var needed = std.ArrayList([]const u8).empty;
    var runpath = std.ArrayList([]const u8).empty;
    var rpath = std.ArrayList([]const u8).empty;
    var k: usize = 0;
    while (k + 16 <= draw.len) : (k += 16) {
        const tag = try rd(u64, draw, k);
        const val = try rd(u64, draw, k + 8);
        switch (tag) {
            DT_NULL => break,
            DT_NEEDED => try needed.append(alloc, try cstr(dstr, val)),
            DT_SONAME => out.soname = try cstr(dstr, val),
            DT_RUNPATH => try runpath.append(alloc, try cstr(dstr, val)),
            DT_RPATH => try rpath.append(alloc, try cstr(dstr, val)),
            DT_SYMBOLIC => out.symbolic_tag = true,
            DT_FLAGS => out.flags = val,
            DT_FLAGS_1 => out.flags_1 = val,
            else => {},
        }
    }
    out.needed = try needed.toOwnedSlice(alloc);
    out.runpath = try runpath.toOwnedSlice(alloc);
    out.rpath = try rpath.toOwnedSlice(alloc);

    const ds = e.find(SHT_DYNSYM) orelse return bad("no dynamic symbol table");
    const dstrtab = try e.strtab(ds);
    // Version index -> name: needed versions (vna_other), defined ones (vd_ndx).
    var names = std.AutoHashMap(u16, []const u8).init(alloc);
    var verneed = std.ArrayList(Need).empty;
    if (e.find(SHT_GNU_VERNEED)) |vn| {
        const v = try e.data(vn);
        const vs = try e.strtab(vn);
        var off: usize = 0;
        var n: u32 = 0;
        while (n < vn.info) : (n += 1) {
            const file = try cstr(vs, try rd(u32, v, off + 4));
            const cnt = try rd(u16, v, off + 2);
            var aux = off + try rd(u32, v, off + 8);
            var j: u16 = 0;
            while (j < cnt) : (j += 1) {
                const other = try rd(u16, v, aux + 6);
                const ver = try cstr(vs, try rd(u32, v, aux + 8));
                try names.put(other & 0x7fff, ver);
                try verneed.append(alloc, .{ .file = file, .version = ver });
                const next = try rd(u32, v, aux + 12);
                if (next == 0) break;
                aux += next;
            }
            const next = try rd(u32, v, off + 12);
            if (next == 0) break;
            off += next;
        }
    }
    if (e.find(SHT_GNU_VERDEF)) |vd| {
        const v = try e.data(vd);
        const vs = try e.strtab(vd);
        var off: usize = 0;
        var n: u32 = 0;
        while (n < vd.info) : (n += 1) {
            const ndx = try rd(u16, v, off + 4);
            const aux = off + try rd(u32, v, off + 12);
            try names.put(ndx & 0x7fff, try cstr(vs, try rd(u32, v, aux)));
            const next = try rd(u32, v, off + 16);
            if (next == 0) break;
            off += next;
        }
    }
    const versym: ?[]const u8 = if (e.find(SHT_GNU_VERSYM)) |s| try e.data(s) else null;

    const raw = try e.data(ds);
    if (raw.len % 24 != 0) return bad("the dynamic symbol table's size is not a multiple of 24");
    var syms = std.ArrayList(Sym).empty;
    var i: usize = 1;
    while (i * 24 < raw.len) : (i += 1) {
        const at = i * 24;
        const bind = bindOf(raw[at + 4]);
        if (bind == .local) continue;
        var s = Sym{
            .name = try cstr(dstrtab, try rd(u32, raw, at)),
            .defined = (try rd(u16, raw, at + 6)) != SHN_UNDEF,
            .bind = bind,
            .vis = visOf(raw[at + 5]),
        };
        if (versym) |vsym| {
            const idx = (try rd(u16, vsym, i * 2)) & 0x7fff;
            // 0 local, 1 the object's base (unversioned): no version name.
            if (idx >= 2) s.version = names.get(idx) orelse return bad("a symbol's version index names no version");
        }
        try syms.append(alloc, s);
    }
    out.syms = try syms.toOwnedSlice(alloc);
    out.verneed = try verneed.toOwnedSlice(alloc);
    return out;
}

/// `readShared`'s result, one line per entry: the dynamic section (SONAME,
/// NEEDED, RUNPATH, RPATH, SYMBOLIC, FLAGS, FLAGS_1), every needed version
/// (`VERNEED <file> <version>`), then every non-local dynamic symbol as
/// `DEF|UND <bind> <visibility> <name>[@<version>]`. A Mach-O library's
/// lines are its own: `INSTALL_NAME`, `LOAD`, `RPATH` (LC_RPATH), `FLAGS`
/// (the header's), `MINOS <platform> <version>`, then the symbols, each
/// undefined one with ` from <library>`.
pub fn writeShared(w: anytype, s: Shared) !void {
    if (s.format == .macho) return writeMachO(w, s);
    if (s.soname) |n| try w.print("SONAME {s}\n", .{n});
    for (s.needed) |n| try w.print("NEEDED {s}\n", .{n});
    for (s.runpath) |n| try w.print("RUNPATH {s}\n", .{n});
    for (s.rpath) |n| try w.print("RPATH {s}\n", .{n});
    if (s.symbolic_tag) try w.writeAll("SYMBOLIC\n");
    if (s.flags) |f| try w.print("FLAGS 0x{x}\n", .{f});
    if (s.flags_1) |f| try w.print("FLAGS_1 0x{x}\n", .{f});
    for (s.verneed) |n| try w.print("VERNEED {s} {s}\n", .{ n.file, n.version });
    for (s.syms) |y| {
        try w.print("{s} {s} {s} {s}", .{ if (y.defined) "DEF" else "UND", @tagName(y.bind), @tagName(y.vis), y.name });
        if (y.version) |v| try w.print("@{s}", .{v});
        try w.writeAll("\n");
    }
}

fn writeMachO(w: anytype, s: Shared) !void {
    if (s.soname) |n| try w.print("INSTALL_NAME {s}\n", .{n});
    for (s.needed, 0..) |n, i| {
        if (i < s.load_cmds.len and s.load_cmds[i] != macho.LC_LOAD_DYLIB) {
            try w.print("LOAD {s} ({s})\n", .{ n, macho.loadName(s.load_cmds[i]) });
        } else try w.print("LOAD {s}\n", .{n});
    }
    for (s.runpath) |n| try w.print("RPATH {s}\n", .{n});
    try w.print("FLAGS 0x{x}\n", .{s.mh_flags});
    if (s.minos) |v| try w.print("MINOS {d} {s}\n", .{ s.platform orelse 0, v });
    for (s.syms) |y| {
        try w.print("{s} {s} {s} {s}", .{ if (y.defined) "DEF" else "UND", @tagName(y.bind), @tagName(y.vis), y.name });
        if (y.lib) |l| try w.print(" from {s}", .{l});
        try w.writeAll("\n");
    }
}

pub const PT_NULL: u32 = 0;
pub const PT_LOAD: u32 = 1;
pub const PT_DYNAMIC: u32 = 2;
pub const PT_INTERP: u32 = 3;

/// One entry of the program header table.
pub const Phdr = struct { ptype: u32, flags: u32, offset: u64, vaddr: u64, filesz: u64, memsz: u64 };

/// What `readProgramHeaders` reads of an executable or shared object.
pub const Image = struct {
    etype: u16,
    machine: u16,
    entry: u64,
    phdrs: []const Phdr,
    /// The PT_INTERP path, when the table has one.
    interp: ?[]const u8 = null,
    /// A PT_DYNAMIC segment is present.
    has_dynamic: bool = false,
    /// The DT_NEEDED names of the PT_DYNAMIC segment, in order.
    needed: []const []const u8 = &.{},
};

/// The address `vaddr` of a loaded image as an offset in the file, through the
/// PT_LOAD segment that holds it; null when no segment does.
fn fileOffset(phdrs: []const Phdr, vaddr: u64) ?u64 {
    for (phdrs) |p| {
        if (p.ptype != PT_LOAD or vaddr < p.vaddr) continue;
        const rel = vaddr - p.vaddr;
        if (rel < p.filesz) return std.math.add(u64, p.offset, rel) catch null;
    }
    return null;
}

fn segment(b: []const u8, offset: u64, size: u64) Error![]const u8 {
    if (offset > b.len or b.len - offset < size) return bad("a segment lies outside the file");
    return b[@intCast(offset)..][0..@intCast(size)];
}

/// The ELF header and the program header table of a 64-bit little-endian
/// file of any type, with the PT_INTERP path and the DT_NEEDED names. The
/// section headers are not read (a linked program may have none): the
/// dynamic segment is found through its program header, and its string
/// table through DT_STRTAB (a virtual address) mapped back to the file by the
/// PT_LOAD segment holding it, as the dynamic loader finds it, sized by
/// DT_STRSZ when the section has one.
pub fn readProgramHeaders(alloc: Alloc, b: []const u8) !Image {
    if (b.len < 4 or !std.mem.eql(u8, b[0..4], "\x7fELF")) return bad("not an ELF file");
    if (b.len < 6 or b[4] != 2 or b[5] != 1) return bad("not 64-bit little-endian ELF");
    const phoff = try rd(u64, b, 32);
    const phentsize = try rd(u16, b, 54);
    const phnum = try rd(u16, b, 56);
    if (phnum > 0 and phentsize != 56) return bad("program headers are not 56 bytes");
    var out = Image{
        .etype = try rd(u16, b, 16),
        .machine = try rd(u16, b, 18),
        .entry = try rd(u64, b, 24),
        .phdrs = &.{},
    };
    const phdrs = try alloc.alloc(Phdr, phnum);
    for (phdrs, 0..) |*p, i| {
        const h = std.math.add(usize, @intCast(std.math.cast(usize, phoff) orelse return bad("a header lies outside the file")), i * 56) catch return bad("a header lies outside the file");
        p.* = .{
            .ptype = try rd(u32, b, h),
            .flags = try rd(u32, b, h + 4),
            .offset = try rd(u64, b, h + 8),
            .vaddr = try rd(u64, b, h + 16),
            .filesz = try rd(u64, b, h + 32),
            .memsz = try rd(u64, b, h + 40),
        };
    }
    out.phdrs = phdrs;
    for (phdrs) |p| switch (p.ptype) {
        PT_INTERP => {
            const seg = try segment(b, p.offset, p.filesz);
            out.interp = try cstr(seg, 0);
        },
        PT_DYNAMIC => {
            out.has_dynamic = true;
            const raw = try segment(b, p.offset, p.filesz);
            var strtab: ?u64 = null;
            var strsz: ?u64 = null;
            var names = std.ArrayList(u64).empty;
            var k: usize = 0;
            while (k + 16 <= raw.len) : (k += 16) {
                const tag = try rd(u64, raw, k);
                const val = try rd(u64, raw, k + 8);
                switch (tag) {
                    DT_NULL => break,
                    DT_NEEDED => try names.append(alloc, val),
                    DT_STRTAB => strtab = val,
                    DT_STRSZ => strsz = val,
                    else => {},
                }
            }
            if (names.items.len == 0) continue;
            const at = strtab orelse return bad("a dynamic section with DT_NEEDED has no DT_STRTAB");
            const off = fileOffset(phdrs, at) orelse return bad("DT_STRTAB lies in no loadable segment");
            const size = strsz orelse (if (off <= b.len) b.len - off else 0);
            const tab = try segment(b, off, size);
            var list = std.ArrayList([]const u8).empty;
            for (names.items) |n| try list.append(alloc, try cstr(tab, n));
            out.needed = try list.toOwnedSlice(alloc);
        },
        else => {},
    };
    return out;
}
