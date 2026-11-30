//! The frame every page shares: the head, the five navigation items (Install,
//! Examples, Performance, Reference, GitHub) and the search box, the footer
//! (with the release notes), and the stylesheet. Pure: no I/O.
//!
//! The hooks the browser script wires (site.js), none needed to read a page:
//!   - `[data-search]`, the search `<input>`, and `[data-search-results]`, the
//!     `<ul>` (hidden) it fills with links from /search.json;
//!   - `[data-copy]`, a button inside `div.code` before its `<pre>`: it copies
//!     that block's text;
//!   - on /examples/: `[data-filter]` (a text `<input>`), `[data-filters]` (the
//!     group of category buttons, each `[data-category]`, empty for all), and
//!     the entries `[data-examples] [data-example]`, each with
//!     `data-category`, `data-status` and `data-words` (the lower-case words
//!     of its code, space separated); the fragment
//!     `#category=<percent-encoded category>` picks a category;
//!   - on /: `[data-tabs]` holding `[data-tablist]` (hidden when the browser
//!     runs no script), its buttons `[data-tab="sql|pandas|polars"]`, and the
//!     panels `[data-panel="sql|pandas|polars"]` (all three shown without a
//!     script, in that order).

const std = @import("std");
const text = @import("text.zig");
const Allocator = std.mem.Allocator;
const Buf = text.Buf;

pub const CSS = @embedFile("site.css");

pub const REPO_URL = "https://github.com/komira-ai/komira";

const NAV = [_]struct { label: []const u8, href: []const u8 }{
    .{ .label = "Install", .href = "/install/" },
    .{ .label = "Examples", .href = "/examples/" },
    .{ .label = "Performance", .href = "/performance/" },
    .{ .label = "Reference", .href = "/reference/" },
    .{ .label = "GitHub", .href = REPO_URL },
};

pub const Page = struct {
    /// `/`, `/examples/read-csv-file/`: the directory of the page.
    path: []const u8,
    title: []const u8,
    description: []const u8,
    /// The page's body, written inside `<main>`.
    body: []const u8,
    /// The page has an `index.md` twin.
    twin: bool,
};

/// The page as an HTML document of the site at `base` (no trailing slash).
pub fn document(alloc: Allocator, base: []const u8, p: Page) Allocator.Error![]const u8 {
    var b = Buf.init(alloc);
    try b.put("<!doctype html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n");
    try b.put("<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n<title>");
    try b.escaped(p.title);
    try b.put("</title>\n<meta name=\"description\" content=\"");
    try b.escaped(p.description);
    try b.put("\">\n<link rel=\"canonical\" href=\"");
    try b.escaped(base);
    try b.escaped(p.path);
    try b.put("\">\n");
    if (p.twin) {
        try b.put("<link rel=\"alternate\" type=\"text/markdown\" href=\"");
        try b.escaped(p.path);
        try b.put("index.md\">\n");
    }
    try b.put("<link rel=\"stylesheet\" href=\"/site.css\">\n<noscript><style>[data-tablist]{display:none}</style></noscript>\n</head>\n<body>\n");
    try b.put("<a class=\"skip\" href=\"#main\">Skip to content</a>\n<header class=\"site-header\">\n");
    try b.put("<a class=\"brand\" href=\"/\">komira</a>\n<nav aria-label=\"Main\">");
    for (NAV) |n| {
        try b.print("<a href=\"{s}\"", .{n.href});
        if (n.href[0] == '/' and std.mem.startsWith(u8, p.path, n.href)) try b.put(" aria-current=\"page\"");
        try b.print(">{s}</a>", .{n.label});
    }
    try b.put("</nav>\n<div class=\"search\" role=\"search\">");
    try b.put("<input type=\"search\" data-search placeholder=\"Search\" aria-label=\"Search examples and reference\" autocomplete=\"off\">");
    try b.put("<ul class=\"results\" data-search-results hidden></ul></div>\n</header>\n<main id=\"main\">\n");
    try b.put(p.body);
    try b.put("</main>\n<footer class=\"site-footer\"><p>komira: SQL and DataFrames over your files. ");
    if (p.twin) {
        try b.put("<a href=\"");
        try b.escaped(p.path);
        try b.put("index.md\">This page as Markdown</a>. ");
    }
    try b.print("<a href=\"/releases/\">Release notes</a>. <a href=\"{s}\">Source on GitHub</a>.</p></footer>\n", .{REPO_URL});
    try b.put("<script src=\"/site.js\" defer></script>\n</body>\n</html>\n");
    return b.text();
}
