//! single_file: holds a native directory that a package carries as one shared
//! native to being exactly one ELF shared library whose NEEDED entries are
//! glibc's and the Mojo runtime's, run by one build action
//! (`komira//tools/build/package/libkomira:libkomira_single_file_test`).
//!
//!   single_file --result <out> --dir <dir> --lib <file name>
//!               (--runtime <soname>)... (--expect <line>)...
//!
//! It refuses, one line each, in this order:
//!   - every file (or link) in `<dir>` other than `<file name>`, by its path
//!     relative to `<dir>`, sorted (a native owner's library in lib/ beside
//!     it among them);
//!   - a missing `<file name>`, or one that is not a 64-bit little-endian ELF
//!     shared object;
//!   - every NEEDED entry of the library, in its order, that is neither glibc
//!     (`libc.so.6`, `libm.so.6`, `libdl.so.2`, `libpthread.so.0`,
//!     `ld-linux-*`) nor one of the `--runtime` sonames (the Mojo runtime
//!     libraries a Mojo host has loaded already, which the directory leaves
//!     out on purpose).
//!
//! With no `--expect`, the check is green when there is no refusal. With
//! `--expect`, it is green only when the refusals are exactly those lines in
//! that order, so a fixture whose defect the check must name is held to the
//! words it names it with. Green writes `<out>`; red prints each refusal (or,
//! under `--expect`, both lists) on stderr and exits 1. Exit 2: a usage
//! error.

const std = @import("std");
const elf = @import("native_elf.zig");

const Alloc = std.mem.Allocator;

/// The glibc sonames a library may be NEEDED on; `ld-linux-` is a prefix
/// (`ld-linux-x86-64.so.2`, `ld-linux-aarch64.so.1`).
pub const GLIBC = [_][]const u8{ "libc.so.6", "libm.so.6", "libdl.so.2", "libpthread.so.0" };
pub const LOADER_PREFIX = "ld-linux-";

pub fn isGlibc(soname: []const u8) bool {
    for (GLIBC) |g| {
        if (std.mem.eql(u8, g, soname)) return true;
    }
    return std.mem.startsWith(u8, soname, LOADER_PREFIX) and soname.len > LOADER_PREFIX.len;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// The refusals for a directory holding `files` (paths relative to it, any
/// order) whose library `lib` has the NEEDED entries `needed` (null when the
/// library is missing or unreadable: `unreadable` says why), with the Mojo
/// runtime sonames `runtime` allowed.
pub fn judge(
    alloc: Alloc,
    lib: []const u8,
    files: []const []const u8,
    needed: ?[]const []const u8,
    unreadable: []const u8,
    runtime: []const []const u8,
) Alloc.Error![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    const sorted = try alloc.dupe([]const u8, files);
    std.mem.sort([]const u8, sorted, {}, lessThan);
    for (sorted) |f| {
        if (std.mem.eql(u8, f, lib)) continue;
        try out.append(alloc, try std.fmt.allocPrint(alloc, "{s}: a file other than {s} is in the directory", .{ f, lib }));
    }
    const n = needed orelse {
        try out.append(alloc, try std.fmt.allocPrint(alloc, "{s}: {s}", .{ lib, unreadable }));
        return out.items;
    };
    outer: for (n) |s| {
        if (isGlibc(s)) continue;
        for (runtime) |r| {
            if (std.mem.eql(u8, r, s)) continue :outer;
        }
        try out.append(alloc, try std.fmt.allocPrint(alloc, "{s}: NEEDED {s}, which is neither glibc nor the Mojo runtime", .{ lib, s }));
    }
    return out.items;
}

/// Whether `got` is the verdict asked for: no refusal when `expect` is empty,
/// otherwise exactly the `expect` lines in order.
pub fn green(got: []const []const u8, expect: []const []const u8) bool {
    if (got.len != expect.len) return false;
    for (got, expect) |g, e| {
        if (!std.mem.eql(u8, g, e)) return false;
    }
    return true;
}

pub const Args = struct {
    result: []const u8,
    dir: []const u8,
    lib: []const u8,
    runtime: []const []const u8,
    expect: []const []const u8,
};

pub const ArgError = error{ Usage, NoResult, NoDir, NoLib };

/// Reads the arguments after the program name; a mistake is an error, never a
/// default.
pub fn parseArgs(alloc: Alloc, argv: []const []const u8) (ArgError || Alloc.Error)!Args {
    var result: ?[]const u8 = null;
    var dir: ?[]const u8 = null;
    var lib: ?[]const u8 = null;
    var runtime = std.ArrayList([]const u8).empty;
    var expect = std.ArrayList([]const u8).empty;
    var i: usize = 0;
    while (i < argv.len) : (i += 2) {
        if (i + 1 >= argv.len) return error.Usage;
        const a = argv[i];
        const v = argv[i + 1];
        if (std.mem.eql(u8, a, "--result")) {
            result = v;
        } else if (std.mem.eql(u8, a, "--dir")) {
            dir = v;
        } else if (std.mem.eql(u8, a, "--lib")) {
            lib = v;
        } else if (std.mem.eql(u8, a, "--runtime")) {
            try runtime.append(alloc, v);
        } else if (std.mem.eql(u8, a, "--expect")) {
            try expect.append(alloc, v);
        } else return error.Usage;
    }
    return .{
        .result = result orelse return error.NoResult,
        .dir = dir orelse return error.NoDir,
        .lib = lib orelse return error.NoLib,
        .runtime = runtime.items,
        .expect = expect.items,
    };
}

/// Every file and link under `path`, relative to it; directories are walked,
/// not listed.
pub fn listFiles(alloc: Alloc, path: []const u8) ![]const []const u8 {
    var dir = try std.fs.cwd().openDir(path, .{ .iterate = true });
    defer dir.close();
    var w = try dir.walk(alloc);
    defer w.deinit();
    var out = std.ArrayList([]const u8).empty;
    while (try w.next()) |e| {
        if (e.kind == .directory) continue;
        try out.append(alloc, try alloc.dupe(u8, e.path));
    }
    return out.items;
}

/// The NEEDED entries of `<dir>/<lib>`, or null with `why` set.
pub fn readNeeded(alloc: Alloc, dir: []const u8, lib: []const u8, why: *[]const u8) !?[]const []const u8 {
    const path = try std.fs.path.join(alloc, &.{ dir, lib });
    const b = std.fs.cwd().readFileAlloc(alloc, path, 1 << 31) catch |err| {
        why.* = try std.fmt.allocPrint(alloc, "cannot be read ({s})", .{@errorName(err)});
        return null;
    };
    const so = elf.readShared(alloc, b) catch {
        why.* = try std.fmt.allocPrint(alloc, "is not an ELF shared library ({s})", .{elf.why});
        return null;
    };
    if (so.format != .elf) {
        why.* = "is not an ELF shared library (Mach-O)";
        return null;
    }
    return so.needed;
}

fn usage(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("single_file: " ++ fmt ++ "\n", args);
    std.process.exit(2);
}

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const alloc = arena.allocator();
    const argv = try std.process.argsAlloc(alloc);
    const args = parseArgs(alloc, argv[1..]) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => usage("{s}: single_file --result <out> --dir <dir> --lib <file> (--runtime <soname>)... (--expect <line>)...", .{@errorName(err)}),
    };
    const files = listFiles(alloc, args.dir) catch |err| usage("cannot list {s}: {s}", .{ args.dir, @errorName(err) });
    var why: []const u8 = "";
    const needed = try readNeeded(alloc, args.dir, args.lib, &why);
    const got = try judge(alloc, args.lib, files, needed, why, args.runtime);
    if (!green(got, args.expect)) {
        if (args.expect.len == 0) {
            std.debug.print("single_file RED: {d} refusal(s) of {s}:\n", .{ got.len, args.dir });
        } else {
            std.debug.print("single_file RED: the refusals are not the {d} expected line(s); expected:\n", .{args.expect.len});
            for (args.expect) |e| std.debug.print("  {s}\n", .{e});
            std.debug.print("got:\n", .{});
        }
        for (got) |g| std.debug.print("  {s}\n", .{g});
        std.process.exit(1);
    }
    var f = std.fs.cwd().createFile(args.result, .{}) catch |err| usage("cannot write {s}: {s}", .{ args.result, @errorName(err) });
    defer f.close();
    var b = std.ArrayList(u8).empty;
    const w = b.writer(alloc);
    if (got.len == 0) try w.print("{s}: the one file, NEEDED only on glibc and the Mojo runtime\n", .{args.lib});
    for (got) |g| try w.print("refused as expected: {s}\n", .{g});
    f.writeAll(b.items) catch |err| usage("cannot write {s}: {s}", .{ args.result, @errorName(err) });
}

test {
    _ = @import("single_file_test.zig");
}
