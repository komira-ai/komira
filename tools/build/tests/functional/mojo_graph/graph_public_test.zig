//! The public boundary over a library's `[graph]` outputs (BUCK, `graph_public_refuses_a_leak`): the check
//! that holds the repository's graph snapshot (tools/build/mojo/graph, `:public`) is the public_boundary tool
//! over the snapshot's files, and it reads the outputs of a `[graph]` as text, KGFI objects included.
//!
//!   - a library whose public function holds a word of the deny list is refused: the result names that word
//!     on the line of public.syms that lists it and on each line of the source's KGFI object that holds it,
//!     and nothing else;
//!   - the outputs of a library that holds no such word pass, every file read.
const std = @import("std");
const t = std.testing;

const WORD = "quillfeather";

const Work = struct {
    arena: std.heap.ArenaAllocator,
    dir: []const u8,

    fn init() !Work {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        const dir = try std.process.getEnvVarOwned(arena.allocator(), "KOMIRA_TEST_WORK");
        return .{ .arena = arena, .dir = dir };
    }

    fn deinit(self: *Work) void {
        self.arena.deinit();
    }

    fn p(self: *Work, name: []const u8) []const u8 {
        return std.fs.path.join(self.arena.allocator(), &.{ self.dir, name }) catch @panic("oom");
    }

    fn read(self: *Work, name: []const u8) []const u8 {
        return std.fs.cwd().readFileAlloc(self.arena.allocator(), self.p(name), 1 << 26) catch |e| std.debug.panic("cannot read {s}: {s}", .{ name, @errorName(e) });
    }

    fn put(self: *Work, name: []const u8, data: []const u8) void {
        std.fs.cwd().writeFile(.{ .sub_path = self.p(name), .data = data }) catch @panic("write");
    }

    const Result = struct { status: []const u8, message: []const u8 };

    /// The tool over the tree `tree` with the deny list holding WORD and empty ledgers; its result.
    fn check(self: *Work, tree: []const u8) !Result {
        const a = self.arena.allocator();
        self.put("deny.txt", WORD ++ "\n");
        self.put("holds.tsv", "# none\n");
        self.put("hosts.tsv", "# none\n");
        const out = try std.fmt.allocPrint(a, "{s}.json", .{tree});
        const tool = try std.process.getEnvVarOwned(a, "PUBLIC_BOUNDARY");
        const argv = [_][]const u8{
            tool,
            "--tree",
            self.p(tree),
            "--prefix",
            "graph//",
            "--holds",
            self.p("holds.tsv"),
            "--holds-name",
            "holds",
            "--hosts",
            self.p("hosts.tsv"),
            "--hosts-name",
            "hosts",
            "--deny",
            self.p("deny.txt"),
            "--from",
            "2025",
            "--public",
            "2026-09-01",
            "--out",
            self.p(out),
        };
        const r = try std.process.Child.run(.{ .allocator = a, .argv = &argv });
        try t.expectEqual(std.process.Child.Term{ .Exited = 0 }, r.term);
        const Json = struct { version: u32, data: Result };
        const parsed = try std.json.parseFromSliceLeaky(Json, a, self.read(out), .{});
        return parsed.data;
    }
};

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

test "a public symbol holding a word of the deny list is refused, on every line that holds it" {
    var w = try Work.init();
    defer w.deinit();
    const a = w.arena.allocator();
    const syms = w.read("leak/public.syms");
    // The indexer names a definition under one namespace per segment of its source's name without the
    // extension, `__init__` included (graph.md, "The indexer").
    try t.expectEqualStrings("public.syms 1\nbuildrules . //functional/mojo_graph:graphleak . functional/mojo_graph/leak/graphleak/__init__/quillfeather_probe().\n", syms);

    // The finding lines the tool must write, from the files: public.syms's second line, and each line
    // of the KGFI object (split at its newline bytes, as the tool reads text) that holds the word.
    const kgfi = "files/functional/mojo_graph/leak/graphleak/__init__.mojo.kgfi";
    var want = std.ArrayList([]const u8).empty;
    try want.append(a, "graph//public.syms:2: deny: " ++ WORD ++ " -- a word of the private deny list");
    var it = std.mem.splitScalar(u8, w.read("leak/" ++ kgfi), '\n');
    var n: usize = 0;
    var in_kgfi: usize = 0;
    while (it.next()) |line| {
        n += 1;
        if (std.ascii.indexOfIgnoreCase(line, WORD) != null) {
            try want.append(a, try std.fmt.allocPrint(a, "graph//{s}:{d}: deny: " ++ WORD ++ " -- a word of the private deny list", .{ kgfi, n }));
            in_kgfi += 1;
        }
    }
    // The object holds the symbol and its display name.
    try t.expect(in_kgfi >= 1);
    std.mem.sort([]const u8, want.items, {}, lessThan);
    var msg = std.ArrayList(u8).empty;
    try msg.appendSlice(a, try std.fmt.allocPrint(a, "public_boundary: {d} finding line(s)\n", .{want.items.len}));
    for (want.items) |l| try msg.appendSlice(a, try std.fmt.allocPrint(a, "{s}\n", .{l}));

    const r = try w.check("leak");
    try t.expectEqualStrings("failure", r.status);
    try t.expectEqualStrings(msg.items, r.message);
}

test "the outputs of a library without such a word pass, every file read" {
    var w = try Work.init();
    defer w.deinit();
    const r = try w.check("clean");
    try t.expectEqualStrings("success", r.status);
    // Two KGFI objects, public.syms and graph.key.
    try t.expectEqualStrings("public_boundary: 4 checked", r.message);
}
