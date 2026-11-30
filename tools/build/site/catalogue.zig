//! The catalogue of common tasks (docs/tasks/catalogue.json), the reference
//! names list (`names.tsv`) and what a task's example uses of it. Pure: no
//! I/O.

const std = @import("std");
const text = @import("text.zig");
const md = @import("markdown");
const Allocator = std.mem.Allocator;

pub const Status = enum { works, partial, gap };

/// An issue named `komira-ai/<repo>#<n>`, and its page.
pub const Issue = struct { label: []const u8, url: []const u8 };

pub const Entry = struct {
    rank: u32,
    slug: []const u8,
    category: []const u8,
    question: []const u8,
    status: Status,
    issues: []const Issue,

    /// Whether the task has a page.
    pub fn hasPage(self: Entry) bool {
        return self.status != .gap;
    }
};

const Raw = struct {
    rank: u32,
    slug: []const u8,
    category: []const u8,
    question: []const u8,
    status: []const u8,
    issues: ?[]const []const u8 = null,
};

fn issueOf(alloc: Allocator, s: []const u8) Allocator.Error!?Issue {
    const prefix = "komira-ai/";
    if (!std.mem.startsWith(u8, s, prefix)) return null;
    const hash = std.mem.indexOfScalar(u8, s, '#') orelse return null;
    const repo = s[prefix.len..hash];
    const number = s[hash + 1 ..];
    if (repo.len == 0 or number.len == 0) return null;
    for (repo) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return null;
    }
    for (number) |c| {
        if (!std.ascii.isDigit(c)) return null;
    }
    return .{ .label = s, .url = try std.fmt.allocPrint(alloc, "https://github.com/{s}/issues/{s}", .{ s[0..hash], number }) };
}

fn byRank(_: void, a: Entry, b: Entry) bool {
    return a.rank < b.rank;
}

/// The entries of the catalogue text `json`, in rank order. A refusal is
/// added to `refusals` and the result is null.
pub fn parseCatalogue(alloc: Allocator, refusals: *text.Refusals, json: []const u8) Allocator.Error!?[]const Entry {
    const raw = std.json.parseFromSliceLeaky([]const Raw, alloc, json, .{ .ignore_unknown_fields = true }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try refusals.add("catalogue.json: not a list of entries (rank, slug, category, question, status, issues): {s}", .{@errorName(e)});
            return null;
        },
    };
    var out: std.ArrayList(Entry) = .empty;
    for (raw) |r| {
        const status = std.meta.stringToEnum(Status, r.status) orelse {
            try refusals.add("catalogue.json: rank {d}: status {s} is not works, partial or gap", .{ r.rank, r.status });
            return null;
        };
        var issues: std.ArrayList(Issue) = .empty;
        for (r.issues orelse &.{}) |text_of_issue| {
            const issue = (try issueOf(alloc, text_of_issue)) orelse {
                try refusals.add("catalogue.json: rank {d}: issue {s} is not komira-ai/<repo>#<number>", .{ r.rank, text_of_issue });
                return null;
            };
            try issues.append(alloc, issue);
        }
        try out.append(alloc, .{ .rank = r.rank, .slug = r.slug, .category = r.category, .question = r.question, .status = status, .issues = issues.items });
    }
    std.mem.sort(Entry, out.items, {}, byRank);
    return out.items;
}

pub const Name = struct { name: []const u8, url: []const u8, line: usize = 0 };

fn isIdent(s: []const u8) bool {
    if (s.len == 0 or !(std.ascii.isAlphabetic(s[0]) or s[0] == '_')) return false;
    for (s) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    }
    return true;
}

fn isQualified(s: []const u8) bool {
    var it = std.mem.splitScalar(u8, s, '.');
    if (!std.mem.eql(u8, it.next() orelse "", "komira")) return false;
    while (it.next()) |seg| {
        if (!isIdent(seg)) return false;
    }
    return true;
}

fn isRelativeUrl(s: []const u8) bool {
    if (s.len == 0 or s[0] == '/') return false;
    for (s) |c| {
        if (md.isSpace(c) or c == ':') return false;
    }
    return true;
}

/// The lines of `names.tsv`: a qualified name (`komira`, then `.name`s), a
/// tab, a relative URL. Each malformed line is a refusal.
pub fn parseNames(alloc: Allocator, refusals: *text.Refusals, tsv: []const u8) Allocator.Error![]const Name {
    var out: std.ArrayList(Name) = .empty;
    for (try md.splitLines(alloc, tsv), 1..) |line, n| {
        const tab = std.mem.indexOfScalar(u8, line, '\t');
        if (tab) |t| {
            if (isQualified(line[0..t]) and isRelativeUrl(line[t + 1 ..])) {
                try out.append(alloc, .{ .name = line[0..t], .url = line[t + 1 ..], .line = n });
                continue;
            }
        }
        try refusals.add("names.tsv:{d}: {s}: not a qualified name, a tab and a relative URL", .{ n, line });
    }
    return out.items;
}

// ---- what an example uses --------------------------------------------------

fn nameLess(_: void, a: Name, b: Name) bool {
    return std.mem.lessThan(u8, a.name, b.name);
}

fn find(names: []const Name, name: []const u8) ?Name {
    for (names) |n| {
        if (std.mem.eql(u8, n.name, name)) return n;
    }
    return null;
}

fn isIdentChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn add(alloc: Allocator, found: *std.ArrayList(Name), n: Name) Allocator.Error!void {
    for (found.items) |f| {
        if (std.mem.eql(u8, f.name, n.name)) return;
    }
    try found.append(alloc, n);
}

const Alias = struct { alias: []const u8, module: []const u8 };

/// The `import komira... as <alias>` lines of `example`.
fn aliasesOf(alloc: Allocator, example: []const u8) Allocator.Error![]const Alias {
    var out: std.ArrayList(Alias) = .empty;
    for (try md.splitLines(alloc, example)) |line| {
        var it = std.mem.tokenizeAny(u8, line, " \t");
        const kw = it.next() orelse continue;
        const module = it.next() orelse continue;
        const kw_as = it.next() orelse continue;
        const alias = it.next() orelse continue;
        if (std.mem.eql(u8, kw, "import") and std.mem.eql(u8, kw_as, "as") and isQualified(module)) {
            try out.append(alloc, .{ .alias = alias, .module = module });
        }
    }
    return out.items;
}

/// The reference entries `example` uses: each `komira.<name>` it writes
/// (through the alias of an `import komira.<module> as <alias>` too), and
/// each `.<method>(` call whose name exactly one class of `names` has. A
/// method name that two classes have is not linked. Sorted by name.
pub fn uses(alloc: Allocator, example: []const u8, names: []const Name) Allocator.Error![]const Name {
    var found: std.ArrayList(Name) = .empty;
    const aliases = try aliasesOf(alloc, example);
    var i: usize = 0;
    while (i < example.len) {
        const c = example[i];
        if (!(std.ascii.isAlphabetic(c) or c == '_') or (i > 0 and (isIdentChar(example[i - 1]) or example[i - 1] == '.'))) {
            i += 1;
            continue;
        }
        var end = i;
        while (end < example.len and (isIdentChar(example[end]) or (example[end] == '.' and end + 1 < example.len and (std.ascii.isAlphabetic(example[end + 1]) or example[end + 1] == '_')))) end += 1;
        const chain = example[i..end];
        i = end;
        const dot = std.mem.indexOfScalar(u8, chain, '.') orelse chain.len;
        const head = chain[0..dot];
        var root: []const u8 = "";
        if (std.mem.eql(u8, head, "komira")) root = "komira";
        for (aliases) |a| {
            if (std.mem.eql(u8, a.alias, head)) root = a.module;
        }
        if (root.len == 0) continue;
        var full = try std.mem.concat(alloc, u8, &.{ root, chain[dot..] });
        while (true) {
            if (find(names, full)) |n| {
                try add(alloc, &found, n);
                break;
            }
            const cut = std.mem.lastIndexOfScalar(u8, full, '.') orelse break;
            full = full[0..cut];
        }
    }
    try methodUses(alloc, example, names, &found);
    std.mem.sort(Name, found.items, {}, nameLess);
    return found.items;
}

/// The name of `names` that is the method `method` of a class, when exactly
/// one is.
fn uniqueMethod(names: []const Name, method: []const u8) ?Name {
    var hit: ?Name = null;
    var count: usize = 0;
    for (names) |n| {
        const last = std.mem.lastIndexOfScalar(u8, n.name, '.') orelse continue;
        if (!std.mem.eql(u8, n.name[last + 1 ..], method)) continue;
        const before = n.name[0..last];
        const class = if (std.mem.lastIndexOfScalar(u8, before, '.')) |c| before[c + 1 ..] else before;
        if (!std.ascii.isUpper(class[0])) continue;
        hit = n;
        count += 1;
    }
    return if (count == 1) hit else null;
}

fn methodUses(alloc: Allocator, example: []const u8, names: []const Name, found: *std.ArrayList(Name)) Allocator.Error!void {
    var i: usize = 0;
    while (std.mem.indexOfScalarPos(u8, example, i, '.')) |dot| {
        var end = dot + 1;
        while (end < example.len and isIdentChar(example[end])) end += 1;
        i = dot + 1;
        if (end == dot + 1 or end >= example.len or example[end] != '(') continue;
        if (uniqueMethod(names, example[dot + 1 .. end])) |n| try add(alloc, found, n);
    }
}
