// Why Zig: build tools are Zig (tools/build/README.md); the check reads JSON
// with std.json, so it needs no interpreter on the worker.
//! sbom_check: the gate of a `mojo_binary`'s `[sbom]` (sbom.bzl).
//!
//! usage: sbom_check --program <name> --sbom <in> --out <out> [--pkg=<path>]...
//!
//! <in> is the CycloneDX document the rule wrote from the build graph. Each
//! `--pkg=` is one package of the program's `deps` closure, the `.mojoc` file
//! its compile reads (the closure's `pkg` projection, providers.bzl): its
//! import name is the file name without `.mojoc`. The document passes when it
//! is CycloneDX 1.5, its `metadata.component` names <name>, and its
//! `components` name every package of the closure once and nothing else; the
//! tool then copies it to <out>. Otherwise <out> is not written, and each
//! finding is one line `sbom_check: <in>: <finding>` on stderr.
//!
//! Exit status: 0 when the document passes; 1 with findings; 2 for a usage
//! error (an unknown argument, a `--pkg=` that is not a `.mojoc` file, a file
//! that cannot be read or written).

const std = @import("std");

/// The CycloneDX version the rule writes and the check holds it to.
pub const SPEC_VERSION = "1.5";

/// The most bytes of a document the check reads; a program's SBOM is a few KiB.
pub const MAX_SBOM_BYTES: usize = 1 << 24;

/// The import name of the package file `path`: its file name without `.mojoc`,
/// or null when it is not a `.mojoc` file with a name.
pub fn importName(path: []const u8) ?[]const u8 {
    const base = std.fs.path.basename(path);
    const ext = ".mojoc";
    if (!std.mem.endsWith(u8, base, ext) or base.len == ext.len) return null;
    return base[0 .. base.len - ext.len];
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn contains(list: []const []const u8, name: []const u8) bool {
    for (list) |x| {
        if (std.mem.eql(u8, x, name)) return true;
    }
    return false;
}

fn isString(v: ?std.json.Value, want: []const u8) bool {
    const s = v orelse return false;
    return switch (s) {
        .string => |x| std.mem.eql(u8, x, want),
        else => false,
    };
}

fn field(v: std.json.Value, name: []const u8) ?std.json.Value {
    return switch (v) {
        .object => |o| o.get(name),
        else => null,
    };
}

/// The findings of the document `text` against the program `program` and the
/// import names `closure` (in any order, repeats allowed), one message each,
/// in this order: the document's shape, then repeated components, then
/// packages of the closure that are not components, then components that are
/// not packages of the closure, each group sorted by name. Empty when it
/// passes. Allocates every message in `a` (an arena).
pub fn check(a: std.mem.Allocator, program: []const u8, text: []const u8, closure: []const []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    const doc = std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch |e| {
        try out.append(a, try std.fmt.allocPrint(a, "not JSON: {s}", .{@errorName(e)}));
        return out.toOwnedSlice(a);
    };
    if (doc != .object) {
        try out.append(a, "not a CycloneDX document: the top level is not an object");
        return out.toOwnedSlice(a);
    }
    if (!isString(field(doc, "bomFormat"), "CycloneDX")) {
        try out.append(a, "bomFormat is not \"CycloneDX\"");
    }
    if (!isString(field(doc, "specVersion"), SPEC_VERSION)) {
        try out.append(a, "specVersion is not \"" ++ SPEC_VERSION ++ "\"");
    }
    const meta = field(doc, "metadata");
    const root = if (meta) |m| field(m, "component") else null;
    const root_name = if (root) |r| field(r, "name") else null;
    if (!isString(root_name, program)) {
        try out.append(a, try std.fmt.allocPrint(a, "metadata.component.name is not \"{s}\"", .{program}));
    }
    const comps = field(doc, "components") orelse {
        try out.append(a, "components is missing");
        return out.toOwnedSlice(a);
    };
    if (comps != .array) {
        try out.append(a, "components is not a list");
        return out.toOwnedSlice(a);
    }

    var named = std.ArrayList([]const u8).empty;
    var twice = std.ArrayList([]const u8).empty;
    for (comps.array.items, 0..) |c, i| {
        const n = field(c, "name");
        if (n == null or n.? != .string) {
            try out.append(a, try std.fmt.allocPrint(a, "component {d} has no name", .{i}));
            continue;
        }
        const name = n.?.string;
        if (contains(named.items, name)) {
            if (!contains(twice.items, name)) try twice.append(a, name);
            continue;
        }
        try named.append(a, name);
    }

    var missing = std.ArrayList([]const u8).empty;
    for (closure) |p| {
        if (!contains(named.items, p) and !contains(missing.items, p)) try missing.append(a, p);
    }
    var extra = std.ArrayList([]const u8).empty;
    for (named.items) |n| {
        if (!contains(closure, n)) try extra.append(a, n);
    }
    std.mem.sort([]const u8, twice.items, {}, lessThan);
    std.mem.sort([]const u8, missing.items, {}, lessThan);
    std.mem.sort([]const u8, extra.items, {}, lessThan);
    for (twice.items) |n| try out.append(a, try std.fmt.allocPrint(a, "the component `{s}` is listed twice", .{n}));
    for (missing.items) |n| try out.append(a, try std.fmt.allocPrint(a, "the package `{s}` of the closure is not a component", .{n}));
    for (extra.items) |n| try out.append(a, try std.fmt.allocPrint(a, "the component `{s}` is not a package of the closure", .{n}));
    return out.toOwnedSlice(a);
}

/// The parsed command line, or the reason it is refused.
pub const Args = struct {
    program: []const u8,
    sbom: []const u8,
    out: []const u8,
    closure: []const []const u8,
};

pub const ArgsError = struct { message: []const u8 };

/// Parses `argv` (without the program name). Returns the arguments, or sets
/// `err.message` and returns null.
pub fn parseArgs(a: std.mem.Allocator, argv: []const []const u8, err: *ArgsError) !?Args {
    var program: ?[]const u8 = null;
    var sbom: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var closure = std.ArrayList([]const u8).empty;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (std.mem.startsWith(u8, arg, "--pkg=")) {
            const path = arg["--pkg=".len..];
            const name = importName(path) orelse {
                err.message = try std.fmt.allocPrint(a, "--pkg={s} is not a .mojoc package file", .{path});
                return null;
            };
            try closure.append(a, name);
            continue;
        }
        const slot: *?[]const u8 = if (std.mem.eql(u8, arg, "--program"))
            &program
        else if (std.mem.eql(u8, arg, "--sbom"))
            &sbom
        else if (std.mem.eql(u8, arg, "--out"))
            &out
        else {
            err.message = try std.fmt.allocPrint(a, "unknown argument {s}", .{arg});
            return null;
        };
        if (i + 1 >= argv.len) {
            err.message = try std.fmt.allocPrint(a, "{s} needs a value", .{arg});
            return null;
        }
        i += 1;
        slot.* = argv[i];
    }
    if (program == null or sbom == null or out == null) {
        err.message = "usage: sbom_check --program <name> --sbom <in> --out <out> [--pkg=<path>]...";
        return null;
    }
    return .{ .program = program.?, .sbom = sbom.?, .out = out.?, .closure = try closure.toOwnedSlice(a) };
}

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    var err = ArgsError{ .message = "" };
    const args = (try parseArgs(a, argv[1..], &err)) orelse {
        std.debug.print("sbom_check: {s}\n", .{err.message});
        std.process.exit(2);
    };
    const text = std.fs.cwd().readFileAlloc(a, args.sbom, MAX_SBOM_BYTES) catch |e| {
        std.debug.print("sbom_check: cannot read {s}: {s}\n", .{ args.sbom, @errorName(e) });
        std.process.exit(2);
    };
    const findings = try check(a, args.program, text, args.closure);
    if (findings.len > 0) {
        for (findings) |f| std.debug.print("sbom_check: {s}: {s}\n", .{ args.sbom, f });
        std.process.exit(1);
    }
    std.fs.cwd().writeFile(.{ .sub_path = args.out, .data = text }) catch |e| {
        std.debug.print("sbom_check: cannot write {s}: {s}\n", .{ args.out, @errorName(e) });
        std.process.exit(2);
    };
}
