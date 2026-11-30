//! A page generated from its source (docs/design/documentation_tests.md,
//! "Source and output"): a source-first README is two files, `README.source.md`,
//! the source an author edits (prose and include markers, never code), and
//! `README.md`, which this module writes from it and which is checked in
//! because GitHub and the package registries render the file as stored.
//! Source and output never share a file, so no hand edit of the output can
//! disagree with what generation writes: the freshness check compares the two
//! byte for byte. Pure: no I/O.
//!
//! Generation writes, in this order:
//!
//!   - one line, `<!-- GENERATED FILE - DO NOT EDIT. Source File: <source>.
//!     To change it, edit <source>, then run: <command> -->` (`header`; the
//!     header MarkdownSnippets writes, in one line), whose first word
//!     `GENERATED` is a marker word (include.zig, MARKER_WORDS), so a renderer
//!     that draws HTML comments as text drops it;
//!   - the source, byte for byte, with the fence of each include written on
//!     the lines after its marker: the include's fence word, the file less one
//!     final line feed, and a fence of backticks longer than any run in the
//!     file that would close it.
//!
//! The source is held to every rule of its kind (include.zig, `check`), each
//! refusal naming the source's line, and to two of its own: no fence stands
//! directly under an include (generation writes it, so a fence there is code
//! in the source), and the source holds no `GENERATED` line.

const std = @import("std");
const md = @import("markdown");
const markers = @import("markers.zig");
const include = @import("include.zig");
const Allocator = std.mem.Allocator;

/// The first word of the line that opens a generated page, a marker word.
pub const GENERATED = "GENERATED";

/// How the line that opens a generated page starts, after `<!-- `.
pub const HEADER_LEAD = GENERATED ++ " FILE - DO NOT EDIT.";

/// The line that opens a page generated from the source named `source`
/// (`README.source.md`) by `command`.
pub fn header(alloc: Allocator, source: []const u8, command: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(alloc, "{s}{s} Source File: {s}. To change it, edit {s}, then run: {s}{s}", .{ markers.MARKERS.open, HEADER_LEAD, source, source, command, markers.MARKERS.close });
}

/// A source and what generation makes of it.
pub const Source = struct {
    /// The source's bytes.
    text: []const u8,
    /// The source as a refusal names it (`src/anomaly/README.source.md`).
    display: []const u8,
    /// The generated page as a refusal names it (`src/anomaly/README.md`).
    page: []const u8,
    /// What the header names as the command that writes the page.
    command: []const u8,
};

pub const Generated = struct {
    /// The page as generation writes it, its header line first.
    text: []const u8,
    /// False when an include cannot be written (a refusal says why); `text`
    /// is then not a page to write.
    writable: bool,
    /// Every refusal of the source, one line each, in source line order.
    refusals: []const []const u8,
    /// How many listed files an include shows.
    shown: usize,
};

fn fenceAt(fences: []const md.Fence, line: usize) bool {
    for (fences) |f| {
        if (f.open_line == line) return true;
    }
    return false;
}

fn findListed(listed: []const include.Listed, path: []const u8) ?usize {
    for (listed, 0..) |l, k| {
        if (std.mem.eql(u8, l.path, path)) return k;
    }
    return null;
}

/// The page of kind `kind` that generation writes from `src`, whose files are
/// `listed`, with every refusal of the source.
pub fn generate(alloc: Allocator, kind: *const include.Kind, src: Source, listed: []const include.Listed) Allocator.Error!Generated {
    const text = src.text;
    const lines = try md.splitLines(alloc, text);
    const sp = try include.spans(alloc, text);
    const fences = try md.fences(alloc, lines);
    const mask = try md.codeMask(alloc, lines);
    var pre = std.ArrayList(include.Refusal).empty;
    const page_name = std.fs.path.basename(src.page);
    const source_name = std.fs.path.basename(src.display);

    // The include lines of the source, and its own two rules.
    const is_include = try alloc.alloc(bool, lines.len);
    @memset(is_include, false);
    for (try md.htmlComments(alloc, lines, mask)) |cm| {
        const i = cm.open_line;
        if (markers.marker(lines[i], markers.MARKERS.include)) |path| {
            is_include[i] = true;
            if (fenceAt(fences, i + 1)) {
                try pre.append(alloc, .{ .line = i + 1, .text = try std.fmt.allocPrint(alloc, "{s}:{d}: include {s}: a fence stands under it; generation writes the fence into {s}, and {s} holds no code, so remove this one", .{ src.display, i + 1, path, page_name, source_name }) });
            }
            continue;
        }
        if (std.mem.startsWith(u8, lines[i], markers.MARKERS.open ++ GENERATED)) {
            try pre.append(alloc, .{ .line = i + 1, .text = try std.fmt.allocPrint(alloc, "{s}:{d}: a `<!-- {s}` line opens {s}, which generation writes; {s} does not hold one", .{ src.display, i + 1, GENERATED, page_name, source_name }) });
        }
    }

    // The source with each include's fence written after it, and the source
    // line (from 1) of each of its lines.
    var out = std.ArrayList(u8).empty;
    var map = std.ArrayList(usize).empty;
    var writable = true;
    for (sp, 0..) |s, i| {
        try out.appendSlice(alloc, text[s.start..s.next]);
        try map.append(alloc, i + 1);
        if (!is_include[i]) continue;
        if (s.next == s.end) try out.append(alloc, '\n');
        const path = markers.marker(lines[i], markers.MARKERS.include).?;
        const ext = include.extOf(kind, path);
        const k = findListed(listed, path);
        var shows: ?[]const u8 = null;
        if (ext != null) {
            if (k) |at| {
                const name = try include.fileDisplay(alloc, src.display, path);
                if (try include.fileRefusal(alloc, name, listed[at].data) == null) shows = listed[at].data;
            }
        }
        const word = if (ext) |e| e.word else "";
        if (shows) |data| {
            const body = try include.bodyOf(alloc, data);
            const fence = try repeat(alloc, '`', include.fenceLength(body, '`', 3));
            try out.writer(alloc).print("{s}{s}\n", .{ fence, word });
            try map.append(alloc, i + 1);
            for (body) |l| {
                try out.writer(alloc).print("{s}\n", .{l});
                try map.append(alloc, i + 1);
            }
            try out.writer(alloc).print("{s}\n", .{fence});
            try map.append(alloc, i + 1);
        } else {
            // An empty fence, so the include's own refusal is the one `check`
            // gives (its path, its listing or its file), naming this line.
            writable = false;
            try out.writer(alloc).print("```{s}\n```\n", .{word});
            try map.append(alloc, i + 1);
            try map.append(alloc, i + 1);
        }
    }
    const body = out.items;
    const checked = try include.checkMapped(alloc, kind, body, src.display, listed, map.items, pre.items);
    const head = try header(alloc, source_name, src.command);
    return .{
        .text = try std.mem.concat(alloc, u8, &.{ head, "\n", body }),
        // Every include was written with its file, so `check` fills them all.
        .writable = writable,
        .refusals = checked.refusals,
        .shown = checked.shown,
    };
}

fn repeat(alloc: Allocator, c: u8, n: usize) Allocator.Error![]const u8 {
    const buf = try alloc.alloc(u8, n);
    @memset(buf, c);
    return buf;
}

/// Why the page `page` (its bytes, named `src.page`) is not the page
/// `generated` that generation writes from `src`, or null when it is, byte
/// for byte: the first line that differs, the source to edit and the command
/// that writes the page.
pub fn stale(alloc: Allocator, src: Source, page: []const u8, generated: []const u8) Allocator.Error!?[]const u8 {
    if (std.mem.eql(u8, page, generated)) return null;
    const have = try md.splitLines(alloc, page);
    const want = try md.splitLines(alloc, generated);
    var n = include.firstDifference(have, want);
    // Equal lines and other bytes: a line ending, so the last line (there is
    // one: equal texts of no line are both empty, and returned above).
    if (n == have.len and n == want.len) n -= 1;
    return try std.fmt.allocPrint(alloc, "{s}:{d}: {s} is generated from {s}, and this line is not what generation writes; edit {s}, not {s}, then run {s}", .{
        src.page,
        n + 1,
        std.fs.path.basename(src.page),
        src.display,
        std.fs.path.basename(src.display),
        std.fs.path.basename(src.page),
        src.command,
    });
}

/// `page` without its first line when that line is a generated page's header
/// (`<!-- GENERATED FILE - DO NOT EDIT. ...`), and how many lines that took
/// off (0 or 1).
pub fn withoutHeader(page: []const u8) struct { body: []const u8, lines: usize } {
    if (!std.mem.startsWith(u8, page, markers.MARKERS.open ++ HEADER_LEAD)) return .{ .body = page, .lines = 0 };
    const nl = std.mem.indexOfScalar(u8, page, '\n') orelse return .{ .body = "", .lines = 1 };
    return .{ .body = page[nl + 1 ..], .lines = 1 };
}
