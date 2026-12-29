//! darwin_src: the twin of release/darwin_src.bxl:generate and of the guard it holds (`stale`, `real_cases`),
//! read from a buildrules query of the graph instead of Buck2's uquery (README.md).
//!
//! `libraries` is `kind(<kinds>, <scope>)` over the cell's graph. `answer` prints what `generate`
//! writes: the path of each library's file under release/, sorted, one per line; or refuses with
//! the failure `generate` ends in when no library is left to write. `findings` is the text of
//! `darwin_src_findings` (release/darwin_src.bzl) and `realCases` the failures of `real_cases`;
//! release/query/darwin_analysis.zig and the cases twin of tools/build/ci/cases.bxl call them.
//!
//! The data file holds what darwin_src.bzl declares, one row per line:
//!   scope        DARWIN_SRC_SCOPE
//!   kinds        DARWIN_SRC_KINDS
//!   path         DARWIN_SRC_PATH
//!   regenerate   DARWIN_SRC_REGENERATE
//!   excluded     label, reason: a row of DARWIN_SRC_EXCLUDED
//!   one_of_each  kind, label: a row of DARWIN_SRC_ONE_OF_EACH
const std = @import("std");
const tk = @import("twinkit");
const Ctx = tk.Ctx;
const Error = tk.Error;

/// The cell the query reads.
pub const CELL = "komira";
/// The name of the query of the libraries.
pub const LIBRARIES = "libraries";
/// What `generate` strips from a path to name the file in its output directory.
pub const RELEASE_PREFIX = "release/";
/// How many files a finding names.
const NAMED = 10;

/// A row of DARWIN_SRC_EXCLUDED.
pub const Excluded = struct { label: []const u8, why: []const u8 };

/// What darwin_src.bzl declares.
pub const Table = struct {
    scope: []const u8,
    kinds: []const u8,
    path: []const u8,
    regenerate: []const u8,
    excluded: []const Excluded,
};

/// The table of the data file.
pub fn table(c: *Ctx) Error!Table {
    const rows = try c.all("excluded");
    const excluded = try c.a.alloc(Excluded, rows.len);
    for (rows, excluded) |r, *e| {
        if (r.len != 2) return c.bad("an `excluded` row of the data is not `<label><TAB><reason>`", .{});
        e.* = .{ .label = r[0], .why = r[1] };
    }
    return .{
        .scope = try c.one("scope"),
        .kinds = try c.one("kinds"),
        .path = try c.one("path"),
        .regenerate = try c.one("regenerate"),
        .excluded = excluded,
    };
}

/// The query of the libraries: `kind(<kinds>, <scope>)`, printing labels.
pub fn libraryQuery(c: *Ctx) Error!tk.Query {
    const t = try table(c);
    return .{ .name = LIBRARIES, .cell = CELL, .attrs = "", .expr = try std.fmt.allocPrint(c.a, "kind(\"{s}\", {s})", .{ t.kinds, t.scope }) };
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

fn isExcluded(t: Table, label: []const u8) bool {
    for (t.excluded) |e| if (std.mem.eql(u8, e.label, label)) return true;
    return false;
}

/// `cell//package:name` -> `cell/package:name`, the file's path under its tree.
fn rootPath(c: *Ctx, label: []const u8) Error![]const u8 {
    const sep = std.mem.indexOf(u8, label, "//") orelse return c.bad("the label `{s}` names no cell (`<cell>//<package>:<name>`)", .{label});
    return std.fmt.allocPrint(c.a, "{s}/{s}", .{ label[0..sep], label[sep + 2 ..] });
}

/// The sorted cell-relative paths of the files the list needs: one per label of `libraries` that is
/// not excluded.
pub fn files(c: *Ctx, t: Table, libraries: []const []const u8) Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (libraries) |l| {
        if (isExcluded(t, l)) continue;
        try out.append(c.a, try std.fmt.allocPrint(c.a, "{s}/{s}", .{ t.path, try rootPath(c, l) }));
    }
    std.mem.sort([]const u8, out.items, {}, lessThan);
    return out.items;
}

fn set(c: *Ctx, list: []const []const u8) Error!std.StringHashMapUnmanaged(void) {
    var m: std.StringHashMapUnmanaged(void) = .empty;
    for (list) |s| try m.put(c.a, s, {});
    return m;
}

fn sortedCopy(c: *Ctx, list: []const []const u8) Error![]const []const u8 {
    const out = try c.a.dupe([]const u8, list);
    std.mem.sort([]const u8, out, {}, lessThan);
    return out;
}

fn isBlank(s: []const u8) bool {
    return std.mem.trim(u8, s, " \t\r\n\x0b\x0c").len == 0;
}

/// `n` and the first NAMED of `names`, as a finding writes them: `<n> <what> (first <k>), <how>: <names>`.
fn named(c: *Ctx, what: []const u8, how: []const u8, names: []const []const u8) Error![]const u8 {
    const shown = names[0..@min(names.len, NAMED)];
    return std.fmt.allocPrint(c.a, "{d} {s} (first {d}), {s}: {s}", .{ names.len, what, shown.len, how, try std.mem.join(c.a, " ", shown) });
}

/// The guard's failure text, or "" when the committed files `have` (their cell-relative paths) are
/// those of the libraries the query lists.
pub fn findings(c: *Ctx, t: Table, libraries: []const []const u8, have: []const []const u8) Error![]const u8 {
    // At most one finding of each of the four kinds.
    var out = try std.ArrayList([]const u8).initCapacity(c.a, 4);
    const known = try set(c, libraries);
    var gone: std.ArrayList([]const u8) = .empty;
    var blank: std.ArrayList([]const u8) = .empty;
    for (t.excluded) |e| {
        if (!known.contains(e.label)) try gone.append(c.a, e.label);
        if (isBlank(e.why)) try blank.append(c.a, e.label);
    }
    if (gone.items.len > 0) {
        const names = try sortedCopy(c, gone.items);
        out.appendAssumeCapacity(try std.fmt.allocPrint(c.a, "DARWIN_SRC_EXCLUDED (release/darwin_src.bzl) names {d} target(s) that are no library of {s} (delete each row): {s}", .{ names.len, t.scope, try std.mem.join(c.a, " ", names) }));
    }
    if (blank.items.len > 0) {
        const names = try sortedCopy(c, blank.items);
        out.appendAssumeCapacity(try std.fmt.allocPrint(c.a, "DARWIN_SRC_EXCLUDED (release/darwin_src.bzl) gives no reason for {d} target(s) (name the limit or the issue that keeps each out): {s}", .{ names.len, try std.mem.join(c.a, " ", names) }));
    }
    const want = try files(c, t, libraries);
    const want_set = try set(c, want);
    const have_set = try set(c, have);
    var missing: std.ArrayList([]const u8) = .empty;
    for (want) |p| if (!have_set.contains(p)) try missing.append(c.a, p);
    var stale: std.ArrayList([]const u8) = .empty;
    for (have) |p| if (!want_set.contains(p)) try stale.append(c.a, p);
    if (missing.items.len > 0) {
        const what = try std.fmt.allocPrint(c.a, "library target(s) of {s} have no file", .{t.scope});
        out.appendAssumeCapacity(try named(c, what, "add each as an empty file", missing.items));
    }
    if (stale.items.len > 0) {
        const names = try sortedCopy(c, stale.items);
        out.appendAssumeCapacity(try named(c, "file(s) name no library of the list", "delete each", names));
    }
    if (out.items.len == 0) return "";
    return std.fmt.allocPrint(c.a, "the macOS list of the //src libraries (//release:darwin_src_libs, release/darwin_src/) is out of date: {s}. Write every file from the graph: {s}", .{ try std.mem.join(c.a, "; ", out.items), t.regenerate });
}

/// A guard: the failure text of `findings`' arguments.
pub const Guard = *const fn (*Ctx, Table, []const []const u8, []const []const u8) Error![]const u8;

/// The failures of `real_cases` over the libraries the query lists and the files committed under
/// the table's path: none when every case holds.
pub fn realCases(c: *Ctx) Error![]const []const u8 {
    return realCasesBy(c, findings);
}

/// `realCases` with the guard under test given: a guard that passes a tree it should refuse is named.
pub fn realCasesBy(c: *Ctx, guard: Guard) Error![]const []const u8 {
    const t = try table(c);
    const libs = try c.labels(LIBRARIES);
    const have = try c.files(t.path);
    const kinds = try c.all("one_of_each");
    // One failure for each kind, then at most three more.
    var out = try std.ArrayList([]const u8).initCapacity(c.a, kinds.len + 3);
    for (kinds) |r| {
        if (r.len != 2) return c.bad("a `one_of_each` row of the data is not `<kind><TAB><label>`", .{});
        if (!contains(libs, r[1])) out.appendAssumeCapacity(try std.fmt.allocPrint(c.a, "darwin_src: the query {s} does not list {s} (a {s}): it no longer finds that kind", .{ t.kinds, r[1], r[0] }));
    }
    const text = try guard(c, t, libs, have);
    if (text.len > 0) {
        out.appendAssumeCapacity(try std.fmt.allocPrint(c.a, "darwin_src: the real tree: {s}", .{text}));
        return out.items;
    }
    if (have.len == 0) {
        out.appendAssumeCapacity("darwin_src: the real tree holds no file, so these cases prove nothing");
        return out.items;
    }
    const first = (try sortedCopy(c, have))[0];
    const less = try c.a.alloc([]const u8, have.len - 1);
    var n: usize = 0;
    for (have) |p| {
        if (std.mem.eql(u8, p, first)) continue;
        less[n] = p;
        n += 1;
    }
    if (std.mem.indexOf(u8, try guard(c, t, libs, less), first) == null) {
        out.appendAssumeCapacity(try std.fmt.allocPrint(c.a, "darwin_src: the guard passed the real tree less {s}", .{first}));
    }
    const extra = try std.fmt.allocPrint(c.a, "{s}/komira/src/no_such_library:no_such_library", .{t.path});
    const more = try c.a.alloc([]const u8, have.len + 1);
    @memcpy(more[0..have.len], have);
    more[have.len] = extra;
    if (std.mem.indexOf(u8, try guard(c, t, libs, more), extra) == null) {
        out.appendAssumeCapacity(try std.fmt.allocPrint(c.a, "darwin_src: the guard passed the real tree with {s} added", .{extra}));
    }
    return out.items;
}

fn queries(c: *Ctx) Error![]const tk.Query {
    const q = try c.a.alloc(tk.Query, 1);
    q[0] = try libraryQuery(c);
    return q;
}

fn answer(c: *Ctx) Error!tk.Verdict {
    const t = try table(c);
    const want = try files(c, t, try c.labels(LIBRARIES));
    if (want.len == 0) return .{ .refused = try std.fmt.allocPrint(c.a, "darwin_src: the query {s} over {s} lists no library to write", .{ t.kinds, t.scope }) };
    const listed = try c.a.alloc([]const u8, want.len);
    for (want, listed) |p, *l| l.* = if (std.mem.startsWith(u8, p, RELEASE_PREFIX)) p[RELEASE_PREFIX.len..] else p;
    return .{ .accepted = try std.fmt.allocPrint(c.a, "{s}\n", .{try std.mem.join(c.a, "\n", listed)}) };
}

/// The twin of darwin_src.bxl:generate.
pub const twin: tk.Twin = .{ .name = "darwin_src_list", .queries = queries, .answer = answer };
