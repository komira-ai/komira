//! The examples page (`/examples/`): every entry of the catalogue in rank
//! order, a works or partial entry with a preview of its example and of what
//! it prints, a gap tagged not yet and specified. Also the words of an
//! example's code, which the page's filter and search.json match. Pure: no
//! I/O.
//!
//! A preview is the first PREVIEW_CODE lines of `example.py` and the first
//! PREVIEW_OUTPUT of `expected_output.txt`, cut at a line boundary; a cut
//! preview ends with a line `…`, which the HTML marks `<span class="cut">`.
//! A preview has no copy button, since a cut block is not a whole file.

const std = @import("std");
const sub = @import("subset.zig");
const cat = @import("catalogue.zig");
const render = @import("render.zig");
const text = @import("text.zig");
const Allocator = std.mem.Allocator;
const Block = sub.Block;
const Buf = text.Buf;

pub const PREVIEW_CODE = 12;
pub const PREVIEW_OUTPUT = 6;
pub const CUT = "…";

pub const INTRO = "The data-analysis examples people ask for most often, in rank order. Each preview shows the first lines of an example and of what it prints; open the example for the whole program. Every example here ran on Linux x86_64 and macOS arm64 in the build of this site. An example tagged not yet is specified and not built.";

/// The code and the output of the example of a catalogue entry.
pub const Source = struct { slug: []const u8, example: []const u8, output: []const u8 };

pub const Preview = struct {
    /// The lines kept, each ended by a line feed.
    body: []const u8,
    cut: bool,
};

/// The first `max` lines of `data`; `cut` when more lines follow.
pub fn preview(data: []const u8, max: usize) Preview {
    var end: usize = 0;
    var n: usize = 0;
    var cut = false;
    while (end < data.len) {
        const nl = std.mem.indexOfScalarPos(u8, data, end, '\n') orelse data.len - 1;
        if (n == max) {
            cut = true;
            break;
        }
        end = nl + 1;
        n += 1;
    }
    return .{ .body = data[0..end], .cut = cut };
}

fn isWordByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn lessText(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// The words of `data` (runs of letters, digits and `_`, lower case, at least
/// two bytes), each once, sorted, separated by a space.
pub fn words(alloc: Allocator, data: []const u8) Allocator.Error![]const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < data.len) {
        if (!isWordByte(data[i])) {
            i += 1;
            continue;
        }
        var j = i;
        while (j < data.len and isWordByte(data[j])) j += 1;
        if (j - i >= 2) {
            const w = try alloc.dupe(u8, data[i..j]);
            for (w) |*c| c.* = std.ascii.toLower(c.*);
            var known = false;
            for (list.items) |x| {
                if (std.mem.eql(u8, x, w)) known = true;
            }
            if (!known) try list.append(alloc, w);
        }
        i = j;
    }
    std.mem.sort([]const u8, list.items, {}, lessText);
    return std.mem.join(alloc, " ", list.items);
}

fn previewHtml(b: *Buf, lang: []const u8, p: Preview) Allocator.Error!void {
    try b.put("<div class=\"code preview\"><pre><code class=\"language-");
    try b.escaped(lang);
    try b.put("\">");
    try b.escaped(p.body);
    if (p.cut) try b.put("<span class=\"cut\">" ++ CUT ++ "</span>\n");
    try b.put("</code></pre></div>\n");
}

/// The preview as a fenced block of the Markdown twin.
fn previewMd(alloc: Allocator, b: *Buf, lang: []const u8, p: Preview) Allocator.Error!void {
    const body = if (p.cut) try std.fmt.allocPrint(alloc, "{s}" ++ CUT ++ "\n", .{p.body}) else p.body;
    try render.blocksMd(b, &.{.{ .code = .{ .lang = lang, .body = body, .copy = false } }});
}

fn mdCell(alloc: Allocator, s: []const u8) Allocator.Error![]const u8 {
    return std.mem.replaceOwned(u8, alloc, s, "|", "\\|");
}

fn sourceOf(sources: []const Source, slug: []const u8) ?Source {
    for (sources) |s| {
        if (std.mem.eql(u8, s.slug, slug)) return s;
    }
    return null;
}

/// The categories of `entries`, once each, sorted.
pub fn categories(alloc: Allocator, entries: []const cat.Entry) Allocator.Error![]const []const u8 {
    var cats: std.ArrayList([]const u8) = .empty;
    for (entries) |e| {
        var known = false;
        for (cats.items) |x| {
            if (std.mem.eql(u8, x, e.category)) known = true;
        }
        if (!known) try cats.append(alloc, e.category);
    }
    std.mem.sort([]const u8, cats.items, {}, lessText);
    return cats.items;
}

/// The page's blocks: the heading, the intro, the filter and the entries.
pub fn pageBlocks(alloc: Allocator, entries: []const cat.Entry, sources: []const Source) Allocator.Error![]const Block {
    var h = Buf.init(alloc);
    var m = Buf.init(alloc);
    try h.put("<div class=\"filters\" data-filters>\n<input type=\"search\" data-filter placeholder=\"Search examples\" aria-label=\"Search examples\">\n");
    try h.put("<div class=\"chips\" role=\"group\" aria-label=\"Category\">\n<button type=\"button\" class=\"chip\" data-category=\"\" aria-pressed=\"true\">All</button>\n");
    for (try categories(alloc, entries)) |x| {
        try h.put("<button type=\"button\" class=\"chip\" data-category=\"");
        try h.escaped(x);
        try h.put("\" aria-pressed=\"false\">");
        try h.escaped(x);
        try h.put("</button>\n");
    }
    try h.put("</div>\n</div>\n<div class=\"examples\" data-examples>\n");
    for (entries) |e| {
        const source = if (e.hasPage()) sourceOf(sources, e.slug) else null;
        const link = try std.fmt.allocPrint(alloc, "/examples/{s}/", .{e.slug});
        try h.put("<article class=\"example\" data-example data-category=\"");
        try h.escaped(e.category);
        try h.print("\" data-status=\"{s}\"", .{@tagName(e.status)});
        if (source) |s| {
            try h.put(" data-words=\"");
            try h.escaped(try words(alloc, s.example));
            try h.put("\"");
        }
        try h.print(">\n<h2><span class=\"rank\">{d}</span> ", .{e.rank});
        try m.print("## {d}. ", .{e.rank});
        if (e.hasPage()) {
            try h.print("<a href=\"{s}\">", .{link});
            try h.escaped(e.question);
            try h.put("</a>");
            try m.print("[{s}]({s})", .{ try mdCell(alloc, e.question), link });
        } else {
            try h.escaped(e.question);
            try m.put(try mdCell(alloc, e.question));
        }
        try h.put("</h2>\n<p class=\"meta\"><span class=\"tag\">");
        try h.escaped(e.category);
        try h.put("</span> ");
        try m.print("\n\n{s}, ", .{try mdCell(alloc, e.category)});
        if (e.hasPage()) {
            try h.print("<span class=\"tag\">{s}</span>", .{@tagName(e.status)});
            try m.put(@tagName(e.status));
        } else {
            try h.put("<span class=\"tag\">not yet</span> <span class=\"tag\">specified</span>");
            try m.put("not yet, specified");
        }
        for (e.issues) |issue| {
            try h.print(" <a href=\"{s}\">{s}</a>", .{ issue.url, issue.label });
            try m.print(" [{s}]({s})", .{ issue.label, issue.url });
        }
        try h.put("</p>\n");
        try m.put("\n\n");
        if (source) |s| {
            try previewHtml(&h, "python", preview(s.example, PREVIEW_CODE));
            try previewMd(alloc, &m, "python", preview(s.example, PREVIEW_CODE));
            try previewHtml(&h, "text", preview(s.output, PREVIEW_OUTPUT));
            try previewMd(alloc, &m, "text", preview(s.output, PREVIEW_OUTPUT));
            try h.print("<p><a href=\"{s}\">Open the example</a></p>\n", .{link});
        }
        try h.put("</article>\n");
    }
    try h.put("</div>\n");

    const out = try alloc.alloc(Block, 4);
    const title = try alloc.alloc(sub.Inline, 1);
    title[0] = .{ .text = "Examples" };
    out[0] = .{ .heading = .{ .level = 1, .inl = title } };
    const intro = try alloc.alloc(sub.Inline, 1);
    intro[0] = .{ .text = INTRO };
    out[1] = .{ .para = intro };
    out[2] = .{ .raw = .{ .html = h.text(), .md = "" } };
    out[3] = .{ .raw = .{ .html = "", .md = m.text() } };
    return out;
}
