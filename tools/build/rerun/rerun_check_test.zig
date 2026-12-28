//! The cases of rerun_check (rerun_check.zig). The fixture testdata/query.json is five targets of
//! `buildrules uquery 'komira//...' --json --output-attribute '^(buck\.type|_rerun)$'` over a graph
//! made with `-c komira.rerun=komira//tools/build/bisect:flake_unit#1`; the expected texts are what
//! check.bxl printed for the same values.
const std = @import("std");
const t = std.testing;
const rc = @import("rerun_check.zig");
const Owning = @import("testkit").Owning;

const FIXTURE = @embedFile("testdata/query.json");
const FIXTURE_VALUE = "komira//tools/build/bisect:flake_unit#1";

const Harness = struct {
    arena: std.heap.ArenaAllocator,

    fn init() Harness {
        return .{ .arena = std.heap.ArenaAllocator.init(t.allocator) };
    }
    fn deinit(h: *Harness) void {
        h.arena.deinit();
    }
    fn verdict(h: *Harness, raw: []const u8, query: []const u8) !rc.Verdict {
        return rc.verdict(h.arena.allocator(), raw, query);
    }
    fn refused(h: *Harness, raw: []const u8, query: []const u8) ![]const u8 {
        return switch (try h.verdict(raw, query)) {
            .refused => |m| m,
            else => error.TestExpectedRefusal,
        };
    }
    fn parseRefusal(h: *Harness, raw: []const u8) ![]const u8 {
        return switch (try rc.parse(h.arena.allocator(), raw)) {
            .refused => |m| m,
            .runs => error.TestExpectedRefusal,
        };
    }
    /// A query of the given targets, each `{"buck.type": "r", "_rerun": <rerun>}` (no `_rerun` when null).
    fn makeQuery(h: *Harness, nodes: []const struct { []const u8, ?[]const u8 }) ![]const u8 {
        var w = std.Io.Writer.Allocating.init(h.arena.allocator());
        var s: std.json.Stringify = .{ .writer = &w.writer };
        try s.beginObject();
        for (nodes) |n| {
            try s.objectField(n[0]);
            try s.beginObject();
            try s.objectField("buck.type");
            try s.write("r");
            if (n[1]) |v| {
                try s.objectField("_rerun");
                try s.write(v);
            }
            try s.endObject();
        }
        try s.endObject();
        return w.written();
    }
};

test "the fixture: a label whose rule takes KOMIRA_RERUN is accepted with check.bxl's line" {
    var h = Harness.init();
    defer h.deinit();
    const v = try h.verdict(FIXTURE_VALUE, FIXTURE);
    try t.expectEqualStrings("rerun: komira//tools/build/bisect:flake_unit runs its test actions again with KOMIRA_RERUN=1\n", v.accepted);
}

test "the fixture: a label whose rule runs no test action is refused with check.bxl's message" {
    var h = Harness.init();
    defer h.deinit();
    try t.expectEqualStrings(
        "[komira] rerun names komira//tools/build/bisect:bisect, which runs no test action: its rule does not call rerun_env (tools/build/rerun/README.md lists the rules that do)",
        try h.refused("komira//tools/build/bisect:bisect#2", FIXTURE),
    );
}

test "the fixture: a target with no _rerun among labels that take it is refused, and nothing is printed" {
    var h = Harness.init();
    defer h.deinit();
    // check.bxl prints nothing when it fails: its lines are printed when it ends.
    const m = try h.refused("komira//tools/build/bisect:main_unit#1, komira//src/json:lib#1", FIXTURE);
    try t.expectEqualStrings("[komira] rerun names komira//src/json:lib, which runs no test action: its rule does not call rerun_env (tools/build/rerun/README.md lists the rules that do)", m);
}

test "labels are checked and printed in sorted order, each with its own n" {
    var h = Harness.init();
    defer h.deinit();
    const raw = "c//p:b#2,c//p:a#10";
    const q = try h.makeQuery(&.{ .{ "c//p:a", raw }, .{ "c//p:b", raw } });
    const v = try h.verdict(raw, q);
    try t.expectEqualStrings(
        "rerun: c//p:a runs its test actions again with KOMIRA_RERUN=10\nrerun: c//p:b runs its test actions again with KOMIRA_RERUN=2\n",
        v.accepted,
    );
}

test "a _rerun holding another value is refused: the rule reads another cell's key" {
    var h = Harness.init();
    defer h.deinit();
    const q = try h.makeQuery(&.{.{ "c//p:a", "" }});
    try t.expectEqualStrings(
        "[komira] rerun names c//p:a, which runs no test action: its rule does not call rerun_env (tools/build/rerun/README.md lists the rules that do)",
        try h.refused("c//p:a#1", q),
    );
}

test "a _rerun that is not a string is refused" {
    var h = Harness.init();
    defer h.deinit();
    const m = try h.refused("c//p:a#1", "{\"c//p:a\": {\"_rerun\": 1}}");
    try t.expect(std.mem.endsWith(u8, m, "which runs no test action: its rule does not call rerun_env (tools/build/rerun/README.md lists the rules that do)"));
}

test "the value is compared as given, surrounding space included, as the attribute holds it" {
    var h = Harness.init();
    defer h.deinit();
    const raw = " c//p:a#1 ";
    const q = try h.makeQuery(&.{.{ "c//p:a", raw }});
    try t.expectEqualStrings("rerun: c//p:a runs its test actions again with KOMIRA_RERUN=1\n", (try h.verdict(raw, q)).accepted);
}

test "a label that names nothing gets Buck2's message: a target the package lacks, a package the cell lacks" {
    var h = Harness.init();
    defer h.deinit();
    try t.expectEqualStrings(
        "Unknown target `nope` from package `komira//tools/build/bisect`.",
        try h.refused("komira//tools/build/bisect:nope#1", FIXTURE),
    );
    try t.expectEqualStrings(
        "Error loading targets in package `komira//no/such/pkg` for target `komira//no/such/pkg:t`",
        try h.refused("komira//no/such/pkg:t#1", FIXTURE),
    );
    // `komira//tools/build:` is a prefix of the cell's labels but no package of the query.
    try t.expectEqualStrings(
        "Error loading targets in package `komira//tools/build` for target `komira//tools/build:x`",
        try h.refused("komira//tools/build:x#1", FIXTURE),
    );
}

test "a label of a cell the query holds nothing of is refused, naming the graph to query" {
    var h = Harness.init();
    defer h.deinit();
    try t.expectEqualStrings(
        "[komira] rerun names tests//functional/test_weld:ok, of a cell the query holds no target of: query that cell's graph",
        try h.refused("tests//functional/test_weld:ok#1", FIXTURE),
    );
}

test "an unset value is refused with check.bxl's message, before the query is read" {
    var h = Harness.init();
    defer h.deinit();
    const want = "[komira] rerun is not set: pass -c komira.rerun='<cell>//<package>:<name>#<n>'";
    try t.expectEqualStrings(want, try h.refused("", "not json"));
    try t.expectEqualStrings(want, try h.refused(" \t\n", "not json"));
}

test "a query that is not a buildrules query's JSON object is a bad query" {
    var h = Harness.init();
    defer h.deinit();
    try t.expect((try h.verdict("c//p:a#1", "not json")) == .bad_query);
    try t.expect((try h.verdict("c//p:a#1", "[1]")) == .bad_query);
    try t.expect((try h.verdict("c//p:a#1", "{\"c//p:a\": 3}")) == .bad_query);
}

test "parse_rerun's refusals, word for word" {
    var h = Harness.init();
    defer h.deinit();
    try t.expectEqualStrings(
        "[komira] rerun = \"komira//tools/build/bisect:flake_unit\": the entry \"komira//tools/build/bisect:flake_unit\" has no `#<n>`; give `<cell>//<package>:<name>#<n>`",
        try h.parseRefusal("komira//tools/build/bisect:flake_unit"),
    );
    try t.expectEqualStrings(
        "[komira] rerun = \"a//b:c#1,,a//b:d#1\": an empty entry; give `<cell>//<package>:<name>#<n>`, comma-separated",
        try h.parseRefusal("a//b:c#1,,a//b:d#1"),
    );
    try t.expectEqualStrings("[komira] rerun = \"a//b:c#x\": the entry \"a//b:c#x\": `x` is not a whole number from 1", try h.parseRefusal("a//b:c#x"));
    try t.expectEqualStrings("[komira] rerun = \"a//b:c#0\": the entry \"a//b:c#0\": `0` is not a whole number from 1", try h.parseRefusal("a//b:c#0"));
    try t.expectEqualStrings("[komira] rerun = \"a//b:c#\": the entry \"a//b:c#\": `` is not a whole number from 1", try h.parseRefusal("a//b:c#"));
    try t.expectEqualStrings("[komira] rerun = \"a//b:c#1x\": the entry \"a//b:c#1x\": `1x` is not a whole number from 1", try h.parseRefusal("a//b:c#1x"));
    try t.expectEqualStrings(
        "[komira] rerun = \"//b:c#1\": the entry \"//b:c#1\": name the cell, as `komira//b:c` or `<cell>//b:c`",
        try h.parseRefusal("//b:c#1"),
    );
    try t.expectEqualStrings(
        "[komira] rerun = \"a//b:c[x]#1\": the entry \"a//b:c[x]#1\": name the target, without a sub-target or a configuration",
        try h.parseRefusal("a//b:c[x]#1"),
    );
    try t.expectEqualStrings(
        "[komira] rerun = \"a//b:c (cfg)#1\": the entry \"a//b:c (cfg)#1\": name the target, without a sub-target or a configuration",
        try h.parseRefusal("a//b:c (cfg)#1"),
    );
    try t.expectEqualStrings(
        "[komira] rerun = \"a//b#1\": the entry \"a//b#1\": `a//b` is not a target label `<cell>//<package>:<name>`",
        try h.parseRefusal("a//b#1"),
    );
    try t.expectEqualStrings(
        "[komira] rerun = \"a//b:c#1, a//b:c #2\": a//b:c is named twice",
        try h.parseRefusal("a//b:c#1, a//b:c #2"),
    );
}

test "a label is refused unless it is `<cell>//<package>:<name>` with _LABEL's characters" {
    const bad = [_][]const u8{
        "ab", // no `//`
        "//p:n", // no cell
        ".c//p:n", // a cell that starts with `.`
        "c!//p:n", // a character no cell holds
        "c//p", // no `:`
        "c//p:", // no name
        "c//p q:n", // a space in the package
        "c//p:n,m", // a comma in the name
        "c//p:n:m", // a second `:`
        "a/b//p:n", // a cell holding `/`
    };
    for (bad) |s| try t.expect(rc.splitLabel(s) == null);
    const p = rc.splitLabel("_c.1-x//a/b:n.zig").?;
    try t.expectEqualStrings("_c.1-x//", p.cell);
    try t.expectEqualStrings("_c.1-x//a/b", p.package);
    try t.expectEqualStrings("n.zig", p.name);
    try t.expectEqualStrings("c//", rc.splitLabel("c//:n").?.package);
}

test "a value is trimmed, and each entry, label and number in it" {
    var h = Harness.init();
    defer h.deinit();
    const runs = (try rc.parse(h.arena.allocator(), "  a//b:c # 3 ,\td//e:f#4\n")).runs;
    try t.expectEqual(@as(usize, 2), runs.len);
    try t.expectEqualStrings("a//b:c", runs[0].label);
    try t.expectEqualStrings("3", runs[0].n);
    try t.expectEqualStrings("d//e:f", runs[1].label);
    try t.expectEqualStrings("4", runs[1].n);
    // The last `#` splits the label from n.
    try t.expectEqualStrings(
        "[komira] rerun = \"a//b:c#1#2\": the entry \"a//b:c#1#2\": `a//b:c#1` is not a target label `<cell>//<package>:<name>`",
        try h.parseRefusal("a//b:c#1#2"),
    );
}

test "repr quotes as Starlark does: quotes, backslashes and control characters escaped" {
    var h = Harness.init();
    defer h.deinit();
    try t.expectEqualStrings("\"a\\\"b\\\\c\\n\\r\\t\\x01\\x7f\"", try rc.repr(h.arena.allocator(), "a\"b\\c\n\r\t\x01\x7f"));
}

fn runOf(a: std.mem.Allocator, dir: std.fs.Dir, args: []const []const u8, out: []u8, err: []u8) !struct { u8, []const u8, []const u8 } {
    var ow = std.Io.Writer.fixed(out);
    var ew = std.Io.Writer.fixed(err);
    const code = try rc.run(a, dir, args, &ow, &ew);
    return .{ code, ow.buffered(), ew.buffered() };
}

test "the command: exit 0 with the lines on stdout, 3 with the message on stderr, 1 for a query it cannot read, 2 for usage" {
    var h = Harness.init();
    defer h.deinit();
    const a = h.arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "q.json", .data = FIXTURE });
    try tmp.dir.writeFile(.{ .sub_path = "bad.json", .data = "[]" });
    var out: [4096]u8 = undefined;
    var err: [4096]u8 = undefined;

    var r = try runOf(a, tmp.dir, &.{ "--query", "q.json", "--rerun", FIXTURE_VALUE }, &out, &err);
    try t.expectEqual(@as(u8, rc.EXIT_OK), r[0]);
    try t.expectEqualStrings("rerun: komira//tools/build/bisect:flake_unit runs its test actions again with KOMIRA_RERUN=1\n", r[1]);
    try t.expectEqualStrings("", r[2]);

    r = try runOf(a, tmp.dir, &.{ "--rerun", "komira//tools/build/bisect:bisect#2", "--query", "q.json" }, &out, &err);
    try t.expectEqual(@as(u8, rc.EXIT_REFUSED), r[0]);
    try t.expectEqualStrings("", r[1]);
    try t.expectEqualStrings("[komira] rerun names komira//tools/build/bisect:bisect, which runs no test action: its rule does not call rerun_env (tools/build/rerun/README.md lists the rules that do)\n", r[2]);

    r = try runOf(a, tmp.dir, &.{ "--rerun", FIXTURE_VALUE, "--query", "missing.json" }, &out, &err);
    try t.expectEqual(@as(u8, rc.EXIT_QUERY), r[0]);
    try t.expectEqualStrings("rerun_check: cannot read missing.json: FileNotFound\n", r[2]);

    r = try runOf(a, tmp.dir, &.{ "--rerun", FIXTURE_VALUE, "--query", "bad.json" }, &out, &err);
    try t.expectEqual(@as(u8, rc.EXIT_QUERY), r[0]);
    try t.expectEqualStrings("rerun_check: bad.json is not the JSON object of a buildrules query\n", r[2]);

    const usages = [_][]const []const u8{
        &.{},
        &.{ "--rerun", "x" },
        &.{ "--rerun", "x", "--query" },
        &.{ "--rerun", "x", "--rerun", "y" },
        &.{ "--rerun", "x", "--other", "y" },
        &.{ "--query", "q.json", "--query", "q.json" },
        &.{ "--other", "x", "--query", "q.json" },
        &.{ "--rerun", "x", "--query", "q.json", "extra", "z" },
    };
    for (usages) |args| {
        r = try runOf(a, tmp.dir, args, &out, &err);
        try t.expectEqual(@as(u8, rc.EXIT_USAGE), r[0]);
        try t.expectEqualStrings(rc.USAGE, r[2]);
    }
}

test "the command: a stdout or stderr that cannot be written is an error, never a verdict" {
    var h = Harness.init();
    defer h.deinit();
    const a = h.arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "q.json", .data = FIXTURE });
    try tmp.dir.writeFile(.{ .sub_path = "bad.json", .data = "[]" });
    var big: [4096]u8 = undefined;
    var none: [0]u8 = .{};
    const cases = [_]struct { args: []const []const u8, out_fails: bool }{
        .{ .args = &.{}, .out_fails = false },
        .{ .args = &.{ "--rerun", FIXTURE_VALUE, "--query", "missing.json" }, .out_fails = false },
        .{ .args = &.{ "--rerun", FIXTURE_VALUE, "--query", "bad.json" }, .out_fails = false },
        .{ .args = &.{ "--rerun", "komira//tools/build/bisect:bisect#2", "--query", "q.json" }, .out_fails = false },
        .{ .args = &.{ "--rerun", FIXTURE_VALUE, "--query", "q.json" }, .out_fails = true },
    };
    for (cases) |c| {
        const res = if (c.out_fails) runOf(a, tmp.dir, c.args, &none, &big) else runOf(a, tmp.dir, c.args, &big, &none);
        try t.expectError(error.WriteFailed, res);
    }
}

fn verdictUnderFailures(failing: std.mem.Allocator, raw: []const u8, query: []const u8) !void {
    var owning = Owning.init(failing);
    defer owning.deinit();
    _ = try rc.verdict(owning.allocator(), raw, query);
}

fn runUnderFailures(failing: std.mem.Allocator, dir: std.fs.Dir, args: []const []const u8) !void {
    var owning = Owning.init(failing);
    defer owning.deinit();
    var out: [4096]u8 = undefined;
    var err: [4096]u8 = undefined;
    _ = try runOf(owning.allocator(), dir, args, &out, &err);
}

test "an allocation that fails at any point ends the check with OutOfMemory, never a verdict" {
    // Every allocation of the check reaches the failing allocator (Owning), and none leaks.
    const a = t.allocator;
    const raw = "c//p:b#2,c//p:a#1,c//p:c#3";
    var h = Harness.init();
    defer h.deinit();
    const q = try h.makeQuery(&.{ .{ "c//p:a", raw }, .{ "c//p:b", raw } });
    const cases = [_][2][]const u8{
        .{ raw, q }, // accepted lines, then a target the package lacks
        .{ "c//p:a#1", "{}" }, // a cell the query lacks
        .{ "c//q:a#1", q }, // a package the cell lacks
        .{ "c//p:a#1", q }, // a _rerun of another value
        .{ "c//p:a", q }, // a parse refusal
        .{ "c//p:a#1,,", q },
        .{ "c//p:a#x", q },
        .{ "//p:a#1", q },
        .{ "c//p:a[s]#1", q },
        .{ "c//p#1", q },
        .{ "c//p:a#1,c//p:a#2", q },
        .{ "c//p:a#1", "[" }, // a query that is not JSON
        .{ "a\"\\\n\r\t\x01b#x", q }, // every escape of repr
    };
    for (cases) |c| try t.checkAllAllocationFailures(a, verdictUnderFailures, .{ c[0], c[1] });
    try t.checkAllAllocationFailures(a, verdictUnderFailures, .{ FIXTURE_VALUE, FIXTURE });

    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "q.json", .data = FIXTURE });
    try t.checkAllAllocationFailures(a, runUnderFailures, .{ tmp.dir, @as([]const []const u8, &.{ "--rerun", FIXTURE_VALUE, "--query", "q.json" }) });
}
