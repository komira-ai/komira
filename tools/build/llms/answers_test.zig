//! The questions and the rounds of answers: the summary of good records,
//! and each refusal by its whole line.

const std = @import("std");
const ans = @import("answers.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;
const Allocator = std.mem.Allocator;

/// A catalogue of task-1 ... task-21 whose Python form works (task-2 is
/// partial), and a gap, task-22.
fn catalogue(a: Allocator) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    try out.appendSlice(a, "[");
    for (1..22) |i| {
        try out.print(a, "{{\"rank\": {d}, \"slug\": \"task-{d}\", \"forms\": {{\"python\": {{\"status\": \"{s}\"}}}}}},", .{ i, i, if (i == 2) "partial" else "works" });
    }
    try out.appendSlice(a, "{\"rank\": 22, \"slug\": \"task-22\", \"status\": \"gap\"}]");
    return out.items;
}

/// The questions file of `rows` (each row's fields joined by tabs).
fn questionsOf(a: Allocator, rows: []const []const u8) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    try out.print(a, "{s}\n", .{ans.QUESTIONS_HEADER});
    for (rows) |r| try out.print(a, "{s}\n", .{r});
    return out.items;
}

/// Row n (1-based) of good questions.
fn row(a: Allocator, n: usize) ![]const u8 {
    return std.fmt.allocPrint(a, "q{d:0>2}\ttask-{d}\tHow do I do task {d} in Python?\tHow do I do task {d} with komira?", .{ n, n, n, n });
}

fn goodRows(a: Allocator) ![ans.QUESTIONS][]const u8 {
    var rows: [ans.QUESTIONS][]const u8 = undefined;
    for (&rows, 1..) |*r, n| r.* = try row(a, n);
    return rows;
}

fn inputs(a: Allocator, questions: []const u8, rounds: []const ans.Round) !ans.Inputs {
    return .{
        .questions = questions,
        .questions_display = "docs/llm_answers/questions.tsv",
        .catalogue = try catalogue(a),
        .catalogue_display = "docs/tasks/catalogue.json",
        .rounds = rounds,
    };
}

fn roundOf(a: Allocator, rows: []const []const u8) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    try out.print(a, "{s}\n", .{ans.ROUND_HEADER});
    for (rows) |r| try out.print(a, "{s}\n", .{r});
    return out.items;
}

/// The refusals of checking `in`, joined by "\n"; the summary is empty.
fn refusals(a: Allocator, in: ans.Inputs) ![]const u8 {
    const r = try ans.check(a, in);
    try t.expectEqualStrings("", r.summary);
    try t.expect(r.refusals.len > 0);
    return std.mem.join(a, "\n", r.refusals);
}

test "good questions and no round: the summary says so" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = try goodRows(a);
    const r = try ans.check(a, try inputs(a, try questionsOf(a, &rows), &.{}));
    try t.expectEqual(@as(usize, 0), r.refusals.len);
    try t.expectEqualStrings("# Answers to the 20 data-task questions\n\nNo round yet.\n", r.summary);
}

test "the summary: one table per round in date order, one row per assistant, model, search and phrasing" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = try goodRows(a);
    const later = try roundOf(a, &.{
        "q01\topen\tChatGPT\tgpt-x\ton\t1\tno\tno\tno-code\t-\t",
        "q01\topen\tChatGPT\tgpt-x\ton\t2\tyes\tyes\truns\t0.4.0\tlinked the CSV page",
        "q01\tnamed\tChatGPT\tgpt-x\ton\t1\tyes\tno\tattribute-error\t0.4.0\tAttributeError: no read_xlsx",
        "q02\tnamed\tChatGPT\tgpt-x\ton\t1\tyes\tno\truns\t0.4.0\t",
        "q02\tnamed\tClaude\tm-1\toff\t1\tyes\tno\tno-code\t-\tdescribed it in words",
        "q03\tnamed\tChatGPT\tgpt-x\toff\t1\tyes\tno\twrong-output\t0.4.0\t",
    });
    const earlier = try roundOf(a, &.{"q20\topen\tGemini\tg-2\toff\t1\tno\tno\tno-code\t-\t"});
    const rounds = [_]ans.Round{
        .{ .display = "docs/llm_answers/rounds/2026-12-30.tsv", .data = later },
        .{ .display = "docs/llm_answers/rounds/2026-11-30.tsv", .data = earlier },
    };
    const r = try ans.check(a, try inputs(a, try questionsOf(a, &rows), &rounds));
    try t.expectEqual(@as(usize, 0), r.refusals.len);
    try t.expectEqualStrings(
        \\# Answers to the 20 data-task questions
        \\
        \\## 2026-11-30
        \\
        \\| Assistant | Model | Search | Phrasing | Answers | Name komira | Link the site | Hold komira code | Code runs |
        \\|---|---|---|---|---|---|---|---|---|
        \\| Gemini | g-2 | off | open | 1 | 0 | 0 | 0 | 0 |
        \\
        \\## 2026-12-30
        \\
        \\| Assistant | Model | Search | Phrasing | Answers | Name komira | Link the site | Hold komira code | Code runs |
        \\|---|---|---|---|---|---|---|---|---|
        \\| ChatGPT | gpt-x | off | named | 1 | 1 | 0 | 1 | 0 |
        \\| ChatGPT | gpt-x | on | named | 2 | 2 | 0 | 2 | 1 |
        \\| ChatGPT | gpt-x | on | open | 2 | 1 | 1 | 1 | 1 |
        \\| Claude | m-1 | off | named | 1 | 1 | 0 | 0 | 0 |
        \\
    , r.summary);
}

test "refuses questions that are not the fixed list of good rows" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const D = "docs/llm_answers/questions.tsv";
    // The header.
    try t.expectEqualStrings(D ++ ":1: the header is not \"id\tslug\topen\tnamed\"", try refusals(a, try inputs(a, "", &.{})));
    try t.expectEqualStrings(D ++ ":1: the header is not \"id\tslug\topen\tnamed\"", try refusals(a, try inputs(a, "id slug open named\n", &.{})));
    // One row too few.
    const rows = try goodRows(a);
    try t.expectEqualStrings(D ++ ": 19 questions, not 20", try refusals(a, try inputs(a, try questionsOf(a, rows[0..19]), &.{})));
    // One row changed: its line is n + 1.
    const cases = [_]struct { n: usize, row: []const u8, want: []const u8 }{
        .{ .n = 3, .row = "q03\ttask-3\tHow?", .want = D ++ ":4: 3 fields, not 4" },
        .{ .n = 3, .row = "q3\ttask-3\tHow do I?\tWith komira?", .want = D ++ ":4: the id is \"q3\", not \"q03\"" },
        .{ .n = 3, .row = "q03\ttask-22\tHow do I?\tWith komira?", .want = D ++ ":4: task-22 is not a catalogue entry (docs/tasks/catalogue.json) whose Python form works or is partial" },
        .{ .n = 3, .row = "q03\tnone\tHow do I?\tWith komira?", .want = D ++ ":4: none is not a catalogue entry (docs/tasks/catalogue.json) whose Python form works or is partial" },
        .{ .n = 3, .row = "q03\ttask-1\tHow do I?\tWith komira?", .want = D ++ ":4: task-1 is asked twice" },
        .{ .n = 3, .row = "q03\ttask-3\tHow do I\tWith komira?", .want = D ++ ":4: the open question does not end \"?\"" },
        .{ .n = 3, .row = "q03\ttask-3\tHow do I?\tWith komira", .want = D ++ ":4: the named question does not end \"?\"" },
        .{ .n = 3, .row = "q03\ttask-3\t?\tWith komira?", .want = D ++ ":4: the open question does not end \"?\"" },
        .{ .n = 3, .row = "q03\ttask-3\tHow do I?\r\tWith komira?", .want = D ++ ":4: the open question does not end \"?\"" },
        .{ .n = 3, .row = "q03\ttask-3\tHow do I with Komira?\tWith komira?", .want = D ++ ":4: the open question names komira" },
        .{ .n = 3, .row = "q03\ttask-3\tHow do I?\tWith polars?", .want = D ++ ":4: the named question does not name komira" },
    };
    for (cases) |c| {
        var changed = rows;
        changed[c.n - 1] = c.row;
        try t.expectEqualStrings(c.want, try refusals(a, try inputs(a, try questionsOf(a, &changed), &.{})));
    }
    // Any slug with a Python page is good, not only the first twenty.
    var partial = rows;
    partial[0] = "q01\ttask-21\tHow do I?\tWith komira?";
    try t.expectEqual(@as(usize, 0), (try ans.check(a, try inputs(a, try questionsOf(a, &partial), &.{}))).refusals.len);
}

test "refuses a catalogue it cannot read the slugs of" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = try goodRows(a);
    for ([_][]const u8{ "[", "{}", "[1]", "[{}]", "[{\"slug\": 1}]", "[{\"slug\": \"a\", \"forms\": 1}]", "[{\"slug\": \"a\", \"forms\": {\"python\": 1}}]" }) |cat| {
        var in = try inputs(a, try questionsOf(a, &rows), &.{});
        in.catalogue = cat;
        try t.expectEqualStrings("docs/tasks/catalogue.json: not a JSON array of entries with slugs", try refusals(a, in));
    }
}

test "refuses a round's name, header or rows that break the record's rules" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = try goodRows(a);
    const questions = try questionsOf(a, &rows);
    const R = "docs/llm_answers/rounds/2026-12-01.tsv";
    for ([_][]const u8{ "docs/llm_answers/rounds/2026-12-1.tsv", "rounds/2027-02-29.tsv", "2027-13-01.tsv", "2027-04-31.tsv", "2026-12-00.tsv", "2026-12-01.txt", "20261201.tsv", "2026-12-01x.tsv" }) |name| {
        const rounds = [_]ans.Round{.{ .display = name, .data = try roundOf(a, &.{}) }};
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "{s}: not named <YYYY-MM-DD>.tsv after a day", .{name}), try refusals(a, try inputs(a, questions, &rounds)));
    }
    // A leap day is a day.
    const leap = [_]ans.Round{.{ .display = "2028-02-29.tsv", .data = try roundOf(a, &.{"q01\topen\tGemini\tg\toff\t1\tno\tno\tno-code\t-\t"}) }};
    const empty = [_]ans.Round{.{ .display = R, .data = try roundOf(a, &.{}) }};
    try t.expectEqualStrings(R ++ ": no answer under the header", try refusals(a, try inputs(a, questions, &empty)));
    try t.expectEqual(@as(usize, 0), (try ans.check(a, try inputs(a, questions, &leap))).refusals.len);
    const no_header = [_]ans.Round{.{ .display = R, .data = "question\tphrasing\n" }};
    try t.expectEqualStrings(R ++ ":1: the header is not \"" ++ ans.ROUND_HEADER ++ "\"", try refusals(a, try inputs(a, questions, &no_header)));
    const good = "q01\tnamed\tChatGPT\tgpt-x\ton\t1\tyes\tno\truns\t0.4.0\t";
    const cases = [_][2][]const u8{
        .{ "q01\tnamed", R ++ ":2: 2 fields, not 11" },
        .{ "q21\tnamed\tChatGPT\tgpt-x\ton\t1\tyes\tno\truns\t0.4.0\t", R ++ ":2: q21 is not a question id" },
        .{ "q01\tasked\tChatGPT\tgpt-x\ton\t1\tyes\tno\truns\t0.4.0\t", R ++ ":2: phrasing is \"asked\", not open or named" },
        .{ "q01\tnamed\t \tgpt-x\ton\t1\tyes\tno\truns\t0.4.0\t", R ++ ":2: no assistant, or one holding `|` or a control character" },
        .{ "q01\tnamed\tChatGPT\tgpt|x\ton\t1\tyes\tno\truns\t0.4.0\t", R ++ ":2: no model, or one holding `|` or a control character" },
        .{ "q01\tnamed\tChatGPT\tgpt-x\tyes\t1\tyes\tno\truns\t0.4.0\t", R ++ ":2: search is \"yes\", not on or off" },
        .{ "q01\tnamed\tChatGPT\tgpt-x\ton\t0\tyes\tno\truns\t0.4.0\t", R ++ ":2: run is \"0\", not 1, 2, ..." },
        .{ "q01\tnamed\tChatGPT\tgpt-x\ton\t01\tyes\tno\truns\t0.4.0\t", R ++ ":2: run is \"01\", not 1, 2, ..." },
        .{ "q01\tnamed\tChatGPT\tgpt-x\ton\t+1\tyes\tno\truns\t0.4.0\t", R ++ ":2: run is \"+1\", not 1, 2, ..." },
        .{ "q01\tnamed\tChatGPT\tgpt-x\ton\t\tyes\tno\truns\t0.4.0\t", R ++ ":2: run is \"\", not 1, 2, ..." },
        .{ "q01\tnamed\tChatGPT\tgpt-x\ton\t1\tYes\tno\truns\t0.4.0\t", R ++ ":2: mentions is \"Yes\", not yes or no" },
        .{ "q01\tnamed\tChatGPT\tgpt-x\ton\t1\tyes\t1\truns\t0.4.0\t", R ++ ":2: links is \"1\", not yes or no" },
        .{ "q01\tnamed\tChatGPT\tgpt-x\ton\t1\tyes\tno\tran\t0.4.0\t", R ++ ":2: code is \"ran\", not one of runs, wrong-output, import-error, attribute-error, type-error, other-error, no-code" },
        .{ "q01\topen\tChatGPT\tgpt-x\ton\t1\tno\tyes\tno-code\t-\t", R ++ ":2: links the site but does not name komira" },
        .{ "q01\topen\tChatGPT\tgpt-x\ton\t1\tno\tno\truns\t0.4.0\t", R ++ ":2: does not name komira but has komira code \"runs\"" },
        .{ "q01\tnamed\tChatGPT\tgpt-x\ton\t1\tyes\tno\truns\t-\t", R ++ ":2: komira is \"-\": the version run, or - exactly when code is no-code" },
        .{ "q01\tnamed\tChatGPT\tgpt-x\ton\t1\tyes\tno\tno-code\t0.4.0\t", R ++ ":2: komira is \"0.4.0\": the version run, or - exactly when code is no-code" },
        .{ "q01\tnamed\tChatGPT\tgpt-x\ton\t1\tyes\tno\truns\t0.4.0\ta\x01b", R ++ ":2: a control character" },
        .{ "q01\tnamed\tChatGPT\tgpt-x\ton\t1\tyes\tno\truns\t0.4.0\tend\r", R ++ ":2: a control character" },
    };
    for (cases) |c| {
        const rounds = [_]ans.Round{.{ .display = R, .data = try roundOf(a, &.{ c[0], good }) }};
        try t.expectEqualStrings(c[1], try refusals(a, try inputs(a, questions, &rounds)));
    }
    // The same answer twice; and one row with every field wrong reports each.
    const twice = [_]ans.Round{.{ .display = R, .data = try roundOf(a, &.{ good, "q02\topen\tGemini\tg\toff\t1\tno\tno\tno-code\t-\t", good }) }};
    try t.expectEqualStrings(R ++ ":4: the same answer as line 2 (question, phrasing, assistant, model, search and run)", try refusals(a, try inputs(a, questions, &twice)));
    const all = [_]ans.Round{.{ .display = R, .data = try roundOf(a, &.{"x\ty\t\t\tz\t0\tm\tn\tc\t\t"}) }};
    try t.expectEqualStrings(R ++ ":2: x is not a question id\n" ++
        R ++ ":2: phrasing is \"y\", not open or named\n" ++
        R ++ ":2: no assistant, or one holding `|` or a control character\n" ++
        R ++ ":2: no model, or one holding `|` or a control character\n" ++
        R ++ ":2: search is \"z\", not on or off\n" ++
        R ++ ":2: run is \"0\", not 1, 2, ...\n" ++
        R ++ ":2: mentions is \"m\", not yes or no\n" ++
        R ++ ":2: links is \"n\", not yes or no\n" ++
        R ++ ":2: code is \"c\", not one of runs, wrong-output, import-error, attribute-error, type-error, other-error, no-code\n" ++
        R ++ ":2: komira is \"\": the version run, or - exactly when code is no-code", try refusals(a, try inputs(a, questions, &all)));
}

test "a refused round refuses the check, and the other rounds' refusals are reported too" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = try goodRows(a);
    const rounds = [_]ans.Round{
        .{ .display = "2026-12-01.tsv", .data = "bad\n" },
        .{ .display = "2026-12-02.tsv", .data = try roundOf(a, &.{"q01\topen"}) },
    };
    try t.expectEqualStrings("2026-12-01.tsv:1: the header is not \"" ++ ans.ROUND_HEADER ++ "\"\n2026-12-02.tsv:2: 2 fields, not 11", try refusals(a, try inputs(a, try questionsOf(a, &rows), &rounds)));
}

test "refused questions stop the check before the rounds" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rounds = [_]ans.Round{.{ .display = "bad-name", .data = "" }};
    try t.expectEqualStrings("docs/llm_answers/questions.tsv:1: the header is not \"id\tslug\topen\tnamed\"", try refusals(a, try inputs(a, "x\n", &rounds)));
}
