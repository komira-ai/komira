//! The Markdown subset of the site's pages (`python/site/*.md`, a task's
//! `page.md`, `python/CHANGELOG.md`) as blocks and inlines. Pure: no I/O.
//!
//! The subset is: ATX headings (`#` to `######`, the closing `#`s of
//! CommonMark are not stripped), paragraphs, bullet and numbered lists (items
//! may hold paragraphs, nested lists and fences; a line less indented than
//! the item continues its paragraph), pipe tables (a header row, a separator
//! row, rows of the same number of cells), fenced code, code spans, `*` and
//! `_` emphasis, `**` and `__` strong emphasis, and inline links
//! `[text](target)`. A link target is an `https://` or `http://` URL, a
//! `mailto:` address, an absolute path, an `#anchor`, or `../<folder>/page.md`
//! naming a task folder (written as `/examples/<slug>/`).
//!
//! On a task page (`Ctx.files` set), the marker line `<!-- include <file> -->`
//! directly before a fence makes the fence the file's bytes, a block with a
//! copy button; `<!-- not-tested: <reason> -->` directly before a fence marks
//! a fragment. Both are the markers of tools/build/readme_examples/task_page.zig.
//!
//! Everything else is refused with `<file>:<line>:`: raw HTML (any other
//! comment too), block quotes, thematic breaks, setext headings, indented
//! code, images, reference-style links, a table row of the wrong width, a
//! fence that is not closed.
//!
//! Fences are read with //tools/build/markdown, the reader the README
//! examples tool uses.

const std = @import("std");
const md = @import("markdown");
const Allocator = std.mem.Allocator;

pub const Error = error{ OutOfMemory, Refused };

pub const Inline = union(enum) {
    text: []const u8,
    code: []const u8,
    em: []const Inline,
    strong: []const Inline,
    link: Link,
};

pub const Link = struct { href: []const u8, children: []const Inline };

pub const Code = struct {
    /// The fence word; empty when the fence has none.
    lang: []const u8,
    /// Each line ended by a line feed.
    body: []const u8,
    /// A whole file a reader can copy as it is (a page's include, an install line).
    copy: bool,
};

pub const Table = struct {
    head: []const []const Inline,
    rows: []const []const []const Inline,
};

pub const List = struct {
    ordered: bool,
    start: usize,
    items: []const []const Block,
};

pub const Block = union(enum) {
    heading: struct { level: u8, inl: []const Inline },
    para: []const Inline,
    list: List,
    table: Table,
    code: Code,
    /// A part the generator writes itself: its HTML and its Markdown twin
    /// (empty when the part has none).
    raw: struct { html: []const u8, md: []const u8 },
};

pub const File = struct { name: []const u8, data: []const u8 };

/// A folder of files, as a task's or a see-it-work program's.
pub const TaskDir = struct { folder: []const u8, files: []const File };

pub const TaskRef = struct { folder: []const u8, slug: []const u8 };

pub const Ctx = struct {
    alloc: Allocator,
    /// What a refusal calls the file.
    file: []const u8,
    /// The task folders a link may name as `../<folder>/page.md`.
    tasks: []const TaskRef = &.{},
    /// Set on a task page: the files its include markers read.
    files: ?[]const File = null,
    /// The text of the last refusal.
    message: []const u8 = "",

    pub fn refuse(self: *Ctx, line: usize, comptime f: []const u8, args: anytype) Error {
        const what = std.fmt.allocPrint(self.alloc, f, args) catch return error.OutOfMemory;
        self.message = std.fmt.allocPrint(self.alloc, "{s}:{d}: {s}", .{ self.file, line, what }) catch return error.OutOfMemory;
        return error.Refused;
    }
};

/// The blocks of the Markdown text `text`.
pub fn parse(ctx: *Ctx, text: []const u8) Error![]const Block {
    const lines = try md.splitLines(ctx.alloc, text);
    return parseLines(ctx, lines, 0);
}

/// The blocks of `lines`, the first of which is line `first + 1` of the file.
pub fn parseLines(ctx: *Ctx, lines: []const []const u8, first: usize) Error![]const Block {
    var out: std.ArrayList(Block) = .empty;
    var i: usize = 0;
    while (i < lines.len) {
        const line = lines[i];
        const at = first + i + 1;
        if (isBlank(line)) {
            i += 1;
            continue;
        }
        if (md.indentOf(line) >= 4) return ctx.refuse(at, "an indented code block is outside the Markdown subset", .{});
        if (md.openingFence(line)) |o| {
            const r = try readFence(ctx, lines, i, o, first);
            try out.append(ctx.alloc, .{ .code = .{ .lang = word(o.info), .body = r.body, .copy = false } });
            i = r.next;
            continue;
        }
        if (ctx.files) |files| {
            if (markerOf(line)) |m| {
                const o = (if (i + 1 < lines.len) md.openingFence(lines[i + 1]) else null) orelse
                    return ctx.refuse(at, "{s}: the next line is not a code fence", .{line});
                const r = try readFence(ctx, lines, i + 1, o, first);
                switch (m) {
                    .include => |name| {
                        const f = try includeFile(ctx, at, files, name);
                        try out.append(ctx.alloc, .{ .code = .{ .lang = f.lang, .body = f.body, .copy = true } });
                    },
                    .not_tested => try out.append(ctx.alloc, .{ .code = .{ .lang = word(o.info), .body = r.body, .copy = false } }),
                }
                i = r.next;
                continue;
            }
        }
        if (htmlStart(line)) return ctx.refuse(at, "raw HTML is outside the Markdown subset", .{});
        if (headingOf(line)) |h| {
            try out.append(ctx.alloc, .{ .heading = .{ .level = h.level, .inl = try inlines(ctx, at, h.text) } });
            i += 1;
            continue;
        }
        if (line[md.indentOf(line)] == '>') return ctx.refuse(at, "a block quote is outside the Markdown subset", .{});
        if (isThematic(line)) return ctx.refuse(at, "a thematic break is outside the Markdown subset", .{});
        if (i + 1 < lines.len and std.mem.indexOfScalar(u8, line, '|') != null and try isSeparator(ctx.alloc, lines[i + 1])) {
            const r = try readTable(ctx, lines, i, first);
            try out.append(ctx.alloc, .{ .table = r.table });
            i = r.next;
            continue;
        }
        if (listMarker(line)) |m| {
            const r = try readList(ctx, lines, i, m, first);
            try out.append(ctx.alloc, .{ .list = r.list });
            i = r.next;
            continue;
        }
        var j = i + 1;
        while (j < lines.len and !isBlank(lines[j]) and !interrupts(lines[j])) : (j += 1) {
            if (isSetext(lines[j])) return ctx.refuse(first + j + 1, "a setext heading is outside the Markdown subset", .{});
        }
        var text: std.ArrayList(u8) = .empty;
        for (lines[i..j], 0..) |l, k| {
            if (k > 0) try text.append(ctx.alloc, '\n');
            try text.appendSlice(ctx.alloc, md.strip(l));
        }
        try out.append(ctx.alloc, .{ .para = try inlines(ctx, at, text.items) });
        i = j;
    }
    return out.items;
}

// ---- lines -----------------------------------------------------------------

fn isBlank(line: []const u8) bool {
    return md.strip(line).len == 0;
}

fn word(info: []const u8) []const u8 {
    const end = std.mem.indexOfAny(u8, info, " \t") orelse info.len;
    return info[0..end];
}

/// `line` without up to `n` leading spaces.
fn dedent(line: []const u8, n: usize) []const u8 {
    var k: usize = 0;
    while (k < n and k < line.len and line[k] == ' ') k += 1;
    return line[k..];
}

fn htmlStart(line: []const u8) bool {
    const i = md.indentOf(line);
    if (i + 1 >= line.len or line[i] != '<') return false;
    const c = line[i + 1];
    return std.ascii.isAlphabetic(c) or c == '/' or c == '!' or c == '?';
}

const Heading = struct { level: u8, text: []const u8 };

fn headingOf(line: []const u8) ?Heading {
    const i = md.indentOf(line);
    if (i > 3) return null;
    var k = i;
    while (k < line.len and line[k] == '#') k += 1;
    const n = k - i;
    if (n < 1 or n > 6) return null;
    if (k < line.len and line[k] != ' ' and line[k] != '\t') return null;
    return .{ .level = @intCast(n), .text = md.strip(line[k..]) };
}

fn isThematic(line: []const u8) bool {
    const s = md.strip(line);
    if (s.len < 3 or (s[0] != '-' and s[0] != '*' and s[0] != '_')) return false;
    var n: usize = 0;
    for (s) |c| {
        if (c == s[0]) n += 1 else if (c != ' ') return false;
    }
    return n >= 3;
}

fn isSetext(line: []const u8) bool {
    const s = md.strip(line);
    for (s) |c| {
        if (c != s[0]) return false;
    }
    return s[0] == '=' or s[0] == '-';
}

const ListMark = struct {
    ordered: bool,
    /// `-`, `*`, `+`, `.` or `)`.
    delim: u8,
    number: usize,
    /// Where an item's content lines are indented to.
    width: usize,
    /// The text after the marker on its line.
    rest: []const u8,
};

fn listMarker(line: []const u8) ?ListMark {
    const ind = md.indentOf(line);
    if (ind > 3 or ind >= line.len) return null;
    const c = line[ind];
    var j = ind + 1;
    var number: usize = 0;
    var ordered = false;
    var delim = c;
    if (std.ascii.isDigit(c)) {
        var k = ind;
        while (k < line.len and k - ind < 9 and std.ascii.isDigit(line[k])) : (k += 1) number = number * 10 + (line[k] - '0');
        if (k >= line.len or (line[k] != '.' and line[k] != ')')) return null;
        ordered = true;
        delim = line[k];
        j = k + 1;
    } else if (c != '-' and c != '*' and c != '+') return null;
    if (j < line.len and line[j] != ' ') return null;
    var sp = j;
    while (sp < line.len and line[sp] == ' ') sp += 1;
    if (sp >= line.len or sp - j >= 5) return .{ .ordered = ordered, .delim = delim, .number = number, .width = j + 1, .rest = if (sp >= line.len) "" else line[j + 1 ..] };
    return .{ .ordered = ordered, .delim = delim, .number = number, .width = sp, .rest = line[sp..] };
}

/// Whether `line` ends the paragraph before it.
fn interrupts(line: []const u8) bool {
    if (md.openingFence(line) != null or headingOf(line) != null or isThematic(line)) return true;
    const i = md.indentOf(line);
    if (line[i] == '>' or std.mem.startsWith(u8, line[i..], "<!--")) return true;
    if (listMarker(line)) |m| return !isBlank(m.rest) and (!m.ordered or m.number == 1);
    return false;
}

// ---- markers and fences ----------------------------------------------------

const Marker = union(enum) { include: []const u8, not_tested: []const u8 };

fn markerOf(line: []const u8) ?Marker {
    const open = "<!-- ";
    const close = " -->";
    if (line.len < open.len + close.len or !std.mem.startsWith(u8, line, open) or !std.mem.endsWith(u8, line, close)) return null;
    const inner = line[open.len .. line.len - close.len];
    if (std.mem.startsWith(u8, inner, "include ")) return .{ .include = inner["include ".len..] };
    if (std.mem.startsWith(u8, inner, "not-tested: ")) return .{ .not_tested = inner["not-tested: ".len..] };
    return null;
}

const IncludedFile = struct { lang: []const u8, body: []const u8 };

fn includeFile(ctx: *Ctx, at: usize, files: []const File, name: []const u8) Error!IncludedFile {
    var data: ?[]const u8 = null;
    for (files) |f| {
        if (std.mem.eql(u8, f.name, name)) data = f.data;
    }
    const bytes = data orelse return ctx.refuse(at, "include {s}: the task directory has no such file", .{name});
    const lang = if (std.mem.endsWith(u8, name, ".py")) "python" else if (std.mem.endsWith(u8, name, ".txt")) "text" else return ctx.refuse(at, "include {s}: a page includes only .py and .txt files", .{name});
    return .{ .lang = lang, .body = try wholeLines(ctx.alloc, bytes) };
}

/// `data`, ended by a line feed when it is not empty.
pub fn wholeLines(alloc: Allocator, data: []const u8) Allocator.Error![]const u8 {
    if (data.len == 0 or data[data.len - 1] == '\n') return data;
    return std.mem.concat(alloc, u8, &.{ data, "\n" });
}

const FenceRead = struct { body: []const u8, next: usize };

fn readFence(ctx: *Ctx, lines: []const []const u8, i: usize, o: md.Opening, first: usize) Error!FenceRead {
    var j = i + 1;
    while (j < lines.len and !md.closes(lines[j], o.char, o.length)) j += 1;
    if (j >= lines.len) return ctx.refuse(first + i + 1, "the code fence is not closed", .{});
    var body: std.ArrayList(u8) = .empty;
    for (lines[i + 1 .. j]) |l| {
        try body.appendSlice(ctx.alloc, dedent(l, o.indent));
        try body.append(ctx.alloc, '\n');
    }
    return .{ .body = body.items, .next = j + 1 };
}

// ---- tables ----------------------------------------------------------------

fn splitCells(alloc: Allocator, line: []const u8) Allocator.Error![]const []const u8 {
    var t = md.strip(line);
    if (std.mem.startsWith(u8, t, "|")) t = t[1..];
    if (std.mem.endsWith(u8, t, "|") and !std.mem.endsWith(u8, t, "\\|")) t = t[0 .. t.len - 1];
    var out: std.ArrayList([]const u8) = .empty;
    var start: usize = 0;
    var i: usize = 0;
    while (i < t.len) : (i += 1) {
        if (t[i] == '\\' and i + 1 < t.len and t[i + 1] == '|') {
            i += 1;
        } else if (t[i] == '|') {
            try out.append(alloc, md.strip(t[start..i]));
            start = i + 1;
        }
    }
    try out.append(alloc, md.strip(t[start..]));
    return out.items;
}

fn isSeparator(alloc: Allocator, line: []const u8) Allocator.Error!bool {
    if (std.mem.indexOfScalar(u8, line, '|') == null) return false;
    for (try splitCells(alloc, line)) |c| {
        const dashes = std.mem.trim(u8, c, ":");
        if (dashes.len == 0 or c.len - dashes.len > 2) return false;
        for (dashes) |d| {
            if (d != '-') return false;
        }
    }
    return true;
}

fn unescapePipes(alloc: Allocator, cell: []const u8) Allocator.Error![]const u8 {
    return std.mem.replaceOwned(u8, alloc, cell, "\\|", "|");
}

fn tableCells(ctx: *Ctx, line: []const u8, at: usize) Error![]const []const Inline {
    const raw = try splitCells(ctx.alloc, line);
    const out = try ctx.alloc.alloc([]const Inline, raw.len);
    for (raw, out) |c, *o| o.* = try inlines(ctx, at, try unescapePipes(ctx.alloc, c));
    return out;
}

const TableRead = struct { table: Table, next: usize };

fn readTable(ctx: *Ctx, lines: []const []const u8, i: usize, first: usize) Error!TableRead {
    const head = try tableCells(ctx, lines[i], first + i + 1);
    const sep = try splitCells(ctx.alloc, lines[i + 1]);
    if (sep.len != head.len) return ctx.refuse(first + i + 2, "the separator row has {d} cells, the header row {d}", .{ sep.len, head.len });
    var rows: std.ArrayList([]const []const Inline) = .empty;
    var j = i + 2;
    while (j < lines.len and !isBlank(lines[j]) and std.mem.indexOfScalar(u8, lines[j], '|') != null) : (j += 1) {
        const cells = try tableCells(ctx, lines[j], first + j + 1);
        if (cells.len != head.len) return ctx.refuse(first + j + 1, "a table row has {d} cells, the header row {d}", .{ cells.len, head.len });
        try rows.append(ctx.alloc, cells);
    }
    return .{ .table = .{ .head = head, .rows = rows.items }, .next = j };
}

// ---- lists -----------------------------------------------------------------

const ListRead = struct { list: List, next: usize };

fn readList(ctx: *Ctx, lines: []const []const u8, start: usize, mark: ListMark, first: usize) Error!ListRead {
    var items: std.ArrayList([]const Block) = .empty;
    var i = start;
    var m = mark;
    while (true) {
        var body: std.ArrayList([]const u8) = .empty;
        try body.append(ctx.alloc, m.rest);
        var j = i + 1;
        var after_blank = false;
        while (j < lines.len) : (j += 1) {
            const l = lines[j];
            if (isBlank(l)) {
                try body.append(ctx.alloc, "");
                after_blank = true;
            } else if (md.indentOf(l) >= m.width) {
                try body.append(ctx.alloc, dedent(l, m.width));
                after_blank = false;
            } else if (after_blank or interrupts(l) or listMarker(l) != null) {
                break;
            } else {
                try body.append(ctx.alloc, md.strip(l));
            }
        }
        var end = body.items.len;
        while (end > 1 and body.items[end - 1].len == 0) end -= 1;
        try items.append(ctx.alloc, try parseLines(ctx, body.items[0..end], first + i));
        const sibling = if (j < lines.len and !isThematic(lines[j])) listMarker(lines[j]) else null;
        const next = sibling orelse return .{ .list = .{ .ordered = mark.ordered, .start = mark.number, .items = items.items }, .next = j };
        if (next.ordered != mark.ordered or next.delim != mark.delim) return .{ .list = .{ .ordered = mark.ordered, .start = mark.number, .items = items.items }, .next = j };
        m = next;
        i = j;
    }
}

// ---- inlines ---------------------------------------------------------------

fn isPunct(c: u8) bool {
    return (c >= '!' and c <= '/') or (c >= ':' and c <= '@') or (c >= '[' and c <= '`') or (c >= '{' and c <= '~');
}

fn runLen(s: []const u8, i: usize, c: u8) usize {
    var k = i;
    while (k < s.len and s[k] == c) k += 1;
    return k - i;
}

/// The index where the next run of exactly `n` `c`s starts at or after `from`.
fn findRun(s: []const u8, from: usize, c: u8, n: usize) ?usize {
    var j = from;
    while (j < s.len) {
        if (s[j] != c) {
            j += 1;
            continue;
        }
        const m = runLen(s, j, c);
        if (m == n) return j;
        j += m;
    }
    return null;
}

/// The text of a code span: line feeds are spaces, and one space is taken off
/// each end when both ends have one and the span is not all spaces.
fn codeText(alloc: Allocator, raw: []const u8) Allocator.Error![]const u8 {
    const t = try alloc.dupe(u8, raw);
    std.mem.replaceScalar(u8, t, '\n', ' ');
    if (t.len >= 2 and t[0] == ' ' and t[t.len - 1] == ' ' and std.mem.indexOfNone(u8, t, " ") != null) return t[1 .. t.len - 1];
    return t;
}

/// The index just past the code span that opens at `i`, or past its opening
/// run when no run closes it.
fn skipCode(s: []const u8, i: usize) usize {
    const n = runLen(s, i, '`');
    return if (findRun(s, i + n, '`', n)) |close| close + n else i + n;
}

/// The index of the `]` that closes the `[` at `i`, skipping code spans and
/// escapes.
fn closeBracket(s: []const u8, i: usize) ?usize {
    var depth: usize = 0;
    var j = i;
    while (j < s.len) {
        switch (s[j]) {
            '\\' => j += 2,
            '`' => j = skipCode(s, j),
            '[' => {
                depth += 1;
                j += 1;
            },
            ']' => {
                depth -= 1;
                if (depth == 0) return j;
                j += 1;
            },
            else => j += 1,
        }
    }
    return null;
}

/// The index of the `)` that closes the `(` at `i`.
fn closeParen(s: []const u8, i: usize) ?usize {
    var depth: usize = 0;
    var j = i;
    while (j < s.len) : (j += 1) {
        switch (s[j]) {
            '(' => depth += 1,
            ')' => {
                depth -= 1;
                if (depth == 0) return j;
            },
            else => {},
        }
    }
    return null;
}

/// The index where the emphasis that opens before `from` closes: a run of
/// exactly `n` `c`s after a non-space (and, for `_`, before a non-letter).
fn findCloser(s: []const u8, from: usize, c: u8, n: usize) ?usize {
    var j = from;
    while (j < s.len) {
        if (s[j] == '\\') {
            j += 2;
        } else if (s[j] == '`') {
            j = skipCode(s, j);
        } else if (s[j] == c) {
            const m = runLen(s, j, c);
            if (m == n and !md.isSpace(s[j - 1]) and (c == '*' or j + m >= s.len or !std.ascii.isAlphanumeric(s[j + m]))) return j;
            j += m;
        } else j += 1;
    }
    return null;
}

fn resolveHref(ctx: *Ctx, line: usize, target: []const u8) Error![]const u8 {
    const absolute = [_][]const u8{ "https://", "http://", "mailto:", "/", "#" };
    for (absolute) |p| {
        if (std.mem.startsWith(u8, target, p)) return target;
    }
    if (std.mem.startsWith(u8, target, "../")) {
        const rest = target["../".len..];
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
        const folder = rest[0..slash];
        const tail = rest[slash..];
        if (std.mem.startsWith(u8, tail, "/page.md") and (tail.len == "/page.md".len or tail["/page.md".len] == '#')) {
            for (ctx.tasks) |t| {
                if (std.mem.eql(u8, t.folder, folder)) return std.fmt.allocPrint(ctx.alloc, "/examples/{s}/{s}", .{ t.slug, tail["/page.md".len..] });
            }
            return ctx.refuse(line, "link {s}: no task folder {s} has a page", .{ target, folder });
        }
    }
    return ctx.refuse(line, "link {s}: a link is an https URL, an absolute path, an #anchor or ../<folder>/page.md of a task", .{target});
}

const Pending = struct {
    alloc: Allocator,
    out: std.ArrayList(Inline) = .empty,
    lit: std.ArrayList(u8) = .empty,

    fn flush(self: *Pending) Allocator.Error!void {
        if (self.lit.items.len > 0) {
            try self.out.append(self.alloc, .{ .text = self.lit.items });
            self.lit = .empty;
        }
    }

    fn add(self: *Pending, node: Inline) Allocator.Error!void {
        try self.flush();
        try self.out.append(self.alloc, node);
    }
};

/// The inlines of `s`, a paragraph's text (or a heading's, a cell's) that
/// starts on line `line`.
pub fn inlines(ctx: *Ctx, line: usize, s: []const u8) Error![]const Inline {
    var p = Pending{ .alloc = ctx.alloc };
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        switch (c) {
            '\\' => {
                if (i + 1 < s.len and isPunct(s[i + 1])) {
                    try p.lit.append(ctx.alloc, s[i + 1]);
                    i += 2;
                } else {
                    try p.lit.append(ctx.alloc, c);
                    i += 1;
                }
            },
            '`' => {
                const n = runLen(s, i, '`');
                if (findRun(s, i + n, '`', n)) |close| {
                    try p.add(.{ .code = try codeText(ctx.alloc, s[i + n .. close]) });
                    i = close + n;
                } else {
                    try p.lit.appendSlice(ctx.alloc, s[i .. i + n]);
                    i += n;
                }
            },
            '!' => {
                if (i + 1 < s.len and s[i + 1] == '[') return ctx.refuse(line, "an image is outside the Markdown subset", .{});
                try p.lit.append(ctx.alloc, c);
                i += 1;
            },
            '<' => {
                if (i + 1 < s.len and (std.ascii.isAlphabetic(s[i + 1]) or s[i + 1] == '/' or s[i + 1] == '!' or s[i + 1] == '?')) {
                    return ctx.refuse(line, "raw HTML is outside the Markdown subset", .{});
                }
                try p.lit.append(ctx.alloc, c);
                i += 1;
            },
            '[' => i = try linkAt(ctx, line, s, i, &p),
            '*', '_' => i = try emphasisAt(ctx, line, s, i, &p),
            else => {
                try p.lit.append(ctx.alloc, c);
                i += 1;
            },
        }
    }
    try p.flush();
    return p.out.items;
}

/// Reads the link that opens at `s[i]` into `p` and returns the index after
/// it; when `[` opens no link it is text.
fn linkAt(ctx: *Ctx, line: usize, s: []const u8, i: usize, p: *Pending) Error!usize {
    const close = closeBracket(s, i) orelse {
        try p.lit.append(ctx.alloc, '[');
        return i + 1;
    };
    const after = close + 1;
    if (after < s.len and s[after] == '[') return ctx.refuse(line, "a reference-style link is outside the Markdown subset", .{});
    const end = if (after < s.len and s[after] == '(') closeParen(s, after) else null;
    const stop = end orelse {
        try p.lit.append(ctx.alloc, '[');
        return i + 1;
    };
    const dest = md.strip(s[after + 1 .. stop]);
    var target = dest[0 .. std.mem.indexOfAny(u8, dest, " \t\n") orelse dest.len];
    if (target.len >= 2 and target[0] == '<' and target[target.len - 1] == '>') target = target[1 .. target.len - 1];
    const href = try resolveHref(ctx, line, target);
    try p.add(.{ .link = .{ .href = href, .children = try inlines(ctx, line, s[i + 1 .. close]) } });
    return stop + 1;
}

/// Reads the emphasis that opens at `s[i]` into `p` and returns the index
/// after it; a run with no closer is text.
fn emphasisAt(ctx: *Ctx, line: usize, s: []const u8, i: usize, p: *Pending) Error!usize {
    const c = s[i];
    const n = runLen(s, i, c);
    const after = i + n;
    const opens = n <= 2 and after < s.len and !md.isSpace(s[after]) and (c == '*' or i == 0 or !std.ascii.isAlphanumeric(s[i - 1]));
    const close = if (opens) findCloser(s, after, c, n) else null;
    const at = close orelse {
        try p.lit.appendSlice(ctx.alloc, s[i..after]);
        return after;
    };
    const kids = try inlines(ctx, line, s[after..at]);
    try p.add(if (n == 2) .{ .strong = kids } else .{ .em = kids });
    return at + n;
}

/// The text of `ins` without its markup.
pub fn plain(alloc: Allocator, ins: []const Inline) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (ins) |n| switch (n) {
        .text, .code => |t| try out.appendSlice(alloc, t),
        .em, .strong => |k| try out.appendSlice(alloc, try plain(alloc, k)),
        .link => |l| try out.appendSlice(alloc, try plain(alloc, l.children)),
    };
    return out.items;
}
