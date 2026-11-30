//! The common-tasks check (`tool tasks-check`, cli.zig): the catalogue of
//! common data-analysis tasks (docs/tasks/catalogue.json) and the task
//! directories of one form's tree (python/docs/tasks, node/docs/tasks);
//! docs/tasks/README.md says what each file is, profiles.zig what a tree's
//! file names and fence word are.
//!
//! The catalogue is a JSON array of entries, the entry at index i of rank
//! i + 1. Each entry is an object with exactly the keys `rank`, `slug`,
//! `category`, `question`, `status` and, optionally, `issues` and `forms`:
//!
//!   - `slug`: lowercase ASCII letters, digits and single hyphens, neither
//!     first nor last; no two entries share one;
//!   - `category`: a non-empty string;
//!   - `question`: starts "How do I " and ends "?";
//!   - `status`: "works", "partial" or "gap";
//!   - `issues`: a non-empty array of issue names `komira-ai/<repo>#<n>`;
//!     a "gap" entry must have it;
//!   - `forms`: an object whose keys are exactly the profile names, each
//!     value an object with `status` ("works", "partial", "not-shown" or
//!     "no-tab"), a `reason` (one non-empty line; for "not-shown" and
//!     "no-tab" only, and required there) and optionally `issues` as above.
//!     An entry that is not a gap has it, a gap does not. The entry's
//!     `status` is the best of its forms ("works" when any form works,
//!     else "partial"); an entry no form works or is partial for is a gap.
//!     A form whose profile has no tree yet is neither works nor partial,
//!     for no example of it runs.
//!
//! A task directory is named `<rank>-<slug>` after an entry that is not a
//! gap and whose form of the checked profile works or is partial: the slug
//! finds the entry, and the rank must be the entry's. Every such entry has
//! its directory. A directory holds the profile's example (`example.py`),
//! `expected_output.txt` and `page.md`, and nothing else but probes. A probe
//! is the pair `probe_<name><ext>` (`.py`) and `probe_<name>.error.txt`
//! (`<name>` lowercase letters, digits and `_`): a program that must fail,
//! and the one line it fails with. Only a partial form has probes. The page
//! follows task_page.zig. A profile with `statements` (sql) also holds the
//! example and each probe program to the rules of sql_statements.zig. What a
//! program prints, or fails with, is held by
//! the run of the directory (python/docs/tasks/BUCK,
//! node/docs/tasks/BUCK, python/docs/sql_tasks/BUCK), not here.
//!
//! A profile's shared files (profiles.zig: `run_sql.py` and `run_sql.ts` of
//! sql) are given to `check` by name and bytes. They live beside the task
//! directories, not in them, and are listed beside each directory's files for
//! its page, which must show them.
//!
//! The report, when nothing is refused: a line `<directory> <form status>`
//! per task directory, a line `rank <n> <slug>: sql <status>, ...` per entry
//! that is not a gap (one status per profile, in the profiles' order), and
//! a line `<profile>: works <n>, partial <n>, not-shown <n>, no-tab <n>` per
//! profile.
//!
//! Every refusal is one line naming the file, and the line of the file
//! where there is one. The fences are the shared Markdown reader's
//! (`@import("markdown")`, tools/build/markdown).

const std = @import("std");
const page_rules = @import("task_page.zig");
const sql_statements = @import("sql_statements.zig");
const profiles = @import("profiles.zig");
const Allocator = std.mem.Allocator;
const Profile = profiles.Profile;

const FORMS = profiles.PROFILES.len;

pub const Status = enum { works, partial, gap };

/// What one form of an entry says: its example works, does part of the
/// task, is not shown yet, or cannot express the task (no tab).
pub const FormStatus = enum {
    works,
    partial,
    not_shown,
    no_tab,

    /// The word the catalogue and the report write.
    pub fn word(self: FormStatus) []const u8 {
        return switch (self) {
            .works => "works",
            .partial => "partial",
            .not_shown => "not-shown",
            .no_tab => "no-tab",
        };
    }

    fn parse(s: []const u8) ?FormStatus {
        inline for (std.meta.fields(FormStatus)) |f| {
            const v: FormStatus = @enumFromInt(f.value);
            if (std.mem.eql(u8, s, v.word())) return v;
        }
        return null;
    }

    /// Whether the form has an example: works or partial.
    fn shown(self: FormStatus) bool {
        return self == .works or self == .partial;
    }
};

pub const File = page_rules.File;

/// One task directory as the check reads it.
pub const Task = struct {
    /// The directory's name, `<rank>-<slug>`.
    name: []const u8,
    /// Everything the directory holds, in any order.
    files: []const File,
};

const Entry = struct {
    slug: []const u8,
    question: []const u8,
    status: Status,
    /// The status of each form in the profiles' order; null for a gap.
    forms: ?[FORMS]FormStatus,
};

/// What the check found: the refusals, one line each in the order found,
/// and, when there are none, the report (see the header).
pub const Result = struct {
    refusals: []const []const u8,
    report: []const u8,
};

fn probeNameOk(n: []const u8) bool {
    if (n.len == 0) return false;
    for (n) |ch| {
        if (!((ch >= 'a' and ch <= 'z') or (ch >= '0' and ch <= '9') or ch == '_')) return false;
    }
    return true;
}

/// The `<name>` of `probe_<name><suffix>`, or null.
fn probeOf(file: []const u8, suffix: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, file, profiles.PROBE) or !std.mem.endsWith(u8, file, suffix)) return null;
    if (file.len < profiles.PROBE.len + suffix.len) return null;
    const n = file[profiles.PROBE.len .. file.len - suffix.len];
    return if (probeNameOk(n)) n else null;
}

fn findFile(files: []const File, name: []const u8) ?File {
    for (files) |f| {
        if (std.mem.eql(u8, f.name, name)) return f;
    }
    return null;
}

const KEYS = [_][]const u8{ "rank", "slug", "category", "question", "status", "issues", "forms" };

/// The keys of one form's object.
const FORM_KEYS = [_][]const u8{ "status", "reason", "issues" };

const Check = struct {
    alloc: Allocator,
    /// The profile whose tree is checked, and its place in the profiles.
    profile: *const Profile,
    index: usize,
    /// The directory the task files are named under, and the catalogue's name.
    display: []const u8,
    catalogue: []const u8,
    /// The profile's shared files, which each page may show beside the
    /// directory's own.
    shared: []const File,
    refusals: std.ArrayList([]const u8) = .empty,

    fn refuse(self: *Check, comptime f: []const u8, args: anytype) Allocator.Error!void {
        try self.refusals.append(self.alloc, try std.fmt.allocPrint(self.alloc, f, args));
    }
};

fn slugOk(s: []const u8) bool {
    if (s.len == 0 or s[0] == '-' or s[s.len - 1] == '-') return false;
    for (s, 0..) |c, i| {
        const ok = (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '-';
        if (!ok) return false;
        if (c == '-' and s[i - 1] == '-') return false;
    }
    return true;
}

/// Whether `s` is `komira-ai/<repo>#<n>`: a repo of lowercase letters,
/// digits and hyphens, and a decimal number with no leading zero.
fn issueOk(s: []const u8) bool {
    const owner = "komira-ai/";
    if (!std.mem.startsWith(u8, s, owner)) return false;
    const rest = s[owner.len..];
    const hash = std.mem.indexOfScalar(u8, rest, '#') orelse return false;
    const repo = rest[0..hash];
    const num = rest[hash + 1 ..];
    if (repo.len == 0 or num.len == 0 or num[0] == '0') return false;
    for (repo) |c| {
        if (!((c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '-')) return false;
    }
    for (num) |c| {
        if (c < '0' or c > '9') return false;
    }
    return true;
}

fn stringField(c: *Check, obj: std.json.ObjectMap, rank: usize, key: []const u8) Allocator.Error!?[]const u8 {
    const v = obj.get(key) orelse {
        try c.refuse("{s}: rank {d}: no \"{s}\"", .{ c.catalogue, rank, key });
        return null;
    };
    if (v != .string or v.string.len == 0) {
        try c.refuse("{s}: rank {d}: \"{s}\" is not a non-empty string", .{ c.catalogue, rank, key });
        return null;
    }
    return v.string;
}

/// Checks the `issues` value `v` of an entry (`where` empty) or of one of its
/// forms (`where` `forms.<name>: `); returns whether it is fine.
fn issuesOk(c: *Check, rank: usize, where: []const u8, v: std.json.Value) Allocator.Error!bool {
    if (v != .array or v.array.items.len == 0) {
        try c.refuse("{s}: rank {d}: {s}\"issues\" is not a non-empty array", .{ c.catalogue, rank, where });
        return false;
    }
    var ok = true;
    for (v.array.items) |x| {
        if (x != .string or !issueOk(x.string)) {
            try c.refuse("{s}: rank {d}: {s}an issue is not komira-ai/<repo>#<n>", .{ c.catalogue, rank, where });
            ok = false;
        }
    }
    return ok;
}

/// Whether `v` is a reason: a string with a character other than a space or
/// tab, on one line.
fn reasonOk(v: std.json.Value) bool {
    if (v != .string) return false;
    if (std.mem.trim(u8, v.string, " \t").len == 0) return false;
    return std.mem.indexOfAny(u8, v.string, "\r\n") == null;
}

/// The status of the form `name` whose value is `v`, or null when it is
/// refused (each refusal names `forms.<name>`).
fn readForm(c: *Check, rank: usize, name: []const u8, v: std.json.Value) Allocator.Error!?FormStatus {
    if (v != .object) {
        try c.refuse("{s}: rank {d}: forms.{s} is not an object", .{ c.catalogue, rank, name });
        return null;
    }
    const obj = v.object;
    var ok = true;
    for (obj.keys()) |k| {
        const known = for (FORM_KEYS) |want| {
            if (std.mem.eql(u8, k, want)) break true;
        } else false;
        if (!known) {
            try c.refuse("{s}: rank {d}: forms.{s}: unknown key \"{s}\"", .{ c.catalogue, rank, name, k });
            ok = false;
        }
    }
    var status: ?FormStatus = null;
    if (obj.get("status")) |sv| {
        if (sv != .string) {
            try c.refuse("{s}: rank {d}: forms.{s}: \"status\" is not a string", .{ c.catalogue, rank, name });
            ok = false;
        } else if (FormStatus.parse(sv.string)) |s| {
            status = s;
        } else {
            try c.refuse("{s}: rank {d}: forms.{s}: status \"{s}\" is not works, partial, not-shown or no-tab", .{ c.catalogue, rank, name, sv.string });
            ok = false;
        }
    } else {
        try c.refuse("{s}: rank {d}: forms.{s}: no \"status\"", .{ c.catalogue, rank, name });
        ok = false;
    }
    const needs_reason = status != null and !status.?.shown();
    if (obj.get("reason")) |rv| {
        if (status != null and !needs_reason) {
            try c.refuse("{s}: rank {d}: forms.{s}: a {s} form has no \"reason\"", .{ c.catalogue, rank, name, status.?.word() });
            ok = false;
        } else if (!reasonOk(rv)) {
            try c.refuse("{s}: rank {d}: forms.{s}: \"reason\" is not a non-empty single line", .{ c.catalogue, rank, name });
            ok = false;
        }
    } else if (needs_reason) {
        try c.refuse("{s}: rank {d}: forms.{s}: a {s} form names why in \"reason\"", .{ c.catalogue, rank, name, status.?.word() });
        ok = false;
    }
    if (obj.get("issues")) |iv| {
        const where = try std.fmt.allocPrint(c.alloc, "forms.{s}: ", .{name});
        if (!try issuesOk(c, rank, where, iv)) ok = false;
    }
    return if (ok) status else null;
}

/// The status of every form of the entry of `rank` (in the profiles' order),
/// or null when `forms` or one of its forms is refused.
fn readForms(c: *Check, obj: std.json.ObjectMap, rank: usize) Allocator.Error!?[FORMS]FormStatus {
    const v = obj.get("forms") orelse {
        try c.refuse("{s}: rank {d}: no \"forms\"", .{ c.catalogue, rank });
        return null;
    };
    if (v != .object) {
        try c.refuse("{s}: rank {d}: \"forms\" is not an object", .{ c.catalogue, rank });
        return null;
    }
    var ok = true;
    for (v.object.keys()) |k| {
        if (profiles.named(k) == null) {
            try c.refuse("{s}: rank {d}: forms: no profile is named \"{s}\"", .{ c.catalogue, rank, k });
            ok = false;
        }
    }
    var out: [FORMS]FormStatus = undefined;
    for (profiles.PROFILES, 0..) |p, i| {
        const fv = v.object.get(p.name) orelse {
            try c.refuse("{s}: rank {d}: forms has no \"{s}\"", .{ c.catalogue, rank, p.name });
            ok = false;
            continue;
        };
        if (try readForm(c, rank, p.name, fv)) |s| out[i] = s else ok = false;
    }
    return if (ok) out else null;
}

/// The best status of the forms: works when any works, else partial when any
/// is, else null.
fn bestOf(forms: [FORMS]FormStatus) ?Status {
    var best: ?Status = null;
    for (forms) |f| {
        if (f == .works) return .works;
        if (f == .partial) best = .partial;
    }
    return best;
}

const Catalogue = struct {
    /// The entry of each rank (index rank - 1), null when it is refused.
    entries: []const ?Entry,
    /// The rank of each slug an entry gives, refused entry or not.
    ranks: std.StringHashMap(usize),
};

/// The entries of the catalogue, null at an index whose entry is refused.
fn readCatalogue(c: *Check, text: []const u8) Allocator.Error!Catalogue {
    var slugs = std.StringHashMap(usize).init(c.alloc);
    const value = std.json.parseFromSliceLeaky(std.json.Value, c.alloc, text, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try c.refuse("{s}: not JSON: {s}", .{ c.catalogue, @errorName(e) });
            return .{ .entries = &.{}, .ranks = slugs };
        },
    };
    if (value != .array or value.array.items.len == 0) {
        try c.refuse("{s}: not a non-empty JSON array", .{c.catalogue});
        return .{ .entries = &.{}, .ranks = slugs };
    }
    const items = value.array.items;
    const out = try c.alloc.alloc(?Entry, items.len);
    for (items, 0..) |item, i| {
        out[i] = null;
        const rank = i + 1;
        if (item != .object) {
            try c.refuse("{s}: entry {d} is not an object", .{ c.catalogue, rank });
            continue;
        }
        const obj = item.object;
        var bad = false;
        for (obj.keys()) |k| {
            const known = for (KEYS) |want| {
                if (std.mem.eql(u8, k, want)) break true;
            } else false;
            if (!known) {
                try c.refuse("{s}: rank {d}: unknown key \"{s}\"", .{ c.catalogue, rank, k });
                bad = true;
            }
        }
        const r = obj.get("rank");
        if (r == null or r.? != .integer or r.?.integer != @as(i64, @intCast(rank))) {
            try c.refuse("{s}: entry {d} does not have \"rank\": {d} (the entries are in rank order from 1)", .{ c.catalogue, rank, rank });
            bad = true;
        }
        const slug = try stringField(c, obj, rank, "slug");
        if (slug) |s| {
            if (!slugOk(s)) {
                try c.refuse("{s}: rank {d}: slug \"{s}\" is not lowercase letters, digits and single hyphens", .{ c.catalogue, rank, s });
                bad = true;
            } else if (slugs.get(s)) |other| {
                try c.refuse("{s}: rank {d}: slug \"{s}\" is also rank {d}'s", .{ c.catalogue, rank, s, other });
                bad = true;
            } else {
                try slugs.put(s, rank);
            }
        } else bad = true;
        if ((try stringField(c, obj, rank, "category")) == null) bad = true;
        const question = try stringField(c, obj, rank, "question");
        if (question) |q| {
            if (!std.mem.startsWith(u8, q, "How do I ") or !std.mem.endsWith(u8, q, "?")) {
                try c.refuse("{s}: rank {d}: the question does not start \"How do I \" and end \"?\"", .{ c.catalogue, rank });
                bad = true;
            }
        } else bad = true;
        var status: ?Status = null;
        if (try stringField(c, obj, rank, "status")) |s| {
            status = std.meta.stringToEnum(Status, s);
            if (status == null) {
                try c.refuse("{s}: rank {d}: status \"{s}\" is not works, partial or gap", .{ c.catalogue, rank, s });
                bad = true;
            }
        } else bad = true;
        if (obj.get("issues")) |v| {
            if (!try issuesOk(c, rank, "", v)) bad = true;
        } else if (status != null and status.? == .gap) {
            try c.refuse("{s}: rank {d}: a gap names the issues that block it in \"issues\"", .{ c.catalogue, rank });
            bad = true;
        }
        var forms: ?[FORMS]FormStatus = null;
        if (status) |s| {
            if (s == .gap) {
                if (obj.get("forms") != null) {
                    try c.refuse("{s}: rank {d}: a gap has no forms", .{ c.catalogue, rank });
                    bad = true;
                }
            } else if (try readForms(c, obj, rank)) |f| {
                forms = f;
                if (bestOf(f)) |best| {
                    if (best != s) {
                        try c.refuse("{s}: rank {d}: status \"{s}\" is not the best of its forms, \"{s}\"", .{ c.catalogue, rank, @tagName(s), @tagName(best) });
                        bad = true;
                    }
                } else {
                    try c.refuse("{s}: rank {d}: no form works or is partial, so it is a gap and not \"{s}\"", .{ c.catalogue, rank, @tagName(s) });
                    bad = true;
                }
                for (profiles.PROFILES, 0..) |p, k| {
                    if (p.tree == null and f[k].shown()) {
                        try c.refuse("{s}: rank {d}: {s} {s}, but the {s} profile has no tree yet, so no example of it runs", .{ c.catalogue, rank, p.name, f[k].word(), p.name });
                        bad = true;
                    }
                }
            } else bad = true;
        }
        if (!bad) out[i] = .{ .slug = slug.?, .question = question.?, .status = status.?, .forms = forms };
    }
    return .{ .entries = out, .ranks = slugs };
}

/// The rank a directory name starts with (`<rank>-`, no leading zero) and
/// the rest, or null.
fn splitName(name: []const u8) ?struct { rank: usize, slug: []const u8 } {
    const dash = std.mem.indexOfScalar(u8, name, '-') orelse return null;
    const digits = name[0..dash];
    if (digits.len == 0 or digits[0] == '0') return null;
    const rank = std.fmt.parseInt(usize, digits, 10) catch return null;
    return .{ .rank = rank, .slug = name[dash + 1 ..] };
}

/// Appends the refusals of the SQL file `f` of the directory `dir` (sql_statements.zig).
fn statementRules(c: *Check, dir: []const u8, f: File) Allocator.Error!void {
    const name = try std.fmt.allocPrint(c.alloc, "{s}/{s}", .{ dir, f.name });
    try c.refusals.appendSlice(c.alloc, try sql_statements.check(c.alloc, name, f.data.?));
}

/// The status of the checked profile's form of the entry the directory
/// `task` is the task of, or null when the directory is refused as a whole.
fn checkTask(c: *Check, task: Task, cat: Catalogue) Allocator.Error!?FormStatus {
    const split = splitName(task.name) orelse {
        try c.refuse("{s}/{s}: a task directory is named <rank>-<slug>", .{ c.display, task.name });
        return null;
    };
    const rank = cat.ranks.get(split.slug) orelse {
        try c.refuse("{s}/{s}: the catalogue has no slug \"{s}\"", .{ c.display, task.name, split.slug });
        return null;
    };
    if (rank != split.rank) {
        try c.refuse("{s}/{s}: slug \"{s}\" is rank {d} in the catalogue", .{ c.display, task.name, split.slug, rank });
        return null;
    }
    // A refused entry is named by the catalogue's own refusal.
    const entry = cat.entries[rank - 1] orelse return null;
    const forms = entry.forms orelse {
        try c.refuse("{s}/{s}: rank {d} is a gap, which has no example", .{ c.display, task.name, rank });
        return null;
    };
    const form = forms[c.index];
    if (!form.shown()) {
        try c.refuse("{s}/{s}: rank {d} is {s} in {s}, which has no example", .{ c.display, task.name, rank, form.word(), c.profile.name });
        return null;
    }
    const files = [_][]const u8{ c.profile.example, profiles.EXPECTED, profiles.PAGE };
    var probes: usize = 0;
    for (task.files) |f| {
        const dir = try std.fmt.allocPrint(c.alloc, "{s}/{s}", .{ c.display, task.name });
        if (f.data == null) {
            try c.refuse("{s}/{s}/: a task directory holds no directory", .{ dir, f.name });
            continue;
        }
        const known = for (files) |want| {
            if (std.mem.eql(u8, f.name, want)) break true;
        } else false;
        if (known) {
            if (c.profile.statements and std.mem.eql(u8, f.name, c.profile.example)) try statementRules(c, dir, f);
            continue;
        }
        if (probeOf(f.name, profiles.PROBE_ERROR)) |n| {
            const program = try std.mem.concat(c.alloc, u8, &.{ profiles.PROBE, n, c.profile.ext });
            if (findFile(task.files, program) == null) try c.refuse("{s}/{s}: no {s}, the probe it is the failure of", .{ dir, f.name, program });
            const d = f.data.?;
            const one_line = d.len > 1 and d[d.len - 1] == '\n' and std.mem.indexOfScalar(u8, d[0 .. d.len - 1], '\n') == null and std.mem.indexOfScalar(u8, d, '\r') == null;
            if (!one_line) try c.refuse("{s}/{s}: not one line ended by a line feed", .{ dir, f.name });
            continue;
        }
        if (probeOf(f.name, c.profile.ext)) |n| {
            probes += 1;
            if (c.profile.statements) try statementRules(c, dir, f);
            const err = try std.mem.concat(c.alloc, u8, &.{ profiles.PROBE, n, profiles.PROBE_ERROR });
            if (findFile(task.files, err) == null) try c.refuse("{s}/{s}: no {s}, the line the probe must fail with", .{ dir, f.name, err });
            continue;
        }
        try c.refuse("{s}/{s}: a task directory holds only {s}, {s}, {s} and probe_<name>{s} with probe_<name>{s}", .{ dir, f.name, files[0], files[1], files[2], c.profile.ext, profiles.PROBE_ERROR });
    }
    if (probes > 0 and form == .works) {
        try c.refuse("{s}/{s}: rank {d} works in {s}, and a probe is for a partial form (what komira cannot do yet)", .{ c.display, task.name, rank, c.profile.name });
    }
    for (files) |want| {
        if (findFile(task.files, want) == null) try c.refuse("{s}/{s}: no {s}", .{ c.display, task.name, want });
    }
    if (findFile(task.files, profiles.PAGE)) |p| {
        if (p.data) |text| {
            const name = try std.fmt.allocPrint(c.alloc, "{s}/{s}/{s}", .{ c.display, task.name, profiles.PAGE });
            const shown = try std.mem.concat(c.alloc, File, &.{ task.files, c.shared });
            try page_rules.check(c.alloc, c.profile, &c.refusals, name, entry.question, text, shown);
        }
    }
    return form;
}

fn hasTask(tasks: []const Task, name: []const u8) bool {
    for (tasks) |t| {
        if (std.mem.eql(u8, t.name, name)) return true;
    }
    return false;
}

/// The report: a line per task directory, a line per entry that is not a gap
/// and a line per profile (see the header).
fn report(alloc: Allocator, cat: Catalogue, directories: []const u8) Allocator.Error![]const u8 {
    var out = std.ArrayList(u8).empty;
    try out.appendSlice(alloc, directories);
    var counts = [_][4]usize{.{ 0, 0, 0, 0 }} ** FORMS;
    for (cat.entries, 0..) |maybe, i| {
        const e = maybe orelse continue;
        const forms = e.forms orelse continue;
        try out.writer(alloc).print("rank {d} {s}:", .{ i + 1, e.slug });
        for (profiles.PROFILES, forms, 0..) |p, f, k| {
            try out.writer(alloc).print("{s} {s} {s}", .{ if (k == 0) "" else ",", p.name, f.word() });
            counts[k][@intFromEnum(f)] += 1;
        }
        try out.append(alloc, '\n');
    }
    for (profiles.PROFILES, counts) |p, n| {
        try out.writer(alloc).print("{s}: works {d}, partial {d}, not-shown {d}, no-tab {d}\n", .{ p.name, n[0], n[1], n[2], n[3] });
    }
    return out.toOwnedSlice(alloc);
}

/// Checks the catalogue text against the task directories of the tree of
/// `profile`. `display` is the directory the refusals name the task files
/// under, and `catalogue_display` the name they give the catalogue. `shared`
/// holds the profile's shared files (its `shared`, in any order), which every
/// page is checked with beside its directory's files.
pub fn check(alloc: Allocator, profile: *const Profile, display: []const u8, catalogue_display: []const u8, catalogue: []const u8, tasks: []const Task, shared: []const File) Allocator.Error!Result {
    var c = Check{ .alloc = alloc, .profile = profile, .index = profiles.indexOf(profile), .display = display, .catalogue = catalogue_display, .shared = shared };
    const cat = try readCatalogue(&c, catalogue);
    var directories = std.ArrayList(u8).empty;
    for (tasks) |task| {
        const form = try checkTask(&c, task, cat) orelse continue;
        try directories.writer(alloc).print("{s} {s}\n", .{ task.name, form.word() });
    }
    if (profile.tree != null) {
        for (cat.entries, 0..) |maybe, i| {
            const e = maybe orelse continue;
            const forms = e.forms orelse continue;
            if (!forms[c.index].shown()) continue;
            const dir = try std.fmt.allocPrint(alloc, "{d}-{s}", .{ i + 1, e.slug });
            if (!hasTask(tasks, dir)) {
                try c.refuse("{s}: rank {d}: {s} {s}, and {s} has no directory {s}", .{ c.catalogue, i + 1, profile.name, forms[c.index].word(), display, dir });
            }
        }
    }
    if (c.refusals.items.len > 0) return .{ .refusals = c.refusals.items, .report = "" };
    return .{ .refusals = &.{}, .report = try report(alloc, cat, directories.items) };
}
