//! The record of what assistants answer to the fixed data-task questions
//! (docs/llm_answers/README.md): the questions, the rounds of answers, and
//! the summary of each round.
//!
//! The questions, `questions.tsv`: a header line, then exactly QUESTIONS
//! rows, tab-separated, `<id> <slug> <open> <named>`:
//!
//!   - `id`: `q01`, `q02`, ... in order;
//!   - `slug`: a catalogue entry whose Python form works or is partial (so
//!     the pages check holds that its page exists); no two rows share one;
//!   - `open`: the question as people ask it, ending `?`, without the word
//!     komira (any case);
//!   - `named`: the same question naming komira, ending `?`.
//!
//! A round, `rounds/<YYYY-MM-DD>.tsv`: a header line, then one row per
//! answer, tab-separated, `<question> <phrasing> <assistant> <model>
//! <search> <run> <mentions> <links> <code> <komira> <note>`:
//!
//!   - `question`: an id of the questions;
//!   - `phrasing`: `open` or `named`, the wording asked;
//!   - `assistant`, `model`: the product asked and the model it reported,
//!     non-empty;
//!   - `search`: `on` or `off`, web search;
//!   - `run`: 1, 2, ...: the same prompt asked again in a new conversation;
//!   - `mentions`: `yes` or `no`, the answer names komira;
//!   - `links`: `yes` or `no`, it links a page of the site; `yes` needs
//!     `mentions` `yes`;
//!   - `code`: what the answer's komira program did when run in a new
//!     environment with the komira of `komira` installed: `runs` (it ran and
//!     did the task), `wrong-output`, `import-error`, `attribute-error`,
//!     `type-error`, `other-error`, or `no-code` (no komira program in the
//!     answer; the only value when `mentions` is `no`);
//!   - `komira`: the version run, or `-` exactly when `code` is `no-code`;
//!   - `note`: anything, possibly empty (the error line, the link).
//!
//! A round holds at least one answer. No two rows share question,
//! phrasing, assistant, model, search and run.
//! Every refusal is one line naming the file and its line (1-based).
//!
//! The summary, written when nothing is refused: per round, in date order,
//! one Markdown table row per assistant, model, search and phrasing, in
//! that order: the answers, how many name komira, link the site, hold a
//! komira program, and hold one that runs.
//!
//! Pure: no I/O; callers pass an arena.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The number of questions: a fixed list, asked again each round.
pub const QUESTIONS = 20;

pub const QUESTIONS_HEADER = "id\tslug\topen\tnamed";
pub const ROUND_HEADER = "question\tphrasing\tassistant\tmodel\tsearch\trun\tmentions\tlinks\tcode\tkomira\tnote";

const CODES = [_][]const u8{ "runs", "wrong-output", "import-error", "attribute-error", "type-error", "other-error", "no-code" };

/// One round's file: the name it is shown by (ending `<YYYY-MM-DD>.tsv`)
/// and its bytes.
pub const Round = struct { display: []const u8, data: []const u8 };

pub const Inputs = struct {
    questions: []const u8,
    questions_display: []const u8,
    catalogue: []const u8,
    catalogue_display: []const u8,
    rounds: []const Round,
};

pub const Result = struct {
    refusals: []const []const u8,
    summary: []const u8,
};

const Check = struct {
    alloc: Allocator,
    refusals: std.ArrayList([]const u8) = .empty,

    fn refuse(self: *Check, comptime f: []const u8, args: anytype) Allocator.Error!void {
        try self.refusals.append(self.alloc, try std.fmt.allocPrint(self.alloc, f, args));
    }
};

/// The lines of `text`, each without its "\n"; a final "\n" ends the last
/// line. A "\r" is refused by the field checks (it is not a TSV line end
/// here), never dropped.
fn lines(alloc: Allocator, text: []const u8) Allocator.Error![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| try out.append(alloc, l);
    if (out.items.len > 0 and out.items[out.items.len - 1].len == 0) _ = out.pop();
    return out.items;
}

fn fields(alloc: Allocator, line: []const u8) Allocator.Error![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    var it = std.mem.splitScalar(u8, line, '\t');
    while (it.next()) |f| try out.append(alloc, f);
    return out.items;
}

fn oneOf(v: []const u8, comptime set: []const []const u8) bool {
    inline for (set) |s| {
        if (std.mem.eql(u8, v, s)) return true;
    }
    return false;
}

fn hasKomira(s: []const u8) bool {
    return std.ascii.indexOfIgnoreCase(s, "komira") != null;
}

fn printable(s: []const u8) bool {
    for (s) |c| {
        if (c < 0x20 or c == 0x7f) return false;
    }
    return true;
}

/// The slugs of the catalogue whose Python form works or is partial; null
/// when the catalogue cannot be read as an array of entries.
fn shownSlugs(alloc: Allocator, catalogue: []const u8) Allocator.Error!?[]const []const u8 {
    const root = std.json.parseFromSliceLeaky(std.json.Value, alloc, catalogue, .{}) catch return null;
    if (root != .array) return null;
    var out = std.ArrayList([]const u8).empty;
    for (root.array.items) |v| {
        if (v != .object) return null;
        const slug = v.object.get("slug") orelse return null;
        if (slug != .string) return null;
        const forms = v.object.get("forms") orelse continue;
        if (forms != .object) return null;
        const py = forms.object.get("python") orelse continue;
        if (py != .object) return null;
        const st = py.object.get("status") orelse continue;
        if (st == .string and (std.mem.eql(u8, st.string, "works") or std.mem.eql(u8, st.string, "partial"))) try out.append(alloc, slug.string);
    }
    return out.items;
}

fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| {
        if (std.mem.eql(u8, x, s)) return true;
    }
    return false;
}

/// The ids of the questions, or null when they are refused.
fn readQuestions(c: *Check, in: Inputs, shown: []const []const u8) Allocator.Error!?[]const []const u8 {
    const before = c.refusals.items.len;
    const d = in.questions_display;
    const ls = try lines(c.alloc, in.questions);
    if (ls.len == 0 or !std.mem.eql(u8, ls[0], QUESTIONS_HEADER)) {
        try c.refuse("{s}:1: the header is not \"{s}\"", .{ d, QUESTIONS_HEADER });
        return null;
    }
    if (ls.len - 1 != QUESTIONS) try c.refuse("{s}: {d} questions, not {d}", .{ d, ls.len - 1, QUESTIONS });
    var ids = std.ArrayList([]const u8).empty;
    var slugs = std.ArrayList([]const u8).empty;
    for (ls[1..], 2..) |l, n| {
        const f = try fields(c.alloc, l);
        if (f.len != 4) {
            try c.refuse("{s}:{d}: {d} fields, not 4", .{ d, n, f.len });
            continue;
        }
        const want = try std.fmt.allocPrint(c.alloc, "q{d:0>2}", .{n - 1});
        if (!std.mem.eql(u8, f[0], want)) try c.refuse("{s}:{d}: the id is \"{s}\", not \"{s}\"", .{ d, n, f[0], want });
        if (!contains(shown, f[1])) {
            try c.refuse("{s}:{d}: {s} is not a catalogue entry ({s}) whose Python form works or is partial", .{ d, n, f[1], in.catalogue_display });
        } else if (contains(slugs.items, f[1])) {
            try c.refuse("{s}:{d}: {s} is asked twice", .{ d, n, f[1] });
        }
        for (f[2..], [_][]const u8{ "open", "named" }) |q, which| {
            if (q.len < 2 or q[q.len - 1] != '?' or !printable(q)) try c.refuse("{s}:{d}: the {s} question does not end \"?\"", .{ d, n, which });
        }
        if (hasKomira(f[2])) try c.refuse("{s}:{d}: the open question names komira", .{ d, n });
        if (!hasKomira(f[3])) try c.refuse("{s}:{d}: the named question does not name komira", .{ d, n });
        try ids.append(c.alloc, f[0]);
        try slugs.append(c.alloc, f[1]);
    }
    if (c.refusals.items.len > before) return null;
    return ids.items;
}

/// Whether `name` ends `/<YYYY-MM-DD>.tsv` or is that, a real day.
fn roundDate(name: []const u8) ?[]const u8 {
    const base = if (std.mem.lastIndexOfScalar(u8, name, '/')) |s| name[s + 1 ..] else name;
    if (base.len != 14 or !std.mem.endsWith(u8, base, ".tsv")) return null;
    const d = base[0..10];
    if (d[4] != '-' or d[7] != '-') return null;
    for ([_]usize{ 0, 1, 2, 3, 5, 6, 8, 9 }) |i| {
        if (!std.ascii.isDigit(d[i])) return null;
    }
    const m = std.fmt.parseInt(u8, d[5..7], 10) catch return null;
    const day = std.fmt.parseInt(u8, d[8..10], 10) catch return null;
    const y = std.fmt.parseInt(u16, d[0..4], 10) catch return null;
    if (m < 1 or m > 12 or day < 1) return null;
    const leap = (y % 4 == 0 and y % 100 != 0) or y % 400 == 0;
    const days = [_]u8{ 31, if (leap) 29 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    if (day > days[m - 1]) return null;
    return d;
}

/// One table row of the summary: the group, and its counts.
const Group = struct {
    key: [4][]const u8,
    answers: usize = 0,
    mentions: usize = 0,
    links: usize = 0,
    code: usize = 0,
    runs: usize = 0,
};

fn keyLess(_: void, a: Group, b: Group) bool {
    for (a.key, b.key) |x, y| {
        switch (std.mem.order(u8, x, y)) {
            .lt => return true,
            .gt => return false,
            .eq => {},
        }
    }
    return false;
}

fn roundLess(_: void, a: Round, b: Round) bool {
    return std.mem.lessThan(u8, roundDate(a.display) orelse a.display, roundDate(b.display) orelse b.display);
}

/// The groups of one round, or null when it is refused.
fn readRound(c: *Check, r: Round, ids: []const []const u8) Allocator.Error!?[]Group {
    const before = c.refusals.items.len;
    const d = r.display;
    if (roundDate(d) == null) {
        try c.refuse("{s}: not named <YYYY-MM-DD>.tsv after a day", .{d});
        return null;
    }
    const ls = try lines(c.alloc, r.data);
    if (ls.len == 0 or !std.mem.eql(u8, ls[0], ROUND_HEADER)) {
        try c.refuse("{s}:1: the header is not \"{s}\"", .{ d, ROUND_HEADER });
        return null;
    }
    if (ls.len == 1) {
        try c.refuse("{s}: no answer under the header", .{d});
        return null;
    }
    var groups = std.ArrayList(Group).empty;
    var seen = std.StringHashMap(usize).init(c.alloc);
    for (ls[1..], 2..) |l, n| {
        const f = try fields(c.alloc, l);
        if (f.len != 11) {
            try c.refuse("{s}:{d}: {d} fields, not 11", .{ d, n, f.len });
            continue;
        }
        const refused = c.refusals.items.len;
        if (!contains(ids, f[0])) try c.refuse("{s}:{d}: {s} is not a question id", .{ d, n, f[0] });
        if (!oneOf(f[1], &.{ "open", "named" })) try c.refuse("{s}:{d}: phrasing is \"{s}\", not open or named", .{ d, n, f[1] });
        for (f[2..4], [_][]const u8{ "assistant", "model" }) |v, which| {
            if (std.mem.trim(u8, v, " ").len == 0 or !printable(v) or std.mem.indexOfScalar(u8, v, '|') != null) try c.refuse("{s}:{d}: no {s}, or one holding `|` or a control character", .{ d, n, which });
        }
        if (!oneOf(f[4], &.{ "on", "off" })) try c.refuse("{s}:{d}: search is \"{s}\", not on or off", .{ d, n, f[4] });
        const run = std.fmt.parseInt(u32, f[5], 10) catch 0;
        if (run == 0 or f[5][0] == '0' or f[5][0] == '+') try c.refuse("{s}:{d}: run is \"{s}\", not 1, 2, ...", .{ d, n, f[5] });
        if (!oneOf(f[6], &.{ "yes", "no" })) try c.refuse("{s}:{d}: mentions is \"{s}\", not yes or no", .{ d, n, f[6] });
        if (!oneOf(f[7], &.{ "yes", "no" })) try c.refuse("{s}:{d}: links is \"{s}\", not yes or no", .{ d, n, f[7] });
        if (!oneOf(f[8], &CODES)) try c.refuse("{s}:{d}: code is \"{s}\", not one of runs, wrong-output, import-error, attribute-error, type-error, other-error, no-code", .{ d, n, f[8] });
        const mentions = std.mem.eql(u8, f[6], "yes");
        const no_code = std.mem.eql(u8, f[8], "no-code");
        if (std.mem.eql(u8, f[7], "yes") and !mentions) try c.refuse("{s}:{d}: links the site but does not name komira", .{ d, n });
        if (std.mem.eql(u8, f[6], "no") and !no_code) try c.refuse("{s}:{d}: does not name komira but has komira code \"{s}\"", .{ d, n, f[8] });
        const version_ok = if (no_code) std.mem.eql(u8, f[9], "-") else f[9].len > 0 and !std.mem.eql(u8, f[9], "-");
        if (!version_ok) try c.refuse("{s}:{d}: komira is \"{s}\": the version run, or - exactly when code is no-code", .{ d, n, f[9] });
        if (!printable(f[9]) or !printable(f[10])) try c.refuse("{s}:{d}: a control character", .{ d, n });
        if (c.refusals.items.len > refused) continue;
        const key = try std.mem.join(c.alloc, "\t", f[0..6]);
        if (seen.get(key)) |first| {
            try c.refuse("{s}:{d}: the same answer as line {d} (question, phrasing, assistant, model, search and run)", .{ d, n, first });
            continue;
        }
        try seen.put(key, n);
        const gk = [4][]const u8{ f[2], f[3], f[4], f[1] };
        const g = for (groups.items) |*x| {
            if (!keyLess({}, x.*, .{ .key = gk }) and !keyLess({}, .{ .key = gk }, x.*)) break x;
        } else blk: {
            try groups.append(c.alloc, .{ .key = gk });
            break :blk &groups.items[groups.items.len - 1];
        };
        g.answers += 1;
        if (mentions) g.mentions += 1;
        if (std.mem.eql(u8, f[7], "yes")) g.links += 1;
        if (!no_code) g.code += 1;
        if (std.mem.eql(u8, f[8], "runs")) g.runs += 1;
    }
    if (c.refusals.items.len > before) return null;
    std.mem.sort(Group, groups.items, {}, keyLess);
    return groups.items;
}

pub fn check(alloc: Allocator, in: Inputs) Allocator.Error!Result {
    var c = Check{ .alloc = alloc };
    const shown = (try shownSlugs(alloc, in.catalogue)) orelse {
        try c.refuse("{s}: not a JSON array of entries with slugs", .{in.catalogue_display});
        return .{ .refusals = c.refusals.items, .summary = "" };
    };
    const ids = (try readQuestions(&c, in, shown)) orelse return .{ .refusals = c.refusals.items, .summary = "" };
    const rounds = try alloc.dupe(Round, in.rounds);
    std.mem.sort(Round, rounds, {}, roundLess);
    var out = std.ArrayList(u8).empty;
    try out.print(alloc, "# Answers to the {d} data-task questions\n", .{QUESTIONS});
    if (rounds.len == 0) try out.appendSlice(alloc, "\nNo round yet.\n");
    for (rounds) |r| {
        const groups = (try readRound(&c, r, ids)) orelse continue;
        try out.print(alloc, "\n## {s}\n\n| Assistant | Model | Search | Phrasing | Answers | Name komira | Link the site | Hold komira code | Code runs |\n|---|---|---|---|---|---|---|---|---|\n", .{roundDate(r.display).?});
        for (groups) |g| {
            try out.print(alloc, "| {s} | {s} | {s} | {s} | {d} | {d} | {d} | {d} | {d} |\n", .{ g.key[0], g.key[1], g.key[2], g.key[3], g.answers, g.mentions, g.links, g.code, g.runs });
        }
    }
    if (c.refusals.items.len > 0) return .{ .refusals = c.refusals.items, .summary = "" };
    return .{ .refusals = &.{}, .summary = out.items };
}
