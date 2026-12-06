//! The site's text for machines (docs/design/komira_dev_for_machines.md):
//! from the catalogue of common tasks (docs/tasks/catalogue.json) and the
//! Python task pages (python/docs/tasks/<rank>-<slug>/page.md), the files
//! `build` returns, at their paths in the site:
//!
//!   - `tasks/<slug>/index.md`: the Markdown copy of each task page, beside
//!     its HTML page `tasks/<slug>/`. It is page.md with each include marker
//!     line dropped (the fence after it is the file it shows, which the pages
//!     check holds equal byte for byte), each `<!-- not-tested: <why> -->`
//!     line made the visible line `Not run by komira's tests: <why>.`, and
//!     each link to another task page, `../<rank>-<slug>/page.md`, made
//!     that page's canonical URL `<base>/tasks/<slug>/`.
//!   - `llms.txt`: the head (a Markdown file of the site's own: its first
//!     line `# ` and the name, then a `> ` summary line, as llmstxt.org
//!     asks), then `## Tasks`, one item per task page in rank order,
//!     `- [<question>](<base>/tasks/<slug>/index.md): <answer>`, the answer
//!     the page's first paragraph, followed for a partial task by ` Part of
//!     this works today; the page says which.`; then `## Not yet`, one item
//!     per catalogue entry with no Python page, tagged specified, linking
//!     its first issue when it has one.
//!   - `llms-full.txt`: the head, then every task page's copy in rank order,
//!     each heading one level deeper, its title followed by the line
//!     `Page: <base>/tasks/<slug>/`.
//!   - `sitemap.xml`: the site's own pages (`pages`, paths from `/`) and
//!     every task page, each by its canonical URL.
//!   - `robots.txt`: every agent allowed, and the sitemap.
//!
//! Refused, each one line naming the file (and its line, 1-based, where
//! there is one), and then nothing is written: a base that is not
//! `https://<host>`; a page path that does not start and end with `/`; a
//! head without its title or summary line; a catalogue entry without the
//! fields read here, whose question holds `[` or `]`, or with no Python
//! page whose first issue is not `komira-ai/<repo>#<n>`; a task directory
//! not named after an entry with a Python page; such an entry without its
//! directory or the directory without page.md; a page whose title is not
//! the entry's question or which has no answer paragraph under it (its
//! first line indented, or a heading, HTML, a list item, a quote or a table
//! row); an HTML comment on a page other than the two markers above, or
//! over more than one line; a reference definition; a link that is neither
//! a URL with a scheme, nor an anchor, nor a task page of the tree at its
//! rank; a task-page link not written `](<target>` (in `<...>`, or with a
//! code span on its line holding the same text). The catalogue's own rules (ranks, slugs, forms)
//! are the pages check's (tools/build/readme_examples/tasks.zig); here an
//! entry is read only as far as the files need it.
//!
//! Pure: no I/O. Every slice it returns was allocated with the allocator
//! it was given; callers pass an arena.

const std = @import("std");
const markdown = @import("markdown");
const Allocator = std.mem.Allocator;

pub const File = struct { name: []const u8, data: []const u8 };

/// One task directory: its name, `<rank>-<slug>`, and the files it holds.
pub const Task = struct { name: []const u8, files: []const File };

/// One file of the site: its path from the site's root, and its bytes.
pub const Output = struct { path: []const u8, data: []const u8 };

pub const Inputs = struct {
    /// The site's origin, `https://<host>`, no `/` at the end.
    base: []const u8,
    /// The site's own pages besides the task pages, each a path from the
    /// root that starts and ends with `/` (`/`, `/install/`).
    pages: []const []const u8,
    head: []const u8,
    head_display: []const u8,
    catalogue: []const u8,
    catalogue_display: []const u8,
    /// The tree's path in the repository (`python/docs/tasks`), for refusals.
    tree_display: []const u8,
    tasks: []const Task,
};

/// The refusals, one line each in the order found; when there are none,
/// the files, in the order the header lists them (the task copies in rank
/// order first).
pub const Result = struct {
    refusals: []const []const u8,
    outputs: []const Output,
};

/// The note a partial task's item carries in llms.txt.
pub const PARTIAL_NOTE = " Part of this works today; the page says which.";

/// What a `not-tested` marker becomes.
pub const NOT_TESTED = "Not run by komira's tests: ";

const Entry = struct {
    rank: usize,
    slug: []const u8,
    question: []const u8,
    /// The Python form works or is partial, so the tree has its page.
    shown: bool,
    partial: bool,
    /// The issues of the Python form, then the entry's: the first is the
    /// link of a `## Not yet` item.
    issues: []const []const u8,
    /// The task's directory, once found.
    dir: ?Task = null,
};

const Build = struct {
    alloc: Allocator,
    in: Inputs,
    refusals: std.ArrayList([]const u8) = .empty,

    fn refuse(self: *Build, comptime f: []const u8, args: anytype) Allocator.Error!void {
        try self.refusals.append(self.alloc, try std.fmt.allocPrint(self.alloc, f, args));
    }
};

fn hostOk(h: []const u8) bool {
    if (h.len == 0 or h[0] == '.' or h[0] == '-' or h[h.len - 1] == '.' or h[h.len - 1] == '-') return false;
    if (std.mem.indexOf(u8, h, "..") != null) return false;
    for (h) |c| {
        if (!((c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '.' or c == '-')) return false;
    }
    return true;
}

/// Whether `base` is `https://<host>`: lowercase letters, digits, `.` and
/// `-`, no port, path or `/` at the end.
pub fn baseOk(base: []const u8) bool {
    const scheme = "https://";
    return std.mem.startsWith(u8, base, scheme) and hostOk(base[scheme.len..]);
}

/// Whether `p` is a page path: starts and ends with `/`, and holds only
/// lowercase letters, digits, `-` and `/`, never `//`.
pub fn pageOk(p: []const u8) bool {
    if (p.len == 0 or p[0] != '/' or p[p.len - 1] != '/') return false;
    if (std.mem.indexOf(u8, p, "//") != null) return false;
    for (p) |c| {
        if (!((c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '-' or c == '/')) return false;
    }
    return true;
}

/// Whether `s` is a slug: lowercase ASCII letters, digits and single
/// hyphens, neither first nor last (the catalogue's rule, which makes it
/// safe in a URL and in XML as it is).
pub fn slugOk(s: []const u8) bool {
    if (s.len == 0 or s[0] == '-' or s[s.len - 1] == '-') return false;
    for (s, 0..) |c, i| {
        if (!((c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '-')) return false;
        if (c == '-' and s[i - 1] == '-') return false;
    }
    return true;
}

fn str(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    return if (v == .string and v.string.len > 0) v.string else null;
}

/// The strings of the array `key` of `obj`, or an empty list when it has
/// none; null when it is there and not an array of strings.
fn strings(alloc: Allocator, obj: std.json.ObjectMap, key: []const u8) Allocator.Error!?[]const []const u8 {
    const v = obj.get(key) orelse return &.{};
    if (v != .array) return null;
    var out = std.ArrayList([]const u8).empty;
    for (v.array.items) |item| {
        if (item != .string or item.string.len == 0) return null;
        try out.append(alloc, item.string);
    }
    return out.items;
}

/// The entries of the catalogue as far as the files need them, or null
/// when it is refused (the refusals are in `b`).
fn readCatalogue(b: *Build) Allocator.Error!?[]Entry {
    const cat = b.in.catalogue_display;
    const root = std.json.parseFromSliceLeaky(std.json.Value, b.alloc, b.in.catalogue, .{}) catch {
        try b.refuse("{s}: not JSON", .{cat});
        return null;
    };
    if (root != .array) {
        try b.refuse("{s}: not a JSON array of entries", .{cat});
        return null;
    }
    var out = std.ArrayList(Entry).empty;
    const before = b.refusals.items.len;
    for (root.array.items, 0..) |v, i| {
        const rank = i + 1;
        if (v != .object) {
            try b.refuse("{s}: entry {d}: not an object", .{ cat, rank });
            continue;
        }
        const o = v.object;
        const r = o.get("rank");
        if (r == null or r.? != .integer or r.?.integer != @as(i64, @intCast(rank))) {
            try b.refuse("{s}: entry {d}: \"rank\" is not {d}", .{ cat, rank, rank });
            continue;
        }
        const slug = str(o, "slug") orelse "";
        if (!slugOk(slug)) {
            try b.refuse("{s}: rank {d}: \"slug\" is not lowercase letters, digits and single hyphens", .{ cat, rank });
            continue;
        }
        const question = str(o, "question") orelse {
            try b.refuse("{s}: rank {d}: no \"question\"", .{ cat, rank });
            continue;
        };
        if (std.mem.indexOfAny(u8, question, "[]") != null) {
            try b.refuse("{s}: rank {d}: the question holds `[` or `]`, which a link's text cannot", .{ cat, rank });
            continue;
        }
        const status = str(o, "status") orelse {
            try b.refuse("{s}: rank {d}: no \"status\"", .{ cat, rank });
            continue;
        };
        const entry_issues = (try strings(b.alloc, o, "issues")) orelse {
            try b.refuse("{s}: rank {d}: \"issues\" is not an array of strings", .{ cat, rank });
            continue;
        };
        var shown = false;
        var partial = false;
        var form_issues: []const []const u8 = &.{};
        if (!std.mem.eql(u8, status, "gap")) {
            const forms = o.get("forms");
            const py = if (forms != null and forms.? == .object) forms.?.object.get("python") else null;
            const ps = if (py != null and py.? == .object) str(py.?.object, "status") else null;
            if (ps == null) {
                try b.refuse("{s}: rank {d}: no \"forms\".\"python\".\"status\"", .{ cat, rank });
                continue;
            }
            partial = std.mem.eql(u8, ps.?, "partial");
            shown = partial or std.mem.eql(u8, ps.?, "works");
            form_issues = (try strings(b.alloc, py.?.object, "issues")) orelse {
                try b.refuse("{s}: rank {d}: \"forms\".\"python\".\"issues\" is not an array of strings", .{ cat, rank });
                continue;
            };
        }
        const all_issues = try std.mem.concat(b.alloc, []const u8, &.{ form_issues, entry_issues });
        if (!shown and all_issues.len > 0 and (try issueUrl(b.alloc, all_issues[0])) == null) {
            try b.refuse("{s}: rank {d}: the issue {s} is not komira-ai/<repo>#<n>", .{ cat, rank, all_issues[0] });
            continue;
        }
        try out.append(b.alloc, .{
            .rank = rank,
            .slug = slug,
            .question = question,
            .shown = shown,
            .partial = partial,
            .issues = all_issues,
        });
    }
    if (b.refusals.items.len > before) return null;
    return out.items;
}

/// The rank and slug of a directory name `<rank>-<slug>`, or null.
fn splitName(name: []const u8) ?struct { rank: usize, slug: []const u8 } {
    const dash = std.mem.indexOfScalar(u8, name, '-') orelse return null;
    if (dash == 0 or dash + 1 >= name.len or name[0] == '0') return null;
    for (name[0..dash]) |c| {
        if (!std.ascii.isDigit(c)) return null;
    }
    const rank = std.fmt.parseInt(usize, name[0..dash], 10) catch return null;
    return .{ .rank = rank, .slug = name[dash + 1 ..] };
}

fn bySlug(entries: []Entry, slug: []const u8) ?*Entry {
    for (entries) |*e| {
        if (std.mem.eql(u8, e.slug, slug)) return e;
    }
    return null;
}

fn findFile(files: []const File, name: []const u8) ?File {
    for (files) |f| {
        if (std.mem.eql(u8, f.name, name)) return f;
    }
    return null;
}

/// The canonical URL of the task page of `slug`.
pub fn pageUrl(alloc: Allocator, base: []const u8, slug: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(alloc, "{s}/tasks/{s}/", .{ base, slug });
}

/// The URL of its Markdown copy.
pub fn copyUrl(alloc: Allocator, base: []const u8, slug: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(alloc, "{s}/tasks/{s}/index.md", .{ base, slug });
}

/// The issue `komira-ai/<repo>#<n>` as its URL on GitHub, or null when it
/// is not of that form (a repo of lowercase letters, digits and hyphens, a
/// number with no leading zero).
fn issueUrl(alloc: Allocator, issue: []const u8) Allocator.Error!?[]const u8 {
    const owner = "komira-ai/";
    if (!std.mem.startsWith(u8, issue, owner)) return null;
    const rest = issue[owner.len..];
    const hash = std.mem.indexOfScalar(u8, rest, '#') orelse return null;
    const repo = rest[0..hash];
    const num = rest[hash + 1 ..];
    if (repo.len == 0 or num.len == 0 or num[0] == '0') return null;
    for (repo) |c| {
        if (!((c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '-')) return null;
    }
    for (num) |c| {
        if (!std.ascii.isDigit(c)) return null;
    }
    return try std.fmt.allocPrint(alloc, "https://github.com/{s}/issues/{s}", .{ issue[0 .. owner.len + hash], num });
}

/// One task page made its Markdown copy: its lines, and its answer (the
/// first paragraph under the title, joined into one line).
const Copy = struct { lines: []const []const u8, answer: []const u8 };

/// The task page that a relative link `../<rank>-<slug>/page.md` names,
/// when it is one of the tree's at its rank.
fn linkedTask(entries: []Entry, target: []const u8) ?*Entry {
    const prefix = "../";
    const suffix = "/page.md";
    if (!std.mem.startsWith(u8, target, prefix) or !std.mem.endsWith(u8, target, suffix)) return null;
    if (target.len <= prefix.len + suffix.len) return null;
    const n = splitName(target[prefix.len .. target.len - suffix.len]) orelse return null;
    const e = bySlug(entries, n.slug) orelse return null;
    if (e.rank != n.rank or !e.shown) return null;
    return e;
}

/// Whether `line` can open a paragraph: not indented, and not a heading,
/// HTML, list item, quote or table row.
fn paragraphStart(line: []const u8) bool {
    if (std.mem.indexOfScalar(u8, "#<->*+|", line[0]) != null or markdown.isSpace(line[0])) return false;
    var d: usize = 0;
    while (d < line.len and std.ascii.isDigit(line[d])) d += 1;
    return !(d > 0 and d < line.len and (line[d] == '.' or line[d] == ')'));
}

fn copyOf(b: *Build, entries: []Entry, e: *const Entry, page: []const u8, display: []const u8) Allocator.Error!?Copy {
    const alloc = b.alloc;
    const before = b.refusals.items.len;
    const lines = try markdown.splitLines(alloc, page);
    const title = try std.fmt.allocPrint(alloc, "# {s}", .{e.question});
    if (lines.len == 0 or !std.mem.eql(u8, lines[0], title)) {
        try b.refuse("{s}:1: the title is not \"{s}\", the catalogue's question", .{ display, title });
        return null;
    }
    // The answer: the paragraph of the first line after the title that is
    // not blank, up to the next blank line.
    var a: usize = 1;
    while (a < lines.len and markdown.strip(lines[a]).len == 0) a += 1;
    const code = try markdown.codeMask(alloc, lines);
    if (a >= lines.len or code[a] or !paragraphStart(lines[a])) {
        try b.refuse("{s}:{d}: no answer paragraph under the title", .{ display, a + 1 });
        return null;
    }
    var out = std.ArrayList([]const u8).empty;
    const comments = try markdown.htmlComments(alloc, lines, code);
    var ci: usize = 0;
    for (lines, 0..) |line, i| {
        if (code[i]) {
            try out.append(alloc, line);
            continue;
        }
        if (ci < comments.len and comments[ci].open_line == i) {
            const c = comments[ci];
            ci += 1;
            if (c.close_line == null or c.close_line.? != i) {
                try b.refuse("{s}:{d}: an HTML comment over more than one line", .{ display, i + 1 });
                continue;
            }
            const s = markdown.strip(line);
            if (std.mem.startsWith(u8, s, "<!-- include ") and std.mem.endsWith(u8, s, " -->")) continue;
            const nt = "<!-- not-tested: ";
            if (std.mem.startsWith(u8, s, nt) and std.mem.endsWith(u8, s, " -->") and s.len > nt.len + 4) {
                const why = markdown.strip(s[nt.len .. s.len - 4]);
                const dot: []const u8 = if (std.mem.endsWith(u8, why, ".")) "" else ".";
                try out.append(alloc, try std.mem.concat(alloc, u8, &.{ NOT_TESTED, why, dot }));
                continue;
            }
            try b.refuse("{s}:{d}: an HTML comment the copy cannot carry: {s}", .{ display, i + 1, s });
            continue;
        }
        if (markdown.refdefTarget(line) != null) {
            try b.refuse("{s}:{d}: a reference definition (write the link inline)", .{ display, i + 1 });
            continue;
        }
        var made = line;
        const targets = try markdown.inlineTargets(alloc, try markdown.maskCodeSpans(alloc, line));
        for (targets) |t| {
            if (markdown.isExternal(t) or t[0] == '#') continue;
            const to = linkedTask(entries, t) orelse {
                try b.refuse("{s}:{d}: the link {s} is not a task page of {s} at its rank", .{ display, i + 1, t, b.in.tree_display });
                continue;
            };
            const from = try std.mem.concat(alloc, u8, &.{ "](", t });
            // The target is replaced where it is written `](<target>`: a
            // link in `<...>` or after a space, or a code span on the line
            // holding the same text, would be missed or rewritten too.
            var wanted: usize = 0;
            for (targets) |u| {
                if (std.mem.eql(u8, u, t)) wanted += 1;
            }
            if (std.mem.count(u8, line, from) != wanted) {
                try b.refuse("{s}:{d}: the link {s} is not written `]({s}` once per link on its line (no `<...>`, no space after `(`, no code span with the same text)", .{ display, i + 1, t, t });
                continue;
            }
            const into = try std.mem.concat(alloc, u8, &.{ "](", try pageUrl(alloc, b.in.base, to.slug) });
            made = try std.mem.replaceOwned(u8, alloc, made, from, into);
        }
        try out.append(alloc, made);
    }
    if (b.refusals.items.len > before) return null;
    // The answer as the copy has it (its links made URLs): lines a up to the
    // first blank line, code line or comment. No line before them is
    // dropped (a comment there is refused above), so line i of the page is
    // line i of the copy up to that end.
    var answer = std.ArrayList(u8).empty;
    var z = a;
    while (z < lines.len and !code[z] and markdown.strip(lines[z]).len > 0 and !std.mem.startsWith(u8, markdown.strip(lines[z]), "<!--")) : (z += 1) {
        if (z > a) try answer.append(alloc, ' ');
        try answer.appendSlice(alloc, markdown.strip(out.items[z]));
    }
    return .{ .lines = out.items, .answer = answer.items };
}

fn joinLines(alloc: Allocator, lines: []const []const u8) Allocator.Error![]const u8 {
    var out = std.ArrayList(u8).empty;
    for (lines) |l| {
        try out.appendSlice(alloc, l);
        try out.append(alloc, '\n');
    }
    return out.items;
}

/// The copy as a section of llms-full.txt: every heading outside code one
/// level deeper, and the page's URL under its title.
fn section(alloc: Allocator, copy: Copy, url: []const u8) Allocator.Error![]const u8 {
    const code = try markdown.codeMask(alloc, copy.lines);
    var out = std.ArrayList(u8).empty;
    for (copy.lines, 0..) |l, i| {
        if (!code[i] and l.len > 0 and l[0] == '#') try out.append(alloc, '#');
        try out.appendSlice(alloc, l);
        try out.append(alloc, '\n');
        if (i == 0) try out.print(alloc, "\nPage: {s}\n", .{url});
    }
    return out.items;
}

/// The head with exactly one line ending at its end, or null when it is
/// refused.
fn readHead(b: *Build) Allocator.Error!?[]const u8 {
    const lines = try markdown.splitLines(b.alloc, b.in.head);
    if (lines.len == 0 or !std.mem.startsWith(u8, lines[0], "# ") or markdown.strip(lines[0][2..]).len == 0) {
        try b.refuse("{s}:1: the first line is not `# ` and the site's name", .{b.in.head_display});
        return null;
    }
    var summary = false;
    for (lines[1..]) |l| {
        if (std.mem.startsWith(u8, l, "> ") and markdown.strip(l[2..]).len > 0) summary = true;
    }
    if (!summary) {
        try b.refuse("{s}: no `> ` summary line", .{b.in.head_display});
        return null;
    }
    var end = lines.len;
    while (end > 1 and markdown.strip(lines[end - 1]).len == 0) end -= 1;
    return try joinLines(b.alloc, lines[0..end]);
}

pub fn build(alloc: Allocator, in: Inputs) Allocator.Error!Result {
    var b = Build{ .alloc = alloc, .in = in };
    if (!baseOk(in.base)) try b.refuse("--base: {s} is not https://<host> (lowercase, no port, no path)", .{in.base});
    for (in.pages) |p| {
        if (!pageOk(p)) try b.refuse("--page: {s} is not a path that starts and ends with /", .{p});
    }
    const head = try readHead(&b);
    const entries = (try readCatalogue(&b)) orelse return .{ .refusals = b.refusals.items, .outputs = &.{} };
    for (in.tasks) |t| {
        const n = splitName(t.name);
        const e = if (n) |x| bySlug(entries, x.slug) else null;
        if (e == null or e.?.rank != n.?.rank or !e.?.shown) {
            try b.refuse("{s}/{s}: not named <rank>-<slug> after a catalogue entry whose Python form works or is partial", .{ in.tree_display, t.name });
            continue;
        }
        e.?.dir = t;
    }
    for (entries) |e| {
        if (e.shown and e.dir == null) try b.refuse("{s}: rank {d} {s}: its Python form is shown, and {s} has no {d}-{s}/", .{ in.catalogue_display, e.rank, e.slug, in.tree_display, e.rank, e.slug });
    }
    var outputs = std.ArrayList(Output).empty;
    var tasks_list = std.ArrayList(u8).empty;
    var not_yet = std.ArrayList(u8).empty;
    var full = std.ArrayList(u8).empty;
    var urls = std.ArrayList([]const u8).empty;
    for (in.pages) |p| try urls.append(alloc, try std.mem.concat(alloc, u8, &.{ in.base, p }));
    for (entries) |*e| {
        if (!e.shown) {
            try not_yet.print(alloc, "- ", .{});
            if (e.issues.len == 0) {
                try not_yet.print(alloc, "{s}: not in the Python package yet (specified)\n", .{e.question});
                continue;
            }
            try not_yet.print(alloc, "[{s}]({s}): not in komira yet (specified);", .{ e.question, (try issueUrl(alloc, e.issues[0])).? });
            for (e.issues, 0..) |issue, k| {
                try not_yet.print(alloc, "{s} {s}", .{ if (k == 0) "" else ",", issue });
            }
            try not_yet.append(alloc, '\n');
            continue;
        }
        // An entry with no directory was refused above.
        const dir = e.dir orelse continue;
        const display = try std.fmt.allocPrint(alloc, "{s}/{s}/page.md", .{ in.tree_display, dir.name });
        const page = findFile(dir.files, "page.md") orelse {
            try b.refuse("{s}/{s}: no page.md", .{ in.tree_display, dir.name });
            continue;
        };
        const copy = (try copyOf(&b, entries, e, page.data, display)) orelse continue;
        const url = try pageUrl(alloc, in.base, e.slug);
        try outputs.append(alloc, .{ .path = try std.fmt.allocPrint(alloc, "tasks/{s}/index.md", .{e.slug}), .data = try joinLines(alloc, copy.lines) });
        try tasks_list.print(alloc, "- [{s}]({s}): {s}{s}\n", .{ e.question, try copyUrl(alloc, in.base, e.slug), copy.answer, if (e.partial) PARTIAL_NOTE else "" });
        try full.print(alloc, "\n{s}", .{try section(alloc, copy, url)});
        try urls.append(alloc, url);
    }
    if (head == null or b.refusals.items.len > 0) return .{ .refusals = b.refusals.items, .outputs = &.{} };

    var llms = std.ArrayList(u8).empty;
    try llms.print(alloc, "{s}\n## Tasks\n\n{s}", .{ head.?, tasks_list.items });
    if (not_yet.items.len > 0) try llms.print(alloc, "\n## Not yet\n\n{s}", .{not_yet.items});
    try outputs.append(alloc, .{ .path = "llms.txt", .data = llms.items });
    try outputs.append(alloc, .{ .path = "llms-full.txt", .data = try std.mem.concat(alloc, u8, &.{ head.?, full.items }) });

    var sitemap = std.ArrayList(u8).empty;
    try sitemap.appendSlice(alloc, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n");
    for (urls.items) |u| try sitemap.print(alloc, "  <url><loc>{s}</loc></url>\n", .{u});
    try sitemap.appendSlice(alloc, "</urlset>\n");
    try outputs.append(alloc, .{ .path = "sitemap.xml", .data = sitemap.items });
    try outputs.append(alloc, .{ .path = "robots.txt", .data = try std.fmt.allocPrint(alloc, "User-agent: *\nAllow: /\n\nSitemap: {s}/sitemap.xml\n", .{in.base}) });
    return .{ .refusals = &.{}, .outputs = outputs.items };
}
