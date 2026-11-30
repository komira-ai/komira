//! Blocks (subset.zig) as HTML and as Markdown, and the check that the two
//! show the same code. Pure: no I/O.
//!
//! A page is written twice from one list of blocks: the HTML by `blocksHtml`
//! and its `index.md` twin by `blocksMd`. `checkTwin` then reads the two
//! outputs back, the twin's fences with //tools/build/markdown and the
//! HTML's `<pre><code>` elements, and refuses a page whose code blocks
//! differ, so a renderer that escapes, drops or alters code is caught by
//! reading what it wrote, not by trusting it.

const std = @import("std");
const md = @import("markdown");
const sub = @import("subset.zig");
const text = @import("text.zig");
const Allocator = std.mem.Allocator;
const Buf = text.Buf;

// ---- HTML ------------------------------------------------------------------

pub fn inlinesHtml(b: *Buf, ins: []const sub.Inline) Allocator.Error!void {
    for (ins) |n| switch (n) {
        .text => |t| try b.escaped(t),
        .code => |t| {
            try b.put("<code>");
            try b.escaped(t);
            try b.put("</code>");
        },
        .em => |k| {
            try b.put("<em>");
            try inlinesHtml(b, k);
            try b.put("</em>");
        },
        .strong => |k| {
            try b.put("<strong>");
            try inlinesHtml(b, k);
            try b.put("</strong>");
        },
        .link => |l| {
            try b.put("<a href=\"");
            try b.escaped(l.href);
            try b.put("\">");
            try inlinesHtml(b, l.children);
            try b.put("</a>");
        },
    };
}

/// The anchor of each top-level `##` and `###` heading of `blocks` (empty
/// for every other block): its text as a slug, made unique by a number.
pub fn headingIds(alloc: Allocator, blocks: []const sub.Block) Allocator.Error![]const []const u8 {
    const ids = try alloc.alloc([]const u8, blocks.len);
    for (blocks, 0..) |b, i| {
        ids[i] = "";
        const head = switch (b) {
            .heading => |hd| hd,
            else => continue,
        };
        if (head.level != 2 and head.level != 3) continue;
        const slug = try text.slugify(alloc, try sub.plain(alloc, head.inl));
        const base = if (slug.len == 0) "section" else slug;
        var id = base;
        var n: usize = 1;
        while (taken(ids[0..i], id)) {
            n += 1;
            id = try std.fmt.allocPrint(alloc, "{s}-{d}", .{ base, n });
        }
        ids[i] = id;
    }
    return ids;
}

fn taken(ids: []const []const u8, id: []const u8) bool {
    for (ids) |x| {
        if (std.mem.eql(u8, x, id)) return true;
    }
    return false;
}

/// `ids` is `headingIds` of `blocks`, or empty for no anchors.
pub fn blocksHtml(b: *Buf, blocks: []const sub.Block, ids: []const []const u8) Allocator.Error!void {
    for (blocks, 0..) |blk, i| try blockHtml(b, blk, if (i < ids.len) ids[i] else "");
}

fn blockHtml(b: *Buf, blk: sub.Block, id: []const u8) Allocator.Error!void {
    switch (blk) {
        .heading => |h| {
            try b.print("<h{d}", .{h.level});
            if (id.len > 0) {
                try b.print(" id=\"{s}\"", .{id});
            }
            try b.putByte('>');
            try inlinesHtml(b, h.inl);
            try b.print("</h{d}>\n", .{h.level});
        },
        .para => |p| {
            try b.put("<p>");
            try inlinesHtml(b, p);
            try b.put("</p>\n");
        },
        .list => |l| {
            if (l.ordered) {
                try b.put("<ol");
                if (l.start != 1) try b.print(" start=\"{d}\"", .{l.start});
                try b.put(">\n");
            } else try b.put("<ul>\n");
            for (l.items) |item| {
                try b.put("<li>");
                // A leading paragraph is written bare, as a tight list's is.
                const lead = item.len > 0 and item[0] == .para;
                if (lead) try inlinesHtml(b, item[0].para);
                const rest = if (lead) item[1..] else item;
                if (!lead or rest.len > 0) try b.putByte('\n');
                try blocksHtml(b, rest, &.{});
                try b.put("</li>\n");
            }
            try b.put(if (l.ordered) "</ol>\n" else "</ul>\n");
        },
        .table => |t| {
            try b.put("<div class=\"table\"><table>\n<thead><tr>");
            for (t.head) |c| {
                try b.put("<th>");
                try inlinesHtml(b, c);
                try b.put("</th>");
            }
            try b.put("</tr></thead>\n<tbody>\n");
            for (t.rows) |row| {
                try b.put("<tr>");
                for (row) |c| {
                    try b.put("<td>");
                    try inlinesHtml(b, c);
                    try b.put("</td>");
                }
                try b.put("</tr>\n");
            }
            try b.put("</tbody>\n</table></div>\n");
        },
        .code => |c| {
            try b.put("<div class=\"code\">");
            if (c.copy) try b.put("<button type=\"button\" data-copy>Copy</button>");
            try b.put("<pre><code");
            if (c.lang.len > 0) {
                try b.put(" class=\"language-");
                try b.escaped(c.lang);
                try b.put("\"");
            }
            try b.putByte('>');
            try b.escaped(c.body);
            try b.put("</code></pre></div>\n");
        },
        .raw => |r| try b.put(r.html),
    }
}

// ---- Markdown --------------------------------------------------------------

pub fn inlinesMd(b: *Buf, ins: []const sub.Inline) Allocator.Error!void {
    for (ins) |n| switch (n) {
        .text => |t| try b.put(t),
        .code => |t| {
            const n_ticks = longestRun(t, '`') + 1;
            const pad = std.mem.startsWith(u8, t, "`") or std.mem.endsWith(u8, t, "`");
            try repeat(b, '`', n_ticks);
            if (pad) try b.putByte(' ');
            try b.put(t);
            if (pad) try b.putByte(' ');
            try repeat(b, '`', n_ticks);
        },
        .em => |k| {
            try b.putByte('*');
            try inlinesMd(b, k);
            try b.putByte('*');
        },
        .strong => |k| {
            try b.put("**");
            try inlinesMd(b, k);
            try b.put("**");
        },
        .link => |l| {
            try b.putByte('[');
            try inlinesMd(b, l.children);
            try b.print("]({s})", .{l.href});
        },
    };
}

fn repeat(b: *Buf, c: u8, n: usize) Allocator.Error!void {
    for (0..n) |_| try b.putByte(c);
}

fn longestRun(s: []const u8, c: u8) usize {
    var best: usize = 0;
    var run: usize = 0;
    for (s) |x| {
        run = if (x == c) run + 1 else 0;
        best = @max(best, run);
    }
    return best;
}

pub fn blocksMd(b: *Buf, blocks: []const sub.Block) Allocator.Error!void {
    for (blocks) |blk| try blockMd(b, blk);
}

fn blockMd(b: *Buf, blk: sub.Block) Allocator.Error!void {
    switch (blk) {
        .heading => |h| {
            try repeat(b, '#', h.level);
            try b.putByte(' ');
            try inlinesMd(b, h.inl);
            try b.put("\n\n");
        },
        .para => |p| {
            try inlinesMd(b, p);
            try b.put("\n\n");
        },
        .list => |l| {
            for (l.items, 0..) |item, k| {
                const marker = if (l.ordered) try std.fmt.allocPrint(b.alloc, "{d}. ", .{l.start + k}) else "- ";
                var inner = Buf.init(b.alloc);
                try blocksMd(&inner, item);
                const body = std.mem.trimRight(u8, inner.text(), "\n");
                const code_first = item.len > 0 and item[0] == .code;
                try b.put(if (code_first) std.mem.trimRight(u8, marker, " ") else marker);
                if (code_first) try b.putByte('\n');
                var rows = std.mem.splitScalar(u8, body, '\n');
                var n: usize = 0;
                while (rows.next()) |row| : (n += 1) {
                    if (n > 0) try b.putByte('\n');
                    if (row.len > 0 and (n > 0 or code_first)) try repeat(b, ' ', marker.len);
                    try b.put(row);
                }
                try b.putByte('\n');
            }
            try b.putByte('\n');
        },
        .table => |t| {
            try rowMd(b, t.head);
            try b.putByte('|');
            for (t.head) |_| try b.put(" --- |");
            try b.putByte('\n');
            for (t.rows) |row| try rowMd(b, row);
            try b.putByte('\n');
        },
        .code => |c| {
            const n = @max(3, longestRun(c.body, '`') + 1);
            try repeat(b, '`', n);
            try b.put(c.lang);
            try b.putByte('\n');
            try b.put(c.body);
            try repeat(b, '`', n);
            try b.put("\n\n");
        },
        .raw => |r| try b.put(r.md),
    }
}

fn rowMd(b: *Buf, row: []const []const sub.Inline) Allocator.Error!void {
    try b.putByte('|');
    for (row) |cell| {
        var inner = Buf.init(b.alloc);
        try inlinesMd(&inner, cell);
        try b.putByte(' ');
        try b.put(try std.mem.replaceOwned(u8, b.alloc, inner.text(), "|", "\\|"));
        try b.put(" |");
    }
    try b.putByte('\n');
}

// ---- the twin check --------------------------------------------------------

fn mdCodeBlocks(alloc: Allocator, twin: []const u8) Allocator.Error![]const []const u8 {
    const lines = try md.splitLines(alloc, twin);
    var out: std.ArrayList([]const u8) = .empty;
    for (try md.fences(alloc, lines)) |f| {
        var body = Buf.init(alloc);
        for (lines[f.open_line + 1 .. f.close_line orelse lines.len]) |l| {
            try body.put(l[@min(f.indent, l.len)..]);
            try body.putByte('\n');
        }
        try out.append(alloc, body.text());
    }
    return out.items;
}

fn htmlCodeBlocks(alloc: Allocator, html: []const u8) Allocator.Error![]const []const u8 {
    const open = "<pre><code";
    var out: std.ArrayList([]const u8) = .empty;
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, html, pos, open)) |at| {
        const gt = std.mem.indexOfPos(u8, html, at + open.len, ">") orelse break;
        const end = std.mem.indexOfPos(u8, html, gt, "</code></pre>") orelse break;
        // The preview's cut marker is markup inside the code element; the
        // twin shows it as its last line.
        const inner = try std.mem.replaceOwned(u8, alloc, html[gt + 1 .. end], "<span class=\"cut\">", "");
        try out.append(alloc, try text.unescapeHtml(alloc, try std.mem.replaceOwned(u8, alloc, inner, "</span>", "")));
        pos = end;
    }
    return out.items;
}

/// null when the page's `index.md` (`twin`) and `index.html` (`html`) show
/// the same code blocks, in the same order; otherwise the refusal naming
/// `page`.
pub fn checkTwin(alloc: Allocator, page: []const u8, twin: []const u8, html: []const u8) Allocator.Error!?[]const u8 {
    const a = try mdCodeBlocks(alloc, twin);
    const h = try htmlCodeBlocks(alloc, html);
    if (a.len != h.len) return try std.fmt.allocPrint(alloc, "{s}: index.md has {d} code blocks and index.html has {d}", .{ page, a.len, h.len });
    for (a, h, 1..) |x, y, n| {
        if (!std.mem.eql(u8, x, y)) return try std.fmt.allocPrint(alloc, "{s}: code block {d} differs between index.md and index.html", .{ page, n });
    }
    return null;
}
