//! The rule table (include.zig, KINDS): a README and a task page of each
//! profile are held by the same rules and differ only by their row, so each
//! test here runs one rule on every kind, each refusal word for word.

const std = @import("std");
const inc = @import("include.zig");
const profiles = @import("profiles.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;

const MAIN = "def main():\n    print(1)\n";

const TASK_CODE_RULE = "put <!-- include <file> --> or <!-- not-tested: <reason> --> on the line before it";

fn refusals(a: std.mem.Allocator, kind: *const inc.Kind, text: []const u8, display: []const u8, listed: []const inc.Listed) ![]const u8 {
    const c = try inc.check(a, kind, text, display, listed);
    return std.mem.join(a, "\n", c.refusals);
}

/// The task page kind of the profile `name`.
fn task(name: []const u8) *const inc.Kind {
    return inc.taskKind(profiles.named(name).?);
}

test "the table has a row for a README and one for a task page of each profile, found by name and profile" {
    try t.expectEqual(1 + profiles.PROFILES.len, inc.KINDS.len);
    try t.expectEqual(&inc.README, inc.kindNamed("readme", null).?);
    for (0..profiles.PROFILES.len) |i| {
        const p = &profiles.PROFILES[i];
        const kind = inc.kindNamed("task", p).?;
        try t.expectEqual(inc.KINDS[1 + i], kind);
        try t.expectEqual(kind, inc.taskKind(p));
        try t.expectEqualStrings("task", kind.name);
        // The profile's own program and the expected output are the files every page shows.
        // And the profile's shared files, each by its own extension and fence word.
        try t.expectEqual(2 + p.shared.len, kind.required.len);
        try t.expectEqual(2 + p.shared.len, kind.exts.len);
        try t.expectEqualStrings(p.example, kind.required[0]);
        try t.expectEqualStrings("expected_output.txt", kind.required[1]);
        for (p.shared, 0..) |sh, k| {
            try t.expectEqualStrings(sh.name, kind.required[2 + k]);
            try t.expectEqualStrings(sh.ext, kind.exts[2 + k].ext);
            try t.expectEqualStrings(sh.word, kind.exts[2 + k].word);
        }
        try t.expectEqualStrings(p.ext, kind.exts[0].ext);
        try t.expectEqualStrings(p.word, kind.exts[0].word);
        try t.expectEqualStrings(".txt", kind.exts[1].ext);
        try t.expectEqualStrings("text", kind.exts[1].word);
    }
    // A task page needs its profile, a README has none, and no other name is a kind.
    try t.expectEqual(@as(?*const inc.Kind, null), inc.kindNamed("task", null));
    try t.expectEqual(@as(?*const inc.Kind, null), inc.kindNamed("readme", profiles.named("python")));
    try t.expectEqual(@as(?*const inc.Kind, null), inc.kindNamed("Readme", null));
    try t.expectEqual(@as(?*const inc.Kind, null), inc.kindNamed("", null));
}

test "every task page lists every profile's word as code, and refuses every near miss; a README lists mojo and refuses none" {
    try t.expectEqual(@as(usize, 1), inc.README.codes.len);
    try t.expectEqualStrings("mojo", inc.README.codes[0]);
    try t.expectEqual(@as(usize, 0), inc.README.near.len);
    for (profiles.PROFILES) |p| {
        const kind = task(p.name);
        try t.expectEqual(profiles.PROFILES.len, kind.codes.len);
        try t.expectEqual(profiles.PROFILES.len, kind.near.len);
        for (profiles.PROFILES, kind.codes, kind.near) |q, w, n| {
            try t.expectEqualStrings(q.word, w);
            try t.expectEqualStrings(q.near_miss, n.miss);
            try t.expectEqualStrings(q.word, n.use);
        }
    }
}

test "an include outside its kind's directory or extensions is refused, for each kind" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const readme_shape = "a source-first README shows examples/<name>.mojo or examples/<name>.expected_output.txt, a file of examples/ beside it";
    const task_shape = "a task page shows <name>.py or <name>.txt, a file beside it named alone";
    const cases = [_]struct { kind: *const inc.Kind, path: []const u8, want: []const u8 }{
        // A README names a file of examples/, a .mojo or its expected output.
        .{ .kind = &inc.README, .path = "a.mojo", .want = readme_shape },
        .{ .kind = &inc.README, .path = "examples/a.py", .want = readme_shape },
        .{ .kind = &inc.README, .path = "examples/a.txt", .want = readme_shape },
        .{ .kind = &inc.README, .path = "examples/.mojo", .want = readme_shape },
        .{ .kind = &inc.README, .path = "examples/sub/a.mojo", .want = readme_shape },
        .{ .kind = &inc.README, .path = "examples/..a.mojo", .want = readme_shape },
        // A task page names a .py or .txt of its own directory, alone.
        .{ .kind = task("python"), .path = "examples/a.py", .want = task_shape },
        .{ .kind = task("python"), .path = "a.mojo", .want = task_shape },
        .{ .kind = task("python"), .path = "a.expected_output.md", .want = task_shape },
        .{ .kind = task("python"), .path = ".py", .want = task_shape },
        .{ .kind = task("python"), .path = "../a.py", .want = task_shape },
    };
    for (cases) |k| {
        const text = try std.fmt.allocPrint(a, "<!-- include {s} -->\n```mojo\n```\n", .{k.path});
        const want = try std.fmt.allocPrint(a, "d/page.md:1: include \"{s}\": {s}", .{ k.path, k.want });
        try t.expectEqualStrings(want, try refusals(a, k.kind, text, "d/page.md", &.{}));
        // Nothing to fill from: `fill` leaves the page as it was.
        const c = try inc.check(a, k.kind, text, "d/page.md", &.{});
        try t.expect(!c.fillable);
        try t.expectEqualStrings(text, c.filled);
    }
}

test "the fence word is the extension's, for each kind" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { kind: *const inc.Kind, path: []const u8, word: []const u8, other: []const u8, ext: []const u8 }{
        .{ .kind = &inc.README, .path = "examples/a.mojo", .word = "mojo", .other = "python", .ext = ".mojo" },
        .{ .kind = task("python"), .path = "a.py", .word = "python", .other = "py", .ext = ".py" },
        .{ .kind = task("python"), .path = "a.txt", .word = "text", .other = "output", .ext = ".txt" },
        .{ .kind = task("typescript"), .path = "a.ts", .word = "typescript", .other = "ts", .ext = ".ts" },
        .{ .kind = task("sql"), .path = "a.sql", .word = "sql", .other = "SQL", .ext = ".sql" },
        .{ .kind = task("mojo"), .path = "a.mojo", .word = "mojo", .other = "Mojo", .ext = ".mojo" },
    };
    for (cases) |k| {
        const listed = [_]inc.Listed{.{ .path = k.path, .data = "1\n" }};
        const good = try std.fmt.allocPrint(a, "<!-- include {s} -->\n```{s}\n1\n```\n", .{ k.path, k.word });
        try t.expectEqualStrings("", try refusals(a, k.kind, good, "page.md", &listed));
        const bad = try std.fmt.allocPrint(a, "<!-- include {s} -->\n```{s}\n1\n```\n", .{ k.path, k.other });
        const want = try std.fmt.allocPrint(a, "page.md:2: include {s} is shown in a ```{s} fence; a {s} file is shown in ```{s}", .{ k.path, k.other, k.ext, k.word });
        const got = try inc.check(a, k.kind, bad, "page.md", &listed);
        try t.expectEqualStrings(want, try std.mem.join(a, "\n", got.refusals));
        try t.expect(!got.fillable);
    }
}

test "fill writes a stale page of either kind from its files, lengthening a fence the file would close, and a second fill changes nothing" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const file = "s = \"\"\"\n```\n\"\"\"\nprint(s)\n";
    const cases = [_]struct { kind: *const inc.Kind, path: []const u8, word: []const u8 }{
        .{ .kind = &inc.README, .path = "examples/a.mojo", .word = "mojo" },
        .{ .kind = task("python"), .path = "example.py", .word = "python" },
        .{ .kind = task("typescript"), .path = "example.ts", .word = "typescript" },
    };
    for (cases) |k| {
        const listed = [_]inc.Listed{.{ .path = k.path, .data = file }};
        const text = try std.fmt.allocPrint(a, "Intro.\n\n<!-- include {s} -->\n```{s}\nold\n```\n\nAfter.\n", .{ k.path, k.word });
        const c = try inc.check(a, k.kind, text, "page.md", &listed);
        try t.expect(c.fillable);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "page.md:4: include {s}: {s} holds a line that closes a fence of 3, so its fence is 4 long; {s}", .{ k.path, k.path, k.kind.fill_hint }), c.refusals[0]);
        const want = try std.fmt.allocPrint(a, "Intro.\n\n<!-- include {s} -->\n````{s}\n{s}````\n\nAfter.\n", .{ k.path, k.word, file });
        try t.expectEqualStrings(want, c.filled);
        const again = try inc.check(a, k.kind, c.filled, "page.md", &listed);
        try t.expectEqual(@as(usize, 0), again.refusals.len);
        try t.expectEqualStrings(c.filled, again.filled);
    }
}

test "a README may show an example's expected output with the same marker, and need not" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const listed = [_]inc.Listed{
        .{ .path = "examples/a.mojo", .data = MAIN },
        .{ .path = "examples/a.expected_output.txt", .data = "1\n" },
    };
    const program = "<!-- include examples/a.mojo -->\n```mojo\ndef main():\n    print(1)\n```\n\nPrints:\n\n";
    // Shown right after the program: an include, so not output typed by hand.
    const shown = try inc.check(a, &inc.README, program ++ "<!-- include examples/a.expected_output.txt -->\n```text\n1\n```\n", "src/p/README.md", &listed);
    try t.expectEqual(@as(usize, 0), shown.refusals.len);
    try t.expectEqual(@as(usize, 2), shown.shown);
    // Not shown: the README passes, and the run still compares it (readme.bzl).
    const unshown = try inc.check(a, &inc.README, program, "src/p/README.md", &listed);
    try t.expectEqual(@as(usize, 0), unshown.refusals.len);
    try t.expectEqual(@as(usize, 1), unshown.shown);
    // Stale: named at its line, and `fill` mends it as any include.
    const stale = try inc.check(a, &inc.README, program ++ "<!-- include examples/a.expected_output.txt -->\n```text\n2\n```\n", "src/p/README.md", &listed);
    try t.expectEqualStrings("src/p/README.md:11: include examples/a.expected_output.txt is stale: this line is not line 1 of src/p/examples/a.expected_output.txt; " ++ inc.FILL_HINT, try std.mem.join(a, "\n", stale.refusals));
    try t.expectEqualStrings(program ++ "<!-- include examples/a.expected_output.txt -->\n```text\n1\n```\n", stale.filled);
    // Its fence word is `text`, as for any output.
    try t.expectEqualStrings("src/p/README.md:10: include examples/a.expected_output.txt is shown in a ```output fence; a .expected_output.txt file is shown in ```text", try refusals(a, &inc.README, program ++ "<!-- include examples/a.expected_output.txt -->\n```output\n1\n```\n", "src/p/README.md", &listed));
}

test "an expected output listed without its program is refused" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const listed = [_]inc.Listed{.{ .path = "examples/b.expected_output.txt", .data = "1\n" }};
    try t.expectEqualStrings("src/p/README.md: examples/b.expected_output.txt is the expected output of examples/b.mojo, which is not listed", try refusals(a, &inc.README, "# p\n", "src/p/README.md", &listed));
}

test "a text fence right after any code needs a reason, for each kind; after prose it does not" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const typed = "a ```text fence right after code shows output no run printed: include its file, or put <!-- not-tested: <reason> --> on the line before it";
    for (inc.KINDS) |kind| {
        try t.expectEqualStrings("p.md:5: " ++ typed, try refusals(a, kind, "```sh\nls\n```\n\n```text\na\n```\n", "p.md", &.{}));
        try t.expectEqualStrings("", try refusals(a, kind, "```sh\nls\n```\n\n<!-- not-tested: what ls printed once -->\n```text\na\n```\n", "p.md", &.{}));
        try t.expectEqualStrings("", try refusals(a, kind, "```sh\nls\n```\n\nIt prints:\n\n```text\na\n```\n", "p.md", &.{}));
    }
}

test "a code fence that shows no file: a README refuses it even with a reason, a task page takes the reason" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("p.md:2: a ```mojo fence that shows no file: " ++ inc.README.code_rule, try refusals(a, &inc.README, "<!-- not-tested: needs a GPU -->\n```mojo\nx\n```\n", "p.md", &.{}));
    try t.expectEqualStrings("", try refusals(a, task("python"), "<!-- not-tested: needs Postgres -->\n```python\nx\n```\n", "p.md", &.{}));
    // A README holds only mojo as code; a task page holds the word of every profile, so the page of one form cannot show another form's program unchecked.
    try t.expectEqualStrings("", try refusals(a, &inc.README, "```python\nx\n```\n", "p.md", &.{}));
    try t.expectEqualStrings("p.md:1: a ```mojo fence that shows no file: " ++ TASK_CODE_RULE, try refusals(a, task("python"), "```mojo\nx\n```\n", "p.md", &.{}));
    try t.expectEqualStrings("p.md:1: a ```python fence that shows no file: " ++ TASK_CODE_RULE, try refusals(a, task("typescript"), "```python\nx\n```\n", "p.md", &.{}));
}

test "hidden lines and misspelt markers are refused on a task page as on a README" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("p.md:1: hidden lines (`<!-- mojo-hidden`) are the inline model's: a task page shows the whole file, so the lines go in the example's file\n" ++
        "p.md:2: `<!-- Include example.py -->` is not a marker: an include is the whole line `<!-- include <file> -->` and a reason the whole line `<!-- not-tested: <reason> -->`, each at the start of its line", try refusals(a, task("python"), "<!-- mojo-hidden x = 1 -->\n<!-- Include example.py -->\n", "p.md", &.{}));
}

test "a file that may not be shown is refused for each kind: empty, a byte order mark, a carriage return, no final line feed, a trailing space" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bad = [_]struct { data: []const u8, why: []const u8 }{
        .{ .data = "", .why = "is empty" },
        .{ .data = "\n", .why = "is empty" },
        .{ .data = "\xEF\xBB\xBFx\n", .why = "starts with a byte order mark" },
        .{ .data = "x\r\n", .why = "holds a carriage return" },
        .{ .data = "x", .why = "does not end in a line feed" },
        .{ .data = "x\ny \n", .why = ":2: the line ends in a space or a tab" },
    };
    const cases = [_]struct { kind: *const inc.Kind, path: []const u8, word: []const u8 }{
        .{ .kind = &inc.README, .path = "examples/a.mojo", .word = "mojo" },
        .{ .kind = task("python"), .path = "example.py", .word = "python" },
        .{ .kind = task("typescript"), .path = "example.ts", .word = "typescript" },
    };
    for (cases) |k| {
        for (bad) |b| {
            const text = try std.fmt.allocPrint(a, "<!-- include {s} -->\n```{s}\nx\n```\n", .{ k.path, k.word });
            const sep = if (b.why[0] == ':') "" else " ";
            const want = try std.fmt.allocPrint(a, "d/page.md:1: include {s}: d/{s}{s}{s}", .{ k.path, k.path, sep, b.why });
            const c = try inc.check(a, k.kind, text, "d/page.md", &.{.{ .path = k.path, .data = b.data }});
            try t.expectEqualStrings(want, try std.mem.join(a, "\n", c.refusals));
            try t.expect(!c.fillable);
        }
    }
}

test "a listed file no include can show: a README refuses it, a task directory's other files are its own" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("p.md: examples/notes.txt is listed in readme_examples and no <!-- include examples/notes.txt --> shows it", try refusals(a, &inc.README, "# p\n", "p.md", &.{.{ .path = "examples/notes.txt", .data = "n\n" }}));
    try t.expectEqualStrings("", try refusals(a, task("python"), "# p\n", "p.md", &.{ .{ .path = "data.csv", .data = "a\n" }, .{ .path = "probe_x.py", .data = "x\n" } }));
}

test "a near miss of a fence word is refused on a task page of every profile, and a README refuses none" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { miss: []const u8, use: []const u8 }{
        .{ .miss = "SQL", .use = "sql" },
        .{ .miss = "py", .use = "python" },
        .{ .miss = "ts", .use = "typescript" },
        .{ .miss = "Mojo", .use = "mojo" },
    };
    for (cases) |k| {
        const text = try std.fmt.allocPrint(a, "```{s}\nx\n```\n", .{k.miss});
        const want = try std.fmt.allocPrint(a, "p.md:1: a ```{s} fence: write ```{s}", .{ k.miss, k.use });
        for (profiles.PROFILES) |p| {
            try t.expectEqualStrings(want, try refusals(a, task(p.name), text, "p.md", &.{}));
            // A reason does not excuse a near miss: the word is wrong, not the file's absence.
            const marked = try std.fmt.allocPrint(a, "<!-- not-tested: shown only -->\n{s}", .{text});
            const want_marked = try std.fmt.allocPrint(a, "p.md:2: a ```{s} fence: write ```{s}", .{ k.miss, k.use });
            try t.expectEqualStrings(want_marked, try refusals(a, task(p.name), marked, "p.md", &.{}));
        }
        try t.expectEqualStrings("", try refusals(a, &inc.README, text, "p.md", &.{}));
    }
    // Words that are no profile's near miss are plain fences, on both kinds.
    for ([_][]const u8{ "Python", "typescript2", "javascript", "sh", "" }) |word| {
        const text = try std.fmt.allocPrint(a, "```{s}\nx\n```\n", .{word});
        try t.expectEqualStrings("", try refusals(a, &inc.README, text, "p.md", &.{}));
        try t.expectEqualStrings("", try refusals(a, task("python"), text, "p.md", &.{}));
    }
}
