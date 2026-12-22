//! The cases of the agreement tool (agreement.zig), //tools/build/mojo/graph:agreement_unit: the tool is built
//! only when they pass. git and the indexer are fakes: git answers each command as the case says and
//! records what it was asked; the indexer's public symbols of a source are its lines that start with
//! `pub `. Nothing starts a process.
//! What the cases catch:
//!  - each commit's files are read against its first parent, in the list's order, and written after its
//!    `commit` line in git's order;
//!  - a `.mojo` file whose public symbols differ between the parent and the commit is `public`, one whose
//!    do not is `body`, any other file `other`; a file added or deleted with public symbols is `public`,
//!    one with none is `body`;
//!  - the commits file: blank and `#` lines are skipped; an id that is not 40 lowercase hex digits, a
//!    repeated id and a file with no id are refused with the line;
//!  - git's diff is read as NUL-separated status and path pairs: an added file (`A`) is not read on the
//!    parent's side and a deleted one (`D`) not on the commit's;
//!  - a commit git cannot diff, a diff status with no path, and any `git show` that fails (git's 128
//!    included: an absent side comes from the status, never from a failure) fail the run;
//!  - the options are each given once, with a value; each refusal has its own message, and a refused or
//!    failed run writes no output.
const std = @import("std");
const g = @import("agreement.zig");
const t = std.testing;

const C1 = "1111111111111111111111111111111111111111";
const C2 = "2222222222222222222222222222222222222222";

/// One answer of the fake git: the command it expects (the arguments joined by one space), and what it
/// returns.
const Answer = struct { args: []const u8, code: ?u8 = 0, stdout: []const u8 = "" };

const Fake = struct {
    answers: []const Answer,
    asked: std.ArrayList([]const u8) = .empty,

    fn run(ctx: *anyopaque, a: std.mem.Allocator, args: []const []const u8) g.Error!g.Run {
        const self: *Fake = @ptrCast(@alignCast(ctx));
        const joined = try std.mem.join(a, " ", args);
        try self.asked.append(a, joined);
        for (self.answers) |ans| if (std.mem.eql(u8, ans.args, joined)) return .{ .code = ans.code, .stdout = ans.stdout };
        return error.GitFailed;
    }

    fn git(self: *Fake) g.Git {
        return .{ .ctx = self, .runFn = run };
    }
};

/// The fake indexer: `public.syms 1`, then each line of the text that starts with `pub `, sorted.
fn fakeSyms(_: *anyopaque, a: std.mem.Allocator, name: []const u8, text: []const u8) g.Error![]const u8 {
    var out = std.ArrayList(u8).empty;
    try out.appendSlice(a, "public.syms 1\n");
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| {
        if (std.mem.startsWith(u8, l, "pub ")) try out.appendSlice(a, try std.fmt.allocPrint(a, "{s} {s}\n", .{ name, l }));
    }
    return out.items;
}

var fake_ix_ctx: u8 = 0;
const fake_indexer = g.Indexer{ .ctx = &fake_ix_ctx, .symsFn = fakeSyms };

fn failingSyms(_: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const u8) g.Error![]const u8 {
    return error.IndexerFailed;
}

const failing_indexer = g.Indexer{ .ctx = &fake_ix_ctx, .symsFn = failingSyms };

const STORY = [_]Answer{
    .{ .args = "diff --no-renames --name-status -z " ++ C1 ++ "^1 " ++ C1, .stdout = "M\x00src/a/api.mojo\x00M\x00src/a/body.mojo\x00M\x00src/a/BUCK\x00A\x00src/a/new.mojo\x00D\x00src/a/gone.mojo\x00A\x00src/a/quiet.mojo\x00" },
    .{ .args = "show " ++ C1 ++ "^1:src/a/api.mojo", .stdout = "pub f\n" },
    .{ .args = "show " ++ C1 ++ ":src/a/api.mojo", .stdout = "pub f\npub g\n" },
    .{ .args = "show " ++ C1 ++ "^1:src/a/body.mojo", .stdout = "pub f\nbody 1\n" },
    .{ .args = "show " ++ C1 ++ ":src/a/body.mojo", .stdout = "pub f\nbody 2\n" },
    .{ .args = "show " ++ C1 ++ ":src/a/new.mojo", .stdout = "pub h\n" },
    .{ .args = "show " ++ C1 ++ "^1:src/a/gone.mojo", .stdout = "pub k\n" },
    .{ .args = "show " ++ C1 ++ ":src/a/quiet.mojo", .stdout = "body only\n" },
    .{ .args = "diff --no-renames --name-status -z " ++ C2 ++ "^1 " ++ C2, .stdout = "" },
};

test "each commit's files, in order, each with its kind" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fake = Fake{ .answers = &STORY };
    var report = g.Report{};
    const out = try g.render(a, fake.git(), fake_indexer, &.{ C1, C2 }, &report);
    try t.expectEqualStrings(
        "commit " ++ C1 ++ "\n" ++
            "file public src/a/api.mojo\n" ++
            "file body src/a/body.mojo\n" ++
            "file other src/a/BUCK\n" ++
            "file public src/a/new.mojo\n" ++
            "file public src/a/gone.mojo\n" ++
            "file body src/a/quiet.mojo\n" ++
            "commit " ++ C2 ++ "\n",
        out,
    );
    // The first commit's diff first, then its files' two sides, then the second commit's diff.
    try t.expectEqualStrings("diff --no-renames --name-status -z " ++ C1 ++ "^1 " ++ C1, fake.asked.items[0]);
    try t.expectEqualStrings("show " ++ C1 ++ "^1:src/a/api.mojo", fake.asked.items[1]);
    try t.expectEqualStrings("diff --no-renames --name-status -z " ++ C2 ++ "^1 " ++ C2, fake.asked.items[fake.asked.items.len - 1]);
    try t.expectEqual(@as(usize, 9), fake.asked.items.len);
}

test "a commit git cannot diff, or a show that fails, fails the run with the reason" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var report = g.Report{};
    var none = Fake{ .answers = &.{.{ .args = "diff --no-renames --name-status -z " ++ C1 ++ "^1 " ++ C1, .code = 128 }} };
    try t.expectError(error.GitFailed, g.render(a, none.git(), fake_indexer, &.{C1}, &report));
    try t.expectEqualStrings("agreement: git diff of commit " ++ C1 ++ " failed: is it in this clone's history?", report.line);

    var bad_show = Fake{ .answers = &.{
        .{ .args = "diff --no-renames --name-status -z " ++ C1 ++ "^1 " ++ C1, .stdout = "M\x00x.mojo\x00" },
        .{ .args = "show " ++ C1 ++ "^1:x.mojo", .code = 1 },
    } };
    try t.expectError(error.GitFailed, g.render(a, bad_show.git(), fake_indexer, &.{C1}, &report));
    try t.expectEqualStrings("agreement: git show " ++ C1 ++ "^1:x.mojo failed", report.line);

    var missing_side = Fake{ .answers = &.{
        .{ .args = "diff --no-renames --name-status -z " ++ C1 ++ "^1 " ++ C1, .stdout = "M\x00y.mojo\x00" },
        .{ .args = "show " ++ C1 ++ "^1:y.mojo", .stdout = "pub f\n" },
        .{ .args = "show " ++ C1 ++ ":y.mojo", .code = 128 },
    } };
    try t.expectError(error.GitFailed, g.render(a, missing_side.git(), fake_indexer, &.{C1}, &report));
    try t.expectEqualStrings("agreement: git show " ++ C1 ++ ":y.mojo failed", report.line);

    var no_path = Fake{ .answers = &.{.{ .args = "diff --no-renames --name-status -z " ++ C1 ++ "^1 " ++ C1, .stdout = "M\x00" }} };
    try t.expectError(error.GitFailed, g.render(a, no_path.git(), fake_indexer, &.{C1}, &report));
    try t.expectEqualStrings("agreement: git diff of commit " ++ C1 ++ " wrote the status M with no path", report.line);

    var killed = Fake{ .answers = &.{.{ .args = "diff --no-renames --name-status -z " ++ C1 ++ "^1 " ++ C1, .code = null }} };
    try t.expectError(error.GitFailed, g.render(a, killed.git(), fake_indexer, &.{C1}, &report));

    var ok = Fake{ .answers = &STORY };
    try t.expectError(error.IndexerFailed, g.render(a, ok.git(), failing_indexer, &.{C1}, &report));
}

test "the commits file: comments skipped, every malformed or repeated id refused with its line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var report = g.Report{};
    const got = try g.parseCommits(a, "# landed commits\n\n" ++ C1 ++ "\n  " ++ C2 ++ "  \n", &report);
    try t.expectEqual(@as(usize, 2), got.len);
    try t.expectEqualStrings(C1, got[0]);
    try t.expectEqualStrings(C2, got[1]);

    const cases = [_][2][]const u8{
        .{ C1 ++ "\n" ++ C1 ++ "\n", "agreement: line 2 of the commits repeats line 1: " ++ C1 },
        .{ "abc\n", "agreement: line 1 of the commits is not a full commit id (40 lowercase hex digits): abc" },
        .{ "\n" ++ "A111111111111111111111111111111111111111\n", "agreement: line 2 of the commits is not a full commit id (40 lowercase hex digits): A111111111111111111111111111111111111111" },
        .{ C1 ++ "1\n", "agreement: line 1 of the commits is not a full commit id (40 lowercase hex digits): " ++ C1 ++ "1" },
        .{ "g111111111111111111111111111111111111111\n", "agreement: line 1 of the commits is not a full commit id (40 lowercase hex digits): g111111111111111111111111111111111111111" },
        .{ "# only a comment\n", "agreement: the commits list no commit" },
        .{ "", "agreement: the commits list no commit" },
    };
    for (cases) |c| {
        try t.expectError(error.BadCommits, g.parseCommits(a, c[0], &report));
        try t.expectEqualStrings(c[1], report.line);
    }
}

test "the options: each once, with a value; each refusal has its own message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var report = g.Report{};
    const all = [_][]const u8{ "--out", "o", "--work", "w", "--indexer", "i", "--git", "g", "--commits", "c" };
    const o = (try g.parseArgs(a, &all, &report)).?;
    try t.expectEqualStrings("c", o.commits);
    try t.expectEqualStrings("g", o.git);
    try t.expectEqualStrings("i", o.indexer);
    try t.expectEqualStrings("w", o.work);
    try t.expectEqualStrings("o", o.out);

    const cases = [_]struct { args: []const []const u8, line: []const u8 }{
        .{ .args = &.{ "--bogus", "x" }, .line = "agreement: unknown option --bogus" },
        .{ .args = &.{"--out"}, .line = "agreement: --out has no value" },
        .{ .args = &.{ "--out", "a", "--out", "b" }, .line = "agreement: --out is given twice" },
        .{ .args = &.{ "--git", "g", "--indexer", "i", "--work", "w", "--out", "o" }, .line = "agreement: --commits is required" },
        .{ .args = &.{ "--commits", "c", "--indexer", "i", "--work", "w", "--out", "o" }, .line = "agreement: --git is required" },
        .{ .args = &.{ "--commits", "c", "--git", "g", "--work", "w", "--out", "o" }, .line = "agreement: --indexer is required" },
        .{ .args = &.{ "--commits", "c", "--git", "g", "--indexer", "i", "--out", "o" }, .line = "agreement: --work is required" },
        .{ .args = &.{ "--commits", "c", "--git", "g", "--indexer", "i", "--work", "w" }, .line = "agreement: --out is required" },
    };
    for (cases) |c| {
        try t.expect((try g.parseArgs(a, c.args, &report)) == null);
        try t.expectEqualStrings(c.line, report.line);
    }
}

// ---- The command, over files in a scratch directory ------------------------------------------------------

var story_fake: Fake = undefined;

fn storyGit(_: []const u8, _: std.mem.Allocator) g.Error!g.Git {
    return story_fake.git();
}

fn fakeIndexer(_: []const u8, _: []const u8, _: std.mem.Allocator) g.Error!g.Indexer {
    return fake_indexer;
}

fn failIndexer(_: []const u8, _: []const u8, _: std.mem.Allocator) g.Error!g.Indexer {
    return failing_indexer;
}

const Cmd = struct { code: u8, stderr: []const u8 };

fn command(a: std.mem.Allocator, args: []const []const u8, make_indexer: *const fn ([]const u8, []const u8, std.mem.Allocator) g.Error!g.Indexer) !Cmd {
    var err = std.Io.Writer.Allocating.init(a);
    const code = try g.command(a, args, storyGit, make_indexer, &err.writer);
    return .{ .code = code, .stderr = err.written() };
}

test "the command writes the output, or nothing and one line on stderr" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realpathAlloc(a, ".");
    const p = struct {
        fn f(al: std.mem.Allocator, d: []const u8, n: []const u8) []const u8 {
            return std.fs.path.join(al, &.{ d, n }) catch @panic("oom");
        }
    }.f;
    try tmp.dir.writeFile(.{ .sub_path = "commits", .data = C1 ++ "\n" ++ C2 ++ "\n" });
    try tmp.dir.writeFile(.{ .sub_path = "bad", .data = "nope\n" });
    const args = [_][]const u8{ "--commits", p(a, dir, "commits"), "--git", "git", "--indexer", "ix", "--work", p(a, dir, "w"), "--out", p(a, dir, "out") };

    story_fake = .{ .answers = &STORY };
    const ok = try command(a, &args, fakeIndexer);
    try t.expectEqual(@as(u8, 0), ok.code);
    try t.expectEqualStrings("", ok.stderr);
    const out = try tmp.dir.readFileAlloc(a, "out", 1 << 20);
    try t.expect(std.mem.startsWith(u8, out, "commit " ++ C1 ++ "\nfile public src/a/api.mojo\n"));
    try t.expect(std.mem.endsWith(u8, out, "commit " ++ C2 ++ "\n"));
    try tmp.dir.deleteFile("out");

    const usage = try command(a, &.{"--commits"}, fakeIndexer);
    try t.expectEqual(@as(u8, 2), usage.code);
    try t.expectEqualStrings("agreement: --commits has no value\nusage: agreement --commits FILE --git PATH --indexer PATH --work DIR --out FILE\n", usage.stderr);

    var missing = args;
    missing[1] = p(a, dir, "absent");
    const unread = try command(a, &missing, fakeIndexer);
    try t.expectEqual(@as(u8, 1), unread.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "agreement: cannot read the commits {s}\n", .{missing[1]}), unread.stderr);

    var bad = args;
    bad[1] = p(a, dir, "bad");
    const refused = try command(a, &bad, fakeIndexer);
    try t.expectEqual(@as(u8, 1), refused.code);
    try t.expectEqualStrings("agreement: line 1 of the commits is not a full commit id (40 lowercase hex digits): nope\n", refused.stderr);

    story_fake = .{ .answers = &STORY };
    const failed = try command(a, &args, failIndexer);
    try t.expectEqual(@as(u8, 1), failed.code);
    try t.expectEqualStrings("agreement: the indexer ix failed\n", failed.stderr);

    var unwritable = args;
    unwritable[9] = p(a, dir, "no/such/dir/out");
    story_fake = .{ .answers = &STORY };
    const nowrite = try command(a, &unwritable, fakeIndexer);
    try t.expectEqual(@as(u8, 1), nowrite.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "agreement: cannot write {s}\n", .{unwritable[9]}), nowrite.stderr);

    // No output was written by any refused or failed run.
    try t.expectError(error.FileNotFound, tmp.dir.access("out", .{}));
}
