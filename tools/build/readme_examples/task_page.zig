//! The rules of a task page (`page.md` of a task directory; tasks.zig
//! checks the directory and the catalogue, docs/tasks/README.md says how a
//! page is written). A page is plain Markdown that links its files
//! (docs/tasks/README.md, "A page that links its files"); the files are run
//! by the tree's tests, and the page holds no copy of them:
//!
//!   - The first line is `# ` and the task's question.
//!   - Every file every page of the tree shows is the target of an inline
//!     link outside code and code spans: the profile's example and
//!     `expected_output.txt` by their names (`[example.py](example.py)`), and
//!     each shared file of the profile by its link from a page
//!     (profiles.zig, `Shared.link`: `[run_sql.py](../run_sql.py)`).
//!   - A fence whose first word is the code word of any profile (`sql`,
//!     `python`, `typescript`, `mojo`; profiles.zig) runs nowhere, so it says
//!     why with `ignore (<reason>)` after its word, the word docblocks reads.
//!     A page of one form cannot show another form's program unmarked.
//!   - A fence whose first word is a near miss of a profile's word (`SQL`,
//!     `py`, `ts`, `Mojo`) is refused, naming the word to write.
//!   - A ```text fence directly after a code fence (any fence whose word is
//!     neither `text` nor empty), with only blank lines between, is output
//!     no run printed: the page links `expected_output.txt` instead.
//!   - For a profile with steps, the page holds them (profiles.zig) word for
//!     word as whole consecutive lines, once.
//!
//! Each refusal names `<page>:<line>`, or `<page>` alone for one that has
//! no line. Pure: no I/O.

const std = @import("std");
const md = @import("markdown");
const profiles = @import("profiles.zig");
const Allocator = std.mem.Allocator;

/// A file of a task directory: its name and its bytes, null for a
/// subdirectory.
pub const File = struct {
    name: []const u8,
    data: ?[]const u8,
};

const Refusal = struct { line: usize, text: []const u8 };

const NO_LINE = std.math.maxInt(usize);

fn byLine(_: void, a: Refusal, b: Refusal) bool {
    return a.line < b.line;
}

/// Appends to `refusals` each refusal of the page text `page`, named
/// `page_name`, of a tree of the profile `profile`, for the task whose
/// question is `question`. `files` are the files of the task directory and
/// the profile's shared files; a required one that is not among them is the
/// directory's refusal (tasks.zig), not the page's.
pub fn check(alloc: Allocator, profile: *const profiles.Profile, refusals: *std.ArrayList([]const u8), page_name: []const u8, question: []const u8, page: []const u8, files: []const File) Allocator.Error!void {
    const lines = try md.splitLines(alloc, page);
    var found = std.ArrayList(Refusal).empty;
    const title = try std.mem.concat(alloc, u8, &.{ "# ", question });
    if (lines.len == 0 or !std.mem.eql(u8, lines[0], title)) {
        try found.append(alloc, .{ .line = 1, .text = try std.fmt.allocPrint(alloc, "{s}:1: the first line is not \"{s}\"", .{ page_name, title }) });
    }
    try fenceRefusals(alloc, &found, page_name, lines);
    const targets = try linkTargets(alloc, lines);
    for (files) |f| {
        if (f.data == null) continue;
        const target = linkOf(profile, f.name) orelse continue;
        if (contains(targets, target)) continue;
        try found.append(alloc, .{ .line = NO_LINE, .text = try std.fmt.allocPrint(alloc, "{s}: {s} is a file every task page shows and no link [{s}]({s}) names it", .{ page_name, f.name, f.name, target }) });
    }
    if (profile.steps) |steps| {
        switch (try stepsHeld(alloc, lines, steps)) {
            0 => try found.append(alloc, .{ .line = NO_LINE, .text = try std.fmt.allocPrint(alloc, "{s}: the page does not hold the steps every {s} page shows, word for word (profiles.zig)", .{ page_name, profile.name }) }),
            1 => {},
            else => try found.append(alloc, .{ .line = NO_LINE, .text = try std.fmt.allocPrint(alloc, "{s}: the page holds the steps every {s} page shows more than once", .{ page_name, profile.name }) }),
        }
    }
    // Page order; stable, so refusals of one line keep their order.
    std.sort.insertion(Refusal, found.items, {}, byLine);
    for (found.items) |r| try refusals.append(alloc, r.text);
}

/// The link target that names the file `name` from a page of `profile`
/// when every page of the tree must link it: the example and the expected
/// output by their names, a shared file by its `link`; null for any other
/// file of the directory (a probe, the page itself).
pub fn linkOf(profile: *const profiles.Profile, name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, profile.example) or std.mem.eql(u8, name, profiles.EXPECTED)) return name;
    for (profile.shared) |sh| {
        if (std.mem.eql(u8, sh.name, name)) return sh.link;
    }
    return null;
}

/// The refusals of the fences of `lines`: a code word without
/// `ignore (<reason>)`, a near miss of a code word, and a ```text fence
/// right after code.
fn fenceRefusals(alloc: Allocator, found: *std.ArrayList(Refusal), page_name: []const u8, lines: []const []const u8) Allocator.Error!void {
    const fences = try md.fences(alloc, lines);
    for (fences) |f| {
        const at = f.open_line + 1;
        const word = firstWord(f.info);
        if (isCodeWord(word)) {
            if (!ignored(f.info)) try found.append(alloc, .{ .line = at, .text = try std.fmt.allocPrint(alloc, "{s}:{d}: a ```{s} fence on a task page: no run backs it, so link the file that is run, or write `ignore (<reason>)` after its word", .{ page_name, at, f.info }) });
            continue;
        }
        if (nearMissOf(word)) |use| {
            try found.append(alloc, .{ .line = at, .text = try std.fmt.allocPrint(alloc, "{s}:{d}: a ```{s} fence: write ```{s}", .{ page_name, at, word, use }) });
            continue;
        }
        if (std.mem.eql(u8, word, "text") and followsCode(lines, fences, f.open_line)) {
            try found.append(alloc, .{ .line = at, .text = try std.fmt.allocPrint(alloc, "{s}:{d}: a ```text fence right after code shows output no run printed: link the file the run compares instead, as [{s}]({s})", .{ page_name, at, profiles.EXPECTED, profiles.EXPECTED }) });
        }
    }
}

/// The info string up to its first space or tab.
fn firstWord(info: []const u8) []const u8 {
    var k: usize = 0;
    while (k < info.len and info[k] != ' ' and info[k] != '\t') k += 1;
    return info[0..k];
}

fn isBlank(s: []const u8) bool {
    return md.indentOf(s) == s.len;
}

/// Whether `word` is the code word of a profile.
fn isCodeWord(word: []const u8) bool {
    for (profiles.PROFILES) |p| {
        if (std.mem.eql(u8, p.word, word)) return true;
    }
    return false;
}

/// The code word to write instead of `word`, when it is a profile's near miss.
fn nearMissOf(word: []const u8) ?[]const u8 {
    for (profiles.PROFILES) |p| {
        if (std.mem.eql(u8, p.near_miss, word)) return p.word;
    }
    return null;
}

/// Whether a fence's info string says `ignore (<reason>)` after its word,
/// as docblocks reads it (its own grammar holds the reason's length).
fn ignored(info: []const u8) bool {
    const at = std.mem.indexOf(u8, info, " ignore (") orelse return false;
    return std.mem.indexOfScalarPos(u8, info, at, ')') != null;
}

/// Whether the last non-blank line before `line` (an index) closes a code
/// fence: one whose word is neither `text` nor empty.
fn followsCode(lines: []const []const u8, fences: []const md.Fence, line: usize) bool {
    var i = line;
    while (i > 0) {
        i -= 1;
        if (isBlank(lines[i])) continue;
        for (fences) |g| {
            const cl = g.close_line orelse continue;
            if (cl != i) continue;
            const word = firstWord(g.info);
            return word.len > 0 and !std.mem.eql(u8, word, "text");
        }
        return false;
    }
    return false;
}

/// The target of every inline link outside code and code spans of `lines`.
fn linkTargets(alloc: Allocator, lines: []const []const u8) Allocator.Error![]const []const u8 {
    const mask = try md.codeMask(alloc, lines);
    var out = std.ArrayList([]const u8).empty;
    for (lines, mask) |l, code| {
        if (code) continue;
        try out.appendSlice(alloc, try md.inlineTargets(alloc, try md.maskCodeSpans(alloc, l)));
    }
    return out.toOwnedSlice(alloc);
}

fn contains(items: []const []const u8, want: []const u8) bool {
    for (items) |x| {
        if (std.mem.eql(u8, x, want)) return true;
    }
    return false;
}

/// How many times the lines of `steps` (whole lines, each ended by a line
/// feed) stand in `lines` as consecutive whole lines.
fn stepsHeld(alloc: Allocator, lines: []const []const u8, steps: []const u8) Allocator.Error!usize {
    const body = if (steps.len > 0 and steps[steps.len - 1] == '\n') steps[0 .. steps.len - 1] else steps;
    var want = std.ArrayList([]const u8).empty;
    var it = std.mem.splitScalar(u8, body, '\n');
    while (it.next()) |l| try want.append(alloc, l);
    var n: usize = 0;
    if (lines.len < want.items.len) return 0;
    for (0..lines.len - want.items.len + 1) |at| {
        for (want.items, 0..) |w, k| {
            if (!std.mem.eql(u8, lines[at + k], w)) break;
        } else n += 1;
    }
    return n;
}
