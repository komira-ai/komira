//! release/artifacts.textproto, read for what the release set must be: the
//! artifact names in order (the libraries, the programs, the metapackage), and
//! the arguments of the metapackage.
//!
//! The file is a textproto the build never parses (the release set is a
//! Buck2 target, //release:release_set); this reader holds the set to it. It
//! reads the file's own layout, one field per line:
//!
//!   artifacts {
//!     name: "<name>"
//!     ... args: "<value>" ...
//!   }
//!
//! `build_systems { ... }` blocks are skipped. A value holding a backslash
//! is refused: none of the file's values has one, and an escape would be
//! read wrongly.
//!
//! `names` is the whole of `release_json names`, which the program only
//! forwards to.
const std = @import("std");
const util = @import("util.zig");

pub const Artifact = struct {
    name: []const u8,
    args: []const []const u8,
};

pub const ParseError = error{ BadLine, NoName, NestedBlock };

/// The value of a `key: "value"` line, or null if the line is another key.
fn quoted(line: []const u8, key: []const u8) !?[]const u8 {
    if (!std.mem.startsWith(u8, line, key)) return null;
    var rest = std.mem.trimLeft(u8, line[key.len..], " \t");
    if (rest.len == 0 or rest[0] != ':') return null;
    rest = std.mem.trim(u8, rest[1..], " \t");
    if (rest.len < 2 or rest[0] != '"' or rest[rest.len - 1] != '"') return error.BadLine;
    const v = rest[1 .. rest.len - 1];
    if (std.mem.indexOfAny(u8, v, "\"\\") != null) return error.BadLine;
    return v;
}

/// Every artifact of the file, in order.
pub fn parse(a: std.mem.Allocator, text: []const u8) ![]Artifact {
    var out = std.ArrayList(Artifact).empty;
    var in_artifact = false;
    var in_other = false;
    var name: ?[]const u8 = null;
    var args = std.ArrayList([]const u8).empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (std.mem.eql(u8, line, "artifacts {")) {
            if (in_artifact or in_other) return error.NestedBlock;
            in_artifact = true;
            name = null;
            args = std.ArrayList([]const u8).empty;
            continue;
        }
        if (std.mem.endsWith(u8, line, "{")) {
            if (in_artifact or in_other) return error.NestedBlock;
            in_other = true;
            continue;
        }
        if (std.mem.eql(u8, line, "}")) {
            if (in_artifact) {
                try out.append(a, .{ .name = name orelse return error.NoName, .args = args.items });
            }
            in_artifact = false;
            in_other = false;
            continue;
        }
        if (!in_artifact) continue;
        if (try quoted(line, "name")) |v| {
            name = v;
        } else if (try quoted(line, "args")) |v| {
            try args.append(a, v);
        }
    }
    return out.items;
}

/// What the release set is, as the Buck2 target states it.
pub const Expect = struct {
    /// The library packages, in order (the artifact names).
    members: []const []const u8,
    /// The programs, in order: they follow the libraries and precede the
    /// metapackage, and the metapackage does not take them.
    programs: []const []const u8 = &.{},
    metapackage: []const u8,
    license: []const u8,
    summary: []const u8,
    home: []const u8,
    /// `<path in the package>=<file>`.
    extra_file: []const u8,
    /// The text before the revision in the metapackage's label.
    label_prefix: []const u8,
};

/// The arguments the metapackage artifact must carry: the packer's
/// `conda-meta` over every library's manifest, in order, and the fixed
/// package metadata.
pub fn metapackageArgs(a: std.mem.Allocator, e: Expect) ![]const []const u8 {
    var v = std.ArrayList([]const u8).empty;
    try v.appendSlice(a, &.{ "conda-meta", "--name", e.metapackage });
    for (e.members) |m| {
        try v.append(a, "--member-manifest");
        try v.append(a, try std.fmt.allocPrint(a, "{{release_dir}}/{s}/manifest.json", .{m}));
    }
    try v.appendSlice(a, &.{ "--license", e.license, "--summary", e.summary, "--home", e.home });
    try v.appendSlice(a, &.{ "--extra-file", e.extra_file });
    try v.appendSlice(a, &.{ "--label", try std.fmt.allocPrint(a, "{s}{{revision_id}}", .{e.label_prefix}) });
    try v.appendSlice(a, &.{ "--out-dir", "{out_dir}" });
    return v.items;
}

/// The name of artifact `i` (from 0) of the release set: the libraries, the
/// programs, then the metapackage.
fn wantedName(e: Expect, i: usize) []const u8 {
    if (i < e.members.len) return e.members[i];
    if (i < e.members.len + e.programs.len) return e.programs[i - e.members.len];
    return e.metapackage;
}

/// Why the set `e` is not the file's, or null when it is: the artifact names
/// (and so the packages) are the file's, in its order (the libraries, then
/// the programs, then the metapackage), and the metapackage
/// is built with the arguments the file gives.
pub fn disagreement(a: std.mem.Allocator, text: []const u8, e: Expect) !?[]const u8 {
    const arts = try parse(a, text);
    const want_n = e.members.len + e.programs.len + 1;
    const common = @min(arts.len, want_n);
    var i: usize = 0;
    while (i < common) : (i += 1) {
        const want = wantedName(e, i);
        if (!std.mem.eql(u8, arts[i].name, want)) {
            return try std.fmt.allocPrint(a, "artifact {d} of the artifacts file is '{s}', and the release set's is '{s}' (the file's order is the release order: the libraries, the programs, the metapackage last)", .{ i + 1, arts[i].name, want });
        }
    }
    if (arts.len > want_n) {
        return try std.fmt.allocPrint(a, "the artifacts file declares '{s}', which the release set does not build", .{arts[want_n].name});
    }
    if (arts.len < want_n) {
        const want = wantedName(e, arts.len);
        return try std.fmt.allocPrint(a, "the release set builds '{s}', which the artifacts file does not declare", .{want});
    }
    const have = arts[arts.len - 1].args;
    const want = try metapackageArgs(a, e);
    const n = @min(have.len, want.len);
    var k: usize = 0;
    while (k < n) : (k += 1) {
        if (!std.mem.eql(u8, have[k], want[k])) {
            return try std.fmt.allocPrint(a, "argument {d} of the metapackage '{s}' in the artifacts file is '{s}', and the release set gives '{s}'", .{ k + 1, e.metapackage, have[k], want[k] });
        }
    }
    if (have.len != want.len) {
        return try std.fmt.allocPrint(a, "the metapackage '{s}' has {d} arguments in the artifacts file and {d} in the release set", .{ e.metapackage, have.len, want.len });
    }
    return null;
}

// ---- the `names` subcommand ----------------------------------------------------

/// What `release_json names` did: the text it wrote to --out (exit 0), a
/// refusal (exit 1) or a usage error (exit 2), each reason without the
/// program's prefix.
pub const NamesResult = union(enum) {
    wrote: []const u8,
    refused: []const u8,
    usage: []const u8,

    pub fn exitCode(self: NamesResult) u8 {
        return switch (self) {
            .wrote => 0,
            .refused => 1,
            .usage => 2,
        };
    }
};

const names_flags = [_][]const u8{ "--artifacts", "--out", "--metapackage", "--license", "--summary", "--home", "--extra-file", "--label-prefix" };

/// `release_json names <argv>`, its paths read and written in `dir`: holds
/// the libraries after `--` and each `--program` (which may repeat, in the
/// order given) to the artifacts file, and writes `<N> artifacts` to --out,
/// N counting the libraries, the programs and the metapackage.
pub fn names(a: std.mem.Allocator, dir: std.fs.Dir, argv: []const []const u8) !NamesResult {
    const split = for (argv, 0..) |arg, i| {
        if (std.mem.eql(u8, arg, "--")) break i;
    } else argv.len;
    var programs = std.ArrayList([]const u8).empty;
    var single = std.ArrayList([]const u8).empty;
    var k: usize = 0;
    while (k < split) : (k += 1) {
        if (std.mem.eql(u8, argv[k], "--program")) {
            if (k + 1 >= split) return .{ .usage = "--program needs a value" };
            try programs.append(a, argv[k + 1]);
            k += 1;
        } else {
            try single.append(a, argv[k]);
        }
    }
    var bad: []const u8 = "";
    const flags = util.Flags.parse(a, single.items, &names_flags, &bad) catch |e| switch (e) {
        error.UnknownFlag, error.MissingValue, error.DuplicateFlag => return .{ .usage = try std.fmt.allocPrint(a, "{s}: {s}", .{ @errorName(e), bad }) },
        else => return e,
    };
    for (names_flags) |need| {
        if (flags.get(need) == null) return .{ .usage = try std.fmt.allocPrint(a, "{s} is required", .{need}) };
    }
    const members = if (split < argv.len) argv[split + 1 ..] else argv[0..0];
    const path = flags.get("--artifacts").?;
    const text = dir.readFileAlloc(a, path, 1 << 24) catch |e|
        return .{ .refused = try std.fmt.allocPrint(a, "cannot read {s}: {s}", .{ path, @errorName(e) }) };
    const why = try disagreement(a, text, .{
        .members = members,
        .programs = programs.items,
        .metapackage = flags.get("--metapackage").?,
        .license = flags.get("--license").?,
        .summary = flags.get("--summary").?,
        .home = flags.get("--home").?,
        .extra_file = flags.get("--extra-file").?,
        .label_prefix = flags.get("--label-prefix").?,
    });
    if (why) |w| return .{ .refused = try std.fmt.allocPrint(a, "the release set is not the artifacts file's: {s}", .{w}) };
    const out = try std.fmt.allocPrint(a, "{d} artifacts\n", .{members.len + programs.items.len + 1});
    try dir.writeFile(.{ .sub_path = flags.get("--out").?, .data = out });
    return .{ .wrote = out };
}
