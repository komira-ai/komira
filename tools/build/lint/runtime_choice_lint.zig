//! runtime_choice_lint: the action of the runtime_choice_lint rule
//! (runtime_choice_lint.bzl). A library never picks or starts a runtime
//! (docs/design/work_stealing_runtime.md, "A library never picks or starts a
//! runtime"): no library file under src/ names a concrete runtime type.
//!
//!   runtime_choice_lint <result.json> <stage> <prefix> <known>
//!       [<package not read>...]
//!
//! Reads every file named `*.mojo` under <stage> (a buck-out directory) and
//! writes <result.json>, the validation result Buck2 reads: status "failure"
//! with the findings as the message when there are any, "success" otherwise.
//! <known> is the known-uses file's path in the tree. Findings name a file of
//! the tree as <prefix><path in the tree> and a row of the known-uses file as
//! <prefix><known>:<line>. It exits 0 either way; Buck2 fails any build
//! whose graph holds the target. A file it cannot read exits non-zero.
//!
//! A site is a concrete runtime type named in code: PerCoreAsyncRuntime,
//! BlockingRuntime, GcpCloudRunRuntime, AwsLambdaRuntime or
//! WorkStealingRuntime, as a whole word. Text is read as code only
//! (mojo_tokens.zig): comments are dropped and docstrings and string literals
//! blanked, so a sentence naming a runtime is not a site. Every occurrence is a
//! site, reported at its line.
//!
//! The files read are the library files: a file `src/<package>/...` where
//! <package> is not `tests` (the test-only packages) and not a package not
//! read (the arguments after <known>: the package that defines the
//! runtimes and the entry points that build one), with no path segment
//! `tests` below the package, a name that does not start with `test_`, and no
//! module-level `def main` or `fn main` (a program). A package not read that
//! holds no `.mojo` file under src/ is a finding.
//!
//! The known-uses file, `#` lines and blank lines comments, rows
//! `<package> <reason>` tab-separated, one package per row in byte order: the
//! packages that named a runtime type when the lint landed. Their sites are
//! not findings. The file only shrinks: a row whose package has no site is a
//! finding, so each fix deletes its row. A row with another number of fields,
//! an empty reason, a package with no `.mojo` file under src/, a package not
//! read, a second row for a package, or a row out of order is a finding.

const std = @import("std");
const tok = @import("mojo_tokens.zig");
const Allocator = std.mem.Allocator;

/// The concrete runtime types: the `Runtime` conformers of async_rt.
pub const runtime_types = [_][]const u8{
    "AwsLambdaRuntime",
    "BlockingRuntime",
    "GcpCloudRunRuntime",
    "PerCoreAsyncRuntime",
    "WorkStealingRuntime",
};

const root = "src/";

const site_why = "a library never picks or starts a runtime: take it from the caller ([RT: Runtime] and the reactor it passes in)";

pub const File = struct { path: []const u8, contents: []const u8 };

pub const Site = struct { name: []const u8, line: usize, text: []const u8 };

pub const FileResult = struct {
    sites: []const Site,
    /// The file holds a module-level `def main` or `fn main`.
    program: bool,
};

/// What a path is to the lint, before its contents are read.
pub const PathKind = enum {
    /// A file of a package under src/ that the lint reads (unless a program).
    library,
    /// Not under src/<package>/.
    outside,
    /// A test: under src/tests/, a `tests` directory, or named `test_*`.
    test_file,
    /// A file of a package not read.
    not_read,
};

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn isBlank(c: u8) bool {
    return c == ' ' or c == '\t';
}

fn skipBlank(s: []const u8, from: usize) usize {
    var i = from;
    while (i < s.len and isBlank(s[i])) i += 1;
    return i;
}

/// The package of a path under src/: its first segment below src/, or null
/// for a path outside src/ or a file directly in it.
pub fn packageOf(path: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, path, root)) return null;
    const rest = path[root.len..];
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return null;
    if (slash == 0) return null;
    return rest[0..slash];
}

fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

pub fn classify(path: []const u8, not_read: []const []const u8) PathKind {
    const pkg = packageOf(path) orelse return .outside;
    if (std.mem.eql(u8, pkg, "tests")) return .test_file;
    if (contains(not_read, pkg)) return .not_read;
    const below = path[root.len + pkg.len ..];
    if (std.mem.indexOf(u8, below, "/tests/") != null) return .test_file;
    const base = path[(std.mem.lastIndexOfScalar(u8, path, '/') orelse 0) + 1 ..];
    if (std.mem.startsWith(u8, base, "test_")) return .test_file;
    return .library;
}

/// `^(def|fn)[ \t]+main[ \t]*[(\[]`: a module-level main.
fn isMain(code: []const u8) bool {
    for ([_][]const u8{ "def", "fn" }) |kw| {
        if (!std.mem.startsWith(u8, code, kw)) continue;
        const j = skipBlank(code, kw.len);
        if (j == kw.len or !std.mem.startsWith(u8, code[j..], "main")) continue;
        const k = skipBlank(code, j + "main".len);
        if (k < code.len and (code[k] == '(' or code[k] == '[')) return true;
    }
    return false;
}

/// The runtime type named at `at` as a whole word, or null.
fn nameAt(s: []const u8, at: usize) ?[]const u8 {
    if (at > 0 and isWord(s[at - 1])) return null;
    for (runtime_types) |n| {
        if (!std.mem.startsWith(u8, s[at..], n)) continue;
        const e = at + n.len;
        if (e < s.len and isWord(s[e])) continue;
        return n;
    }
    return null;
}

/// `s` with each run of blanks made one space, ends trimmed, at most 160 bytes.
fn squeeze(a: Allocator, s: []const u8) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    var blank = false;
    for (s) |c| {
        if (isBlank(c)) {
            blank = true;
            continue;
        }
        if (blank and out.items.len > 0) try out.append(a, ' ');
        blank = false;
        try out.append(a, c);
    }
    return out.items[0..@min(out.items.len, 160)];
}

/// The lines of a text: split at `\n`, no empty last line after a final `\n`.
const Lines = struct {
    text: []const u8,
    pos: usize = 0,

    fn next(self: *Lines) ?[]const u8 {
        if (self.pos >= self.text.len) return null;
        const e = std.mem.indexOfScalarPos(u8, self.text, self.pos, '\n') orelse self.text.len;
        const l = self.text[self.pos..e];
        self.pos = e + 1;
        return l;
    }
};

/// Reads one file as code: its sites, in order, and whether it is a program.
pub fn readFile(a: Allocator, contents: []const u8) !FileResult {
    var sites = std.ArrayList(Site).empty;
    var program = false;
    var lx = tok.Lexer{};
    var spans = std.ArrayList(tok.Span).empty;
    var it = Lines{ .text = contents };
    var ln: usize = 0;
    while (it.next()) |line| {
        ln += 1;
        try lx.scan(a, line, &spans);
        var code = std.ArrayList(u8).empty;
        try tok.view(a, line, spans.items, .blank, &code);
        if (isMain(code.items)) program = true;
        var i: usize = 0;
        while (i < code.items.len) : (i += 1) {
            const n = nameAt(code.items, i) orelse continue;
            try sites.append(a, .{ .name = n, .line = ln, .text = try squeeze(a, code.items) });
            i += n.len - 1;
        }
    }
    return .{ .sites = sites.items, .program = program };
}

pub const Input = struct {
    files: []const File,
    /// The packages under src/ that are not read.
    not_read: []const []const u8,
    known: []const u8,
    known_name: []const u8,
    /// What a finding names a file of the tree by: this, then its path.
    site_prefix: []const u8,
};

fn isSpaceOnly(s: []const u8) bool {
    for (s) |c| if (!std.ascii.isWhitespace(c)) return false;
    return true;
}

/// A row that is a comment: `^[[:space:]]*(#|$)`.
fn isCommentRow(s: []const u8) bool {
    for (s) |c| {
        if (std.ascii.isWhitespace(c)) continue;
        return c == '#';
    }
    return true;
}

/// The findings over the files, sorted bytewise.
pub fn check(a: Allocator, input: Input) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    // Every package with a .mojo file under src/, and the library sites per package.
    var packages = std.StringHashMap(void).init(a);
    var sites = std.StringArrayHashMap(std.ArrayList([]const u8)).init(a);
    for (input.files) |f| {
        if (packageOf(f.path)) |pkg| try packages.put(pkg, {});
        if (classify(f.path, input.not_read) != .library) continue;
        const res = try readFile(a, f.contents);
        if (res.program) continue;
        for (res.sites) |s| {
            const gop = try sites.getOrPut(packageOf(f.path).?);
            if (!gop.found_existing) gop.value_ptr.* = std.ArrayList([]const u8).empty;
            try gop.value_ptr.append(a, try std.fmt.allocPrint(a, "{s}{s}:{d}: {s}: {s} -- {s}", .{ input.site_prefix, f.path, s.line, s.name, s.text, site_why }));
        }
    }
    for (input.not_read) |pkg| {
        if (!packages.contains(pkg)) {
            try out.append(a, try std.fmt.allocPrint(a, "runtime_choice_lint: {s} is a package not read, but no .mojo file of the tree is under src/{s}/; drop it", .{ pkg, pkg }));
        }
    }

    // The known uses: package -> row.
    var known = std.StringArrayHashMap(usize).init(a);
    var prev: []const u8 = "";
    var prev_row: usize = 0;
    var rows = Lines{ .text = input.known };
    var n: usize = 0;
    while (rows.next()) |row| {
        n += 1;
        if (isCommentRow(row)) continue;
        const where = try std.fmt.allocPrint(a, "{s}:{d}: ", .{ input.known_name, n });
        const nf = std.mem.count(u8, row, "\t") + 1;
        if (nf != 2) {
            try out.append(a, try std.fmt.allocPrint(a, "{s}a row has 2 tab-separated fields (package, reason), not {d}", .{ where, nf }));
            continue;
        }
        var fields = std.mem.splitScalar(u8, row, '\t');
        const pkg = fields.next().?;
        const reason = fields.next().?;
        if (prev_row != 0 and std.mem.order(u8, pkg, prev) != .gt and !std.mem.eql(u8, pkg, prev)) {
            try out.append(a, try std.fmt.allocPrint(a, "{s}{s} sorts before {s} (row {d}): one package per row, in byte order", .{ where, pkg, prev, prev_row }));
        }
        prev = pkg;
        prev_row = n;
        if (isSpaceOnly(reason)) {
            try out.append(a, try std.fmt.allocPrint(a, "{s}empty reason: say which runtime the package names and why", .{where}));
        } else if (known.contains(pkg)) {
            try out.append(a, try std.fmt.allocPrint(a, "{s}a second row for {s}", .{ where, pkg }));
        } else if (contains(input.not_read, pkg)) {
            try out.append(a, try std.fmt.allocPrint(a, "{s}{s} is a package the lint does not read; delete the row", .{ where, pkg }));
        } else if (!packages.contains(pkg)) {
            try out.append(a, try std.fmt.allocPrint(a, "{s}{s} is not a package of the tree (no .mojo file under src/{s}/); delete the row", .{ where, pkg, pkg }));
        } else try known.put(pkg, n);
    }

    var sit = sites.iterator();
    while (sit.next()) |e| {
        if (known.contains(e.key_ptr.*)) continue;
        try out.appendSlice(a, e.value_ptr.items);
    }
    var kit = known.iterator();
    while (kit.next()) |e| {
        if (sites.contains(e.key_ptr.*)) continue;
        try out.append(a, try std.fmt.allocPrint(a, "{s}:{d}: {s} names no runtime type in a library file any more; delete the row", .{ input.known_name, e.value_ptr.*, e.key_ptr.* }));
    }
    std.mem.sort([]const u8, out.items, {}, lessThan);
    return out.items;
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

/// The report: the findings with `stage` (a site prefix) named `prefix`,
/// then, when no file was read, a line saying so.
pub fn report(a: Allocator, findings: []const []const u8, stage: []const u8, prefix: []const u8, checked: usize) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    for (findings) |f| {
        try out.append(a, if (stage.len > 0) try std.mem.replaceOwned(u8, a, f, stage, prefix) else f);
    }
    if (checked == 0) try out.append(a, "runtime_choice_lint: checked nothing (no .mojo file in the tree)");
    return out.items;
}

/// The validation result Buck2 reads, for a report of `lines` over
/// `checked` files: at most 200 lines in its message.
pub fn resultJson(a: Allocator, lines: []const []const u8, checked: usize) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    const w = out.writer(a);
    if (lines.len == 0) {
        try w.print("{{\"version\": 1, \"data\": {{\"status\": \"success\", \"message\": \"runtime_choice_lint: {d} checked\"}}}}\n", .{checked});
        return out.items;
    }
    try w.print("{{\"version\": 1, \"data\": {{\"status\": \"failure\", \"message\": \"runtime_choice_lint: {d} finding line(s)\\n", .{lines.len});
    for (lines[0..@min(lines.len, 200)]) |l| {
        for (l) |c| switch (c) {
            '\\' => try w.writeAll("\\\\"),
            '"' => try w.writeAll("\\\""),
            '\t' => try w.writeAll("\\t"),
            0...8, 11...31 => {},
            else => try w.writeByte(c),
        };
        try w.writeAll("\\n");
    }
    try w.writeAll("\"}}\n");
    return out.items;
}

const usage = "usage: runtime_choice_lint <result.json> <stage> <prefix> <known> [<package not read>...]\n";

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    if (argv.len < 5) {
        std.fs.File.stderr().writeAll(usage) catch {};
        std.process.exit(2);
    }
    const stage = argv[2];
    var files = std.ArrayList(File).empty;
    var dir = try std.fs.cwd().openDir(stage, .{ .iterate = true });
    defer dir.close();
    var walker = try dir.walk(a);
    while (try walker.next()) |entry| {
        if (entry.kind != .file and entry.kind != .sym_link) continue;
        if (!std.mem.endsWith(u8, entry.basename, ".mojo")) continue;
        const path = try a.dupe(u8, entry.path);
        try files.append(a, .{ .path = path, .contents = try dir.readFileAlloc(a, path, 1 << 30) });
    }
    var not_read = std.ArrayList([]const u8).empty;
    for (argv[5..]) |p| try not_read.append(a, p);
    const input = Input{
        .files = files.items,
        .not_read = not_read.items,
        .known = try dir.readFileAlloc(a, argv[4], 1 << 30),
        .known_name = try std.mem.concat(a, u8, &.{ argv[3], argv[4] }),
        .site_prefix = try std.mem.concat(a, u8, &.{ stage, "/" }),
    };
    const lines = try report(a, try check(a, input), input.site_prefix, argv[3], files.items.len);
    const json = try resultJson(a, lines, files.items.len);
    try std.fs.cwd().writeFile(.{ .sub_path = argv[1], .data = json });
}
