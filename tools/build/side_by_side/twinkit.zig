//! twinkit: what the twins of komira's target-list BXL scripts share (README.md, "The list cases"): their
//! command line, their data file, and the JSON of the buildrules queries they read.
//!
//!   <twin> queries --data <file>
//!   <twin> answer --data <file> [--query <name>=<file>]... [--out <dir>]
//!
//! `queries` prints the buildrules queries the twin reads, one per line:
//! `<name><TAB><cell><TAB><attribute regex><TAB><expression>`. The side-by-side runner runs each as
//! `buildrules uquery <expression> --store <store of the cell> --cell <cell> --json`, with
//! `--output-attribute <regex>` unless the regex is empty (then the query prints a JSON list of
//! labels), and hands its output to `answer` as `--query <name>=<file>`.
//!
//! `answer` prints what the BXL script prints: exit 0 and the script's stdout; exit 3 (Buck2's exit
//! for a BXL script's fail()) and its message on stderr, whose first line is the one a fail() shows
//! on Buck2's `error:` line. With `--out <dir>`, each line of an accepted stdout is also written as an
//! empty file under <dir>: the directory a script that builds its files (`ctx.output.ensure`) prints.
//!
//! Exit 1: an input that cannot be read or is not what the twin reads, named. Exit 2: usage.
//!
//! The data file holds what the script loads from Starlark (`.bzl` constants), written by
//! `//tools/build/side_by_side:tools` (defs.bzl): one row per line, `<key><TAB><field>...`; a blank
//! line or one starting with `#` is skipped.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const EXIT_OK = 0;
pub const EXIT_INPUT = 1;
pub const EXIT_USAGE = 2;
pub const EXIT_REFUSED = 3;

/// An input that is not what the twin reads: `Ctx.why` says which and why.
pub const Error = error{ OutOfMemory, BadInput };

/// A buildrules query a twin reads: the expression over the store of `cell`, printing the
/// attributes `attrs` matches (none when it is empty).
pub const Query = struct { name: []const u8, cell: []const u8, attrs: []const u8, expr: []const u8 };

/// What the script says: its stdout, or the message of its fail().
pub const Verdict = union(enum) { accepted: []const u8, refused: []const u8 };

/// A twin: the queries it reads, and its answer over them.
pub const Twin = struct {
    /// Its program name, for messages.
    name: []const u8,
    queries: *const fn (c: *Ctx) Error![]const Query,
    answer: *const fn (c: *Ctx) Error!Verdict,
};

/// The data file: its rows, each a key and its fields, in the file's order.
pub const Data = struct {
    rows: []const Row = &.{},

    pub const Row = struct { key: []const u8, fields: []const []const u8 };

    /// The rows of the file, or null when a line that is neither blank nor a comment has no tab or
    /// an empty key.
    pub fn parse(a: Allocator, text: []const u8) error{OutOfMemory}!?Data {
        var rows: std.ArrayList(Row) = .empty;
        var it = std.mem.splitScalar(u8, text, '\n');
        while (it.next()) |line| {
            if (line.len == 0 or line[0] == '#') continue;
            const tab = std.mem.indexOfScalar(u8, line, '\t') orelse return null;
            if (tab == 0) return null;
            var fields: std.ArrayList([]const u8) = .empty;
            var cols = std.mem.splitScalar(u8, line[tab + 1 ..], '\t');
            while (cols.next()) |f| try fields.append(a, f);
            try rows.append(a, .{ .key = line[0..tab], .fields = fields.items });
        }
        return .{ .rows = rows.items };
    }
};

/// A query's output that names `name`, as `--query <name>=<file>` gave it.
pub const Input = struct { name: []const u8, text: []const u8 };

/// A target of a query's JSON and its attributes.
pub const Target = struct { label: []const u8, attrs: std.json.ObjectMap };

fn byLabel(_: void, x: Target, y: Target) bool {
    return std.mem.lessThan(u8, x.label, y.label);
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// What a twin reads, and the reason of an input it refuses.
pub const Ctx = struct {
    a: Allocator,
    /// The checkout: the directory relative paths are read from.
    dir: std.fs.Dir,
    data: Data = .{},
    inputs: []const Input = &.{},
    /// Why the last BadInput was given.
    why: []const u8 = "",

    /// Gives BadInput, with the message `fmt` makes of `args` (OutOfMemory when it cannot be made).
    /// Used as `return c.bad(...)`.
    pub fn bad(c: *Ctx, comptime fmt: []const u8, args: anytype) Error {
        c.why = std.fmt.allocPrint(c.a, fmt, args) catch return error.OutOfMemory;
        return error.BadInput;
    }

    /// The fields of every row of `key`, in the file's order.
    pub fn all(c: *Ctx, key: []const u8) Error![]const []const []const u8 {
        var out: std.ArrayList([]const []const u8) = .empty;
        for (c.data.rows) |r| if (std.mem.eql(u8, r.key, key)) try out.append(c.a, r.fields);
        return out.items;
    }

    /// The first field of every row of `key`.
    pub fn values(c: *Ctx, key: []const u8) Error![]const []const u8 {
        const rows = try c.all(key);
        const out = try c.a.alloc([]const u8, rows.len);
        for (rows, out) |r, *o| o.* = r[0];
        return out;
    }

    /// The first field of the one row of `key`: BadInput when there is none or more than one.
    pub fn one(c: *Ctx, key: []const u8) Error![]const u8 {
        const rows = try c.all(key);
        if (rows.len != 1) return c.bad("the data holds {d} `{s}` rows, not one", .{ rows.len, key });
        return rows[0][0];
    }

    /// The text of the query `name`: BadInput when no `--query` gave it.
    pub fn text(c: *Ctx, name: []const u8) Error![]const u8 {
        for (c.inputs) |i| if (std.mem.eql(u8, i.name, name)) return i.text;
        return c.bad("no --query {s}=<file> was given", .{name});
    }

    fn json(c: *Ctx, name: []const u8) Error!std.json.Value {
        const t = try c.text(name);
        return std.json.parseFromSliceLeaky(std.json.Value, c.a, t, .{}) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return c.bad("the query {s} is not JSON", .{name}),
        };
    }

    /// The targets of the query `name` (a JSON object from each label to the object of its
    /// attributes), sorted by label.
    pub fn targets(c: *Ctx, name: []const u8) Error![]const Target {
        const obj = switch (try c.json(name)) {
            .object => |o| o,
            else => return c.bad("the query {s} is not a JSON object of targets", .{name}),
        };
        const out = try c.a.alloc(Target, obj.count());
        for (obj.keys(), obj.values(), out) |label, v, *o| o.* = .{ .label = label, .attrs = switch (v) {
            .object => |x| x,
            else => return c.bad("the attributes of {s} in the query {s} are not an object", .{ label, name }),
        } };
        std.mem.sort(Target, out, {}, byLabel);
        return out;
    }

    /// The labels of the query `name` (a JSON list of strings, as a query with no attribute
    /// prints), sorted.
    pub fn labels(c: *Ctx, name: []const u8) Error![]const []const u8 {
        const list = switch (try c.json(name)) {
            .array => |l| l,
            else => return c.bad("the query {s} is not a JSON list of labels", .{name}),
        };
        const out = try c.a.alloc([]const u8, list.items.len);
        for (list.items, out) |v, *o| o.* = switch (v) {
            .string => |s| s,
            else => return c.bad("the query {s} is not a JSON list of labels", .{name}),
        };
        std.mem.sort([]const u8, out, {}, lessThan);
        return out;
    }

    /// The paths of the files under the directory `root` of the checkout (relative to the checkout,
    /// `root/...`), sorted; none when `root` does not exist, as BXL's `ctx.fs.exists` reads it.
    pub fn files(c: *Ctx, root: []const u8) Error![]const []const u8 {
        var d = c.dir.openDir(root, .{ .iterate = true }) catch |e| switch (e) {
            error.FileNotFound => return &.{},
            else => return c.bad("cannot list {s}: {s}", .{ root, @errorName(e) }),
        };
        defer d.close();
        var out: std.ArrayList([]const u8) = .empty;
        var walker = try d.walk(c.a);
        defer walker.deinit();
        while (walker.next() catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return c.bad("cannot list {s}: {s}", .{ root, @errorName(e) }),
        }) |entry| {
            if (entry.kind == .directory) continue;
            try out.append(c.a, try std.fs.path.join(c.a, &.{ root, entry.path }));
        }
        std.mem.sort([]const u8, out.items, {}, lessThan);
        return out.items;
    }

    /// The list of strings `key` of `t`: null when it is absent, BadInput when it is not a list of
    /// strings.
    pub fn strings(c: *Ctx, t: Target, key: []const u8) Error!?[]const []const u8 {
        const v = t.attrs.get(key) orelse return null;
        const list = switch (v) {
            .array => |l| l,
            else => return c.bad("the {s} of {s} is not a list of strings", .{ key, t.label }),
        };
        const out = try c.a.alloc([]const u8, list.items.len);
        for (list.items, out) |x, *o| o.* = switch (x) {
            .string => |s| s,
            else => return c.bad("the {s} of {s} is not a list of strings", .{ key, t.label }),
        };
        return out;
    }
};

/// The string attribute `key` of `t`, or null when it is absent or not a string.
pub fn stringAttr(t: Target, key: []const u8) ?[]const u8 {
    return switch (t.attrs.get(key) orelse return null) {
        .string => |s| s,
        else => null,
    };
}

/// The target of `list` labelled `label`, or null (a binary search: `list` is sorted by label).
pub fn find(list: []const Target, label: []const u8) ?Target {
    var lo: usize = 0;
    var hi: usize = list.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        switch (std.mem.order(u8, list[mid].label, label)) {
            .eq => return list[mid],
            .lt => lo = mid + 1,
            .gt => hi = mid,
        }
    }
    return null;
}

pub fn usage(a: Allocator, name: []const u8) error{OutOfMemory}![]const u8 {
    return std.fmt.allocPrint(a, "usage: {s} queries --data <file>\n       {s} answer --data <file> [--query <name>=<file>]... [--out <dir>]\n", .{ name, name });
}

/// The parsed command line: the verb, the data file, the `--query` pairs (name, path) and `--out`.
pub const Args = struct {
    answer: bool,
    data: []const u8,
    queries: []const [2][]const u8,
    out: ?[]const u8,
};

/// The command line (without the program name), or null when it is not one of the two forms:
/// `--data` once, `--query` only with `answer` and each name once, `--out` only with `answer` and once.
pub fn parseArgs(a: Allocator, args: []const []const u8) error{OutOfMemory}!?Args {
    if (args.len == 0) return null;
    const answer = std.mem.eql(u8, args[0], "answer");
    if (!answer and !std.mem.eql(u8, args[0], "queries")) return null;
    var data: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var queries: std.ArrayList([2][]const u8) = .empty;
    var i: usize = 1;
    while (i < args.len) : (i += 2) {
        if (i + 1 == args.len) return null;
        const flag = args[i];
        const value = args[i + 1];
        if (std.mem.eql(u8, flag, "--data")) {
            if (data != null) return null;
            data = value;
        } else if (answer and std.mem.eql(u8, flag, "--out")) {
            if (out != null) return null;
            out = value;
        } else if (answer and std.mem.eql(u8, flag, "--query")) {
            const eq = std.mem.indexOfScalar(u8, value, '=') orelse return null;
            if (eq == 0 or eq + 1 == value.len) return null;
            for (queries.items) |q| if (std.mem.eql(u8, q[0], value[0..eq])) return null;
            try queries.append(a, .{ value[0..eq], value[eq + 1 ..] });
        } else return null;
    }
    return .{ .answer = answer, .data = data orelse return null, .queries = queries.items, .out = out };
}

fn readInput(a: Allocator, dir: std.fs.Dir, name: []const u8, path: []const u8, err: *std.Io.Writer) !?[]const u8 {
    return dir.readFileAlloc(a, path, 1 << 31) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try err.print("{s}: cannot read {s}: {s}\n", .{ name, path, @errorName(e) });
            return null;
        },
    };
}

/// Writes an empty file under `root` at each line of `listing`; a line holding `..`, an empty part
/// or a leading `/` is refused (null names it), so nothing is written outside `root`.
pub fn writeFiles(dir: std.fs.Dir, root: []const u8, listing: []const u8) !?[]const u8 {
    var it = std.mem.splitScalar(u8, listing, '\n');
    while (it.next()) |line| {
        if (line.len == 0) continue;
        if (line[0] == '/') return line;
        var parts = std.mem.splitScalar(u8, line, '/');
        while (parts.next()) |p| if (p.len == 0 or std.mem.eql(u8, p, "..") or std.mem.eql(u8, p, ".")) return line;
    }
    var out = try dir.makeOpenPath(root, .{});
    defer out.close();
    it.reset();
    while (it.next()) |line| {
        if (line.len == 0) continue;
        if (std.fs.path.dirname(line)) |parent| try out.makePath(parent);
        try out.writeFile(.{ .sub_path = line, .data = "" });
    }
    return null;
}

/// The command line (without the program name) to an exit code, with stdout and stderr as given.
pub fn run(a: Allocator, dir: std.fs.Dir, twin: Twin, args: []const []const u8, out: *std.Io.Writer, err: *std.Io.Writer) !u8 {
    const f = (try parseArgs(a, args)) orelse {
        try err.writeAll(try usage(a, twin.name));
        return EXIT_USAGE;
    };
    const data_text = (try readInput(a, dir, twin.name, f.data, err)) orelse return EXIT_INPUT;
    const data = (try Data.parse(a, data_text)) orelse {
        try err.print("{s}: {s}: each line is `<key><TAB><field>...`\n", .{ twin.name, f.data });
        return EXIT_INPUT;
    };
    var c: Ctx = .{ .a = a, .dir = dir, .data = data };
    if (!f.answer) {
        const queries = twin.queries(&c) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadInput => {
                try err.print("{s}: {s}: {s}\n", .{ twin.name, f.data, c.why });
                return EXIT_INPUT;
            },
        };
        for (queries) |q| try out.print("{s}\t{s}\t{s}\t{s}\n", .{ q.name, q.cell, q.attrs, q.expr });
        return EXIT_OK;
    }
    const inputs = try a.alloc(Input, f.queries.len);
    for (f.queries, inputs) |q, *i| i.* = .{ .name = q[0], .text = (try readInput(a, dir, twin.name, q[1], err)) orelse return EXIT_INPUT };
    c.inputs = inputs;
    const v = twin.answer(&c) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadInput => {
            try err.print("{s}: {s}\n", .{ twin.name, c.why });
            return EXIT_INPUT;
        },
    };
    switch (v) {
        .accepted => |s| {
            if (f.out) |root| if (try writeFiles(dir, root, s)) |line| {
                try err.print("{s}: will not write `{s}`: a path under --out is relative, with no empty, `.` or `..` part\n", .{ twin.name, line });
                return EXIT_INPUT;
            };
            try out.writeAll(s);
            return EXIT_OK;
        },
        .refused => |m| {
            try err.print("{s}\n", .{m});
            return EXIT_REFUSED;
        },
    }
}

