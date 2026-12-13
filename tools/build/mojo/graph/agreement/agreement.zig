//! agreement: the change of each landed commit of a list, for the selector agreement check
//! (../agreement.bxl, ../README.md "Selector agreement").
//!
//! usage: agreement --commits FILE --git PATH --indexer PATH --work DIR --out FILE
//!
//! git is the program `--git` names (`git` finds it on PATH), run in the working directory, a clone that
//! holds every listed commit. FILE (`--commits`) holds one full commit id (40 lowercase hex digits) per line; a blank line and a line
//! starting with `#` are skipped, and an id that is not one, or one given twice, is refused. For each
//! commit C, in the file's order, git gives the files C changes against its first parent
//! (`git diff --no-renames --name-status -z C^1 C`; a rename is a delete and an add). Each `.mojo` file is then
//! indexed twice by the indexer at PATH (the syntactic indexer of the `[graph]` sub-target, the same
//! program), once as it was in C^1 and once as it is in C (`git show`), and its public symbols compared;
//! the side the diff's status says the file is absent from (an added file's parent, a deleted file's
//! commit) has none.
//!
//! The output, one argument of the BXL check per line (Buck2 reads an `@file` one argument per line):
//!
//!     commit <id>
//!     file <public|body|other> <path>
//!
//! a `commit` line for each commit, followed by a `file` line for each file it changes, in git's order:
//! `public` a `.mojo` file whose public symbols differ between the two sides, `body` one whose do not,
//! `other` any other file. Every scratch file is under `--work`.
//!
//! Exit status: 0 the output is written; 1 a commit or a file cannot be read (the line on stderr names
//! it), or the indexer failed; 2 bad usage.

const std = @import("std");

pub const Error = error{ GitFailed, IndexerFailed, BadCommits } || std.mem.Allocator.Error;

/// One run of git: its exit code (null when it did not exit) and its stdout.
pub const Run = struct { code: ?u8, stdout: []const u8 };

/// git, as the tool sees it: the real one (`real_git`) or a test's.
pub const Git = struct {
    ctx: *anyopaque,
    runFn: *const fn (ctx: *anyopaque, a: std.mem.Allocator, args: []const []const u8) Error!Run,

    fn run(self: Git, a: std.mem.Allocator, args: []const []const u8) Error!Run {
        return self.runFn(self.ctx, a, args);
    }
};

/// The indexer, as the tool sees it: the public.syms bytes of one source of repository path `name`
/// whose text is `text`.
pub const Indexer = struct {
    ctx: *anyopaque,
    symsFn: *const fn (ctx: *anyopaque, a: std.mem.Allocator, name: []const u8, text: []const u8) Error![]const u8,

    fn syms(self: Indexer, a: std.mem.Allocator, name: []const u8, text: []const u8) Error![]const u8 {
        return self.symsFn(self.ctx, a, name, text);
    }
};

pub const Kind = enum { public, body, other };

pub const Change = struct { kind: Kind, path: []const u8 };

/// Where a refusal or a failure is said: one line, then the error.
pub const Report = struct {
    line: []const u8 = "",
};

fn isId(s: []const u8) bool {
    if (s.len != 40) return false;
    for (s) |c| if (!((c >= '0' and c <= '9') or (c >= 'a' and c <= 'f'))) return false;
    return true;
}

/// The commit ids of a `--commits` file, in order.
pub fn parseCommits(a: std.mem.Allocator, text: []const u8, report: *Report) Error![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    var seen = std.StringHashMap(usize).init(a);
    var it = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (it.next()) |raw| {
        n += 1;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (!isId(line)) {
            report.line = try std.fmt.allocPrint(a, "agreement: line {d} of the commits is not a full commit id (40 lowercase hex digits): {s}", .{ n, line });
            return error.BadCommits;
        }
        if (seen.get(line)) |first| {
            report.line = try std.fmt.allocPrint(a, "agreement: line {d} of the commits repeats line {d}: {s}", .{ n, first, line });
            return error.BadCommits;
        }
        try seen.put(line, n);
        try out.append(a, line);
    }
    if (out.items.len == 0) {
        report.line = "agreement: the commits list no commit";
        return error.BadCommits;
    }
    return out.items;
}

/// The text of `path` at `rev`. Any failure fails the run: the diff's status says which side a file
/// is absent from, so a failing `git show` is never read as an absent file.
fn show(a: std.mem.Allocator, git: Git, rev: []const u8, path: []const u8, report: *Report) Error![]const u8 {
    const spec = try std.fmt.allocPrint(a, "{s}:{s}", .{ rev, path });
    const r = try git.run(a, &.{ "show", spec });
    if (r.code == @as(?u8, 0)) return r.stdout;
    report.line = try std.fmt.allocPrint(a, "agreement: git show {s} failed", .{spec});
    return error.GitFailed;
}

/// The public.syms of a source that may not exist: none when it does not.
fn symsOf(a: std.mem.Allocator, indexer: Indexer, path: []const u8, text: ?[]const u8) Error![]const u8 {
    const t = text orelse return "public.syms 1\n";
    return indexer.syms(a, path, t);
}

/// The files `commit` changes against its first parent, each with its kind. git writes the diff as
/// NUL-separated status and path pairs (`-z`), so a path is read as it is, never quoted; an added file
/// (`A`) has no parent side and a deleted one (`D`) no commit side.
pub fn changesOf(a: std.mem.Allocator, git: Git, indexer: Indexer, commit: []const u8, report: *Report) Error![]const Change {
    const parent = try std.fmt.allocPrint(a, "{s}^1", .{commit});
    const r = try git.run(a, &.{ "diff", "--no-renames", "--name-status", "-z", parent, commit });
    if (r.code != @as(?u8, 0)) {
        report.line = try std.fmt.allocPrint(a, "agreement: git diff of commit {s} failed: is it in this clone's history?", .{commit});
        return error.GitFailed;
    }
    var out = std.ArrayList(Change).empty;
    var it = std.mem.splitScalar(u8, r.stdout, 0);
    while (it.next()) |status| {
        if (status.len == 0) continue;
        const path = it.next() orelse "";
        if (path.len == 0) {
            report.line = try std.fmt.allocPrint(a, "agreement: git diff of commit {s} wrote the status {s} with no path", .{ commit, status });
            return error.GitFailed;
        }
        if (!std.mem.endsWith(u8, path, ".mojo")) {
            try out.append(a, .{ .kind = .other, .path = path });
            continue;
        }
        const before = if (status[0] == 'A') null else try show(a, git, parent, path, report);
        const after = if (status[0] == 'D') null else try show(a, git, commit, path, report);
        const kind: Kind = if (std.mem.eql(u8, try symsOf(a, indexer, path, before), try symsOf(a, indexer, path, after))) .body else .public;
        try out.append(a, .{ .kind = kind, .path = path });
    }
    return out.items;
}

/// The output for `commits`: a `commit` line, then the `file` lines, for each.
pub fn render(a: std.mem.Allocator, git: Git, indexer: Indexer, commits: []const []const u8, report: *Report) Error![]const u8 {
    var out = std.ArrayList(u8).empty;
    for (commits) |c| {
        try out.appendSlice(a, try std.fmt.allocPrint(a, "commit {s}\n", .{c}));
        for (try changesOf(a, git, indexer, c, report)) |ch| {
            try out.appendSlice(a, try std.fmt.allocPrint(a, "file {s} {s}\n", .{ @tagName(ch.kind), ch.path }));
        }
    }
    return out.items;
}

pub const Options = struct { commits: []const u8, git: []const u8, indexer: []const u8, work: []const u8, out: []const u8 };

/// The options of the command line, or null with the reason in `report`.
pub fn parseArgs(a: std.mem.Allocator, args: []const []const u8, report: *Report) Error!?Options {
    var commits: ?[]const u8 = null;
    var git: ?[]const u8 = null;
    var indexer: ?[]const u8 = null;
    var work: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const slot: *?[]const u8 = if (std.mem.eql(u8, args[i], "--commits"))
            &commits
        else if (std.mem.eql(u8, args[i], "--git"))
            &git
        else if (std.mem.eql(u8, args[i], "--indexer"))
            &indexer
        else if (std.mem.eql(u8, args[i], "--work"))
            &work
        else if (std.mem.eql(u8, args[i], "--out"))
            &out
        else {
            report.line = try std.fmt.allocPrint(a, "agreement: unknown option {s}", .{args[i]});
            return null;
        };
        if (i + 1 >= args.len) {
            report.line = try std.fmt.allocPrint(a, "agreement: {s} has no value", .{args[i]});
            return null;
        }
        if (slot.* != null) {
            report.line = try std.fmt.allocPrint(a, "agreement: {s} is given twice", .{args[i]});
            return null;
        }
        slot.* = args[i + 1];
    }
    const names = [_][]const u8{ "--commits", "--git", "--indexer", "--work", "--out" };
    for ([_]?[]const u8{ commits, git, indexer, work, out }, names) |v, name| {
        if (v == null) {
            report.line = try std.fmt.allocPrint(a, "agreement: {s} is required", .{name});
            return null;
        }
    }
    return .{ .commits = commits.?, .git = git.?, .indexer = indexer.?, .work = work.?, .out = out.? };
}

// ---- The real git and indexer ----------------------------------------------------------------------------

/// The git program at `exe`, run in the working directory.
pub const RealGit = struct {
    exe: []const u8,

    fn runFn(ctx: *anyopaque, a: std.mem.Allocator, args: []const []const u8) Error!Run {
        const self: *RealGit = @ptrCast(@alignCast(ctx));
        var argv = std.ArrayList([]const u8).empty;
        try argv.append(a, self.exe);
        try argv.appendSlice(a, args);
        const r = std.process.Child.run(.{ .allocator = a, .argv = argv.items, .max_output_bytes = 1 << 28 }) catch return error.GitFailed;
        return .{ .code = exitCode(r.term), .stdout = r.stdout };
    }

    pub fn git(self: *RealGit) Git {
        return .{ .ctx = self, .runFn = runFn };
    }
};

/// A process's exit code, or null when it did not exit.
fn exitCode(term: std.process.Child.Term) ?u8 {
    return switch (term) {
        .Exited => |c| c,
        else => null,
    };
}

/// The indexer program at `exe`, run with its scratch files under `work`.
pub const RealIndexer = struct {
    exe: []const u8,
    work: []const u8,
    count: usize = 0,

    fn symsFn(ctx: *anyopaque, a: std.mem.Allocator, name: []const u8, text: []const u8) Error![]const u8 {
        const self: *RealIndexer = @ptrCast(@alignCast(ctx));
        self.count += 1;
        const dir = try std.fmt.allocPrint(a, "{s}/{d}", .{ self.work, self.count });
        const src = try std.fmt.allocPrint(a, "{s}/source.mojo", .{dir});
        const files = try std.fmt.allocPrint(a, "{s}/files", .{dir});
        const syms = try std.fmt.allocPrint(a, "{s}/public.syms", .{dir});
        std.fs.cwd().makePath(dir) catch return error.IndexerFailed;
        std.fs.cwd().writeFile(.{ .sub_path = src, .data = text }) catch return error.IndexerFailed;
        const pair = try std.fmt.allocPrint(a, "{s}={s}", .{ name, src });
        const r = std.process.Child.run(.{ .allocator = a, .argv = &.{ self.exe, "--language", "mojo", "--package", "agreement", "--files-out", files, "--syms-out", syms, "--", pair } }) catch return error.IndexerFailed;
        if (exitCode(r.term) != @as(?u8, 0)) return error.IndexerFailed;
        return std.fs.cwd().readFileAlloc(a, syms, 1 << 26) catch return error.IndexerFailed;
    }

    pub fn indexer(self: *RealIndexer) Indexer {
        return .{ .ctx = self, .symsFn = symsFn };
    }
};

/// The whole command: read the commits, render, write `--out`. The exit status. `make_git` and
/// `make_indexer` make the git and the indexer of the options (`realGit` and `realIndexer`, or a test's).
pub fn command(
    a: std.mem.Allocator,
    args: []const []const u8,
    make_git: *const fn (exe: []const u8, a: std.mem.Allocator) Error!Git,
    make_indexer: *const fn (exe: []const u8, work: []const u8, a: std.mem.Allocator) Error!Indexer,
    stderr: *std.Io.Writer,
) Error!u8 {
    var report = Report{};
    const opts = try parseArgs(a, args, &report) orelse {
        stderr.print("{s}\nusage: agreement --commits FILE --git PATH --indexer PATH --work DIR --out FILE\n", .{report.line}) catch {};
        return 2;
    };
    const text = std.fs.cwd().readFileAlloc(a, opts.commits, 1 << 24) catch {
        stderr.print("agreement: cannot read the commits {s}\n", .{opts.commits}) catch {};
        return 1;
    };
    const git = try make_git(opts.git, a);
    const ix = try make_indexer(opts.indexer, opts.work, a);
    const out = blk: {
        const commits = parseCommits(a, text, &report) catch |e| break :blk e;
        break :blk render(a, git, ix, commits, &report);
    } catch |e| switch (e) {
        error.OutOfMemory => return e,
        error.IndexerFailed => {
            stderr.print("agreement: the indexer {s} failed\n", .{opts.indexer}) catch {};
            return 1;
        },
        else => {
            stderr.print("{s}\n", .{report.line}) catch {};
            return 1;
        },
    };
    std.fs.cwd().writeFile(.{ .sub_path = opts.out, .data = out }) catch {
        stderr.print("agreement: cannot write {s}\n", .{opts.out}) catch {};
        return 1;
    };
    return 0;
}

/// A RealGit for `exe`, made in `a`.
pub fn realGit(exe: []const u8, a: std.mem.Allocator) Error!Git {
    const r = try a.create(RealGit);
    r.* = .{ .exe = exe };
    return r.git();
}

/// A RealIndexer for `exe` and `work`, made in `a`.
pub fn realIndexer(exe: []const u8, work: []const u8, a: std.mem.Allocator) Error!Indexer {
    const r = try a.create(RealIndexer);
    r.* = .{ .exe = exe, .work = work };
    return r.indexer();
}
