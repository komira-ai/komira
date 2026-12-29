//! steal_lint: the action of the steal_lint rule (steal_lint.bzl). A task
//! that any worker may run keeps no state of a thread
//! (docs/design/work_stealing_runtime.md, "Thread safety in Mojo"): no struct
//! that declares `StealableTask` holds a field of a type on the deny list.
//!
//!   steal_lint <result.json> <stage> <prefix>
//!
//! Reads every file named `*.mojo` under <stage> (a buck-out directory) and
//! writes <result.json>, the validation result Buck2 reads: status "failure"
//! with the findings as the message when there are any, "success" otherwise.
//! Findings name a file of the tree as <prefix><path in the tree>. It exits 0
//! either way; Buck2 fails any build whose graph holds the target. A file it
//! cannot read exits non-zero.
//!
//! Text is read as code only (mojo_tokens.zig): comments are dropped and
//! docstrings and string literals blanked. Every file is read, tests
//! included: a test's task runs on the runtime's threads like any other.
//!
//! The structs read are those whose conformance list (the parentheses after
//! the name and its parameters, over as many lines as its brackets take)
//! names `StealableTask`, or a trait of the tree whose own list names it or
//! such a trait, as a whole word outside brackets (`task_cell.StealableTask`
//! counts, `Wraps[StealableTask]` does not). A parameter bound
//! (`[T: StealableTask]`) does not make a struct read. A line may end in
//! CRLF. The
//! struct's body is the lines indented deeper than its header, up to the
//! first line at the header's indent or less outside brackets; its fields are
//! the `var <names>: <type>` lines at the body's own indent (a method's
//! locals are deeper), its type running on while its brackets are open.
//!
//! A finding is, for each field of such a struct:
//!   - its type names a denied type (`denied_types`) as a whole word,
//!     anywhere in the type (`Optional[UnsafePointer[...]]`), or names an
//!     alias (`comptime <name> = <type>`: of the module, or of the struct the
//!     type is read in, which is the task or a struct the search entered) or
//!     a struct of the same file whose type, or one of whose fields' types,
//!     does, searched in reading order, each name once; the first denied type
//!     found is reported, with the names it was found through;
//!   - its name is a worker's or a reactor's address (`denied_fields`, the
//!     fields of `TaskContext`).
//! And, anywhere in the struct's body, a call that builds a borrowed erased
//! handle (`denied_calls`). A name imported from another file is not
//! followed. A tree in which no struct is read is a finding: the lint would
//! check nothing.

const std = @import("std");
const tok = @import("mojo_tokens.zig");
const Allocator = std.mem.Allocator;

pub const Deny = struct { name: []const u8, reason: []const u8 };

const per_thread = "per-thread state";
const borrowed = "a borrowed erased handle";
const per_core_reactor = "a per-core reactor";

/// The types a `StealableTask` must not hold, with what each is. Sorted.
pub const denied_types = [_]Deny{
    .{ .name = "H2ClientPool", .reason = per_thread },
    .{ .name = "HttpServer", .reason = per_thread },
    .{ .name = "IoSubsystem", .reason = per_core_reactor },
    .{ .name = "MorselStepCtx", .reason = "a borrow of its worker's reactor" },
    .{ .name = "NestedBorrowBundle", .reason = borrowed },
    .{ .name = "PerCorePool", .reason = per_thread },
    .{ .name = "Pointer", .reason = "a borrow" },
    .{ .name = "Reactor", .reason = per_core_reactor },
    .{ .name = "SessionCache", .reason = per_thread },
    .{ .name = "StateBoundWork", .reason = borrowed },
    .{ .name = "TaskContext", .reason = "its worker's and its reactor's address" },
    .{ .name = "UnsafePointer", .reason = "a raw pointer" },
};

/// The field names that hold a worker's or a reactor's address. Sorted.
pub const denied_fields = [_][]const u8{
    "reactor_addr",
    "worker_addr",
};

/// The calls a `StealableTask`'s body must not make.
pub const denied_calls = [_]Deny{
    .{ .name = "make_borrowed_erased", .reason = borrowed },
};

/// The trait every task conforms to.
pub const task_trait = "StealableTask";

const why = " -- a StealableTask's next step may run on another thread (docs/design/work_stealing_runtime.md, \"Thread safety in Mojo\")";

const nothing_read = "steal_lint: no struct of the tree declares StealableTask or a trait that refines it, so nothing was checked";

pub const File = struct { path: []const u8, contents: []const u8 };

pub const Input = struct {
    files: []const File,
    /// What a finding names a file of the tree by: this, then its path.
    site_prefix: []const u8,
};

pub const Result = struct {
    findings: []const []const u8,
    /// The structs read: those that declare StealableTask.
    checked: usize,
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

fn wordEnd(s: []const u8, from: usize) usize {
    var i = from;
    while (i < s.len and isWord(s[i])) i += 1;
    return i;
}

/// The whole words of a text, in order.
const Words = struct {
    s: []const u8,
    i: usize = 0,

    fn next(self: *Words) ?[]const u8 {
        while (self.i < self.s.len) : (self.i += 1) {
            if (!isWord(self.s[self.i]) or (self.i > 0 and isWord(self.s[self.i - 1]))) continue;
            const start = self.i;
            self.i = wordEnd(self.s, start);
            return self.s[start..self.i];
        }
        return null;
    }
};

fn hasWord(s: []const u8, w: []const u8) bool {
    var it = Words{ .s = s };
    while (it.next()) |x| if (std.mem.eql(u8, x, w)) return true;
    return false;
}

fn deniedType(w: []const u8) ?Deny {
    for (denied_types) |d| if (std.mem.eql(u8, d.name, w)) return d;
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

/// A line of code: its number, its code view and that view's indent. Lines
/// with no code (blank, a comment, the inside of a docstring) are left out.
const Line = struct { no: usize, text: []const u8, indent: usize };

fn codeLines(a: Allocator, contents: []const u8) ![]const Line {
    var out = std.ArrayList(Line).empty;
    var lx = tok.Lexer{};
    var spans = std.ArrayList(tok.Span).empty;
    var pos: usize = 0;
    var no: usize = 0;
    while (pos < contents.len) {
        const e = std.mem.indexOfScalarPos(u8, contents, pos, '\n') orelse contents.len;
        // A CRLF line ends at its `\r`.
        const line = if (e > pos and contents[e - 1] == '\r') contents[pos .. e - 1] else contents[pos..e];
        pos = e + 1;
        no += 1;
        try lx.scan(a, line, &spans);
        var code = std.ArrayList(u8).empty;
        try tok.view(a, line, spans.items, .blank, &code);
        const indent = skipBlank(code.items, 0);
        if (indent == code.items.len) continue;
        try out.append(a, .{ .no = no, .text = code.items, .indent = indent });
    }
    return out.items;
}

/// The lines from `at` that one item takes: while its brackets are open, up
/// to `end`. Returns the index past its last line and its text, the lines
/// joined by a space.
fn gather(a: Allocator, lines: []const Line, at: usize, end: usize) !struct { next: usize, text: []const u8 } {
    var text = std.ArrayList(u8).empty;
    var d: i64 = 0;
    var i = at;
    while (i < end) {
        if (i > at) try text.append(a, ' ');
        try text.appendSlice(a, lines[i].text);
        d += tok.depth(lines[i].text);
        i += 1;
        if (d <= 0) break;
    }
    return .{ .next = i, .text = text.items };
}

const Kind = enum { struct_decl, trait_decl };

/// A struct or a trait: its name, its conformance list's text, and its
/// body's lines `[body_start, body_end)` with their indent.
const Decl = struct {
    kind: Kind,
    name: []const u8,
    parents: []const u8,
    body_start: usize,
    body_end: usize,
    body_indent: usize,
};

fn keywordOf(text: []const u8) ?Kind {
    for ([_]struct { []const u8, Kind }{ .{ "struct", .struct_decl }, .{ "trait", .trait_decl } }) |k| {
        if (std.mem.startsWith(u8, text, k[0]) and text.len > k[0].len and isBlank(text[k[0].len])) return k[1];
    }
    return null;
}

/// The structs and traits of a file. A header runs over lines while its
/// brackets are open and ends with `:`; one that does not is not read.
fn decls(a: Allocator, lines: []const Line) ![]const Decl {
    var out = std.ArrayList(Decl).empty;
    var i: usize = 0;
    while (i < lines.len) {
        const head = lines[i];
        const kind = keywordOf(head.text[head.indent..]) orelse {
            i += 1;
            continue;
        };
        const g = try gather(a, lines, i, lines.len);
        i = g.next;
        const h = std.mem.trimRight(u8, g.text, " \t");
        if (h.len == 0 or h[h.len - 1] != ':') continue;
        var p = skipBlank(h, head.indent + (if (kind == .struct_decl) "struct".len else "trait".len));
        const name_end = wordEnd(h, p);
        if (name_end == p) continue;
        const name = h[p..name_end];
        p = skipBlank(h, name_end);
        if (p < h.len and h[p] == '[') {
            p = skipBlank(h, (tok.closing(h, p) orelse continue) + 1);
        }
        var parents: []const u8 = "";
        if (p < h.len and h[p] == '(') {
            const close = tok.closing(h, p) orelse continue;
            parents = h[p + 1 .. close];
        }
        // The body: deeper than the header, outside brackets.
        var end = i;
        var d: i64 = 0;
        while (end < lines.len) : (end += 1) {
            if (d <= 0 and lines[end].indent <= head.indent) break;
            d += tok.depth(lines[end].text);
        }
        const body_indent = if (end > i) lines[i].indent else 0;
        try out.append(a, .{ .kind = kind, .name = name, .parents = parents, .body_start = i, .body_end = end, .body_indent = body_indent });
    }
    return out.items;
}

const Field = struct { line: usize, names: []const u8, ty: []const u8 };

const Alias = struct { name: []const u8, rhs: []const u8 };

/// `<name> = <rhs>` after `comptime `, with an optional `[params]` and an
/// optional `: <type>` before the `=`; null for `comptime if` and the like.
fn aliasOf(text: []const u8) ?Alias {
    const kw = "comptime";
    if (!std.mem.startsWith(u8, text, kw) or text.len == kw.len or !isBlank(text[kw.len])) return null;
    const s = skipBlank(text, kw.len);
    const e = wordEnd(text, s);
    if (e == s) return null;
    const name = text[s..e];
    for ([_][]const u8{ "assert", "elif", "else", "for", "if", "while" }) |k| if (std.mem.eql(u8, name, k)) return null;
    var p = skipBlank(text, e);
    if (p < text.len and text[p] == '[') p = (tok.closing(text, p) orelse return null) + 1;
    p = skipBlank(text, p);
    if (p < text.len and text[p] == ':') p = std.mem.indexOfScalarPos(u8, text, p, '=') orelse return null;
    if (p >= text.len or text[p] != '=' or (p + 1 < text.len and text[p + 1] == '=')) return null;
    return .{ .name = name, .rhs = text[p + 1 ..] };
}

/// A type a name stands for, and the struct whose aliases the type's words
/// are read in (null: the module's names only).
const Entry = struct { ty: []const u8, scope: ?[]const u8 };

/// Names to the types they stand for.
const Names = std.StringHashMap(std.ArrayList(Entry));

/// The names of a file that a field's type may reach a denied type through:
/// the module's (each alias to its type, each struct to its fields' types),
/// and each struct's own aliases, read only inside that struct.
const Scope = struct { module: Names, of_struct: std.StringHashMap(Names) };

fn addName(a: Allocator, names: *Names, name: []const u8, e: Entry) !void {
    const gop = try names.getOrPut(name);
    if (!gop.found_existing) gop.value_ptr.* = std.ArrayList(Entry).empty;
    try gop.value_ptr.append(a, e);
}

/// The fields of a body, and its aliases into `aliases`.
fn fieldsOf(a: Allocator, lines: []const Line, d: Decl, aliases: *Names) ![]const Field {
    var out = std.ArrayList(Field).empty;
    var i = d.body_start;
    while (i < d.body_end) {
        const l = lines[i];
        if (l.indent != d.body_indent) {
            i += 1;
            continue;
        }
        const g = try gather(a, lines, i, d.body_end);
        i = g.next;
        const text = g.text[l.indent..];
        if (aliasOf(text)) |al| {
            try addName(a, aliases, al.name, .{ .ty = al.rhs, .scope = d.name });
            continue;
        }
        if (!std.mem.startsWith(u8, text, "var") or text.len == 3 or !isBlank(text[3])) continue;
        const colon = std.mem.indexOfScalar(u8, text, ':') orelse continue;
        try out.append(a, .{ .line = l.no, .names = try squeeze(a, text[3..colon]), .ty = text[colon + 1 ..] });
    }
    return out.items;
}

const Hit = struct { deny: Deny, through: []const []const u8 };

/// The first denied type `ty` names, in reading order, directly or through
/// a name not yet `seen`: an alias of the struct `scope` first, then a name
/// of the module.
fn search(a: Allocator, ty: []const u8, scope: ?[]const u8, sc: *const Scope, seen: *std.StringHashMap(void), path: *std.ArrayList([]const u8)) Allocator.Error!?Hit {
    var it = Words{ .s = ty };
    while (it.next()) |w| {
        if (deniedType(w)) |d| return .{ .deny = d, .through = try a.dupe([]const u8, path.items) };
        var key = w;
        var entries: ?std.ArrayList(Entry) = null;
        if (scope) |s| if (sc.of_struct.get(s)) |own| if (own.get(w)) |e| {
            entries = e;
            key = try std.fmt.allocPrint(a, "{s}.{s}", .{ s, w });
        };
        const es = entries orelse sc.module.get(w) orelse continue;
        if (seen.contains(key)) continue;
        try seen.put(key, {});
        try path.append(a, w);
        for (es.items) |e| {
            if (try search(a, e.ty, e.scope, sc, seen, path)) |hit| return hit;
        }
        _ = path.pop();
    }
    return null;
}

const Finding = struct { line: usize, text: []const u8 };

fn byLine(_: void, x: Finding, y: Finding) bool {
    return x.line < y.line;
}

fn byPath(_: void, x: File, y: File) bool {
    return std.mem.order(u8, x.path, y.path) == .lt;
}

/// A file's code lines and its structs and traits.
const Parsed = struct { file: File, lines: []const Line, decls: []const Decl };

/// The conformance list names a trait of `traits` as a whole word outside
/// brackets (`Wraps[StealableTask]` names `Wraps`).
fn conforms(d: Decl, traits: *const std.StringHashMap(void)) bool {
    const s = d.parents;
    var depth: i64 = 0;
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (isWord(c) and (i == 0 or !isWord(s[i - 1]))) {
            const e = wordEnd(s, i);
            if (depth == 0 and traits.contains(s[i..e])) return true;
            i = e;
            continue;
        }
        depth += tok.depth(s[i .. i + 1]);
        i += 1;
    }
    return false;
}

/// The findings over the files: in path order, and in each file in line order.
pub fn check(a: Allocator, input: Input) !Result {
    const files = try a.dupe(File, input.files);
    std.mem.sort(File, files, {}, byPath);
    var parsed = std.ArrayList(Parsed).empty;
    for (files) |f| {
        const lines = try codeLines(a, f.contents);
        try parsed.append(a, .{ .file = f, .lines = lines, .decls = try decls(a, lines) });
    }

    // The task traits: StealableTask and every trait of the tree that refines one.
    var traits = std.StringHashMap(void).init(a);
    try traits.put(task_trait, {});
    var grew = true;
    while (grew) {
        grew = false;
        for (parsed.items) |p| for (p.decls) |d| {
            if (d.kind != .trait_decl or traits.contains(d.name) or !conforms(d, &traits)) continue;
            try traits.put(d.name, {});
            grew = true;
        };
    }

    var out = std.ArrayList([]const u8).empty;
    var checked: usize = 0;
    for (parsed.items) |p| {
        var sc = Scope{ .module = Names.init(a), .of_struct = std.StringHashMap(Names).init(a) };
        for (p.lines, 0..) |l, i| {
            if (l.indent != 0) continue;
            if (aliasOf(l.text)) |al| {
                const g = try gather(a, p.lines, i, p.lines.len);
                try addName(a, &sc.module, al.name, .{ .ty = if (aliasOf(g.text)) |whole| whole.rhs else al.rhs, .scope = null });
            }
        }
        var fields = std.ArrayList([]const Field).empty;
        for (p.decls) |d| {
            var own = Names.init(a);
            const fs = try fieldsOf(a, p.lines, d, &own);
            try fields.append(a, fs);
            try sc.of_struct.put(d.name, own);
            if (d.kind == .struct_decl) for (fs) |f| try addName(a, &sc.module, d.name, .{ .ty = f.ty, .scope = d.name });
        }

        var found = std.ArrayList(Finding).empty;
        for (p.decls, fields.items) |d, fs| {
            if (d.kind != .struct_decl or !conforms(d, &traits)) continue;
            checked += 1;
            const where = p.file.path;
            for (fs) |f| {
                const ty = try squeeze(a, f.ty);
                var names = std.mem.splitScalar(u8, f.names, ',');
                while (names.next()) |raw| {
                    const n = std.mem.trim(u8, raw, " \t");
                    for (denied_fields) |df| if (std.mem.eql(u8, n, df)) {
                        try found.append(a, .{ .line = f.line, .text = try std.fmt.allocPrint(a, "{s}{s}:{d}: {s}.{s}: {s}: names a worker's or a reactor's address{s}", .{ input.site_prefix, where, f.line, d.name, n, ty, why }) });
                    };
                }
                var seen = std.StringHashMap(void).init(a);
                try seen.put(d.name, {});
                var path = std.ArrayList([]const u8).empty;
                const hit = (try search(a, f.ty, d.name, &sc, &seen, &path)) orelse continue;
                var through = std.ArrayList(u8).empty;
                if (hit.through.len > 0) {
                    try through.appendSlice(a, " (through ");
                    for (hit.through, 0..) |t, k| {
                        if (k > 0) try through.appendSlice(a, ", ");
                        try through.appendSlice(a, t);
                    }
                    try through.append(a, ')');
                }
                try found.append(a, .{ .line = f.line, .text = try std.fmt.allocPrint(a, "{s}{s}:{d}: {s}.{s}: {s}: holds {s}{s}, {s}{s}", .{ input.site_prefix, where, f.line, d.name, f.names, ty, hit.deny.name, through.items, hit.deny.reason, why }) });
            }
            for (p.lines[d.body_start..d.body_end]) |l| {
                for (denied_calls) |c| if (hasWord(l.text, c.name)) {
                    try found.append(a, .{ .line = l.no, .text = try std.fmt.allocPrint(a, "{s}{s}:{d}: {s}: {s}: builds {s}{s}", .{ input.site_prefix, where, l.no, d.name, c.name, c.reason, why }) });
                };
            }
        }
        std.mem.sort(Finding, found.items, {}, byLine);
        for (found.items) |f| try out.append(a, f.text);
    }
    if (checked == 0) try out.append(a, nothing_read);
    return .{ .findings = out.items, .checked = checked };
}

/// The report: the findings with `stage` (a site prefix) named `prefix`.
pub fn report(a: Allocator, findings: []const []const u8, stage: []const u8, prefix: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    for (findings) |f| {
        try out.append(a, if (stage.len > 0) try std.mem.replaceOwned(u8, a, f, stage, prefix) else f);
    }
    return out.items;
}

/// The validation result Buck2 reads, for a report of `lines` over
/// `checked` structs: at most 200 lines in its message.
pub fn resultJson(a: Allocator, lines: []const []const u8, checked: usize) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    const w = out.writer(a);
    if (lines.len == 0) {
        try w.print("{{\"version\": 1, \"data\": {{\"status\": \"success\", \"message\": \"steal_lint: {d} StealableTask struct(s) checked\"}}}}\n", .{checked});
        return out.items;
    }
    try w.print("{{\"version\": 1, \"data\": {{\"status\": \"failure\", \"message\": \"steal_lint: {d} finding line(s)\\n", .{lines.len});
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

const usage = "usage: steal_lint <result.json> <stage> <prefix>\n";

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    if (argv.len != 4) {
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
    const site_prefix = try std.mem.concat(a, u8, &.{ stage, "/" });
    const res = try check(a, .{ .files = files.items, .site_prefix = site_prefix });
    const lines = try report(a, res.findings, site_prefix, argv[3]);
    const json = try resultJson(a, lines, res.checked);
    try std.fs.cwd().writeFile(.{ .sub_path = argv[1], .data = json });
}
