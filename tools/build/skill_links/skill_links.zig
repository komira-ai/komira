//! skill_links (README.md): the two checks of a skill that `docs_site` does not make.
//!
//!   skill_links links --text FILE --display PATH --repo URL --example NAME=PATH... --out FILE
//!   skill_links in-dist --dist DIR --bundle DIR --skill NAME --out FILE
//!
//! `links` holds every link of a skill's text to the files of tested examples: each link is an anchor
//! of the page or `<URL><PATH>`, where PATH is a file of one of the examples (`--example NAME=PATH`, one
//! per file), and each example is linked at least once. A URL written outside a link is refused, so no
//! address escapes the check.
//!
//! `in-dist` holds the `skills/` directory of a built site (`--dist`) to the bundle `skillbundle
//! assemble` wrote (`--bundle`): the same paths, each a file in both or a directory in both, each file
//! the same bytes, and `<skill>/SKILL.md` and `<skill>.tar.gz` among them.
//!
//! Exit 0: no refusal, and `--out` written. Exit 1: one line for each refusal on stderr, and no `--out`.
//! Exit 2: usage, an input that cannot be read, or an `--out` that cannot be written.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const EXIT_OK = 0;
pub const EXIT_REFUSED = 1;
pub const EXIT_USAGE = 2;

pub const USAGE =
    \\usage: skill_links links --text FILE --display PATH --repo URL --example NAME=PATH... --out FILE
    \\       skill_links in-dist --dist DIR --bundle DIR --skill NAME --out FILE
    \\
;

/// The largest file either verb reads.
const MAX_FILE = 1 << 26;

/// A link of a page: its line (1-based), its destination, and the offset of the destination in the text.
pub const Link = struct { line: usize, dest: []const u8, offset: usize };

/// What a page links, and the lines holding a URL that no link holds.
pub const Scan = struct { links: []const Link, bare: []const usize };

/// A tested example: the name of its target and the repository paths of its files.
pub const Example = struct { name: []const u8, files: []const []const u8 };

/// `list` with `item` after its items, in a new slice of `alloc`: the lists of links and of refusals are short, and
/// so every push allocates and can fail the same way.
fn push(comptime T: type, alloc: Allocator, list: *[]T, item: T) !void {
    const grown = try alloc.alloc(T, list.len + 1);
    @memcpy(grown[0..list.len], list.*);
    grown[list.len] = item;
    list.* = grown;
}

fn startsWithAny(s: []const u8, prefixes: []const []const u8) bool {
    for (prefixes) |p| if (std.mem.startsWith(u8, s, p)) return true;
    return false;
}

const SCHEMES = [_][]const u8{ "http://", "https://" };

/// The opening of a fenced block on `line` (up to three spaces, then three or more of ` or ~): its
/// character and length.
fn fenceOf(line: []const u8) ?struct { u8, usize } {
    var i: usize = 0;
    while (i < 3 and i < line.len and line[i] == ' ') i += 1;
    if (i >= line.len or (line[i] != '`' and line[i] != '~')) return null;
    const c = line[i];
    var n: usize = 0;
    while (i + n < line.len and line[i + n] == c) n += 1;
    if (n < 3) return null;
    return .{ c, n };
}

/// `line` with each code span made spaces (a run of n backticks to the next run of exactly n).
fn maskCodeSpans(alloc: Allocator, line: []const u8) ![]u8 {
    const out = try alloc.dupe(u8, line);
    var i: usize = 0;
    while (i < out.len) {
        if (out[i] != '`') {
            i += 1;
            continue;
        }
        var n: usize = 0;
        while (i + n < out.len and out[i + n] == '`') n += 1;
        var j = i + n;
        const close: ?usize = while (j < out.len) {
            if (out[j] != '`') {
                j += 1;
                continue;
            }
            var m: usize = 0;
            while (j + m < out.len and out[j + m] == '`') m += 1;
            if (m == n) break j + m;
            j += m;
        } else null;
        if (close) |end| {
            @memset(out[i..end], ' ');
            i = end;
        } else {
            i += n;
        }
    }
    return out;
}

/// The destination at `line[j..]` of an inline link: `<...>`, or the bytes up to a space or `)`. Null
/// when it is not closed on the line.
fn inlineDest(line: []const u8, j: usize) ?[]const u8 {
    if (j < line.len and line[j] == '<') {
        const end = std.mem.indexOfScalarPos(u8, line, j + 1, '>') orelse return null;
        return line[j + 1 .. end];
    }
    const end = std.mem.indexOfAnyPos(u8, line, j, " )") orelse return null;
    return line[j..end];
}

/// The links of `text` outside fenced blocks and code spans: inline links and images, reference
/// definitions and autolinks, in page order; and each line holding a URL outside them.
pub fn scan(alloc: Allocator, text: []const u8) !Scan {
    var out: []Link = &.{};
    var bare = std.ArrayList(usize).empty;
    var fence: ?struct { u8, usize } = null;
    var start: usize = 0;
    var number: usize = 0;
    while (start < text.len) {
        const end = std.mem.indexOfScalarPos(u8, text, start, '\n') orelse text.len;
        const raw = text[start..end];
        const at = start;
        start = end + 1;
        number += 1;
        if (fence) |f| {
            if (fenceOf(raw)) |g| {
                const rest = std.mem.trimLeft(u8, raw, " ");
                if (g[0] == f[0] and g[1] >= f[1] and std.mem.trimRight(u8, rest[g[1]..], " ").len == 0) fence = null;
            }
            continue;
        }
        if (fenceOf(raw)) |f| {
            fence = f;
            continue;
        }
        const line = try maskCodeSpans(alloc, raw);
        const first = out.len;
        var i: usize = 0;
        while (i < line.len) : (i += 1) {
            const dest: ?[]const u8 = if (std.mem.startsWith(u8, line[i..], "]("))
                inlineDest(line, i + 2)
            else if (line[i] == '<' and startsWithAny(line[i + 1 ..], &SCHEMES))
                inlineDest(line, i)
            else
                null;
            if (dest) |d| {
                const off = @intFromPtr(d.ptr) - @intFromPtr(line.ptr);
                try push(Link, alloc, &out, .{ .line = number, .dest = raw[off .. off + d.len], .offset = at + off });
                i = off + d.len;
            }
        }
        const lead = std.mem.indexOfNone(u8, line, " ") orelse line.len;
        if (lead <= 3 and lead < line.len and line[lead] == '[') {
            if (std.mem.indexOf(u8, line[lead..], "]:")) |close| {
                const from = std.mem.indexOfNonePos(u8, line, lead + close + 2, " ") orelse line.len;
                const to = std.mem.indexOfScalarPos(u8, line, from, ' ') orelse line.len;
                if (to > from) try push(Link, alloc, &out, .{ .line = number, .dest = raw[from..to], .offset = at + from });
            }
        }
        // A URL whose bytes no link of the line holds.
        for (SCHEMES) |s| {
            var p: usize = 0;
            while (std.mem.indexOfPos(u8, line, p, s)) |q| : (p = q + 1) {
                const held = for (out[first..]) |l| {
                    if (at + q >= l.offset and at + q < l.offset + l.dest.len) break true;
                } else false;
                if (!held and (bare.items.len == 0 or bare.items[bare.items.len - 1] != number)) try bare.append(alloc, number);
            }
        }
    }
    return .{ .links = out, .bare = try bare.toOwnedSlice(alloc) };
}

/// The refusals of `text` (shown as `display`) against `examples`, each one line, in page order and
/// then in the order of `examples`. `repo` is the URL a link puts before a repository path.
pub fn checkLinks(alloc: Allocator, display: []const u8, text: []const u8, repo: []const u8, examples: []const Example) ![]const []const u8 {
    const s = try scan(alloc, text);
    var refusals: [][]const u8 = &.{};
    const linked = try alloc.alloc(bool, examples.len);
    @memset(linked, false);
    for (s.links) |l| {
        if (l.dest.len > 0 and l.dest[0] == '#') continue;
        if (std.mem.startsWith(u8, l.dest, repo)) {
            const path = l.dest[repo.len..];
            const found = search: for (examples, 0..) |e, k| {
                for (e.files) |f| if (std.mem.eql(u8, f, path)) break :search k;
            } else null;
            if (found) |k| {
                linked[k] = true;
                continue;
            }
            try push([]const u8, alloc, &refusals, try std.fmt.allocPrint(alloc, "{s}:{d}: `{s}` names no file of a tested example", .{ display, l.line, l.dest }));
            continue;
        }
        try push([]const u8, alloc, &refusals, try std.fmt.allocPrint(alloc, "{s}:{d}: `{s}` is neither a file of a tested example under {s} nor an anchor of the page", .{ display, l.line, l.dest, repo }));
    }
    for (s.bare) |n| {
        try push([]const u8, alloc, &refusals, try std.fmt.allocPrint(alloc, "{s}:{d}: a URL outside a link: write it as a link to a file of a tested example", .{ display, n }));
    }
    for (examples, linked) |e, was| {
        if (!was) try push([]const u8, alloc, &refusals, try std.fmt.allocPrint(alloc, "{s}: no link names a file of the tested example {s}: link one, or take it out of the list", .{ display, e.name }));
    }
    return refusals;
}

const Kind = enum { file, directory, other };

const Entry = struct { path: []const u8, kind: Kind };

fn entryLess(_: void, a: Entry, b: Entry) bool {
    return std.mem.lessThan(u8, a.path, b.path);
}

/// The entries under `dir`, sorted by path.
fn entries(alloc: Allocator, dir: std.fs.Dir) ![]Entry {
    var list = std.ArrayList(Entry).empty;
    var walker = try dir.walk(alloc);
    defer walker.deinit();
    while (try walker.next()) |e| {
        const kind: Kind = switch (e.kind) {
            .file => .file,
            .directory => .directory,
            else => .other,
        };
        try list.append(alloc, .{ .path = try alloc.dupe(u8, e.path), .kind = kind });
    }
    const out = try list.toOwnedSlice(alloc);
    std.mem.sort(Entry, out, {}, entryLess);
    return out;
}

fn find(list: []const Entry, path: []const u8) ?Entry {
    for (list) |e| if (std.mem.eql(u8, e.path, path)) return e;
    return null;
}

/// The refusals of the site's `skills/` (`site`) against the bundle (`bundle`) of the skill `skill`, one
/// line each, by path; and the files they share, by path, when there is none.
pub fn checkDist(alloc: Allocator, site: std.fs.Dir, bundle: std.fs.Dir, skill: []const u8) !struct { refusals: []const []const u8, files: []const []const u8 } {
    const ours = try entries(alloc, bundle);
    const theirs = try entries(alloc, site);
    var refusals: [][]const u8 = &.{};
    var files = std.ArrayList([]const u8).empty;
    const md = try std.fmt.allocPrint(alloc, "{s}/SKILL.md", .{skill});
    const tarball = try std.fmt.allocPrint(alloc, "{s}.tar.gz", .{skill});
    for ([_][]const u8{ md, tarball }) |must| {
        const e = find(ours, must);
        if (e == null or e.?.kind != .file) try push([]const u8, alloc, &refusals, try std.fmt.allocPrint(alloc, "{s}: not a file of the bundle", .{must}));
    }
    for (ours) |e| {
        const other = find(theirs, e.path) orelse {
            try push([]const u8, alloc, &refusals, try std.fmt.allocPrint(alloc, "{s}: in the bundle only", .{e.path}));
            continue;
        };
        if (e.kind == .other or other.kind == .other) {
            try push([]const u8, alloc, &refusals, try std.fmt.allocPrint(alloc, "{s}: neither a file nor a directory", .{e.path}));
        } else if (e.kind != other.kind) {
            try push([]const u8, alloc, &refusals, try std.fmt.allocPrint(alloc, "{s}: a {s} in the bundle and a {s} in the site", .{ e.path, @tagName(e.kind), @tagName(other.kind) }));
        } else if (e.kind == .file) {
            const a = try bundle.readFileAlloc(alloc, e.path, MAX_FILE);
            const b = try site.readFileAlloc(alloc, e.path, MAX_FILE);
            if (std.mem.eql(u8, a, b)) {
                try files.append(alloc, e.path);
            } else {
                try push([]const u8, alloc, &refusals, try std.fmt.allocPrint(alloc, "{s}: the bytes differ ({d} in the bundle, {d} in the site)", .{ e.path, a.len, b.len }));
            }
        }
    }
    for (theirs) |e| {
        if (find(ours, e.path) == null) try push([]const u8, alloc, &refusals, try std.fmt.allocPrint(alloc, "{s}: in the site only", .{e.path}));
    }
    return .{ .refusals = refusals, .files = try files.toOwnedSlice(alloc) };
}

/// The flags of a command: the value of each of its names, and the values of its repeated flag.
const Flags = struct { values: []const []const u8, many: []const []const u8 };

/// The value of each flag of `names`, given once each, and of the `repeated` flag, given once or more when
/// there is one; null for anything else.
fn parseFlags(alloc: Allocator, args: []const []const u8, names: []const []const u8, repeated: ?[]const u8) !?Flags {
    if (args.len % 2 != 0) return null;
    const once = try alloc.alloc(?[]const u8, names.len);
    @memset(once, null);
    var many = std.ArrayList([]const u8).empty;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const k = for (names, 0..) |n, j| {
            if (std.mem.eql(u8, args[i], n)) break j;
        } else null;
        if (k) |j| {
            if (once[j] != null) return null;
            once[j] = args[i + 1];
        } else if (repeated != null and std.mem.eql(u8, args[i], repeated.?)) {
            try many.append(alloc, args[i + 1]);
        } else return null;
    }
    const values = try alloc.alloc([]const u8, names.len);
    for (once, values) |v, *o| o.* = v orelse return null;
    if (repeated != null and many.items.len == 0) return null;
    return .{ .values = values, .many = try many.toOwnedSlice(alloc) };
}

/// The examples of `NAME=PATH` values, in the order each name is first given; null when one is not that.
fn examplesOf(alloc: Allocator, values: []const []const u8) !?[]const Example {
    var names = std.ArrayList([]const u8).empty;
    var files = std.ArrayList(std.ArrayList([]const u8)).empty;
    for (values) |v| {
        const eq = std.mem.indexOfScalar(u8, v, '=') orelse return null;
        if (eq == 0 or eq + 1 == v.len) return null;
        const name = v[0..eq];
        const k = for (names.items, 0..) |n, j| {
            if (std.mem.eql(u8, n, name)) break j;
        } else blk: {
            try names.append(alloc, name);
            try files.append(alloc, .empty);
            break :blk names.items.len - 1;
        };
        try files.items[k].append(alloc, v[eq + 1 ..]);
    }
    const out = try alloc.alloc(Example, names.items.len);
    for (out, names.items, files.items) |*e, n, *f| e.* = .{ .name = n, .files = try f.toOwnedSlice(alloc) };
    return out;
}

fn report(err: *std.Io.Writer, refusals: []const []const u8) !u8 {
    for (refusals) |r| try err.print("{s}\n", .{r});
    return EXIT_REFUSED;
}

fn writeOut(dir: std.fs.Dir, err: *std.Io.Writer, path: []const u8, lines: []const []const u8, alloc: Allocator) !u8 {
    var text: []const u8 = "";
    for (lines) |l| text = try std.fmt.allocPrint(alloc, "{s}{s}\n", .{ text, l });
    dir.writeFile(.{ .sub_path = path, .data = text }) catch |e| {
        try err.print("skill_links: cannot write {s}: {s}\n", .{ path, @errorName(e) });
        return EXIT_USAGE;
    };
    return EXIT_OK;
}

fn runLinks(alloc: Allocator, dir: std.fs.Dir, args: []const []const u8, err: *std.Io.Writer) !u8 {
    const parsed = try parseFlags(alloc, args, &.{ "--text", "--display", "--repo", "--out" }, "--example") orelse {
        try err.writeAll(USAGE);
        return EXIT_USAGE;
    };
    const v = parsed.values;
    const examples = try examplesOf(alloc, parsed.many) orelse {
        try err.writeAll(USAGE);
        return EXIT_USAGE;
    };
    const text = dir.readFileAlloc(alloc, v[0], MAX_FILE) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        try err.print("skill_links: cannot read {s}: {s}\n", .{ v[0], @errorName(e) });
        return EXIT_USAGE;
    };
    const refusals = try checkLinks(alloc, v[1], text, v[2], examples);
    if (refusals.len > 0) return report(err, refusals);
    var linked = std.ArrayList([]const u8).empty;
    for (examples) |e| try linked.append(alloc, e.name);
    return writeOut(dir, err, v[3], linked.items, alloc);
}

fn openIterable(dir: std.fs.Dir, path: []const u8, err: *std.Io.Writer) !?std.fs.Dir {
    return dir.openDir(path, .{ .iterate = true }) catch |e| {
        try err.print("skill_links: cannot open {s}: {s}\n", .{ path, @errorName(e) });
        return null;
    };
}

fn runInDist(alloc: Allocator, dir: std.fs.Dir, args: []const []const u8, err: *std.Io.Writer) !u8 {
    const parsed = try parseFlags(alloc, args, &.{ "--dist", "--bundle", "--skill", "--out" }, null) orelse {
        try err.writeAll(USAGE);
        return EXIT_USAGE;
    };
    const v = parsed.values;
    const skills = try std.fmt.allocPrint(alloc, "{s}/skills", .{v[0]});
    var site = try openIterable(dir, skills, err) orelse return EXIT_USAGE;
    defer site.close();
    var bundle = try openIterable(dir, v[1], err) orelse return EXIT_USAGE;
    defer bundle.close();
    const r = try checkDist(alloc, site, bundle, v[2]);
    if (r.refusals.len > 0) return report(err, r.refusals);
    return writeOut(dir, err, v[3], r.files, alloc);
}

/// The command line (without the program's name) to an exit code; refusals and errors go to `err`.
pub fn run(alloc: Allocator, dir: std.fs.Dir, args: []const []const u8, err: *std.Io.Writer) !u8 {
    if (args.len > 0 and std.mem.eql(u8, args[0], "links")) return runLinks(alloc, dir, args[1..], err);
    if (args.len > 0 and std.mem.eql(u8, args[0], "in-dist")) return runInDist(alloc, dir, args[1..], err);
    try err.writeAll(USAGE);
    return EXIT_USAGE;
}
