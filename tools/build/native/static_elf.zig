//! static_elf: holds a linked program to being one static ELF executable, the
//! validation of `mojo_binary(static = True)` (tools/build/mojo/static.bzl).
//!
//!   static_elf <label> <machine> <file> <result.json>
//!
//! `<machine>` is `x86_64` or `aarch64`. `<result.json>` is the validation
//! result Buck2 reads: `{"version":1,"data":{"status":...,"message":...}}`.
//! The status is "success" only when `<file>` is a 64-bit little-endian ELF
//! of type ET_EXEC for that machine, with no PT_INTERP, no PT_DYNAMIC, at
//! least one PT_LOAD, and only program header types the kernel handles for a
//! static executable (PT_LOAD, PT_NOTE, PT_PHDR, PT_TLS, PT_GNU_EH_FRAME,
//! PT_GNU_STACK, PT_GNU_RELRO, PT_GNU_PROPERTY, PT_NULL). Otherwise the
//! status is "failure" and the message lists every finding, one per line.
//!
//! Exit 0 for both verdicts (Buck2 fails the build on "failure"); exit 2 for a
//! usage error or a file that cannot be read or written.

const std = @import("std");
const elf = @import("native_elf.zig");

const Alloc = std.mem.Allocator;

pub const Machine = enum {
    x86_64,
    aarch64,

    fn number(m: Machine) u16 {
        return switch (m) {
            .x86_64 => 62,
            .aarch64 => 183,
        };
    }

    fn name(m: Machine) []const u8 {
        return switch (m) {
            .x86_64 => "EM_X86_64 (62)",
            .aarch64 => "EM_AARCH64 (183)",
        };
    }
};

pub const Verdict = struct { ok: bool, message: []const u8 };

const PT_NOTE: u32 = 4;
const PT_PHDR: u32 = 6;
const PT_TLS: u32 = 7;
const PT_GNU_EH_FRAME: u32 = 0x6474e550;
const PT_GNU_STACK: u32 = 0x6474e551;
const PT_GNU_RELRO: u32 = 0x6474e552;
const PT_GNU_PROPERTY: u32 = 0x6474e553;

/// A program header type a static executable may carry. PT_INTERP and
/// PT_DYNAMIC are not among them (they have findings of their own).
fn allowed(ptype: u32) bool {
    return switch (ptype) {
        elf.PT_NULL, elf.PT_LOAD, PT_NOTE, PT_PHDR, PT_TLS, PT_GNU_EH_FRAME, PT_GNU_STACK, PT_GNU_RELRO, PT_GNU_PROPERTY => true,
        else => false,
    };
}

fn typeName(etype: u16) []const u8 {
    return switch (etype) {
        elf.ET_EXEC => "ET_EXEC",
        elf.ET_DYN => "ET_DYN",
        elf.ET_REL => "ET_REL",
        else => "other",
    };
}

/// The verdict on the bytes of `name` (a file's basename) for `label`.
pub fn judge(alloc: Alloc, label: []const u8, machine: Machine, name: []const u8, bytes: []const u8) !Verdict {
    var out = std.ArrayList(u8).empty;
    const w = out.writer(alloc);
    var found: usize = 0;
    try w.print("static_elf: {s}: {s} is not a static program:\n", .{ label, name });
    const image = elf.readProgramHeaders(alloc, bytes) catch |err| switch (err) {
        error.OutOfMemory => return err,
        error.BadObject => {
            if (std.mem.eql(u8, elf.why, "not an ELF file")) {
                try w.writeAll("  not an ELF file\n");
            } else if (std.mem.eql(u8, elf.why, "not 64-bit little-endian ELF")) {
                try w.writeAll("  not a 64-bit little-endian ELF file\n");
            } else try w.print("  unreadable ELF file: {s}\n", .{elf.why});
            return .{ .ok = false, .message = std.mem.trimRight(u8, out.items, "\n") };
        },
    };
    if (image.etype != elf.ET_EXEC) {
        found += 1;
        try w.print("  ELF type {d} ({s}), want ET_EXEC\n", .{ image.etype, typeName(image.etype) });
    }
    if (image.machine != machine.number()) {
        found += 1;
        try w.print("  machine {d}, want {s}\n", .{ image.machine, machine.name() });
    }
    if (image.interp) |path| {
        found += 1;
        try w.print("  a program interpreter (PT_INTERP): {s}\n", .{path});
    }
    if (image.has_dynamic) {
        found += 1;
        try w.writeAll("  a dynamic section (PT_DYNAMIC) needing ");
        if (image.needed.len == 0) try w.writeAll("nothing");
        for (image.needed, 0..) |n, i| {
            if (i > 0) try w.writeAll(", ");
            try w.writeAll(n);
        }
        try w.writeAll("\n");
    }
    var loads: usize = 0;
    for (image.phdrs) |p| {
        if (p.ptype == elf.PT_LOAD) loads += 1;
    }
    if (loads == 0) {
        found += 1;
        try w.writeAll("  no loadable segment (PT_LOAD)\n");
    }
    for (image.phdrs, 0..) |p, i| {
        if (allowed(p.ptype) or p.ptype == elf.PT_INTERP or p.ptype == elf.PT_DYNAMIC) continue;
        found += 1;
        try w.print("  program header {d} has type 0x{x}, which a static executable does not carry\n", .{ i, p.ptype });
    }
    if (found == 0) {
        const msg = try std.fmt.allocPrint(
            alloc,
            "static_elf: {s}: {s} is one static ELF executable for {s}: no PT_INTERP, no PT_DYNAMIC, no DT_NEEDED",
            .{ label, name, @tagName(machine) },
        );
        return .{ .ok = true, .message = msg };
    }
    return .{ .ok = false, .message = std.mem.trimRight(u8, out.items, "\n") };
}

/// The validation result JSON for a verdict.
pub fn resultJson(alloc: Alloc, v: Verdict) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    const w = out.writer(alloc);
    try w.print("{{\"version\":1,\"data\":{{\"status\":\"{s}\",\"message\":\"", .{if (v.ok) "success" else "failure"});
    for (v.message) |c| switch (c) {
        '\\' => try w.writeAll("\\\\"),
        '"' => try w.writeAll("\\\""),
        '\n' => try w.writeAll("\\n"),
        0...9, 11...31 => try w.print("\\u{x:0>4}", .{c}),
        else => try w.writeByte(c),
    };
    try w.writeAll("\"}}\n");
    return out.items;
}

pub const Args = struct { label: []const u8, machine: Machine, file: []const u8, result: []const u8 };

pub const ArgError = error{ Usage, UnknownMachine };

pub const usage_text = "usage: static_elf <label> <x86_64|aarch64> <file> <result.json>";

/// Reads the arguments after the program name.
pub fn parseArgs(argv: []const []const u8) ArgError!Args {
    if (argv.len != 4) return error.Usage;
    const machine = std.meta.stringToEnum(Machine, argv[1]) orelse return error.UnknownMachine;
    return .{ .label = argv[0], .machine = machine, .file = argv[2], .result = argv[3] };
}

fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("static_elf: " ++ fmt ++ "\n", args);
    std.process.exit(2);
}

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const alloc = arena.allocator();
    const argv = try std.process.argsAlloc(alloc);
    const args = parseArgs(argv[1..]) catch |err| switch (err) {
        error.Usage => fail("{s}", .{usage_text}),
        error.UnknownMachine => fail("unknown machine {s}, want x86_64 or aarch64\n{s}", .{ argv[2], usage_text }),
    };
    const bytes = std.fs.cwd().readFileAlloc(alloc, args.file, 1 << 32) catch |err|
        fail("cannot read {s}: {s}", .{ args.file, @errorName(err) });
    const verdict = try judge(alloc, args.label, args.machine, std.fs.path.basename(args.file), bytes);
    const json = try resultJson(alloc, verdict);
    std.fs.cwd().writeFile(.{ .sub_path = args.result, .data = json }) catch |err|
        fail("cannot write {s}: {s}", .{ args.result, @errorName(err) });
}

test {
    _ = @import("static_elf_test.zig");
}
