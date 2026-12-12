//! The comparison of docblocks with the README examples tool on one README: the same blocks with the same results agree, and
//! every way they can differ is a disagreement naming the README and the line, unless the allow list waives that line.

const std = @import("std");
const agree = @import("agree.zig");
const report = @import("report.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;
const PAGE = "src/x/README.md";

// Lines: 3 a ```mojo example, 7 a ```text block, 11 a ```sh block.
const README =
    \\# x
    \\
    \\```mojo
    \\print(1)
    \\```
    \\
    \\```text
    \\1
    \\```
    \\
    \\```sh
    \\mopm add x
    \\```
    \\
;

const Row = report.Row;

fn rep(rows: []const Row) report.Report {
    return .{ .page = PAGE, .rows = rows };
}

const AGREEING = [_]Row{
    .{ .line = 3, .lang = "mojo", .class = "ran" },
    .{ .line = 7, .lang = "text", .class = "shown" },
    .{ .line = 11, .lang = "sh", .class = "skipped" },
};

fn expectLines(want: []const []const u8, got: []const []const u8) !void {
    if (want.len != got.len) {
        for (got) |g| std.debug.print("got: {s}\n", .{g});
    }
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "the same blocks with the same results agree, and the examples both ran are counted" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const v = try agree.compare(arena.allocator(), PAGE, README, rep(&AGREEING), &.{});
    try expectLines(&.{}, v.disagreements);
    try expectLines(&.{}, v.waived);
    try t.expectEqual(@as(usize, 3), v.blocks);
    try t.expectEqual(@as(usize, 1), v.run_by_both);
}

test "an example the README examples tool ran and docblocks failed is a disagreement with docblocks' reason" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const rows = [_]Row{
        .{ .line = 3, .lang = "mojo", .class = "ran", .diff = "exit 1, expected 0\nstderr:\nsrc/x/README.md:4:1: error: use of unknown declaration" },
        AGREEING[1],
        AGREEING[2],
    };
    const v = try agree.compare(arena.allocator(), PAGE, README, rep(&rows), &.{});
    try expectLines(&.{"src/x/README.md:3: the `mojo` block: the README examples tool ran it and it passed; docblocks ran it and it failed (ran): exit 1, expected 0"}, v.disagreements);
    try t.expectEqual(@as(usize, 0), v.run_by_both);
}

test "a block docblocks runs and the README examples tool does not is a disagreement, and so is the reverse" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ran_text = [_]Row{ AGREEING[0], .{ .line = 7, .lang = "text", .class = "ran" }, AGREEING[2] };
    try expectLines(&.{"src/x/README.md:7: the `text` block: the README examples tool does not run it; docblocks ran it and it passed"}, (try agree.compare(a, PAGE, README, rep(&ran_text), &.{})).disagreements);
    const shown_mojo = [_]Row{ .{ .line = 3, .lang = "mojo", .class = "shown" }, AGREEING[1], AGREEING[2] };
    try expectLines(&.{"src/x/README.md:3: the `mojo` block: the README examples tool ran it and it passed; docblocks does not run it (shown)"}, (try agree.compare(a, PAGE, README, rep(&shown_mojo), &.{})).disagreements);
    const hung = [_]Row{ .{ .line = 3, .lang = "mojo", .class = "hang" }, AGREEING[1], AGREEING[2] };
    try expectLines(&.{"src/x/README.md:3: the `mojo` block: the README examples tool ran it and it passed; docblocks ran it and it failed (hang)"}, (try agree.compare(a, PAGE, README, rep(&hung), &.{})).disagreements);
}

test "a block only one tool finds, and a block the two read in different languages, are disagreements" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const missing = [_]Row{ AGREEING[0], AGREEING[2] };
    try expectLines(&.{"src/x/README.md:7: the README examples tool reads a `text` block here and docblocks reports none"}, (try agree.compare(a, PAGE, README, rep(&missing), &.{})).disagreements);
    const extra = [_]Row{ AGREEING[0], AGREEING[1], AGREEING[2], .{ .line = 12, .lang = "sh", .class = "skipped" } };
    try expectLines(&.{"src/x/README.md:12: docblocks reports a `sh` block here (skipped) and the README examples tool reads none"}, (try agree.compare(a, PAGE, README, rep(&extra), &.{})).disagreements);
    const other = [_]Row{ AGREEING[0], .{ .line = 7, .lang = "txt", .class = "shown" }, AGREEING[2] };
    try expectLines(&.{"src/x/README.md:7: the README examples tool reads a `text` block here and docblocks a `txt` block"}, (try agree.compare(a, PAGE, README, rep(&other), &.{})).disagreements);
}

test "a page docblocks refuses disagrees at each refusal; one of docs.toml no entry can waive" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const refused: report.Report = .{ .page = PAGE, .refusals = &.{
        .{ .file = PAGE, .line = 11, .code = "fence-unknown-lang", .message = "no runner for `sh`" },
        .{ .file = "docs.toml", .line = 4, .code = "runner-unbound", .message = "`x` is bound to nothing" },
    } };
    const v = try agree.compare(a, PAGE, README, refused, &.{.{ .line = 4, .reason = "a reason" }});
    try expectLines(&.{
        "docs.toml:4: docblocks refuses the page (runner-unbound: `x` is bound to nothing), and the README examples tool reads it",
        "src/x/README.md:4: the allow list waives this line, and nothing here disagrees: delete its entry",
        "src/x/README.md:11: docblocks refuses the page (fence-unknown-lang: no runner for `sh`), and the README examples tool reads it",
    }, v.disagreements);
    const w = try agree.compare(a, PAGE, README, refused, &.{.{ .line = 11, .reason = "the README batch gives the fence a language" }});
    try expectLines(&.{"docs.toml:4: docblocks refuses the page (runner-unbound: `x` is bound to nothing), and the README examples tool reads it"}, w.disagreements);
    try expectLines(&.{"src/x/README.md:11: allowed: the README batch gives the fence a language"}, w.waived);
}

test "the allow list waives every disagreement of its line once, and an entry that waives nothing is a disagreement" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_]Row{ .{ .line = 3, .lang = "mojo", .class = "oom", .diff = "oom: killed" }, AGREEING[1], AGREEING[2], .{ .line = 3, .lang = "mojo", .class = "ran" } };
    const v = try agree.compare(a, PAGE, README, rep(&rows), &.{ .{ .line = 3, .reason = "too big for the sandbox's memory" }, .{ .line = 9, .reason = "nothing here" } });
    try expectLines(&.{"src/x/README.md:9: the allow list waives this line, and nothing here disagrees: delete its entry"}, v.disagreements);
    try expectLines(&.{"src/x/README.md:3: allowed: too big for the sandbox's memory"}, v.waived);
}

test "disagreements come in line order" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const rows = [_]Row{ .{ .line = 11, .lang = "sh", .class = "ran" }, .{ .line = 3, .lang = "mojo", .class = "skipped" } };
    const v = try agree.compare(arena.allocator(), PAGE, README, rep(&rows), &.{});
    try expectLines(&.{
        "src/x/README.md:3: the `mojo` block: the README examples tool ran it and it passed; docblocks does not run it (skipped)",
        "src/x/README.md:7: the README examples tool reads a `text` block here and docblocks reports none",
        "src/x/README.md:11: the `sh` block: the README examples tool does not run it; docblocks ran it and it passed",
    }, v.disagreements);
}

test "an output fence is a block of neither tool, and a mojo module fence is a `mojo` block both run" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const text =
        \\# x
        \\
        \\```mojo module
        \\def main():
        \\    print(1)
        \\```
        \\
        \\```output
        \\1
        \\```
        \\
    ;
    const v = try agree.compare(arena.allocator(), PAGE, text, rep(&.{.{ .line = 3, .lang = "mojo", .class = "ran" }}), &.{});
    try expectLines(&.{}, v.disagreements);
    try t.expectEqual(@as(usize, 1), v.blocks);
    try t.expectEqual(@as(usize, 1), v.run_by_both);
}

test "a README the README examples tool refuses is a disagreement no entry can waive" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const text = "# x\n\n```mojo skip\nprint(1)\n```\n";
    const v = try agree.compare(arena.allocator(), PAGE, text, rep(&.{.{ .line = 3, .lang = "mojo", .class = "ran" }}), &.{.{ .line = 3, .reason = "a reason" }});
    try t.expectEqual(@as(usize, 2), v.disagreements.len);
    try t.expect(std.mem.startsWith(u8, v.disagreements[0], "src/x/README.md: the README examples tool refuses the README, and docblocks reads it:\nsrc/x/README.md:3: "));
    try t.expectEqualStrings("src/x/README.md:3: the allow list waives this line, and nothing here disagrees: delete its entry", v.disagreements[1]);
    try expectLines(&.{}, v.waived);
}

test "each class of a row has its result" {
    const cases = [_]struct { row: Row, want: agree.Result }{
        .{ .row = .{ .line = 1, .lang = "mojo", .class = "ran" }, .want = .passed },
        .{ .row = .{ .line = 1, .lang = "mojo", .class = "ran", .no_run = true }, .want = .not_run },
        .{ .row = .{ .line = 1, .lang = "mojo", .class = "ran", .diff = "exit 1, expected 0" }, .want = .failed },
        .{ .row = .{ .line = 1, .lang = "mojo", .class = "ran", .no_run = true, .diff = "exit 1, expected 0" }, .want = .failed },
        .{ .row = .{ .line = 1, .lang = "x", .class = "ignored" }, .want = .not_run },
        .{ .row = .{ .line = 1, .lang = "x", .class = "written" }, .want = .not_run },
        .{ .row = .{ .line = 1, .lang = "x", .class = "shown" }, .want = .not_run },
        .{ .row = .{ .line = 1, .lang = "x", .class = "skipped" }, .want = .not_run },
        .{ .row = .{ .line = 1, .lang = "toml", .class = "checked" }, .want = .not_run },
        .{ .row = .{ .line = 1, .lang = "toml", .class = "checked", .diff = "toml syntax error" }, .want = .failed },
        .{ .row = .{ .line = 1, .lang = "x", .class = "hang" }, .want = .failed },
        .{ .row = .{ .line = 1, .lang = "x", .class = "output-too-big" }, .want = .failed },
        .{ .row = .{ .line = 1, .lang = "x", .class = "signal" }, .want = .failed },
        .{ .row = .{ .line = 1, .lang = "x", .class = "oom" }, .want = .failed },
        .{ .row = .{ .line = 1, .lang = "x", .class = "refused" }, .want = .failed },
        .{ .row = .{ .line = 1, .lang = "x", .class = "a class docblocks may add" }, .want = .failed },
    };
    for (cases) |c| try t.expectEqual(c.want, agree.resultOf(c.row));
}

test "a fence's language is the first word of its info string" {
    try t.expectEqualStrings("mojo", agree.firstWord("mojo module"));
    try t.expectEqualStrings("mojo", agree.firstWord("mojo\tmodule"));
    try t.expectEqualStrings("sh", agree.firstWord("sh"));
    try t.expectEqualStrings("", agree.firstWord(""));
}
