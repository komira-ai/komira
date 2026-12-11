//! rt_entries: the entry-point check of docs/design/static_mojo_programs.md
//! section 3.3. `check` is red when a program's object imports a name that one
//! of the Mojo runtime libraries defines and the static runtime's archive does
//! not; `golden` compares the entries table (third_party/mojo_compiler_rt/
//! entries.tsv) with the archive, the fixture objects and the runtime libraries.
//!
//! The logic is the pure functions below (a table text and name lists in,
//! messages out); `run` reads the files with the object reader of native_so
//! (`native_objects`, tools/build/native/native_elf.zig) and writes the marker.
//! Exit codes: 0 green, 1 a difference or a malformed table (nothing written),
//! 2 a usage error or an unreadable input.

const std = @import("std");
const objects = @import("native_objects");

const Alloc = std.mem.Allocator;
const Names = []const []const u8;

pub const prefix = "KGEN_CompilerRT_";

pub const Kind = enum { static, runtime };
pub const Row = struct { name: []const u8, kind: Kind, path: []const u8, line: u32 };
pub const Table = struct { tag: []const u8, rows: []const Row };
pub const Parsed = union(enum) { ok: Table, err: []const u8 };

fn lessName(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn sortNames(items: [][]const u8) void {
    std.mem.sort([]const u8, items, {}, lessName);
}

fn tableErr(a: Alloc, line: usize, comptime fmt: []const u8, args: anytype) !Parsed {
    const what = try std.fmt.allocPrint(a, fmt, args);
    return .{ .err = try std.fmt.allocPrint(a, "entries.tsv:{d}: {s}", .{ line, what }) };
}

/// The table in `text`, or the first thing wrong with it as
/// `entries.tsv:<line>: <what>` (line 0 when no line is to blame).
pub fn parseTable(a: Alloc, text: []const u8) !Parsed {
    var tag: ?[]const u8 = null;
    var rows = std.ArrayList(Row).empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |raw| {
        n += 1;
        const line = std.mem.trimRight(u8, raw, "\r");
        if (std.mem.trim(u8, line, " \t").len == 0 or line[0] == '#') continue;
        var fields = std.ArrayList([]const u8).empty;
        var it = std.mem.splitScalar(u8, line, '\t');
        while (it.next()) |fld| try fields.append(a, fld);
        const f = fields.items;
        if (std.mem.eql(u8, f[0], "tag")) {
            if (f.len != 2) return tableErr(a, n, "the tag line has {d} fields, want 2", .{f.len});
            if (tag != null) return tableErr(a, n, "a second tag line", .{});
            if (f[1].len == 0) return tableErr(a, n, "the tag is empty", .{});
            tag = f[1];
            continue;
        }
        if (f.len != 3) return tableErr(a, n, "a row has {d} fields, want 3", .{f.len});
        if (!std.mem.startsWith(u8, f[0], prefix)) return tableErr(a, n, "name {s} does not start with {s}", .{ f[0], prefix });
        const kind = std.meta.stringToEnum(Kind, f[1]) orelse return tableErr(a, n, "kind {s} is neither static nor runtime", .{f[1]});
        const colon = std.mem.lastIndexOfScalar(u8, f[2], ':') orelse
            return tableErr(a, n, "location {s} is not <path>:<line>", .{f[2]});
        const num = std.fmt.parseInt(u32, f[2][colon + 1 ..], 10) catch 0;
        if (colon == 0 or num == 0) return tableErr(a, n, "location {s} is not <path>:<line> with a positive line number", .{f[2]});
        if (rows.items.len > 0) {
            const prev = rows.items[rows.items.len - 1].name;
            if (std.mem.eql(u8, prev, f[0])) return tableErr(a, n, "duplicate name {s}", .{f[0]});
            if (!std.mem.lessThan(u8, prev, f[0])) return tableErr(a, n, "{s} is not sorted after {s}", .{ f[0], prev });
        }
        try rows.append(a, .{ .name = f[0], .kind = kind, .path = f[2][0..colon], .line = num });
    }
    const t = tag orelse return tableErr(a, 0, "no tag line", .{});
    return .{ .ok = .{ .tag = t, .rows = try rows.toOwnedSlice(a) } };
}

/// The names of the undefined, non-local symbols (what an object imports).
pub fn importedNames(a: Alloc, syms: []const objects.Sym) !Names {
    var out = std.ArrayList([]const u8).empty;
    for (syms) |s| if (!s.defined and s.bind != .local) try out.append(a, s.name);
    return out.toOwnedSlice(a);
}

/// The names of the global or weak defined symbols.
pub fn definedNames(a: Alloc, syms: []const objects.Sym) !Names {
    var out = std.ArrayList([]const u8).empty;
    for (syms) |s| if (s.defined and (s.bind == .global or s.bind == .weak)) try out.append(a, s.name);
    return out.toOwnedSlice(a);
}

const Set = std.StringHashMapUnmanaged(void);

fn setOf(a: Alloc, names: Names) !Set {
    var s = Set.empty;
    for (names) |n| try s.put(a, n, {});
    return s;
}

/// The sorted, distinct names of `names` that start with the entry prefix.
fn entryNames(a: Alloc, names: Names) !Names {
    var set = try setOf(a, names);
    var out = std.ArrayList([]const u8).empty;
    var it = set.keyIterator();
    while (it.next()) |k| if (std.mem.startsWith(u8, k.*, prefix)) try out.append(a, k.*);
    sortNames(out.items);
    return out.toOwnedSlice(a);
}

pub const Missing = struct { missing: Names, imported: usize };

/// `imports` that `reference` has and `defined` lacks (sorted, distinct), and
/// how many distinct imports `reference` has.
pub fn missingNames(a: Alloc, imports: Names, reference: Names, defined: Names) !Missing {
    var ref = try setOf(a, reference);
    var def = try setOf(a, defined);
    var seen = try setOf(a, imports);
    var out = std.ArrayList([]const u8).empty;
    var imported: usize = 0;
    var it = seen.keyIterator();
    while (it.next()) |k| {
        if (!ref.contains(k.*)) continue;
        imported += 1;
        if (!def.contains(k.*)) try out.append(a, k.*);
    }
    sortNames(out.items);
    return .{ .missing = try out.toOwnedSlice(a), .imported = imported };
}

/// The refusal of `check`: one line per missing name.
pub fn missingReport(a: Alloc, label: []const u8, table: Table, missing: Names) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    const w = out.writer(a);
    for (missing) |name| {
        try w.print("static: {s} imports {s} from the Mojo runtime; the static runtime (third_party/mojo_compiler_rt) does not define it ", .{ label, name });
        for (table.rows) |r| {
            if (std.mem.eql(u8, r.name, name)) {
                try w.print("({s} at {s})\n", .{ r.path, table.tag });
                break;
            }
        } else try w.writeAll("(no row in third_party/mojo_compiler_rt/entries.tsv)\n");
    }
    return out.toOwnedSlice(a);
}

pub fn okLine(a: Alloc, label: []const u8, imported: usize) ![]const u8 {
    return std.fmt.allocPrint(a, "rt_entries: {s}: every Mojo runtime entry point it imports is defined by the static runtime ({d} imported)\n", .{ label, imported });
}

pub const Counts = struct { static: usize, runtime: usize };

pub fn counts(table: Table) Counts {
    var c = Counts{ .static = 0, .runtime = 0 };
    for (table.rows) |r| switch (r.kind) {
        .static => c.static += 1,
        .runtime => c.runtime += 1,
    };
    return c;
}

fn rowsOf(a: Alloc, table: Table, kind: Kind) !Names {
    var out = std.ArrayList([]const u8).empty;
    for (table.rows) |r| if (r.kind == kind) try out.append(a, r.name);
    return out.toOwnedSlice(a);
}

fn onlyIn(a: Alloc, lines: *std.ArrayList([]const u8), left: Names, right: Names, comptime fmt: []const u8) !void {
    var set = try setOf(a, right);
    for (left) |n| if (!set.contains(n)) try lines.append(a, try std.fmt.allocPrint(a, fmt, .{n}));
}

/// The differences `golden` refuses on, each a full line, sorted.
pub fn goldenDiffs(a: Alloc, table: Table, archive_defined: Names, runtime_defined: Names, object_imports: Names) !Names {
    const statics = try rowsOf(a, table, .static);
    const runtimes = try rowsOf(a, table, .runtime);
    const in_archive = try entryNames(a, archive_defined);
    const in_objects = try entryNames(a, object_imports);
    const in_runtime = try entryNames(a, runtime_defined);
    var lines = std.ArrayList([]const u8).empty;
    try onlyIn(a, &lines, statics, in_archive, "golden: {s} is a static row but the archive does not define it");
    try onlyIn(a, &lines, in_archive, statics, "golden: the archive defines {s} but it is no static row");
    try onlyIn(a, &lines, statics, in_objects, "golden: {s} is a static row but no fixture object imports it");
    try onlyIn(a, &lines, in_objects, statics, "golden: a fixture object imports {s} but it is no static row");
    var rows = try setOf(a, statics);
    for (runtimes) |n| try rows.put(a, n, {});
    for (in_runtime) |n| {
        if (!rows.contains(n)) try lines.append(a, try std.fmt.allocPrint(a, "golden: the Mojo runtime defines {s} but entries.tsv has no row for it", .{n}));
    }
    try onlyIn(a, &lines, runtimes, in_runtime, "golden: {s} is a runtime row but no runtime library defines it");
    sortNames(lines.items);
    return lines.toOwnedSlice(a);
}

pub const Outcome = struct { code: u8, stderr: []const u8 };

const usage_text =
    "usage: rt_entries check --program <label> --object <file.o> --archive <lib.a> --entries <entries.tsv> --runtime <lib.so> [--runtime <lib.so>...] --out <marker>\n" ++
    "       rt_entries golden --entries <entries.tsv> --archive <lib.a> --runtime <lib.so>... --object <file.o>... --out <marker>\n";

const Args = struct {
    program: ?[]const u8 = null,
    entries: ?[]const u8 = null,
    archive: ?[]const u8 = null,
    out: ?[]const u8 = null,
    objs: []const []const u8 = &.{},
    runtimes: []const []const u8 = &.{},
};

fn parseArgs(a: Alloc, argv: []const []const u8, golden: bool) !?Args {
    var r = Args{};
    var objs = std.ArrayList([]const u8).empty;
    var rts = std.ArrayList([]const u8).empty;
    var i: usize = 0;
    while (i < argv.len) : (i += 2) {
        if (i + 1 >= argv.len) return null;
        const flag = argv[i];
        const val = argv[i + 1];
        const slot: *?[]const u8 = if (std.mem.eql(u8, flag, "--program"))
            &r.program
        else if (std.mem.eql(u8, flag, "--entries"))
            &r.entries
        else if (std.mem.eql(u8, flag, "--archive"))
            &r.archive
        else if (std.mem.eql(u8, flag, "--out"))
            &r.out
        else if (std.mem.eql(u8, flag, "--object")) {
            try objs.append(a, val);
            continue;
        } else if (std.mem.eql(u8, flag, "--runtime")) {
            try rts.append(a, val);
            continue;
        } else return null;
        if (slot.* != null) return null;
        slot.* = val;
    }
    r.objs = try objs.toOwnedSlice(a);
    r.runtimes = try rts.toOwnedSlice(a);
    if (r.entries == null or r.archive == null or r.out == null or r.runtimes.len == 0 or r.objs.len == 0) return null;
    if (golden) {
        if (r.program != null) return null;
    } else if (r.program == null or r.objs.len != 1) return null;
    return r;
}

fn fail(a: Alloc, code: u8, comptime fmt: []const u8, args: anytype) !Outcome {
    return .{ .code = code, .stderr = try std.fmt.allocPrint(a, fmt ++ "\n", args) };
}

const Read = union(enum) { ok: []const u8, err: Outcome };

fn readFile(a: Alloc, path: []const u8) !Read {
    const bytes = std.fs.cwd().readFileAlloc(a, path, std.math.maxInt(usize)) catch |e|
        return .{ .err = try fail(a, 2, "rt_entries: cannot read {s}: {s}", .{ path, @errorName(e) }) };
    return .{ .ok = bytes };
}

const Syms = union(enum) { ok: []const objects.Sym, err: Outcome };

/// The symbols the reader `which` makes of the file at `path`; a file it refuses is exit 2
/// naming the file and the reader's message.
fn readSymbols(a: Alloc, path: []const u8, comptime which: enum { object, archive, runtime }) !Syms {
    const bytes = switch (try readFile(a, path)) {
        .ok => |b| b,
        .err => |o| return .{ .err = o },
    };
    const result: anyerror![]const objects.Sym = switch (which) {
        .object => objects.readProgram(a, bytes),
        .archive => objects.readArchive(a, bytes),
        .runtime => blk: {
            const shared = objects.readShared(a, bytes) catch |e| break :blk e;
            break :blk shared.syms;
        },
    };
    return if (result) |syms| .{ .ok = syms } else |e| switch (e) {
        error.BadObject => .{ .err = try fail(a, 2, "rt_entries: {s}: {s}", .{ path, objects.why }) },
        else => |other| other,
    };
}

fn writeMarker(a: Alloc, path: []const u8, text: []const u8) !Outcome {
    std.fs.cwd().writeFile(.{ .sub_path = path, .data = text }) catch |e|
        return fail(a, 2, "rt_entries: cannot write {s}: {s}", .{ path, @errorName(e) });
    return .{ .code = 0, .stderr = "" };
}

/// Runs the command in `argv` (without the program name).
pub fn run(a: Alloc, argv: []const []const u8) !Outcome {
    if (argv.len == 0) return fail(a, 2, "{s}", .{std.mem.trimRight(u8, usage_text, "\n")});
    const golden = std.mem.eql(u8, argv[0], "golden");
    if (!golden and !std.mem.eql(u8, argv[0], "check")) return fail(a, 2, "{s}", .{std.mem.trimRight(u8, usage_text, "\n")});
    const args = (try parseArgs(a, argv[1..], golden)) orelse return fail(a, 2, "{s}", .{std.mem.trimRight(u8, usage_text, "\n")});

    var imports = std.ArrayList([]const u8).empty;
    for (args.objs) |p| switch (try readSymbols(a, p, .object)) {
        .ok => |s| try imports.appendSlice(a, try importedNames(a, s)),
        .err => |o| return o,
    };
    var runtime = std.ArrayList([]const u8).empty;
    for (args.runtimes) |p| switch (try readSymbols(a, p, .runtime)) {
        .ok => |s| try runtime.appendSlice(a, try definedNames(a, s)),
        .err => |o| return o,
    };
    const defined = switch (try readSymbols(a, args.archive.?, .archive)) {
        .ok => |s| try definedNames(a, s),
        .err => |o| return o,
    };
    const text = switch (try readFile(a, args.entries.?)) {
        .ok => |b| b,
        .err => |o| return o,
    };
    const table = switch (try parseTable(a, text)) {
        .ok => |t| t,
        .err => |m| return fail(a, 1, "{s}: {s}", .{ if (golden) "golden" else "rt_entries", m }),
    };

    if (golden) {
        const diffs = try goldenDiffs(a, table, defined, runtime.items, imports.items);
        if (diffs.len > 0) {
            var out = std.ArrayList(u8).empty;
            for (diffs) |d| try out.writer(a).print("{s}\n", .{d});
            return .{ .code = 1, .stderr = try out.toOwnedSlice(a) };
        }
        const c = counts(table);
        return writeMarker(a, args.out.?, try std.fmt.allocPrint(a, "rt_entries golden: {d} static rows, {d} runtime rows\n", .{ c.static, c.runtime }));
    }
    const m = try missingNames(a, imports.items, runtime.items, defined);
    if (m.missing.len > 0) return .{ .code = 1, .stderr = try missingReport(a, args.program.?, table, m.missing) };
    return writeMarker(a, args.out.?, try okLine(a, args.program.?, m.imported));
}

pub fn main() !void {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena_state.allocator();
    const argv = try std.process.argsAlloc(a);
    const o = try run(a, argv[1..]);
    std.fs.File.stderr().writeAll(o.stderr) catch {};
    std.process.exit(o.code);
}
