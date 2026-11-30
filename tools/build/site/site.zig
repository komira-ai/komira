//! The site: the pages and files `generate` writes, from the inputs read into
//! memory. Pure: no I/O. cli.zig reads the inputs and writes the result.
//!
//! The pages: `/` (python/site/home.md), `/install/` (python/site/install.md),
//! `/tasks/` (the catalogue), `/tasks/<slug>/` (a task's page.md and files),
//! `/releases/` (python/CHANGELOG.md), each as `index.html` and its Markdown
//! twin `index.md`; and `reference/` (the Sphinx HTML, copied), `site.js`,
//! `site.css`, `search.json`, `llms.txt`, `sitemap.xml`, `robots.txt`,
//! `CNAME` and `404.html`. The output is a function of the inputs: sorted,
//! with no time in it.
//!
//! home.md and install.md are in the Markdown subset (subset.zig). The line
//! `see-it-work: <slug>` names a task with status `works`: the line is
//! replaced by that task's example, its output and the note that the build
//! ran it. home.md has exactly one such line, and its first block is the
//! `#` heading that is the hero sentence; the blocks before the line are the
//! hero's text, the blocks after it the text of the "See it work" section.
//! install.md may have the line, to show the example as the install's check.
//!
//! A task's page.md and the pages the generator writes go through one list of
//! blocks, written as HTML and as Markdown, and `render.checkTwin` reads both
//! outputs back and refuses a page whose code blocks differ.

const std = @import("std");
const md = @import("markdown");
const sub = @import("subset.zig");
const render = @import("render.zig");
const text = @import("text.zig");
const cat = @import("catalogue.zig");
const layout = @import("layout.zig");
const Allocator = std.mem.Allocator;
const Buf = text.Buf;
const Block = sub.Block;
const Inline = sub.Inline;

pub const OutFile = struct { path: []const u8, data: []const u8 };

pub const TaskDir = struct { folder: []const u8, files: []const sub.File };

pub const Input = struct {
    /// docs/tasks/catalogue.json
    catalogue: []const u8,
    /// The folders of python/docs/tasks, each with its files.
    tasks: []const TaskDir,
    home: []const u8,
    install: []const u8,
    changelog: []const u8,
    /// The files of the Sphinx HTML, named relative to its directory.
    reference: []const OutFile,
    names: []const u8,
    script: []const u8,
    /// `https://komira.dev`
    base_url: []const u8,
    /// The one line of CNAME.
    cname: []const u8,
};

pub const Result = struct {
    /// Sorted by path; empty when there are refusals.
    files: []const OutFile,
    refusals: []const []const u8,
};

pub const PLATFORMS = "Linux x86_64 and macOS arm64, CPython 3.11 to 3.14";
pub const INSTALL_LINE = "pip install komira\n";
pub const RUN_NOTE = "Run on Linux x86_64 and macOS arm64 by the build of this page.";
/// How many tasks "What do you want to do?" lists.
pub const HOME_TASKS = 8;

fn lessFile(_: void, a: OutFile, b: OutFile) bool {
    return std.mem.lessThan(u8, a.path, b.path);
}

// ---- small blocks ----------------------------------------------------------

fn textOf(alloc: Allocator, s: []const u8) Allocator.Error![]const Inline {
    const out = try alloc.alloc(Inline, 1);
    out[0] = .{ .text = s };
    return out;
}

fn linkOf(alloc: Allocator, href: []const u8, label: []const u8) Allocator.Error![]const Inline {
    const out = try alloc.alloc(Inline, 1);
    out[0] = .{ .link = .{ .href = href, .children = try textOf(alloc, label) } };
    return out;
}

fn headingOf(alloc: Allocator, level: u8, s: []const u8) Allocator.Error!Block {
    return .{ .heading = .{ .level = level, .inl = try textOf(alloc, s) } };
}

fn paraOf(alloc: Allocator, s: []const u8) Allocator.Error!Block {
    return .{ .para = try textOf(alloc, s) };
}

fn installBlock() Block {
    return .{ .code = .{ .lang = "sh", .body = INSTALL_LINE, .copy = true } };
}

// ---- the build -------------------------------------------------------------

/// A task folder with its catalogue entry and the three files every task has.
const Task = struct {
    entry: cat.Entry,
    folder: []const u8,
    files: []const sub.File,
    page: []const u8,
    example: []const u8,
    output: []const u8,
};

const State = struct {
    alloc: Allocator,
    in: Input,
    base: []const u8,
    refusals: text.Refusals,
    files: std.ArrayList(OutFile) = .empty,
    entries: []const cat.Entry = &.{},
    names: []const cat.Name = &.{},
    tasks: []const Task = &.{},
    /// The task folders, as page links read them.
    refs: []const sub.TaskRef = &.{},
    /// The hero sentence of the home page, for llms.txt.
    hero: []const u8 = "",

    fn out(self: *State, path: []const u8, data: []const u8) Allocator.Error!void {
        try self.files.append(self.alloc, .{ .path = path, .data = data });
    }

    fn entryOf(self: *State, slug: []const u8) ?cat.Entry {
        for (self.entries) |e| {
            if (std.mem.eql(u8, e.slug, slug)) return e;
        }
        return null;
    }

    fn taskOf(self: *State, slug: []const u8) ?Task {
        for (self.tasks) |t| {
            if (std.mem.eql(u8, t.entry.slug, slug)) return t;
        }
        return null;
    }

    fn ctx(self: *State, file: []const u8) sub.Ctx {
        return .{ .alloc = self.alloc, .file = file, .tasks = self.refs };
    }

    /// Writes `path` as `index.html` and `index.md` from `blocks`, and checks
    /// that the two show the same code.
    fn page(self: *State, path: []const u8, title: []const u8, description: []const u8, blocks: []const Block) Allocator.Error!void {
        const ids = try render.headingIds(self.alloc, blocks);
        var body = Buf.init(self.alloc);
        try render.blocksHtml(&body, blocks, ids);
        const full_title = if (std.mem.eql(u8, path, "/")) title else try std.fmt.allocPrint(self.alloc, "{s} - komira", .{title});
        const html = try layout.document(self.alloc, self.base, .{ .path = path, .title = full_title, .description = description, .body = body.text(), .twin = true });
        const dir = std.mem.trimLeft(u8, path, "/");
        try self.out(try std.fmt.allocPrint(self.alloc, "{s}index.html", .{dir}), html);
        var tw = Buf.init(self.alloc);
        try render.blocksMd(&tw, blocks);
        const twin_text = std.mem.trimRight(u8, tw.text(), "\n");
        if (try render.checkTwin(self.alloc, path, twin_text, body.text())) |refusal| {
            try self.refusals.addText(refusal);
            return;
        }
        try self.out(try std.fmt.allocPrint(self.alloc, "{s}index.md", .{dir}), try std.fmt.allocPrint(self.alloc, "{s}\n", .{twin_text}));
    }

    fn pageOrRefusal(self: *State, c: *sub.Ctx, r: sub.Error!void) Allocator.Error!void {
        r catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => try self.refusals.addText(c.message),
        };
    }
};

fn slugOfFolder(folder: []const u8) ?[]const u8 {
    const dash = std.mem.indexOfScalar(u8, folder, '-') orelse return null;
    if (dash == 0 or dash + 1 == folder.len) return null;
    for (folder[0..dash]) |c| {
        if (!std.ascii.isDigit(c)) return null;
    }
    return folder[dash + 1 ..];
}

/// The files and refusals of the site that `in` describes.
pub fn build(alloc: Allocator, in: Input) Allocator.Error!Result {
    var st = State{
        .alloc = alloc,
        .in = in,
        .base = std.mem.trimRight(u8, in.base_url, "/"),
        .refusals = .{ .alloc = alloc },
    };
    st.entries = (try cat.parseCatalogue(alloc, &st.refusals, in.catalogue)) orelse return .{ .files = &.{}, .refusals = st.refusals.list.items };
    st.names = try cat.parseNames(alloc, &st.refusals, in.names);
    try checkReference(&st);
    try matchTasks(&st);

    var home_ctx = st.ctx("home.md");
    try st.pageOrRefusal(&home_ctx, homePage(&st, &home_ctx));
    var install_ctx = st.ctx("install.md");
    try st.pageOrRefusal(&install_ctx, installPage(&st, &install_ctx));
    var releases_ctx = st.ctx("CHANGELOG.md");
    try st.pageOrRefusal(&releases_ctx, releasesPage(&st, &releases_ctx));
    try cataloguePage(&st);
    for (st.tasks) |task| {
        const file = try std.fmt.allocPrint(alloc, "{s}/page.md", .{task.folder});
        var c = st.ctx(file);
        c.files = task.files;
        try st.pageOrRefusal(&c, taskPage(&st, &c, task));
    }
    if (st.refusals.list.items.len > 0) return .{ .files = &.{}, .refusals = st.refusals.list.items };

    try otherFiles(&st);
    std.mem.sort(OutFile, st.files.items, {}, lessFile);
    return .{ .files = st.files.items, .refusals = &.{} };
}

fn checkReference(st: *State) Allocator.Error!void {
    var has_index = false;
    for (st.in.reference) |f| {
        if (std.mem.eql(u8, f.path, "index.html")) has_index = true;
    }
    if (!has_index) try st.refusals.add("reference: the Sphinx HTML has no index.html", .{});
    for (st.names) |n| {
        const file = n.url[0 .. std.mem.indexOfScalar(u8, n.url, '#') orelse n.url.len];
        var found = false;
        for (st.in.reference) |f| {
            if (std.mem.eql(u8, f.path, file)) found = true;
        }
        if (!found) try st.refusals.add("names.tsv:{d}: {s}: no such file in the reference", .{ n.line, n.url });
    }
}

fn fileNamed(files: []const sub.File, name: []const u8) ?[]const u8 {
    for (files) |f| {
        if (std.mem.eql(u8, f.name, name)) return f.data;
    }
    return null;
}

/// Pairs each task folder with its catalogue entry (`tasks`), and refuses the
/// folder with no entry, the folder of a gap, the folder missing one of its
/// three files and the entry with no folder.
fn matchTasks(st: *State) Allocator.Error!void {
    var tasks: std.ArrayList(Task) = .empty;
    var refs: std.ArrayList(sub.TaskRef) = .empty;
    const seen = try st.alloc.alloc(bool, st.entries.len);
    @memset(seen, false);
    for (st.in.tasks) |t| {
        const slug = slugOfFolder(t.folder) orelse {
            try st.refusals.add("{s}: a task folder is named <rank>-<slug>", .{t.folder});
            continue;
        };
        var idx: ?usize = null;
        for (st.entries, 0..) |e, i| {
            if (std.mem.eql(u8, e.slug, slug)) idx = i;
        }
        const i = idx orelse {
            try st.refusals.add("{s}: no entry of catalogue.json has the slug {s}", .{ t.folder, slug });
            continue;
        };
        if (!st.entries[i].hasPage()) {
            try st.refusals.add("{s}: the catalogue entry {s} is a gap, and a gap has no page", .{ t.folder, slug });
            continue;
        }
        seen[i] = true;
        const page = fileNamed(t.files, "page.md");
        const example = fileNamed(t.files, "example.py");
        const output = fileNamed(t.files, "expected_output.txt");
        if (page == null) try st.refusals.add("{s}: no page.md", .{t.folder});
        if (example == null) try st.refusals.add("{s}: no example.py", .{t.folder});
        if (output == null) try st.refusals.add("{s}: no expected_output.txt", .{t.folder});
        if (page) |p| {
            if (example) |x| {
                if (output) |o| {
                    try tasks.append(st.alloc, .{ .entry = st.entries[i], .folder = t.folder, .files = t.files, .page = p, .example = x, .output = o });
                    try refs.append(st.alloc, .{ .folder = t.folder, .slug = slug });
                }
            }
        }
    }
    for (st.entries, seen) |e, ok| {
        if (e.hasPage() and !ok) try st.refusals.add("catalogue.json: rank {d}: {s} is {s} and has no task folder {d}-{s}", .{ e.rank, e.slug, @tagName(e.status), e.rank, e.slug });
    }
    st.tasks = tasks.items;
    st.refs = refs.items;
}

// ---- directives and the example --------------------------------------------

const SEE = "see-it-work:";
const NOT_WORKS = "{s} {s} is not the slug of a task with status works";

const Directive = struct { index: usize, slug: []const u8 };

fn findDirective(c: *sub.Ctx, lines: []const []const u8) sub.Error!?Directive {
    const mask = try md.codeMask(c.alloc, lines);
    var found: ?Directive = null;
    for (lines, 0..) |l, i| {
        if (mask[i] or !std.mem.startsWith(u8, l, SEE)) continue;
        if (found) |f| return c.refuse(i + 1, "a second {s} line; the first is line {d}", .{ SEE, f.index + 1 });
        found = .{ .index = i, .slug = md.strip(l[SEE.len..]) };
    }
    return found;
}

/// The blocks that show a task's example: its question, the program, its
/// output, and the note that the build ran it. Null when the task's folder is
/// missing (refused elsewhere).
fn exampleBlocks(st: *State, c: *sub.Ctx, line: usize, slug: []const u8) sub.Error!?[]const Block {
    const entry = st.entryOf(slug) orelse return c.refuse(line, NOT_WORKS, .{ SEE, slug });
    if (entry.status != .works) return c.refuse(line, NOT_WORKS, .{ SEE, slug });
    const task = st.taskOf(slug) orelse return null;
    const alloc = st.alloc;
    const href = try std.fmt.allocPrint(alloc, "/tasks/{s}/", .{slug});
    const out = try alloc.alloc(Block, 5);
    out[0] = .{ .para = try linkOf(alloc, href, entry.question) };
    out[1] = .{ .code = .{ .lang = "python", .body = try sub.wholeLines(alloc, task.example), .copy = true } };
    out[2] = try paraOf(alloc, "Output:");
    out[3] = .{ .code = .{ .lang = "text", .body = try sub.wholeLines(alloc, task.output), .copy = true } };
    out[4] = try paraOf(alloc, RUN_NOTE);
    return out;
}

fn concat(alloc: Allocator, parts: []const []const Block) Allocator.Error![]const Block {
    var out: std.ArrayList(Block) = .empty;
    for (parts) |p| try out.appendSlice(alloc, p);
    return out.items;
}

fn one(alloc: Allocator, b: Block) Allocator.Error![]const Block {
    const out = try alloc.alloc(Block, 1);
    out[0] = b;
    return out;
}

fn raw(alloc: Allocator, html: []const u8, mdtext: []const u8) Allocator.Error![]const Block {
    return one(alloc, .{ .raw = .{ .html = html, .md = mdtext } });
}

// ---- the pages -------------------------------------------------------------

fn homePage(st: *State, c: *sub.Ctx) sub.Error!void {
    const alloc = st.alloc;
    const lines = try md.splitLines(alloc, st.in.home);
    const d = (try findDirective(c, lines)) orelse return c.refuse(1, "no {s} <slug> line, which names the task of the \"See it work\" section", .{SEE});
    const example = (try exampleBlocks(st, c, d.index + 1, d.slug)) orelse return;
    const before = try sub.parseLines(c, lines[0..d.index], 0);
    const after = try sub.parseLines(c, lines[d.index + 1 ..], d.index + 1);
    if (before.len == 0 or before[0] != .heading or before[0].heading.level != 1) {
        return c.refuse(1, "the first block is not a # heading, the hero sentence", .{});
    }
    st.hero = try sub.plain(alloc, before[0].heading.inl);

    var list: std.ArrayList([]const Block) = .empty;
    var shown: usize = 0;
    var items: std.ArrayList([]const Block) = .empty;
    for (st.entries) |e| {
        if (!e.hasPage() or shown == HOME_TASKS) continue;
        shown += 1;
        try items.append(alloc, try one(alloc, .{ .para = try linkOf(alloc, try std.fmt.allocPrint(alloc, "/tasks/{s}/", .{e.slug}), e.question) }));
    }
    const buttons_html = "<p class=\"buttons\"><a class=\"button primary\" href=\"/install/\">Get started</a> <a class=\"button\" href=\"/tasks/\">Browse tasks</a></p>\n";
    const buttons_md = "[Get started](/install/) - [Browse tasks](/tasks/)\n\n";
    try list.append(alloc, before);
    try list.append(alloc, try one(alloc, installBlock()));
    try list.append(alloc, try one(alloc, try paraOf(alloc, PLATFORMS)));
    try list.append(alloc, try raw(alloc, buttons_html, buttons_md));
    try list.append(alloc, try one(alloc, try headingOf(alloc, 2, "See it work")));
    try list.append(alloc, after);
    try list.append(alloc, example);
    try list.append(alloc, try one(alloc, try headingOf(alloc, 2, "What do you want to do?")));
    try list.append(alloc, try one(alloc, .{ .list = .{ .ordered = false, .start = 1, .items = items.items } }));
    try list.append(alloc, try one(alloc, .{ .para = try linkOf(alloc, "/tasks/", "All tasks") }));
    try list.append(alloc, try one(alloc, installBlock()));
    const blocks = try concat(alloc, list.items);
    try st.page("/", "komira", st.hero, blocks);
}

fn installPage(st: *State, c: *sub.Ctx) sub.Error!void {
    const alloc = st.alloc;
    const lines = try md.splitLines(alloc, st.in.install);
    const d = try findDirective(c, lines);
    const split = if (d) |x| x.index else lines.len;
    const before = try sub.parseLines(c, lines[0..split], 0);
    var after: []const Block = &.{};
    var example: []const Block = &.{};
    if (d) |x| {
        after = try sub.parseLines(c, lines[split + 1 ..], split + 1);
        example = (try exampleBlocks(st, c, x.index + 1, x.slug)) orelse return;
    }
    const blocks = try concat(alloc, &.{ before, example, after });
    try st.page("/install/", "Install", "Install komira with pip on Linux x86_64 or macOS arm64, and check it with one program.", blocks);
}

fn releasesPage(st: *State, c: *sub.Ctx) sub.Error!void {
    const blocks = try sub.parse(c, st.in.changelog);
    try st.page("/releases/", "Releases", "What each release of the Python package komira added or changed, newest first.", blocks);
}

fn mdCell(alloc: Allocator, s: []const u8) Allocator.Error![]const u8 {
    return std.mem.replaceOwned(u8, alloc, s, "|", "\\|");
}

fn cataloguePage(st: *State) Allocator.Error!void {
    const alloc = st.alloc;
    var h = Buf.init(alloc);
    var m = Buf.init(alloc);
    var cats: std.ArrayList([]const u8) = .empty;
    for (st.entries) |e| {
        var known = false;
        for (cats.items) |x| {
            if (std.mem.eql(u8, x, e.category)) known = true;
        }
        if (!known) try cats.append(alloc, e.category);
    }
    std.mem.sort([]const u8, cats.items, {}, lessText);
    try h.put("<div class=\"filters\" data-filters>\n<input type=\"search\" data-filter placeholder=\"Filter tasks\" aria-label=\"Filter tasks\">\n");
    try h.put("<div class=\"chips\" role=\"group\" aria-label=\"Category\">\n<button type=\"button\" class=\"chip\" data-category=\"\" aria-pressed=\"true\">All</button>\n");
    for (cats.items) |x| {
        try h.put("<button type=\"button\" class=\"chip\" data-category=\"");
        try h.escaped(x);
        try h.put("\" aria-pressed=\"false\">");
        try h.escaped(x);
        try h.put("</button>\n");
    }
    try h.put("</div>\n</div>\n<div class=\"table\"><table data-catalogue>\n<thead><tr><th>Rank</th><th>Task</th><th>Category</th><th>Status</th></tr></thead>\n<tbody>\n");
    try m.put("| Rank | Task | Category | Status |\n| --- | --- | --- | --- |\n");
    for (st.entries) |e| {
        try h.put("<tr data-category=\"");
        try h.escaped(e.category);
        try h.print("\" data-status=\"{s}\"><td>{d}</td><td>", .{ @tagName(e.status), e.rank });
        try m.print("| {d} | ", .{e.rank});
        if (e.hasPage()) {
            try h.print("<a href=\"/tasks/{s}/\">", .{e.slug});
            try h.escaped(e.question);
            try h.put("</a>");
            try m.print("[{s}](/tasks/{s}/)", .{ try mdCell(alloc, e.question), e.slug });
        } else {
            try h.escaped(e.question);
            try m.put(try mdCell(alloc, e.question));
        }
        try h.put("</td><td>");
        try h.escaped(e.category);
        try h.put("</td><td>");
        try m.print(" | {s} | ", .{try mdCell(alloc, e.category)});
        if (e.hasPage()) {
            try h.put(@tagName(e.status));
            try m.put(@tagName(e.status));
        } else {
            try h.put("<span class=\"tag\">not yet</span> <span class=\"tag\">specified</span>");
            try m.put("not yet, specified");
        }
        for (e.issues) |issue| {
            try h.print(" <a href=\"{s}\">{s}</a>", .{ issue.url, issue.label });
            try m.print(" [{s}]({s})", .{ issue.label, issue.url });
        }
        try h.put("</td></tr>\n");
        try m.put(" |\n");
    }
    try h.put("</tbody>\n</table></div>\n");
    try m.putByte('\n');
    const intro = "The data-analysis tasks people do most often, in rank order. A task with a page has an example that ran on Linux x86_64 and macOS arm64 in the build of this site. A task tagged not yet is specified and not built.";
    const blocks = try concat(alloc, &.{
        try one(alloc, try headingOf(alloc, 1, "Common tasks")),
        try one(alloc, try paraOf(alloc, intro)),
        try raw(alloc, h.text(), m.text()),
    });
    try st.page("/tasks/", "Common tasks", intro, blocks);
}

fn lessText(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn taskPage(st: *State, c: *sub.Ctx, task: Task) sub.Error!void {
    const alloc = st.alloc;
    const entry = task.entry;
    const parsed = try sub.parse(c, task.page);
    if (parsed.len == 0 or parsed[0] != .heading or parsed[0].heading.level != 1) {
        return c.refuse(1, "the first block is not a # heading, the task's question", .{});
    }
    var last: ?usize = null;
    for (parsed, 0..) |b, i| {
        if (b == .code and b.code.copy) last = i;
    }
    const k = last orelse return c.refuse(1, "the page includes no file: put <!-- include example.py --> before a fence", .{});

    const crumb_href = try std.fmt.allocPrint(alloc, "/tasks/#category={s}", .{try text.percentEncode(alloc, entry.category)});
    var crumb_html = Buf.init(alloc);
    try crumb_html.put("<nav class=\"crumbs\" aria-label=\"Breadcrumb\"><a href=\"/tasks/\">Tasks</a> &gt; <a href=\"");
    try crumb_html.escaped(crumb_href);
    try crumb_html.put("\">");
    try crumb_html.escaped(entry.category);
    try crumb_html.put("</a></nav>\n");
    const crumb_md = try std.fmt.allocPrint(alloc, "[Tasks](/tasks/) > [{s}]({s})\n\n", .{ entry.category, crumb_href });

    const example = task.example;
    const found = try cat.uses(alloc, example, st.names);
    var uses_html = Buf.init(alloc);
    var uses_md = Buf.init(alloc);
    try uses_html.put("<p class=\"uses\">Uses: ");
    try uses_md.put("Uses: ");
    for (found, 0..) |u, i| {
        if (i > 0) {
            try uses_html.put(", ");
            try uses_md.put(", ");
        }
        try uses_html.put("<a href=\"/reference/");
        try uses_html.escaped(u.url);
        try uses_html.put("\"><code>");
        try uses_html.escaped(u.name);
        try uses_html.put("</code></a>");
        try uses_md.print("[`{s}`](/reference/{s})", .{ u.name, u.url });
    }
    try uses_html.put("</p>\n");
    try uses_md.put("\n\n");
    const uses_block: []const Block = if (found.len > 0) try raw(alloc, uses_html.text(), uses_md.text()) else &.{};

    var first_h2: ?usize = null;
    var h2s: usize = 0;
    for (parsed, 0..) |b, i| {
        if (b == .heading and b.heading.level == 2) {
            h2s += 1;
            if (first_h2 == null) first_h2 = i;
        }
    }
    // The table of contents goes before the first `##`, when there are two.
    const toc_at = if (h2s >= 2) first_h2 else null;
    var toc_index: ?usize = null;
    var blocks: std.ArrayList(Block) = .empty;
    try blocks.appendSlice(alloc, try raw(alloc, crumb_html.text(), crumb_md));
    for (parsed, 0..) |b, i| {
        if (toc_at == i) {
            toc_index = blocks.items.len;
            try blocks.append(alloc, .{ .raw = .{ .html = "", .md = "" } });
        }
        try blocks.append(alloc, b);
        if (i == k) {
            try blocks.append(alloc, try paraOf(alloc, RUN_NOTE));
            try blocks.appendSlice(alloc, uses_block);
        }
    }
    if (toc_index) |at| {
        const ids = try render.headingIds(alloc, blocks.items);
        var toc = Buf.init(alloc);
        try toc.put("<nav class=\"toc\" aria-label=\"On this page\"><ol>\n");
        for (blocks.items, ids) |b, id| {
            if (b != .heading or b.heading.level != 2) continue;
            try toc.print("<li><a href=\"#{s}\">", .{id});
            try toc.escaped(try sub.plain(alloc, b.heading.inl));
            try toc.put("</a></li>\n");
        }
        try toc.put("</ol></nav>\n");
        blocks.items[at] = .{ .raw = .{ .html = toc.text(), .md = "" } };
    }
    const description = if (parsed.len > 1 and parsed[1] == .para) try sub.plain(alloc, parsed[1].para) else entry.question;
    try st.page(try std.fmt.allocPrint(alloc, "/tasks/{s}/", .{entry.slug}), try sub.plain(alloc, parsed[0].heading.inl), description, blocks.items);
}

// ---- the other files -------------------------------------------------------

fn otherFiles(st: *State) Allocator.Error!void {
    const alloc = st.alloc;
    for (st.in.reference) |f| try st.out(try std.fmt.allocPrint(alloc, "reference/{s}", .{f.path}), f.data);
    try st.out("site.js", st.in.script);
    try st.out("site.css", layout.CSS);
    try st.out("CNAME", try std.fmt.allocPrint(alloc, "{s}\n", .{st.in.cname}));
    try st.out("robots.txt", try std.fmt.allocPrint(alloc, "User-agent: *\nAllow: /\n\nSitemap: {s}/sitemap.xml\n", .{st.base}));

    const nf_body = "<h1>Page not found</h1>\n<p>No page is here. <a href=\"/\">Home</a>, <a href=\"/install/\">Install</a>, <a href=\"/tasks/\">Tasks</a>.</p>\n";
    try st.out("404.html", try layout.document(alloc, st.base, .{ .path = "/404.html", .title = "Page not found - komira", .description = "No page is here.", .body = nf_body, .twin = false }));

    var search = Buf.init(alloc);
    try search.put("{\"tasks\":[\n");
    var first = true;
    for (st.entries) |e| {
        if (!e.hasPage()) continue;
        if (!first) try search.put(",\n");
        first = false;
        try search.put("{\"question\":");
        try search.json(e.question);
        try search.put(",\"url\":");
        try search.json(try std.fmt.allocPrint(alloc, "/tasks/{s}/", .{e.slug}));
        try search.putByte('}');
    }
    try search.put("\n],\"reference\":[\n");
    const names = try alloc.dupe(cat.Name, st.names);
    std.mem.sort(cat.Name, names, {}, nameLess);
    for (names, 0..) |n, i| {
        if (i > 0) try search.put(",\n");
        try search.put("{\"name\":");
        try search.json(n.name);
        try search.put(",\"url\":");
        try search.json(try std.fmt.allocPrint(alloc, "/reference/{s}", .{n.url}));
        try search.putByte('}');
    }
    try search.put("\n]}\n");
    try st.out("search.json", search.text());

    var llms = Buf.init(alloc);
    try llms.print("# komira\n\n> {s} Install: `pip install komira` ({s}).\n\n## Tasks\n\n", .{ st.hero, PLATFORMS });
    for (st.entries) |e| {
        if (e.hasPage()) {
            try llms.print("- [{s}]({s}/tasks/{s}/index.md): {s}\n", .{ e.question, st.base, e.slug, @tagName(e.status) });
        } else try llms.print("- {s}: not yet, specified\n", .{e.question});
    }
    try llms.print("\n## Pages\n\n- [Install]({s}/install/index.md)\n- [Tasks]({s}/tasks/index.md)\n- [Reference]({s}/reference/)\n- [Releases]({s}/releases/index.md)\n", .{ st.base, st.base, st.base, st.base });
    try st.out("llms.txt", llms.text());

    var sm = Buf.init(alloc);
    try sm.put("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n");
    var urls: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ "/", "/install/", "/tasks/", "/reference/", "/releases/" }) |p| try urls.append(alloc, p);
    for (st.refs) |r| try urls.append(alloc, try std.fmt.allocPrint(alloc, "/tasks/{s}/", .{r.slug}));
    std.mem.sort([]const u8, urls.items, {}, lessText);
    for (urls.items) |u| {
        try sm.put("<url><loc>");
        try sm.escaped(st.base);
        try sm.escaped(u);
        try sm.put("</loc></url>\n");
    }
    try sm.put("</urlset>\n");
    try st.out("sitemap.xml", sm.text());
}

fn nameLess(_: void, a: cat.Name, b: cat.Name) bool {
    return std.mem.lessThan(u8, a.name, b.name);
}
