//! Changes of different declarations of the plan format merge without a
//! conflict, held with the pinned git (`GIT`) over the real files of
//! src/plan_proto: its `.proto` files, the Mojo generated from them
//! (`PROTO_GEN`, `PROTOC`, `PLUGIN`) and the package's lock,
//! `buildrules.mojo.lock.bzl`, which lists each generated file with its sha256
//! for each platform.
//!
//! Each branch makes one of `changes` to the `.proto` text, regenerates and
//! rewrites the lock's lines, as a pull request does. Every two branches must
//! merge (`git merge-tree`), and the merged tree must be what the generator
//! writes for both changes at once, so the second to land has nothing to
//! regenerate.

const std = @import("std");
const kit = @import("driver_kit");
const t = std.testing;

/// The options src/plan_proto/BUCK gives the plugin. The first test holds what
/// they generate to the package's own generation.
const options = "default_wire=proto,default_protocol=connect,package_prefix=plan_proto,one_declaration_per_file=true";

const modules = [_][]const u8{ "bound_source", "optimized_plan", "plan", "plan_vocabulary" };

const gen_dir = "src/plan_proto/generated/plan_proto";

const Change = struct {
    branch: []const u8,
    module: []const u8,
    /// The declaration (`enum X`, `message X`) that gains `text` as its last
    /// line, or that a new declaration `text` goes before.
    at: []const u8,
    text: []const u8,
    new: bool = false,
};

const changes = [_]Change{
    // Two enums whose files are neighbours in the lock but for a `_next` file.
    .{ .branch = "math_fn1", .module = "plan_vocabulary", .at = "enum MathFn1", .text = "  MERGE_CASE_A = 900;" },
    .{ .branch = "math_fn2", .module = "plan_vocabulary", .at = "enum MathFn2", .text = "  MERGE_CASE_B = 900;" },
    // Two messages that are neighbours the same way.
    .{ .branch = "col_idx", .module = "plan", .at = "message WireColIdx", .text = "  uint32 merge_case = 900;" },
    .{ .branch = "col_ref", .module = "plan", .at = "message WireColRef", .text = "  string merge_case = 900;" },
    // The message most changes of the expression format edit.
    .{ .branch = "expr", .module = "plan", .at = "message WireExpr", .text = "  WireColRef merge_case = 900;" },
    // New declarations, one of them the first of its module in name order.
    .{ .branch = "new_message", .module = "plan", .at = "message WireAlias", .text = "message WireMergeCase {\n  WireExpr of = 1;\n}\n", .new = true },
    .{ .branch = "new_first_message", .module = "plan", .at = "message WireSortNode", .text = "message AMergeCase {\n  uint32 n = 1;\n}\n", .new = true },
    .{ .branch = "new_enum", .module = "plan_vocabulary", .at = "enum JoinType", .text = "enum HMergeCase {\n  H_MERGE_CASE_UNSPECIFIED = 0;\n}\n", .new = true },
    .{ .branch = "optimized", .module = "optimized_plan", .at = "message ScanPin", .text = "  uint32 merge_case = 900;" },
};

fn make(al: std.mem.Allocator, proto: []const u8, c: Change) ![]const u8 {
    const head = try std.fmt.allocPrint(al, "\n{s} {{", .{c.at});
    const start = std.mem.indexOf(u8, proto, head) orelse {
        std.debug.print("{s}.proto has no `{s}`\n", .{ c.module, c.at });
        return error.NoSuchDeclaration;
    };
    if (c.new) return std.fmt.allocPrint(al, "{s}\n{s}{s}", .{ proto[0..start], c.text, proto[start..] });
    const end = std.mem.indexOfPos(u8, proto, start, "\n}") orelse return error.NoEnd;
    return std.fmt.allocPrint(al, "{s}\n{s}{s}", .{ proto[0..end], c.text, proto[end..] });
}

const Repo = struct {
    ctx: *kit.Ctx,
    git: []const u8,
    data: []const u8,

    fn init(ctx: *kit.Ctx) !Repo {
        const al = ctx.alloc();
        const r = Repo{
            .ctx = ctx,
            .git = try std.fs.path.join(al, &.{ try ctx.env("GIT"), "bin", "git" }),
            .data = try ctx.env("KOMIRA_TEST_WORK"),
        };
        _ = try r.ok(&.{ "init", "-q", "-b", "main", "." });
        return r;
    }

    fn run(r: Repo, args: []const []const u8) !kit.Result {
        return r.ctx.runTool(r.git, args, &.{
            .{ "HOME", r.ctx.dir },
            .{ "LC_ALL", "C" },
            .{ "GIT_CONFIG_NOSYSTEM", "1" },
            .{ "GIT_AUTHOR_NAME", "Merge Case" },
            .{ "GIT_AUTHOR_EMAIL", "case@example.com" },
            .{ "GIT_COMMITTER_NAME", "Merge Case" },
            .{ "GIT_COMMITTER_EMAIL", "case@example.com" },
        });
    }

    fn ok(r: Repo, args: []const []const u8) ![]const u8 {
        const res = try r.run(args);
        if (res.code != 0) {
            std.debug.print("git {s}: exit {d}\n{s}{s}\n", .{ args[0], res.code, res.stdout, res.stderr });
            return error.GitFailed;
        }
        return std.mem.trim(u8, res.stdout, "\n");
    }

    fn source(r: Repo, path: []const u8) ![]const u8 {
        const al = r.ctx.alloc();
        return std.fs.cwd().readFileAlloc(al, try std.fs.path.join(al, &.{ r.data, path }), 1 << 24);
    }

    /// Writes the `.proto` files with the changes `with`, what the generator
    /// writes for them and the lock that lists it, as the whole work tree.
    fn lay(r: Repo, with: []const Change) !void {
        const al = r.ctx.alloc();
        const root = r.ctx.dir;
        const protos = try std.fs.path.join(al, &.{ root, "src/plan_proto/komira/plan/v1" });
        try std.fs.cwd().deleteTree(try std.fs.path.join(al, &.{ root, "src" }));
        try std.fs.cwd().makePath(protos);
        var argv = std.ArrayList([]const u8).empty;
        try argv.appendSlice(al, &.{
            try r.ctx.env("BUSYBOX"),                           try r.ctx.env("PROTOC"),
            try r.ctx.env("PLUGIN"),                            "mojo",
            try std.fs.path.join(al, &.{ root, gen_dir }),      options,
            "1",                                                try std.fs.path.join(al, &.{ root, "src/plan_proto" }),
            try std.fmt.allocPrint(al, "{d}", .{modules.len}),
        });
        for (modules) |m| try argv.append(al, try std.fmt.allocPrint(al, "{s}.mojo", .{m}));
        for (modules) |m| {
            const rel = try std.fmt.allocPrint(al, "komira/plan/v1/{s}.proto", .{m});
            var text = try r.source(try std.fmt.allocPrint(al, "protos/{s}", .{rel}));
            for (with) |c| {
                if (std.mem.eql(u8, c.module, m)) text = try make(al, text, c);
            }
            try r.ctx.write(try std.fmt.allocPrint(al, "src/plan_proto/{s}", .{rel}), text, 0o644);
            try argv.append(al, rel);
        }
        try std.fs.cwd().makePath(try std.fs.path.join(al, &.{ root, gen_dir }));
        const res = try r.ctx.runTool(try r.ctx.env("PROTO_GEN"), argv.items, &.{});
        if (res.code != 0) {
            std.debug.print("proto_gen: exit {d}\n{s}{s}\n", .{ res.code, res.stdout, res.stderr });
            return error.GenerateFailed;
        }
        try r.ctx.write("src/plan_proto/buildrules.mojo.lock.bzl", try r.lock(), 0o644);
    }

    /// The package's lock with the lines of the generated files, in each of its
    /// graphs, replaced by the lines of the files in the work tree.
    fn lock(r: Repo) ![]const u8 {
        const al = r.ctx.alloc();
        const files = try list(al, try std.fs.path.join(al, &.{ r.ctx.dir, gen_dir }));
        var rows = std.ArrayList(u8).empty;
        for (files, 0..) |f, i| {
            const text = try r.ctx.read(try std.fs.path.join(al, &.{ gen_dir, f }));
            var digest: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(text, &digest, .{});
            try rows.appendSlice(al, try std.fmt.allocPrint(al, "        {{\"path\": \"{s}/{s}\", \"sha256\": \"{s}\"}}{s}\n", .{
                gen_dir, f, std.fmt.bytesToHex(digest, .lower), if (i + 1 < files.len) "," else "",
            }));
        }
        var out = std.ArrayList(u8).empty;
        var inside = false;
        var lines = std.mem.splitScalar(u8, std.mem.trimRight(u8, try r.source("lock.bzl"), "\n"), '\n');
        while (lines.next()) |l| {
            const row = std.mem.startsWith(u8, l, "        {\"path\": \"" ++ gen_dir ++ "/");
            if (row and !inside) try out.appendSlice(al, rows.items);
            inside = row;
            if (!row) {
                try out.appendSlice(al, l);
                try out.append(al, '\n');
            }
        }
        return out.items;
    }

    /// Commits the work tree on a new branch `name` from `main`.
    fn branch(r: Repo, name: []const u8, with: []const Change) !void {
        _ = try r.ok(&.{ "checkout", "-q", "-B", name, "main" });
        try r.lay(with);
        _ = try r.ok(&.{ "add", "-A", "src" });
        _ = try r.ok(&.{ "commit", "-q", "-m", name });
    }

    fn base(r: Repo) !void {
        try r.lay(&.{});
        _ = try r.ok(&.{ "add", "-A", "src" });
        _ = try r.ok(&.{ "commit", "-q", "-m", "base" });
    }
};

/// The files below `dir`, as sorted paths from it.
fn list(al: std.mem.Allocator, dir: []const u8) ![]const []const u8 {
    var d = try std.fs.cwd().openDir(dir, .{ .iterate = true });
    defer d.close();
    var out = std.ArrayList([]const u8).empty;
    var walk = try d.walk(al);
    defer walk.deinit();
    while (try walk.next()) |e| {
        if (e.kind != .directory) try out.append(al, try al.dupe(u8, e.path));
    }
    std.mem.sort([]const u8, out.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
    return out.items;
}

test "with no change, the files and the lock are the package's own" {
    var ctx = try kit.Ctx.init("base", "PROTO_GEN");
    defer ctx.deinit();
    const al = ctx.alloc();
    const repo = try Repo.init(&ctx);
    try repo.lay(&.{});
    const own = try list(al, try std.fs.path.join(al, &.{ repo.data, "generated" }));
    const got = try list(al, try ctx.path(gen_dir));
    try t.expectEqual(own.len, got.len);
    for (own, got) |a, b| {
        try t.expectEqualStrings(a, b);
        try t.expectEqualStrings(
            try repo.source(try std.fs.path.join(al, &.{ "generated", a })),
            try ctx.read(try std.fs.path.join(al, &.{ gen_dir, b })),
        );
    }
    try t.expectEqualStrings(try repo.source("lock.bzl"), try ctx.read("src/plan_proto/buildrules.mojo.lock.bzl"));
}

test "changes of two different declarations merge into what the generator writes for both" {
    var ctx = try kit.Ctx.init("pairs", "PROTO_GEN");
    defer ctx.deinit();
    const al = ctx.alloc();
    const repo = try Repo.init(&ctx);
    try repo.base();
    for (changes) |c| try repo.branch(c.branch, &.{c});
    var failed: usize = 0;
    for (changes, 0..) |a, i| {
        for (changes[i + 1 ..]) |b| {
            const both = try std.fmt.allocPrint(al, "{s}+{s}", .{ a.branch, b.branch });
            const merged = try repo.run(&.{ "merge-tree", "--write-tree", "--name-only", a.branch, b.branch });
            if (merged.code != 0) {
                std.debug.print("{s} does not merge:\n{s}{s}\n", .{ both, merged.stdout, merged.stderr });
                failed += 1;
                continue;
            }
            try repo.branch(both, &.{ a, b });
            const want = try repo.ok(&.{ "rev-parse", try std.fmt.allocPrint(al, "{s}^{{tree}}", .{both}) });
            const got = std.mem.trim(u8, merged.stdout, "\n");
            if (!std.mem.eql(u8, want, got)) {
                std.debug.print("{s} merges into something else than the generator writes:\n{s}\n", .{ both, try repo.ok(&.{ "diff", "--stat", want, got }) });
                failed += 1;
            }
        }
    }
    try t.expectEqual(@as(usize, 0), failed);
}

test "two changes of one declaration conflict, in the .proto too" {
    var ctx = try kit.Ctx.init("same", "PROTO_GEN");
    defer ctx.deinit();
    const repo = try Repo.init(&ctx);
    try repo.base();
    const other = Change{ .branch = "other", .module = "plan", .at = "message WireColRef", .text = "  uint32 other_case = 901;" };
    try repo.branch("col_ref", &.{changes[3]});
    try repo.branch("other", &.{other});
    const merged = try repo.run(&.{ "merge-tree", "--write-tree", "--name-only", "--no-messages", "col_ref", "other" });
    try t.expectEqual(@as(u8, 1), merged.code);
    var lines = std.mem.splitScalar(u8, std.mem.trim(u8, merged.stdout, "\n"), '\n');
    _ = lines.next(); // The tree with the conflict markers.
    for ([_][]const u8{
        "src/plan_proto/buildrules.mojo.lock.bzl",
        gen_dir ++ "/_parts/plan__WireColRef_decl.mojo",
        "src/plan_proto/komira/plan/v1/plan.proto",
    }) |want| try t.expectEqualStrings(want, lines.next() orelse "(nothing)");
    try t.expectEqual(@as(?[]const u8, null), lines.next());
}
