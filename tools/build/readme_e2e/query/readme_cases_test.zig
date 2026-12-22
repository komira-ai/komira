//! The cases of readme_cases.zig, the twin of cases.bxl:run. The fixture testdata/taken_query.json
//! is the output of `buildrules uquery komira//release/staged_set:taken --json --output-attribute
//! '^(buck\.type|buck\.deps)$'` over the graph of `buck2 uquery //...`, uncut (one target). The
//! data rows are STAGED as release/readme_e2e/staged_choice.bzl holds it, the table cases.bxl
//! judges. The expected texts are the format strings of `_staged_findings` and `_run`, built the
//! same way.
const std = @import("std");
const t = std.testing;
const rc = @import("readme_cases.zig");
const twinkit = @import("twinkit");
const Owning = @import("testkit").Owning;

const FIXTURE = @embedFile("testdata/taken_query.json");
const STAGED = "staged\tassembled\t//release/readme_e2e:staged\nstaged\tstage\t//release/staged_set:taken\n";
const SET_DEP = "\"komira//release/staged_set:set\"";
const E2E_DEP = "komira//tools/build/readme_e2e:readme_e2e";

const Result = struct { code: u8, out: []const u8, err: []const u8 };

/// The command line `args` over a directory holding the data file and the query `taken`.
fn runIn(a: std.mem.Allocator, dir: std.fs.Dir, args: []const []const u8, out: []u8, err: []u8) !Result {
    var ow = std.Io.Writer.fixed(out);
    var ew = std.Io.Writer.fixed(err);
    const code = try twinkit.run(a, dir, rc.twin, args, &ow, &ew);
    return .{ .code = code, .out = ow.buffered(), .err = ew.buffered() };
}

fn answerOver(a: std.mem.Allocator, data: []const u8, query: []const u8) !Result {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "data.tsv", .data = data });
    try tmp.dir.writeFile(.{ .sub_path = "taken.json", .data = query });
    const out = try a.alloc(u8, 4096);
    const err = try a.alloc(u8, 4096);
    const r = try runIn(a, tmp.dir, &.{ "answer", "--data", "data.tsv", "--query", "taken=taken.json" }, out, err);
    return .{ .code = r.code, .out = try a.dupe(u8, r.out), .err = try a.dupe(u8, r.err) };
}

fn withDep(a: std.mem.Allocator, to: []const u8) ![]const u8 {
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, FIXTURE, SET_DEP));
    return std.mem.replaceOwned(u8, a, FIXTURE, SET_DEP, to);
}

fn expectRefused(r: Result, text: []const u8) !void {
    try t.expectEqual(@as(u8, twinkit.EXIT_REFUSED), r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings(text, r.err);
}

fn expectBad(r: Result, text: []const u8) !void {
    try t.expectEqual(@as(u8, twinkit.EXIT_INPUT), r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings(text, r.err);
}

const STAGE_TEXT = "`stage` names {s}, not //release/staged_set:taken: each e2e target would upload the files mopm stage wrote itself";
const ASSEMBLED_TEXT = "`assembled` names {s}, not //release/readme_e2e:staged";
const DEPS_TEXT = "komira//release/staged_set:taken does not take komira//release/staged_set:set (its direct deps: {s})";

test "the committed table and the real :taken target are accepted with cases.bxl's line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try answerOver(arena.allocator(), STAGED, FIXTURE);
    try t.expectEqual(@as(u8, twinkit.EXIT_OK), r.code);
    try t.expectEqualStrings("readme_e2e cases: all passed\n", r.out);
    try t.expectEqualStrings("", r.err);
}

test "the query it declares is :taken of cell komira with its type and deps" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "data.tsv", .data = "" });
    var out: [512]u8 = undefined;
    var err: [512]u8 = undefined;
    const r = try runIn(t.allocator, tmp.dir, &.{ "queries", "--data", "data.tsv" }, &out, &err);
    try t.expectEqual(@as(u8, twinkit.EXIT_OK), r.code);
    try t.expectEqualStrings("taken\tkomira\t^(buck\\.type|buck\\.deps)$\tkomira//release/staged_set:taken\n", r.out);
}

test "a stage that names the checkout's files is refused with the finding's exact text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = "staged\tassembled\t//release/readme_e2e:staged\nstaged\tstage\t//release/staged_set:set\n";
    const r = try answerOver(a, data, FIXTURE);
    try expectRefused(r, try std.fmt.allocPrint(a, "1 case(s) failed:\n  " ++ STAGE_TEXT ++ "\n", .{"\"//release/staged_set:set\""}));
}

test "an assembled that moved is refused, and a quote in it is escaped as Starlark prints it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = "staged\tassembled\t//x:\"y\"\nstaged\tstage\t//release/staged_set:taken\n";
    const r = try answerOver(a, data, FIXTURE);
    try expectRefused(r, try std.fmt.allocPrint(a, "1 case(s) failed:\n  " ++ ASSEMBLED_TEXT ++ "\n", .{"\"//x:\\\"y\\\"\""}));
}

test "a :taken that no longer takes :set is refused naming its direct deps as a Starlark list" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try answerOver(a, STAGED, try withDep(a, "\"komira//x:y\""));
    try expectRefused(r, try std.fmt.allocPrint(a, "1 case(s) failed:\n  " ++ DEPS_TEXT ++ "\n", .{"[\"komira//x:y\", \"" ++ E2E_DEP ++ "\"]"}));
}

test "a :taken with no deps is refused with an empty list" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const q =
        \\{"komira//release/staged_set:taken": {"buck.type": "_readme_e2e_take", "buck.deps": []}}
    ;
    const r = try answerOver(a, STAGED, q);
    try expectRefused(r, try std.fmt.allocPrint(a, "1 case(s) failed:\n  " ++ DEPS_TEXT ++ "\n", .{"[]"}));
}

test "a table with no stage or assembled key reads them as None, and every finding is listed in order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const q =
        \\{"komira//release/staged_set:taken": {"buck.deps": []}}
    ;
    const r = try answerOver(a, "", q);
    try expectRefused(r, try std.fmt.allocPrint(a, "3 case(s) failed:\n  " ++ STAGE_TEXT ++ "\n  " ++ ASSEMBLED_TEXT ++ "\n  " ++ DEPS_TEXT ++ "\n", .{ "None", "None", "[]" }));
}

test "a table missing only the assembled key is refused with None for it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try answerOver(a, "staged\tstage\t//release/staged_set:taken\n", FIXTURE);
    try expectRefused(r, try std.fmt.allocPrint(a, "1 case(s) failed:\n  " ++ ASSEMBLED_TEXT ++ "\n", .{"None"}));
}

test "inputs that are not what the twin reads are named and exit 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectBad(try answerOver(a, "staged\tstage\n", FIXTURE), "readme_e2e_cases_check: a `staged` row has 1 fields, not <key> and <value>\n");
    try expectBad(try answerOver(a, STAGED, "{"), "readme_e2e_cases_check: the query taken is not JSON\n");
    try expectBad(try answerOver(a, STAGED, "{}"), "readme_e2e_cases_check: the query taken does not hold komira//release/staged_set:taken\n");
    try expectBad(try answerOver(a, STAGED, "{\"komira//release/staged_set:taken\": {}}"), "readme_e2e_cases_check: the query taken gives komira//release/staged_set:taken no buck.deps\n");
    try expectBad(try answerOver(a, STAGED, "{\"komira//release/staged_set:taken\": {\"buck.deps\": \"x\"}}"), "readme_e2e_cases_check: the buck.deps of komira//release/staged_set:taken is not a list of strings\n");

    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "data.tsv", .data = STAGED });
    var out: [512]u8 = undefined;
    var err: [512]u8 = undefined;
    const r = try runIn(a, tmp.dir, &.{ "answer", "--data", "data.tsv" }, &out, &err);
    try expectBad(r, "readme_e2e_cases_check: no --query taken=<file> was given\n");
}

test "starlark's repr of a string and of a list of strings" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("None", try rc.repr(a, null));
    try t.expectEqualStrings("\"plain\"", try rc.repr(a, "plain"));
    try t.expectEqualStrings("\"a\\\"b\\\\c\\nd\\re\\tf\\x01g\\x0bh\\x7fi\"", try rc.repr(a, "a\"b\\c\nd\re\tf\x01g\x0bh\x7fi"));
    try t.expectEqualStrings("[]", try rc.reprList(a, &.{}));
    try t.expectEqualStrings("[\"a\", \"b\"]", try rc.reprList(a, &.{ "a", "b" }));
}

fn answerUnderFailures(failing: std.mem.Allocator, data: []const u8, query: []const u8) !void {
    var owning = Owning.init(failing);
    defer owning.deinit();
    const a = owning.allocator();
    var c: twinkit.Ctx = .{ .a = a, .dir = std.fs.cwd() };
    c.data = (try twinkit.Data.parse(a, data)).?;
    c.inputs = &.{.{ .name = "taken", .text = query }};
    _ = rc.twin.answer(&c) catch |e| switch (e) {
        error.BadInput => return,
        error.OutOfMemory => return e,
    };
}

test "an allocation that fails at any point ends the answer with OutOfMemory, never a verdict" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][2][]const u8{
        .{ STAGED, FIXTURE },
        .{ "", FIXTURE },
        .{ STAGED, try withDep(a, "\"komira//x:y\"") },
        .{ "staged\tstage\n", FIXTURE },
        .{ STAGED, "{}" },
    };
    for (cases) |c| try t.checkAllAllocationFailures(t.allocator, answerUnderFailures, .{ c[0], c[1] });
}

fn reprUnderFailures(failing: std.mem.Allocator) !void {
    var owning = Owning.init(failing);
    defer owning.deinit();
    const a = owning.allocator();
    try t.expectEqualStrings("\"a\\\"b\\x01\"", try rc.repr(a, "a\"b\x01"));
    try t.expectEqualStrings("[\"p\", \"q\"]", try rc.reprList(a, &.{ "p", "q" }));
    const found = try rc.findings(a, "x", "y", &.{"p"});
    try t.expectEqual(@as(usize, 3), found.len);
}

test "an allocation that fails at any point of a repr, a list's repr or the findings ends with OutOfMemory" {
    try t.checkAllAllocationFailures(t.allocator, reprUnderFailures, .{});
}
