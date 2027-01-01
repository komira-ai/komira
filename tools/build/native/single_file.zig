//! single_file: holds a native directory that a package carries as one shared
//! native to being exactly one ELF shared library whose NEEDED entries are
//! glibc's and the Mojo runtime's and whose size is under a ceiling, run by one
//! build action
//! (`komira//tools/build/package/libkomira:libkomira_single_file_test`).
//!
//!   single_file --result <out> --dir <dir> --lib <file name>
//!               (--runtime <soname>)... (--expect <line>)...
//!               [--max-bytes <n> | --max-bytes-below-size <k>]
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
//!     out on purpose);
//!   - with `--max-bytes <n>`, the library's size when it is over `n` bytes:
//!     `<file name>: <size> bytes, over the limit of <n>`. A size of `n` is
//!     within the limit. `--max-bytes-below-size <k>` sets the limit to the
//!     library's own size less `k`, so a fixture is over it by exactly `k`
//!     bytes with no size written down (`--max-bytes-below-size 0` is at the
//!     limit); a `k` over the size is a usage error. Both flags together are
//!     a usage error. Without either flag the size is not judged. The size
//!     line is the last, and is given for a file that exists even when it is
//!     no ELF object.
//!
//! With no `--expect`, the check is green when there is no refusal. With
//! `--expect`, it is green only when the refusals are exactly those lines in
//! that order, so a fixture whose defect the check must name is held to the
//! words it names it with. An `--expect` line may hold `{size}` and `{limit}`,
//! which stand for the library's size and the limit in bytes, so a fixture
//! whose size is not known when it is written is held to the same words.
//! Green writes `<out>`; red prints each refusal (or,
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

/// The ceiling on the library's size: none, a number of bytes, or the library's
/// own size less a number of bytes (a fixture that is over by exactly that many).
pub const Limit = union(enum) {
    none,
    max: u64,
    below_size: u64,
};

/// The limit in bytes for a library of `size` bytes; null for none. A
/// `below_size` of more than the size has no limit to name.
pub fn limitFor(limit: Limit, size: u64) error{OverSize}!?u64 {
    return switch (limit) {
        .none => null,
        .max => |n| n,
        .below_size => |k| if (k > size) error.OverSize else size - k,
    };
}

/// `got` and, when a library of `size` bytes is over `limit`, the refusal that
/// says so, last. Without a size (the library cannot be read) or a limit, `got`.
pub fn withSize(alloc: Alloc, got: []const []const u8, lib: []const u8, size: ?u64, limit: ?u64) Alloc.Error![]const []const u8 {
    const n = size orelse return got;
    const m = limit orelse return got;
    if (n <= m) return got;
    var out = std.ArrayList([]const u8).empty;
    try out.appendSlice(alloc, got);
    try out.append(alloc, try std.fmt.allocPrint(alloc, "{s}: {d} bytes, over the limit of {d}", .{ lib, n, m }));
    return out.items;
}

/// The `expect` lines with `{size}` and `{limit}` replaced by the library's
/// size and the limit, each when it is known.
pub fn fillExpect(alloc: Alloc, expect: []const []const u8, size: ?u64, limit: ?u64) Alloc.Error![]const []const u8 {
    const out = try alloc.alloc([]const u8, expect.len);
    for (expect, out) |e, *o| {
        o.* = e;
        if (size) |n| o.* = try std.mem.replaceOwned(u8, alloc, o.*, "{size}", try std.fmt.allocPrint(alloc, "{d}", .{n}));
        if (limit) |m| o.* = try std.mem.replaceOwned(u8, alloc, o.*, "{limit}", try std.fmt.allocPrint(alloc, "{d}", .{m}));
    }
    return out;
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
    limit: Limit = .none,
};

pub const ArgError = error{ Usage, NoResult, NoDir, NoLib, BadNumber, TwoLimits };

/// Reads the arguments after the program name; a mistake is an error, never a
/// default.
pub fn parseArgs(alloc: Alloc, argv: []const []const u8) (ArgError || Alloc.Error)!Args {
    var result: ?[]const u8 = null;
    var dir: ?[]const u8 = null;
    var lib: ?[]const u8 = null;
    var runtime = std.ArrayList([]const u8).empty;
    var expect = std.ArrayList([]const u8).empty;
    var limit: Limit = .none;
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
        } else if (std.mem.eql(u8, a, "--max-bytes") or std.mem.eql(u8, a, "--max-bytes-below-size")) {
            switch (limit) {
                .none => {},
                else => return error.TwoLimits,
            }
            const n = std.fmt.parseInt(u64, v, 10) catch return error.BadNumber;
            limit = if (std.mem.eql(u8, a, "--max-bytes")) .{ .max = n } else .{ .below_size = n };
        } else return error.Usage;
    }
    return .{
        .result = result orelse return error.NoResult,
        .dir = dir orelse return error.NoDir,
        .lib = lib orelse return error.NoLib,
        .runtime = runtime.items,
        .expect = expect.items,
        .limit = limit,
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

/// The size of `<dir>/<lib>` in bytes, or null when it cannot be read.
pub fn libSize(alloc: Alloc, dir: []const u8, lib: []const u8) Alloc.Error!?u64 {
    const path = try std.fs.path.join(alloc, &.{ dir, lib });
    const st = std.fs.cwd().statFile(path) catch return null;
    return st.size;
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
        else => usage("{s}: single_file --result <out> --dir <dir> --lib <file> (--runtime <soname>)... (--expect <line>)... [--max-bytes <n> | --max-bytes-below-size <k>]", .{@errorName(err)}),
    };
    const files = listFiles(alloc, args.dir) catch |err| usage("cannot list {s}: {s}", .{ args.dir, @errorName(err) });
    var why: []const u8 = "";
    const needed = try readNeeded(alloc, args.dir, args.lib, &why);
    const size = try libSize(alloc, args.dir, args.lib);
    const limit: ?u64 = if (size) |n| limitFor(args.limit, n) catch usage("--max-bytes-below-size is over the size of {s}", .{args.lib}) else null;
    const got = try withSize(alloc, try judge(alloc, args.lib, files, needed, why, args.runtime), args.lib, size, limit);
    const expect = try fillExpect(alloc, args.expect, size, limit);
    if (!green(got, expect)) {
        if (expect.len == 0) {
            std.debug.print("single_file RED: {d} refusal(s) of {s}:\n", .{ got.len, args.dir });
        } else {
            std.debug.print("single_file RED: the refusals are not the {d} expected line(s); expected:\n", .{expect.len});
            for (expect) |e| std.debug.print("  {s}\n", .{e});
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
