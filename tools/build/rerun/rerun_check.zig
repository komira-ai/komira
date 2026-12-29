//! rerun_check: the verdict of check.bxl (README.md, "The check from the graph"), read from the
//! output of a buildrules query instead of Buck2's analysis.
//!
//!   rerun_check --rerun <value> --query <file>
//!
//! <value> is `[komira] rerun` as check.bxl reads it. <file> is what
//!
//!   buildrules uquery 'komira//...' --json --output-attribute '^(buck\.type|_rerun)$'
//!
//! prints over a graph store that `buildrules graph from-buck2` made from
//! `buck2 uquery --output-all-attributes --json '//...' -c komira.rerun=<value>`.
//!
//! check.bxl accepts a label when its target's rule returns RerunInfo, which every rule that
//! declares RERUN_ATTRS does (rerun.bzl). Such a target has the hidden attribute `_rerun`, whose
//! default is the value of `[komira] rerun`: so here a label is accepted when its target's
//! `_rerun` equals <value>. A rule of another cell that declares an attribute of that name reads
//! its own cell's key, not `[komira] rerun`, and is refused, as check.bxl refuses it.
//!
//! The value is parsed as rerun.bzl's parse_rerun parses it, with the same messages. Then each
//! label, in sorted order, is accepted or refused; the first refusal ends the check.
//!
//! Exit 0: the lines check.bxl prints, on stdout. Exit 3 (Buck2's exit for check.bxl's fail()):
//! the message check.bxl fails with, or the one Buck2 gives for a label that names nothing, on
//! stderr, one line. Exit 2: usage. Exit 1: the query cannot be read.
const std = @import("std");

pub const EXIT_OK = 0;
pub const EXIT_QUERY = 1;
pub const EXIT_USAGE = 2;
pub const EXIT_REFUSED = 3;

/// One entry of the value: a label, its parts, and its `<n>`, as written.
pub const Run = struct { label: []const u8, parts: Parts, n: []const u8 };

/// What the value is: its entries, or the reason it is refused.
pub const Parsed = union(enum) { runs: []const Run, refused: []const u8 };

/// What check.bxl says of a value: the text it prints, or the message it fails with; or that the
/// query is not the JSON object of a buildrules query.
pub const Verdict = union(enum) { accepted: []const u8, refused: []const u8, bad_query };

/// Starlark's str.strip() over ASCII.
const WHITESPACE = " \t\n\r\x0b\x0c";

/// The characters `_LABEL` of rerun.bzl refuses in a package and a name.
fn bannedInPath(c: u8) bool {
    return switch (c) {
        ':', '#', ',', '(', ')', '[', ']', ' ' => true,
        else => false,
    };
}

fn cellChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '.' or c == '-';
}

/// The parts of a label `<cell>//<package>:<name>`: `cell` with its `//`, `package` with the cell.
pub const Parts = struct { cell: []const u8, package: []const u8, name: []const u8 };

/// `^[A-Za-z0-9_][A-Za-z0-9_.-]*//[^:#,()\[\] ]*:[^:#,()\[\] ]+$`, rerun.bzl's `_LABEL`, as its
/// parts, or null. The cell holds no `/`, so it ends at the first `/`; the package holds no `:`, so
/// it ends at the first `:` after the `//`.
pub fn splitLabel(s: []const u8) ?Parts {
    const sep = std.mem.indexOf(u8, s, "//") orelse return null;
    const cell = s[0..sep];
    if (cell.len == 0) return null;
    if (!(std.ascii.isAlphanumeric(cell[0]) or cell[0] == '_')) return null;
    for (cell) |c| if (!cellChar(c)) return null;
    const rest = s[sep + 2 ..];
    const colon = std.mem.indexOfScalar(u8, rest, ':') orelse return null;
    const name = rest[colon + 1 ..];
    if (name.len == 0) return null;
    for (rest[0..colon]) |c| if (bannedInPath(c)) return null;
    for (name) |c| if (bannedInPath(c)) return null;
    return .{ .cell = s[0 .. sep + 2], .package = s[0 .. sep + 2 + colon], .name = name };
}

/// `^[1-9][0-9]*$`.
pub fn isWholeNumber(s: []const u8) bool {
    if (s.len == 0 or s[0] < '1' or s[0] > '9') return false;
    for (s) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

/// `c` as Starlark's repr() writes it inside the quotes, in `buf`.
fn escaped(c: u8, buf: *[4]u8) []const u8 {
    const hex = "0123456789abcdef";
    buf[0] = '\\';
    switch (c) {
        '"', '\\' => buf[1] = c,
        '\n' => buf[1] = 'n',
        '\r' => buf[1] = 'r',
        '\t' => buf[1] = 't',
        else => {
            if (c >= 0x20 and c != 0x7f) {
                buf[0] = c;
                return buf[0..1];
            }
            buf[1] = 'x';
            buf[2] = hex[c >> 4];
            buf[3] = hex[c & 0xf];
            return buf[0..4];
        },
    }
    return buf[0..2];
}

/// Starlark's repr() of a string: double quotes, with `"`, `\` and control characters escaped.
pub fn repr(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    var buf: [4]u8 = undefined;
    var n: usize = 2;
    for (s) |c| n += escaped(c, &buf).len;
    const out = try a.alloc(u8, n);
    out[0] = '"';
    var i: usize = 1;
    for (s) |c| {
        const e = escaped(c, &buf);
        @memcpy(out[i .. i + e.len], e);
        i += e.len;
    }
    out[i] = '"';
    return out;
}

/// rerun.bzl's parse_rerun, its messages word for word.
pub fn parse(a: std.mem.Allocator, raw_in: []const u8) !Parsed {
    var runs: std.ArrayList(Run) = .empty;
    const raw = std.mem.trim(u8, raw_in, WHITESPACE);
    if (raw.len == 0) return .{ .runs = runs.items };
    const r = try repr(a, raw);
    var it = std.mem.splitScalar(u8, raw, ',');
    while (it.next()) |piece| {
        const entry = std.mem.trim(u8, piece, WHITESPACE);
        if (entry.len == 0) return .{ .refused = try std.fmt.allocPrint(a, "[komira] rerun = {s}: an empty entry; give `<cell>//<package>:<name>#<n>`, comma-separated", .{r}) };
        const where = try std.fmt.allocPrint(a, "[komira] rerun = {s}: the entry {s}", .{ r, try repr(a, entry) });
        const i = std.mem.lastIndexOfScalar(u8, entry, '#') orelse
            return .{ .refused = try std.fmt.allocPrint(a, "{s} has no `#<n>`; give `<cell>//<package>:<name>#<n>`", .{where}) };
        const label = std.mem.trim(u8, entry[0..i], WHITESPACE);
        const n = std.mem.trim(u8, entry[i + 1 ..], WHITESPACE);
        if (!isWholeNumber(n)) return .{ .refused = try std.fmt.allocPrint(a, "{s}: `{s}` is not a whole number from 1", .{ where, n }) };
        if (std.mem.startsWith(u8, label, "//")) return .{ .refused = try std.fmt.allocPrint(a, "{s}: name the cell, as `komira{s}` or `<cell>{s}`", .{ where, label, label }) };
        if (std.mem.indexOfAny(u8, label, "[(") != null) return .{ .refused = try std.fmt.allocPrint(a, "{s}: name the target, without a sub-target or a configuration", .{where}) };
        const parts = splitLabel(label) orelse return .{ .refused = try std.fmt.allocPrint(a, "{s}: `{s}` is not a target label `<cell>//<package>:<name>`", .{ where, label }) };
        for (runs.items) |seen| if (std.mem.eql(u8, seen.label, label))
            return .{ .refused = try std.fmt.allocPrint(a, "[komira] rerun = {s}: {s} is named twice", .{ r, label }) };
        try runs.append(a, .{ .label = label, .parts = parts, .n = n });
    }
    return .{ .runs = runs.items };
}

fn byLabel(_: void, x: Run, y: Run) bool {
    return std.mem.lessThan(u8, x.label, y.label);
}

/// Whether any target of the query is in `prefix` (a package, `cell//pkg:`, or a cell, `cell//`).
fn holdsPrefix(obj: std.json.ObjectMap, prefix: []const u8) bool {
    for (obj.keys()) |k| if (std.mem.startsWith(u8, k, prefix)) return true;
    return false;
}

/// check.bxl's verdict on `raw`, the value of `[komira] rerun`, over `query`, the JSON of the
/// buildrules query (the file comment). The query is read only when the value parses.
pub fn verdict(a: std.mem.Allocator, raw: []const u8, query: []const u8) error{OutOfMemory}!Verdict {
    const runs = switch (try parse(a, raw)) {
        .refused => |m| return .{ .refused = m },
        .runs => |rs| rs,
    };
    if (runs.len == 0) return .{ .refused = "[komira] rerun is not set: pass -c komira.rerun='<cell>//<package>:<name>#<n>'" };
    const sorted = try a.dupe(Run, runs);
    std.mem.sort(Run, sorted, {}, byLabel);
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, a, query, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .bad_query,
    };
    const obj = switch (parsed) {
        .object => |o| o,
        else => return .bad_query,
    };
    var out: std.ArrayList(u8) = .empty;
    for (sorted) |r| {
        const p = r.parts;
        const node = obj.get(r.label) orelse {
            if (!holdsPrefix(obj, p.cell)) return .{ .refused = try std.fmt.allocPrint(a, "[komira] rerun names {s}, of a cell the query holds no target of: query that cell's graph", .{r.label}) };
            const in_package = try std.fmt.allocPrint(a, "{s}:", .{p.package});
            if (holdsPrefix(obj, in_package)) return .{ .refused = try std.fmt.allocPrint(a, "Unknown target `{s}` from package `{s}`.", .{ p.name, p.package }) };
            return .{ .refused = try std.fmt.allocPrint(a, "Error loading targets in package `{s}` for target `{s}`", .{ p.package, r.label }) };
        };
        const attrs = switch (node) {
            .object => |o| o,
            else => return .bad_query,
        };
        const takes = if (attrs.get("_rerun")) |v| switch (v) {
            .string => |s| std.mem.eql(u8, s, raw),
            else => false,
        } else false;
        if (!takes) return .{ .refused = try std.fmt.allocPrint(a, "[komira] rerun names {s}, which runs no test action: its rule does not call rerun_env (tools/build/rerun/README.md lists the rules that do)", .{r.label}) };
        try out.print(a, "rerun: {s} runs its test actions again with KOMIRA_RERUN={s}\n", .{ r.label, r.n });
    }
    return .{ .accepted = out.items };
}

pub const USAGE = "usage: rerun_check --rerun <value> --query <file>\n";

/// The values of `--rerun` and `--query`, in either order, each once, and nothing else; or null.
pub fn flags(args: []const []const u8) ?[2][]const u8 {
    if (args.len != 4) return null;
    if (std.mem.eql(u8, args[0], "--rerun") and std.mem.eql(u8, args[2], "--query")) return .{ args[1], args[3] };
    if (std.mem.eql(u8, args[0], "--query") and std.mem.eql(u8, args[2], "--rerun")) return .{ args[3], args[1] };
    return null;
}

/// The command line (without the program name) to an exit code, with stdout and stderr as given.
pub fn run(a: std.mem.Allocator, dir: std.fs.Dir, args: []const []const u8, out: *std.Io.Writer, err: *std.Io.Writer) !u8 {
    const f = flags(args) orelse {
        try err.writeAll(USAGE);
        return EXIT_USAGE;
    };
    const rerun = f[0];
    const query = f[1];
    const text = dir.readFileAlloc(a, query, 1 << 31) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try err.print("rerun_check: cannot read {s}: {s}\n", .{ query, @errorName(e) });
            return EXIT_QUERY;
        },
    };
    switch (try verdict(a, rerun, text)) {
        .accepted => |lines| {
            try out.writeAll(lines);
            return EXIT_OK;
        },
        .refused => |m| {
            try err.print("{s}\n", .{m});
            return EXIT_REFUSED;
        },
        .bad_query => {
            try err.print("rerun_check: {s} is not the JSON object of a buildrules query\n", .{query});
            return EXIT_QUERY;
        },
    }
}
