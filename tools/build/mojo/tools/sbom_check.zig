// Why Zig: build tools are Zig (tools/build/README.md); the check reads JSON
// with std.json, so it needs no interpreter on the worker.
//! sbom_check: the gate of a `mojo_binary`'s `[sbom]` (sbom.bzl).
//!
//! usage: sbom_check --program <name> --sbom <in> --out <out>
//!            [--pkg=<path>]... [--vendor=<package>=<library>]... [--link-input=<arg>]...
//!
//! <in> is the CycloneDX document the rule wrote from the build graph. Its
//! components are told apart by `bom-ref`: `package:<import name>`,
//! `native:<library>` and `toolchain:mojo-compiler`.
//!
//! Each `--pkg=` is one package of the program's `deps` closure, the `.mojoc`
//! file its compile reads (the closure's `pkg` projection, providers.bzl): its
//! import name is the file name without `.mojoc`. Each `--link-input=` is one
//! argument the link of the program appends (`link_tail`, compile.bzl): an
//! archive path, or a flag, which is skipped. Each `--vendor=` says that an
//! archive of the komira cell whose package path starts with <package>
//! (`buck-out/v2/gen/komira/<hash>/<package>/...`) is of the vendored library
//! <library>; where two match, the longer package wins. An archive of
//! another cell is no vendored library.
//!
//! The document passes when it is CycloneDX 1.5 and its `metadata.component`
//! names <name>; every component has a string `bom-ref` of one of the three
//! kinds, with its `name` the part after the colon, once; its packages are
//! the closure's; its native libraries are those of the link inputs; no link
//! input lies in a `third_party` package that no `--vendor=` names; each
//! native and toolchain component has a version and a SHA-256 of 64
//! lowercase hex digits; and the toolchain component is there. The tool then
//! copies it to <out>. Otherwise <out> is not written, and each finding is
//! one line `sbom_check: <in>: <finding>` on stderr.
//!
//! Exit status: 0 when the document passes; 1 with findings; 2 for a usage
//! error (an unknown argument, a `--pkg=` that is not a `.mojoc` file, a
//! `--vendor=` that is not <package>=<library>, a file that cannot be read or
//! written).

const std = @import("std");

/// The CycloneDX version the rule writes and the check holds it to.
pub const SPEC_VERSION = "1.5";

/// The most bytes of a document the check reads; a program's SBOM is a few KiB.
pub const MAX_SBOM_BYTES: usize = 1 << 24;

/// The `bom-ref` of the toolchain's component, which every document has.
pub const TOOLCHAIN_REF = "toolchain:mojo-compiler";

/// The import name of the package file `path`: its file name without `.mojoc`,
/// or null when it is not a `.mojoc` file with a name.
pub fn importName(path: []const u8) ?[]const u8 {
    const base = std.fs.path.basename(path);
    const ext = ".mojoc";
    if (!std.mem.endsWith(u8, base, ext) or base.len == ext.len) return null;
    return base[0 .. base.len - ext.len];
}

/// A package whose archives are of a vendored library.
pub const Vendor = struct { package: []const u8, library: []const u8 };

/// What the document is held to.
pub const Inputs = struct {
    /// The import names of the closure, in any order, repeats allowed.
    closure: []const []const u8 = &.{},
    /// The packages of the vendored libraries.
    vendors: []const Vendor = &.{},
    /// The arguments the link appends.
    link_inputs: []const []const u8 = &.{},
};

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

fn str(v: ?std.json.Value) ?[]const u8 {
    const s = v orelse return null;
    return switch (s) {
        .string => |x| x,
        else => null,
    };
}

fn split(a: std.mem.Allocator, path: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    var it = std.mem.tokenizeScalar(u8, path, '/');
    while (it.next()) |s| try out.append(a, s);
    return out.toOwnedSlice(a);
}

/// The cell of the vendored libraries: an archive path names the package it
/// lies in after this cell's directory and the configuration's
/// (`buck-out/v2/gen/komira/<hash>/third_party/aws-lc/...`).
pub const CELL = "komira";

/// The segments of the package path and file name of the archive `segments`
/// (all after `<CELL>/<hash>/`), or null when it is not of CELL.
fn inCell(segments: []const []const u8) ?[]const []const u8 {
    for (segments, 0..) |s, i| {
        if (std.mem.eql(u8, s, CELL)) return if (i + 2 < segments.len) segments[i + 2 ..] else null;
    }
    return null;
}

/// True when the package `want` holds the file `rest` (a package path and a file name).
fn holds(rest: []const []const u8, want: []const []const u8) bool {
    if (want.len == 0 or want.len >= rest.len) return false;
    for (want, rest[0..want.len]) |w, r| {
        if (!std.mem.eql(u8, w, r)) return false;
    }
    return true;
}

/// What a link input is: a flag (skipped), an archive of a vendored library,
/// an archive of a `third_party` package no vendor names, or anything else
/// (an archive of another package, or of another cell).
pub const Linked = union(enum) {
    other,
    library: []const u8,
    unpinned: []const u8,
};

/// The library of the link input `arg` under `vendors` (see `Linked`).
/// `unpinned` carries the package, `third_party/<dir>`.
pub fn linkedLibrary(a: std.mem.Allocator, arg: []const u8, vendors: []const Vendor) !Linked {
    if (arg.len == 0 or arg[0] == '-') return .other;
    const rest = inCell(try split(a, arg)) orelse return .other;
    var best: ?Vendor = null;
    for (vendors) |v| {
        if (!holds(rest, try split(a, v.package))) continue;
        if (best == null or v.package.len > best.?.package.len) best = v;
    }
    if (best) |v| return .{ .library = v.library };
    if (rest.len >= 3 and std.mem.eql(u8, rest[0], "third_party")) {
        return .{ .unpinned = try std.fmt.allocPrint(a, "third_party/{s}", .{rest[1]}) };
    }
    return .other;
}

fn isSha256(s: []const u8) bool {
    if (s.len != 64) return false;
    for (s) |c| {
        if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return false;
    }
    return true;
}

fn hasSha256(c: std.json.Value) bool {
    const hashes = field(c, "hashes") orelse return false;
    if (hashes != .array) return false;
    for (hashes.array.items) |h| {
        if (isString(field(h, "alg"), "SHA-256")) {
            if (str(field(h, "content"))) |content| {
                if (isSha256(content)) return true;
            }
        }
    }
    return false;
}

const Kind = enum { package, native, toolchain };

fn kindOf(ref: []const u8) ?struct { kind: Kind, name: []const u8 } {
    const kinds = [_]struct { prefix: []const u8, kind: Kind }{
        .{ .prefix = "package:", .kind = .package },
        .{ .prefix = "native:", .kind = .native },
        .{ .prefix = "toolchain:", .kind = .toolchain },
    };
    for (kinds) |k| {
        if (std.mem.startsWith(u8, ref, k.prefix) and ref.len > k.prefix.len) {
            if (k.kind == .toolchain and !std.mem.eql(u8, ref, TOOLCHAIN_REF)) return null;
            return .{ .kind = k.kind, .name = ref[k.prefix.len..] };
        }
    }
    return null;
}

fn sorted(list: *std.ArrayList([]const u8)) []const []const u8 {
    std.mem.sort([]const u8, list.items, {}, lessThan);
    return list.items;
}

/// The findings of the document `text` against the program `program` and
/// `in`, one message each, in this order: the document's shape; each
/// component without a usable `bom-ref` or `name`, by index; then, each
/// group sorted: repeated components; packages of the closure that are not
/// components; components that are not packages of the closure; libraries
/// linked that are not components; native components not linked; link
/// inputs of an unpinned `third_party` package; components with no version;
/// components with no SHA-256; and last a missing toolchain component.
/// Empty when it passes. Allocates every message in `a` (an arena).
pub fn check(a: std.mem.Allocator, program: []const u8, text: []const u8, in: Inputs) ![]const []const u8 {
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

    var refs = std.ArrayList([]const u8).empty;
    var twice = std.ArrayList([]const u8).empty;
    var packages = std.ArrayList([]const u8).empty;
    var natives = std.ArrayList([]const u8).empty;
    var no_version = std.ArrayList([]const u8).empty;
    var no_hash = std.ArrayList([]const u8).empty;
    for (comps.array.items, 0..) |c, i| {
        const ref = str(field(c, "bom-ref")) orelse {
            try out.append(a, try std.fmt.allocPrint(a, "component {d} has no bom-ref", .{i}));
            continue;
        };
        const kind = kindOf(ref) orelse {
            try out.append(a, try std.fmt.allocPrint(a, "component {d}: the bom-ref `{s}` is no package:, native: or " ++ TOOLCHAIN_REF, .{ i, ref }));
            continue;
        };
        const name = str(field(c, "name")) orelse {
            try out.append(a, try std.fmt.allocPrint(a, "component {d} has no name", .{i}));
            continue;
        };
        if (!std.mem.eql(u8, name, kind.name)) {
            try out.append(a, try std.fmt.allocPrint(a, "component {d}: the bom-ref `{s}` names `{s}`, its name is `{s}`", .{ i, ref, kind.name, name }));
            continue;
        }
        if (contains(refs.items, ref)) {
            if (!contains(twice.items, ref)) try twice.append(a, ref);
            continue;
        }
        try refs.append(a, ref);
        switch (kind.kind) {
            .package => try packages.append(a, name),
            .native => try natives.append(a, name),
            .toolchain => {},
        }
        if (kind.kind != .package) {
            const v = str(field(c, "version"));
            if (v == null or v.?.len == 0) try no_version.append(a, ref);
            if (!hasSha256(c)) try no_hash.append(a, ref);
        }
    }

    var missing = std.ArrayList([]const u8).empty;
    for (in.closure) |p| {
        if (!contains(packages.items, p) and !contains(missing.items, p)) try missing.append(a, p);
    }
    var extra = std.ArrayList([]const u8).empty;
    for (packages.items) |n| {
        if (!contains(in.closure, n)) try extra.append(a, n);
    }

    // Each library linked, with the first input of it; each unpinned input.
    var linked = std.ArrayList([]const u8).empty;
    var linked_by = std.ArrayList([]const u8).empty;
    var unpinned = std.ArrayList([]const u8).empty;
    for (in.link_inputs) |arg| {
        switch (try linkedLibrary(a, arg, in.vendors)) {
            .other => {},
            .library => |lib| if (!contains(linked.items, lib)) {
                try linked.append(a, lib);
                try linked_by.append(a, try std.fmt.allocPrint(a, "the library `{s}` is linked ({s}) but is not a component", .{ lib, arg }));
            },
            .unpinned => |pkg| {
                const f = try std.fmt.allocPrint(a, "the link input {s} is of {s}, which no --vendor names: it has no pin", .{ arg, pkg });
                if (!contains(unpinned.items, f)) try unpinned.append(a, f);
            },
        }
    }
    var unlisted = std.ArrayList([]const u8).empty;
    for (linked.items, linked_by.items) |lib, f| {
        if (!contains(natives.items, lib)) try unlisted.append(a, f);
    }
    var unlinked = std.ArrayList([]const u8).empty;
    for (natives.items) |n| {
        if (!contains(linked.items, n)) try unlinked.append(a, n);
    }

    for (sorted(&twice)) |n| try out.append(a, try std.fmt.allocPrint(a, "the component `{s}` is listed twice", .{n}));
    for (sorted(&missing)) |n| try out.append(a, try std.fmt.allocPrint(a, "the package `{s}` of the closure is not a component", .{n}));
    for (sorted(&extra)) |n| try out.append(a, try std.fmt.allocPrint(a, "the component `{s}` is not a package of the closure", .{n}));
    for (sorted(&unlisted)) |f| try out.append(a, f);
    for (sorted(&unlinked)) |n| try out.append(a, try std.fmt.allocPrint(a, "the component `native:{s}` is not linked: no link input is of its packages", .{n}));
    for (sorted(&unpinned)) |f| try out.append(a, f);
    for (sorted(&no_version)) |r| try out.append(a, try std.fmt.allocPrint(a, "the component `{s}` has no version", .{r}));
    for (sorted(&no_hash)) |r| try out.append(a, try std.fmt.allocPrint(a, "the component `{s}` has no SHA-256 hash", .{r}));
    if (!contains(refs.items, TOOLCHAIN_REF)) try out.append(a, "the component `" ++ TOOLCHAIN_REF ++ "` is missing");
    return out.toOwnedSlice(a);
}

/// The parsed command line, or the reason it is refused.
pub const Args = struct {
    program: []const u8,
    sbom: []const u8,
    out: []const u8,
    in: Inputs,
};

pub const ArgsError = struct { message: []const u8 };

pub const USAGE = "usage: sbom_check --program <name> --sbom <in> --out <out> [--pkg=<path>]... [--vendor=<package>=<library>]... [--link-input=<arg>]...";

/// Parses `argv` (without the program name). Returns the arguments, or sets
/// `err.message` and returns null.
pub fn parseArgs(a: std.mem.Allocator, argv: []const []const u8, err: *ArgsError) !?Args {
    var program: ?[]const u8 = null;
    var sbom: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var closure = std.ArrayList([]const u8).empty;
    var vendors = std.ArrayList(Vendor).empty;
    var links = std.ArrayList([]const u8).empty;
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
        if (std.mem.startsWith(u8, arg, "--vendor=")) {
            const v = arg["--vendor=".len..];
            const eq = std.mem.indexOfScalar(u8, v, '=');
            if (eq == null or eq.? == 0 or eq.? + 1 == v.len) {
                err.message = try std.fmt.allocPrint(a, "--vendor={s} is not <package>=<library>", .{v});
                return null;
            }
            try vendors.append(a, .{ .package = v[0..eq.?], .library = v[eq.? + 1 ..] });
            continue;
        }
        if (std.mem.startsWith(u8, arg, "--link-input=")) {
            try links.append(a, arg["--link-input=".len..]);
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
        err.message = USAGE;
        return null;
    }
    return .{ .program = program.?, .sbom = sbom.?, .out = out.?, .in = .{
        .closure = try closure.toOwnedSlice(a),
        .vendors = try vendors.toOwnedSlice(a),
        .link_inputs = try links.toOwnedSlice(a),
    } };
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
    const findings = try check(a, args.program, text, args.in);
    if (findings.len > 0) {
        for (findings) |f| std.debug.print("sbom_check: {s}: {s}\n", .{ args.sbom, f });
        std.process.exit(1);
    }
    std.fs.cwd().writeFile(.{ .sub_path = args.out, .data = text }) catch |e| {
        std.debug.print("sbom_check: cannot write {s}: {s}\n", .{ args.out, @errorName(e) });
        std.process.exit(2);
    };
}
