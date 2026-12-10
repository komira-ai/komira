//! The agreement command with the real git and the real indexer (agreement.zig, `RealGit` and `RealIndexer`),
//! //tools/build/mojo/graph:agreement_real_git: the pinned git (`GIT`, its distribution directory) makes a
//! repository of three commits in the test's scratch directory, and the command reads the last two with that
//! git and the pinned syntactic indexer (`SYNTACTIC`).
//! What the case catches:
//!  - the files of a commit are those git's diff against the first parent names, in its order;
//!  - a body edit of a `.mojo` file is `body`; a file added with a public definition, one that gains a
//!    public definition and one deleted with one are `public`; a Markdown file is `other`;
//!  - a path git would quote (a space, a byte above ASCII) is read as it is;
//!  - the indexer is the real program, run on each side's text under the file's repository path;
//!  - an indexer that exits with a failure, and one that cannot be started, fail the run with the
//!    indexer's name and write no output.
const std = @import("std");
const g = @import("agreement.zig");
const t = std.testing;

const Repo = struct {
    a: std.mem.Allocator,
    git: []const u8,
    dir: []const u8,
    env: *std.process.EnvMap,

    fn run(self: Repo, args: []const []const u8) []const u8 {
        var argv = std.ArrayList([]const u8).empty;
        argv.append(self.a, self.git) catch @panic("oom");
        argv.appendSlice(self.a, args) catch @panic("oom");
        const r = std.process.Child.run(.{ .allocator = self.a, .argv = argv.items, .cwd = self.dir, .env_map = self.env }) catch @panic("git did not start");
        if (r.term != .Exited or r.term.Exited != 0) std.debug.panic("git {s} failed: {s}", .{ args[0], r.stderr });
        return std.mem.trimRight(u8, r.stdout, "\n");
    }

    fn put(self: Repo, path: []const u8, text: []const u8) void {
        const full = std.fs.path.join(self.a, &.{ self.dir, path }) catch @panic("oom");
        if (std.fs.path.dirname(full)) |d| std.fs.cwd().makePath(d) catch @panic("mkdir");
        std.fs.cwd().writeFile(.{ .sub_path = full, .data = text }) catch @panic("write");
    }

    fn commit(self: Repo, message: []const u8) []const u8 {
        _ = self.run(&.{ "add", "-A", "." });
        _ = self.run(&.{ "commit", "-q", "-m", message });
        return self.run(&.{ "rev-parse", "HEAD" });
    }
};

test "a commit's files and kinds, read by the real git and the real indexer" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.process.getEnvVarOwned(a, "KOMIRA_TEST_WORK");
    const git = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "GIT"), "bin", "git" });
    const syntactic = try std.process.getEnvVarOwned(a, "SYNTACTIC");
    const dir = try std.fs.path.join(a, &.{ work, "repo" });
    const home = try std.fs.path.join(a, &.{ work, "home" });
    try std.fs.cwd().makePath(dir);
    try std.fs.cwd().makePath(home);
    var env = try std.process.getEnvMap(a);
    for ([_][2][]const u8{
        .{ "HOME", home },
        .{ "LC_ALL", "C" },
        .{ "GIT_CONFIG_NOSYSTEM", "1" },
        .{ "GIT_TERMINAL_PROMPT", "0" },
        .{ "GIT_AUTHOR_NAME", "Agreement Case" },
        .{ "GIT_AUTHOR_EMAIL", "case@example.com" },
        .{ "GIT_COMMITTER_NAME", "Agreement Case" },
        .{ "GIT_COMMITTER_EMAIL", "case@example.com" },
    }) |kv| try env.put(kv[0], kv[1]);
    const repo = Repo{ .a = a, .git = git, .dir = dir, .env = &env };
    _ = repo.run(&.{ "init", "-q", "-b", "main", "." });

    repo.put("README.md", "one\n");
    repo.put("src/a.mojo", "def f() -> Int:\n    return 1\n");
    _ = repo.commit("base");
    repo.put("README.md", "two\n");
    repo.put("src/a.mojo", "def f() -> Int:\n    return 2\n");
    repo.put("src/b.mojo", "def g() -> Int:\n    return 3\n\n\ndef _hidden() -> Int:\n    return 4\n");
    const c2 = repo.commit("a body edit, a new file");
    repo.put("src/a.mojo", "def f() -> Int:\n    return 2\n\n\ndef h() -> Int:\n    return 5\n");
    try std.fs.cwd().deleteFile(try std.fs.path.join(a, &.{ dir, "src/b.mojo" }));
    repo.put("src/é x.mojo", "def e() -> Int:\n    return 6\n");
    const c3 = repo.commit("a public function added, a file deleted");

    const commits = try std.fs.path.join(a, &.{ work, "commits" });
    try std.fs.cwd().writeFile(.{ .sub_path = commits, .data = try std.fmt.allocPrint(a, "{s}\n{s}\n", .{ c2, c3 }) });
    const out = try std.fs.path.join(a, &.{ work, "out" });
    const ix = try std.fs.path.join(a, &.{ work, "ix" });

    // The command runs git in the working directory: the repository.
    try std.posix.chdir(dir);
    var err = std.Io.Writer.Allocating.init(a);
    const code = try g.command(a, &.{ "--commits", commits, "--git", git, "--indexer", syntactic, "--work", ix, "--out", out }, g.realGit, g.realIndexer, &err.writer);
    try t.expectEqualStrings("", err.written());
    try t.expectEqual(@as(u8, 0), code);
    try t.expectEqualStrings(try std.fmt.allocPrint(a,
        \\commit {s}
        \\file other README.md
        \\file body src/a.mojo
        \\file public src/b.mojo
        \\commit {s}
        \\file public src/a.mojo
        \\file public src/b.mojo
        \\file public src/é x.mojo
        \\
    , .{ c2, c3 }), try std.fs.cwd().readFileAlloc(a, out, 1 << 20));

    // git is no indexer: it exits with a failure on the indexer's options. A path that is no program
    // cannot be started. Each fails the run, naming the indexer, and writes no output.
    const missing = try std.fs.path.join(a, &.{ work, "no-such-indexer" });
    for ([_][]const u8{ git, missing }, [_][]const u8{ "failing", "missing" }) |exe, name| {
        const failed_out = try std.fs.path.join(a, &.{ work, name });
        var failed_err = std.Io.Writer.Allocating.init(a);
        const failed = try g.command(a, &.{ "--commits", commits, "--git", git, "--indexer", exe, "--work", ix, "--out", failed_out }, g.realGit, g.realIndexer, &failed_err.writer);
        try t.expectEqual(@as(u8, 1), failed);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "agreement: the indexer {s} failed\n", .{exe}), failed_err.written());
        try t.expectError(error.FileNotFound, std.fs.cwd().access(failed_out, .{}));
    }
}
