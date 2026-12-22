//! The cases of no_gate_check (no_gate_check.zig). The fixture testdata/no_gate_query.json is the
//! output of `buildrules uquery 'komira//...' --json --output-attribute '^(buck\.type|buck\.deps|coverage_gate)$'`
//! over a graph made with `-c komira.coverage=true`, cut to the targets the gate's directory reaches
//! within the cell and those of the ledger's packages. The expected texts are what no_gate.bxl
//! printed over the same tree: with the ledger as policy.bzl holds it, and with its row for json
//! deleted.
const std = @import("std");
const t = std.testing;
const ng = @import("no_gate_check.zig");
const Owning = @import("testkit").Owning;

const FIXTURE = @embedFile("testdata/no_gate_query.json");
const JSON = "komira//src/json:json";
const COVCHECK = "komira//tools/build/coverage:covcheck";

/// A small graph: the gate's directory reaches `komira//a:lib` (which depends back on it), and a
/// label of another cell; the library's gate is waited for by its conda package, and by a target
/// of another package, which is not a user.
const SMALL =
    \\{
    \\ "komira//tools/build/coverage:cov_gate": {"buck.type": "d", "buck.deps": ["komira//a:lib", "toolchains//:x"]},
    \\ "komira//a:lib": {"buck.type": "mojo_library_rule", "buck.deps": ["komira//tools/build/coverage:cov_gate", "komira//a:tool"], "coverage_gate": null},
    \\ "komira//a:tool": {"buck.deps": []},
    \\ "komira//a:lib_cov_gate": {"buck.type": "g", "buck.deps": ["komira//a:lib"]},
    \\ "komira//a:lib_conda": {"buck.type": "c", "buck.deps": ["komira//a:lib_cov_gate"]},
    \\ "komira//a/sub:x": {"buck.type": "c", "buck.deps": ["komira//a:lib_cov_gate"]}
    \\}
;

const SMALL_ACCEPTED = "no_gate: the 1 libraries of the ledger are within its frozen list and exactly the Mojo libraries komira//tools/build/coverage:cov_gate depends on (komira//a:lib); none has a gate of its own; each one's `<name>_cov_gate` is waited for by its conda package (komira//a:lib_conda)\n";

const Harness = struct {
    arena: std.heap.ArenaAllocator,

    fn init() Harness {
        return .{ .arena = std.heap.ArenaAllocator.init(t.allocator) };
    }
    fn deinit(h: *Harness) void {
        h.arena.deinit();
    }
    fn ledger(h: *Harness, text: []const u8) !ng.Ledger {
        return (try ng.parseLedger(h.arena.allocator(), text)) orelse error.TestBadLedger;
    }
    fn verdict(h: *Harness, q: []const u8, ledger_text: []const u8) !ng.Verdict {
        return ng.verdict(h.arena.allocator(), q, try h.ledger(ledger_text));
    }
    fn refused(h: *Harness, q: []const u8, ledger_text: []const u8) ![]const u8 {
        return switch (try h.verdict(q, ledger_text)) {
            .refused => |m| m,
            else => error.TestExpectedRefusal,
        };
    }
    fn badInput(h: *Harness, q: []const u8, ledger_text: []const u8) ![]const u8 {
        return switch (try h.verdict(q, ledger_text)) {
            .bad_input => |m| m,
            else => error.TestExpectedBadInput,
        };
    }
    /// SMALL with `from` replaced by `to`, once.
    fn small(h: *Harness, from: []const u8, to: []const u8) ![]const u8 {
        try t.expectEqual(@as(usize, 1), std.mem.count(u8, SMALL, from));
        return std.mem.replaceOwned(u8, h.arena.allocator(), SMALL, from, to);
    }
};

const POLICY = "ledger\t" ++ JSON ++ "\nledger\t" ++ COVCHECK ++ "\nceiling\t" ++ JSON ++ "\nceiling\t" ++ COVCHECK ++ "\n";
const SMALL_LEDGER = "ledger\tkomira//a:lib\nceiling\tkomira//a:lib\n";

test "the fixture: a ledger row whose library left the closure is refused with no_gate.bxl's message" {
    var h = Harness.init();
    defer h.deinit();
    try t.expectEqualStrings(
        "no_gate: the ledger COVERAGE_NO_GATE (tools/build/coverage/policy.bzl) must name exactly the Mojo libraries komira//tools/build/coverage:cov_gate depends on (komira//tools/build/coverage:covcheck); rows naming no library of that closure (delete them): komira//src/json:json; ",
        try h.refused(FIXTURE, POLICY),
    );
}

test "the fixture: the ledger without that row is accepted with no_gate.bxl's line" {
    var h = Harness.init();
    defer h.deinit();
    const v = try h.verdict(FIXTURE, "ledger\t" ++ COVCHECK ++ "\nceiling\t" ++ JSON ++ "\nceiling\t" ++ COVCHECK ++ "\n");
    try t.expectEqualStrings(
        "no_gate: the 1 libraries of the ledger are within its frozen list and exactly the Mojo libraries komira//tools/build/coverage:cov_gate depends on (komira//tools/build/coverage:covcheck); none has a gate of its own; each one's `<name>_cov_gate` is waited for by its conda package (komira//tools/build/coverage:covcheck_conda)\n",
        v.accepted,
    );
}

test "a ledger row outside the frozen list is refused first: the ledger only shrinks" {
    var h = Harness.init();
    defer h.deinit();
    try t.expectEqualStrings(
        "no_gate: the ledger COVERAGE_NO_GATE (tools/build/coverage/policy.bzl) only shrinks; these rows are not in its frozen list COVERAGE_NO_GATE_CEILING (tools/build/coverage/policy.bzl): komira//b:x, komira//c:y. Rather than add one, keep the library out of covcheck's closure",
        try h.refused("not json", "ledger\tkomira//c:y\nledger\tkomira//a:lib\nledger\tkomira//b:x\nceiling\tkomira//a:lib\n"),
    );
}

test "the walk stays in the cell, follows a cycle once, and the library is accepted" {
    var h = Harness.init();
    defer h.deinit();
    try t.expectEqualStrings(SMALL_ACCEPTED, (try h.verdict(SMALL, SMALL_LEDGER)).accepted);
}

test "a library of the closure with no row is refused, alone and beside a stale row" {
    var h = Harness.init();
    defer h.deinit();
    try t.expectEqualStrings(
        "no_gate: the ledger COVERAGE_NO_GATE (tools/build/coverage/policy.bzl) must name exactly the Mojo libraries komira//tools/build/coverage:cov_gate depends on (komira//a:lib); libraries of that closure with no row (give each one, with its reason): komira//a:lib",
        try h.refused(SMALL, ""),
    );
    try t.expectEqualStrings(
        "no_gate: the ledger COVERAGE_NO_GATE (tools/build/coverage/policy.bzl) must name exactly the Mojo libraries komira//tools/build/coverage:cov_gate depends on (komira//a:lib); rows naming no library of that closure (delete them): komira//z:old; libraries of that closure with no row (give each one, with its reason): komira//a:lib",
        try h.refused(SMALL, "ledger\tkomira//z:old\nceiling\tkomira//z:old\n"),
    );
}

test "a library of the ledger with a gate of its own is refused; a null or absent coverage_gate is none" {
    var h = Harness.init();
    defer h.deinit();
    try t.expectEqualStrings(
        "no_gate: these libraries are in the ledger but have a coverage gate of their own: komira//a:lib",
        try h.refused(try h.small("\"coverage_gate\": null", "\"coverage_gate\": \"komira//a:gate\""), SMALL_LEDGER),
    );
    const absent = try h.small(", \"coverage_gate\": null", "");
    try t.expectEqualStrings(SMALL_ACCEPTED, (try h.verdict(absent, SMALL_LEDGER)).accepted);
}

test "a library whose `<name>_cov_gate` does not exist gets Buck2's message for the query" {
    var h = Harness.init();
    defer h.deinit();
    const q = try h.small("\"komira//a:lib_cov_gate\": {\"buck.type\": \"g\", \"buck.deps\": [\"komira//a:lib\"]},", "");
    try t.expectEqualStrings("Unknown target `lib_cov_gate` from package `komira//a`.", try h.refused(q, SMALL_LEDGER));
}

test "a gate no conda package waits for is refused, naming what in its package does" {
    var h = Harness.init();
    defer h.deinit();
    const q = try h.small("\"komira//a:lib_conda\": {\"buck.type\": \"c\", \"buck.deps\": [\"komira//a:lib_cov_gate\"]}", "\"komira//a:lib_conda\": {\"buck.type\": \"c\", \"buck.deps\": [\"komira//a:lib\"]}, \"komira//a:other\": {\"buck.deps\": [\"komira//a:lib_cov_gate\"]}");
    try t.expectEqualStrings(
        "no_gate: komira//a:lib's gate komira//a:lib_cov_gate has no conda package waiting for it (komira//a:lib_cov_gate, komira//a:other in its package depend on it); a library of the ledger is gated at what ships",
        try h.refused(q, SMALL_LEDGER),
    );
}

test "a query no_gate_check cannot read is a bad input, named" {
    var h = Harness.init();
    defer h.deinit();
    try t.expectEqualStrings("the query is not JSON", try h.badInput("{", SMALL_LEDGER));
    try t.expectEqualStrings("the query is not a JSON object", try h.badInput("[]", SMALL_LEDGER));
    try t.expectEqualStrings("the query holds no komira//tools/build/coverage:cov_gate", try h.badInput("{}", SMALL_LEDGER));
    try t.expectEqualStrings(
        "the attributes of komira//tools/build/coverage:cov_gate are not an object",
        try h.badInput("{\"komira//tools/build/coverage:cov_gate\": 1}", SMALL_LEDGER),
    );
    try t.expectEqualStrings(
        "the attributes of komira//a:tool are not an object",
        try h.badInput(try h.small("\"komira//a:tool\": {\"buck.deps\": []}", "\"komira//a:tool\": []"), SMALL_LEDGER),
    );
    try t.expectEqualStrings(
        "komira//a:lib depends on komira//a:tool, which the query does not hold",
        try h.badInput(try h.small("\"komira//a:tool\": {\"buck.deps\": []},", ""), SMALL_LEDGER),
    );
    try t.expectEqualStrings(
        "the buck.deps of komira//a:tool are not a list of labels",
        try h.badInput(try h.small("\"komira//a:tool\": {\"buck.deps\": []}", "\"komira//a:tool\": {\"buck.deps\": \"x\"}"), SMALL_LEDGER),
    );
    try t.expectEqualStrings(
        "the buck.deps of komira//a:tool are not a list of labels",
        try h.badInput(try h.small("\"komira//a:tool\": {\"buck.deps\": []}", "\"komira//a:tool\": {\"buck.deps\": [1]}"), SMALL_LEDGER),
    );
    // The scan of the library's package for the gate's users reads every target of it.
    try t.expectEqualStrings(
        "the attributes of komira//a:lib_conda are not an object",
        try h.badInput(try h.small("\"komira//a:lib_conda\": {\"buck.type\": \"c\", \"buck.deps\": [\"komira//a:lib_cov_gate\"]}", "\"komira//a:lib_conda\": null"), SMALL_LEDGER),
    );
    try t.expectEqualStrings(
        "the buck.deps of komira//a:lib_conda are not a list of labels",
        try h.badInput(try h.small("\"komira//a:lib_conda\": {\"buck.type\": \"c\", \"buck.deps\": [\"komira//a:lib_cov_gate\"]}", "\"komira//a:lib_conda\": {\"buck.deps\": {}}"), SMALL_LEDGER),
    );
}

test "a target with no buck.type or no buck.deps is no library and depends on nothing" {
    var h = Harness.init();
    defer h.deinit();
    const q = try h.small("\"komira//a:tool\": {\"buck.deps\": []}", "\"komira//a:tool\": {\"buck.type\": 3}");
    try t.expectEqualStrings(SMALL_ACCEPTED, (try h.verdict(q, SMALL_LEDGER)).accepted);
}

test "the ledger file: its lines, blank lines skipped, and each line it refuses" {
    var h = Harness.init();
    defer h.deinit();
    const a = h.arena.allocator();
    const l = (try ng.parseLedger(a, "\nledger\tc//p:a\n\nceiling\tc//p:a\nceiling\tc//q/r:b\n")).?;
    try t.expectEqual(@as(usize, 1), l.rows.len);
    try t.expectEqualStrings("c//p:a", l.rows[0].label);
    try t.expectEqualStrings("c//p", l.rows[0].package);
    try t.expectEqual(@as(usize, 2), l.ceiling.len);
    const bad = [_][]const u8{
        "ledger c//p:a", // no tab
        "row\tc//p:a", // an unknown kind
        "ledger\tc/p:a", // no `//`
        "ledger\tc//p", // no `:`
        "ledger\tc:x//p", // the `:` before the `//`
        "ledger\tc//p:", // no name
    };
    for (bad) |line| try t.expect((try ng.parseLedger(a, line)) == null);
}

fn runOf(a: std.mem.Allocator, dir: std.fs.Dir, args: []const []const u8, out: []u8, err: []u8) !struct { u8, []const u8, []const u8 } {
    var ow = std.Io.Writer.fixed(out);
    var ew = std.Io.Writer.fixed(err);
    const code = try ng.run(a, dir, args, &ow, &ew);
    return .{ code, ow.buffered(), ew.buffered() };
}

fn files(dir: std.fs.Dir) !void {
    try dir.writeFile(.{ .sub_path = "q.json", .data = SMALL });
    try dir.writeFile(.{ .sub_path = "ledger.tsv", .data = SMALL_LEDGER });
    try dir.writeFile(.{ .sub_path = "empty.tsv", .data = "" });
    try dir.writeFile(.{ .sub_path = "bad.tsv", .data = "nope\n" });
    try dir.writeFile(.{ .sub_path = "bad.json", .data = "[]" });
}

test "the command: exit 0 with the line on stdout, 3 with the message on stderr, 1 for an input it cannot read, 2 for usage" {
    var h = Harness.init();
    defer h.deinit();
    const a = h.arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try files(tmp.dir);
    var out: [4096]u8 = undefined;
    var err: [4096]u8 = undefined;

    var r = try runOf(a, tmp.dir, &.{ "--ledger", "ledger.tsv", "--query", "q.json" }, &out, &err);
    try t.expectEqual(@as(u8, ng.EXIT_OK), r[0]);
    try t.expectEqualStrings(SMALL_ACCEPTED, r[1]);
    try t.expectEqualStrings("", r[2]);

    r = try runOf(a, tmp.dir, &.{ "--query", "q.json", "--ledger", "empty.tsv" }, &out, &err);
    try t.expectEqual(@as(u8, ng.EXIT_REFUSED), r[0]);
    try t.expectEqualStrings("", r[1]);
    try t.expectEqualStrings("no_gate: the ledger COVERAGE_NO_GATE (tools/build/coverage/policy.bzl) must name exactly the Mojo libraries komira//tools/build/coverage:cov_gate depends on (komira//a:lib); libraries of that closure with no row (give each one, with its reason): komira//a:lib\n", r[2]);

    r = try runOf(a, tmp.dir, &.{ "--query", "missing.json", "--ledger", "ledger.tsv" }, &out, &err);
    try t.expectEqual(@as(u8, ng.EXIT_INPUT), r[0]);
    try t.expectEqualStrings("no_gate_check: cannot read missing.json: FileNotFound\n", r[2]);

    r = try runOf(a, tmp.dir, &.{ "--query", "q.json", "--ledger", "missing.tsv" }, &out, &err);
    try t.expectEqual(@as(u8, ng.EXIT_INPUT), r[0]);
    try t.expectEqualStrings("no_gate_check: cannot read missing.tsv: FileNotFound\n", r[2]);

    r = try runOf(a, tmp.dir, &.{ "--query", "q.json", "--ledger", "bad.tsv" }, &out, &err);
    try t.expectEqual(@as(u8, ng.EXIT_INPUT), r[0]);
    try t.expectEqualStrings("no_gate_check: bad.tsv: each line is `ledger<TAB><label>` or `ceiling<TAB><label>`\n", r[2]);

    r = try runOf(a, tmp.dir, &.{ "--query", "bad.json", "--ledger", "ledger.tsv" }, &out, &err);
    try t.expectEqual(@as(u8, ng.EXIT_INPUT), r[0]);
    try t.expectEqualStrings("no_gate_check: bad.json: the query is not a JSON object\n", r[2]);

    const usages = [_][]const []const u8{
        &.{},
        &.{ "--query", "q.json" },
        &.{ "--query", "q.json", "--query", "q.json" },
        &.{ "--ledger", "l", "--ledger", "l" },
        &.{ "--other", "x", "--ledger", "l" },
        &.{ "--query", "q.json", "--ledger", "l", "x", "y" },
    };
    for (usages) |args| {
        r = try runOf(a, tmp.dir, args, &out, &err);
        try t.expectEqual(@as(u8, ng.EXIT_USAGE), r[0]);
        try t.expectEqualStrings(ng.USAGE, r[2]);
    }
}

test "the command: a stdout or stderr that cannot be written is an error, never a verdict" {
    var h = Harness.init();
    defer h.deinit();
    const a = h.arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try files(tmp.dir);
    var big: [4096]u8 = undefined;
    var none: [0]u8 = .{};
    const cases = [_]struct { args: []const []const u8, out_fails: bool }{
        .{ .args = &.{}, .out_fails = false },
        .{ .args = &.{ "--query", "missing.json", "--ledger", "ledger.tsv" }, .out_fails = false },
        .{ .args = &.{ "--query", "q.json", "--ledger", "bad.tsv" }, .out_fails = false },
        .{ .args = &.{ "--query", "bad.json", "--ledger", "ledger.tsv" }, .out_fails = false },
        .{ .args = &.{ "--query", "q.json", "--ledger", "empty.tsv" }, .out_fails = false },
        .{ .args = &.{ "--query", "q.json", "--ledger", "ledger.tsv" }, .out_fails = true },
    };
    for (cases) |c| {
        const res = if (c.out_fails) runOf(a, tmp.dir, c.args, &none, &big) else runOf(a, tmp.dir, c.args, &big, &none);
        try t.expectError(error.WriteFailed, res);
    }
}

fn verdictUnderFailures(failing: std.mem.Allocator, q: []const u8, ledger_text: []const u8) !void {
    var owning = Owning.init(failing);
    defer owning.deinit();
    const a = owning.allocator();
    const l = (try ng.parseLedger(a, ledger_text)).?;
    _ = try ng.verdict(a, q, l);
}

fn runUnderFailures(failing: std.mem.Allocator, dir: std.fs.Dir, args: []const []const u8) !void {
    var owning = Owning.init(failing);
    defer owning.deinit();
    var out: [4096]u8 = undefined;
    var err: [4096]u8 = undefined;
    _ = try runOf(owning.allocator(), dir, args, &out, &err);
}

test "an allocation that fails at any point ends the check with OutOfMemory, never a verdict" {
    var h = Harness.init();
    defer h.deinit();
    const no_conda = try h.small("\"komira//a:lib_conda\": {\"buck.type\": \"c\", \"buck.deps\": [\"komira//a:lib_cov_gate\"]}", "\"komira//a:lib_conda\": {\"buck.deps\": []}");
    const gated = try h.small("\"coverage_gate\": null", "\"coverage_gate\": \"x\"");
    const no_gate = try h.small("\"komira//a:lib_cov_gate\": {\"buck.type\": \"g\", \"buck.deps\": [\"komira//a:lib\"]},", "");
    const cases = [_][2][]const u8{
        .{ SMALL, SMALL_LEDGER },
        .{ SMALL, "ledger\tkomira//z:old\nceiling\tkomira//z:old\n" },
        .{ SMALL, "ledger\tkomira//z:old\n" },
        .{ no_conda, SMALL_LEDGER },
        .{ gated, SMALL_LEDGER },
        .{ no_gate, SMALL_LEDGER },
        .{ "{", SMALL_LEDGER },
        .{ "{}", SMALL_LEDGER },
        .{ try h.small("\"komira//a:tool\": {\"buck.deps\": []},", ""), SMALL_LEDGER },
    };
    for (cases) |c| try t.checkAllAllocationFailures(t.allocator, verdictUnderFailures, .{ c[0], c[1] });

    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try files(tmp.dir);
    try t.checkAllAllocationFailures(t.allocator, runUnderFailures, .{ tmp.dir, @as([]const []const u8, &.{ "--query", "q.json", "--ledger", "ledger.tsv" }) });
    try t.checkAllAllocationFailures(t.allocator, runUnderFailures, .{ tmp.dir, @as([]const []const u8, &.{ "--query", "bad.json", "--ledger", "ledger.tsv" }) });
}
