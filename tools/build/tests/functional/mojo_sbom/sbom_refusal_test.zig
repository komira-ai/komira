//! The check of a mojo_binary's `[sbom]` (BUCK, `sbom_check_refuses_a_missing_package`), the tool the rule
//! runs (tools/build/mojo/tools/sbom_check.zig), over the fixture program's real SBOM:
//!
//!   - held to the program's closure (sbom_leaf, sbom_mid, sbom_side), it passes and is copied unchanged;
//!   - with the component of sbom_leaf taken out, it is refused (exit 1): stderr names that package of the
//!     closure and nothing else, and no output is written;
//!   - held to a closure without sbom_side, it is refused, naming that component as no package of the closure.
const std = @import("std");
const t = std.testing;

const LEAF = "{\"type\":\"library\",\"bom-ref\":\"package:sbom_leaf\",\"name\":\"sbom_leaf\"},";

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
        return std.fs.cwd().readFileAlloc(self.arena.allocator(), self.p(name), 1 << 24) catch |e| std.debug.panic("cannot read {s}: {s}", .{ name, @errorName(e) });
    }

    fn put(self: *Work, name: []const u8, data: []const u8) void {
        std.fs.cwd().writeFile(.{ .sub_path = self.p(name), .data = data }) catch @panic("write");
    }

    fn exists(self: *Work, name: []const u8) bool {
        std.fs.cwd().access(self.p(name), .{}) catch return false;
        return true;
    }

    const Run = struct { term: std.process.Child.Term, stderr: []const u8 };

    /// The tool over the document `sbom`, held to the packages `closure` (import names), writing `out`.
    fn check(self: *Work, sbom: []const u8, out: []const u8, closure: []const []const u8) !Run {
        const a = self.arena.allocator();
        const tool = try std.process.getEnvVarOwned(a, "SBOM_CHECK");
        var argv = std.ArrayList([]const u8).empty;
        try argv.appendSlice(a, &.{ tool, "--program", "sbomprog", "--sbom", self.p(sbom), "--out", self.p(out) });
        for (closure) |n| try argv.append(a, try std.fmt.allocPrint(a, "--pkg=buck-out/{s}/pkg/{s}.mojoc", .{ n, n }));
        const r = try std.process.Child.run(.{ .allocator = a, .argv = argv.items });
        return .{ .term = r.term, .stderr = r.stderr };
    }
};

const CLOSURE = [_][]const u8{ "sbom_leaf", "sbom_mid", "sbom_side" };

test "the fixture program's SBOM held to its closure passes and is copied unchanged" {
    var w = try Work.init();
    defer w.deinit();
    const r = try w.check("sbomprog.cdx.json", "passed.cdx.json", &CLOSURE);
    try t.expectEqualStrings("", r.stderr);
    try t.expectEqual(std.process.Child.Term{ .Exited = 0 }, r.term);
    try t.expectEqualStrings(w.read("sbomprog.cdx.json"), w.read("passed.cdx.json"));
}

test "the SBOM without a package of the closure is refused, naming the package" {
    var w = try Work.init();
    defer w.deinit();
    const real = w.read("sbomprog.cdx.json");
    const i = std.mem.indexOf(u8, real, LEAF) orelse return error.TestUnexpectedResult;
    const cut = try std.mem.concat(w.arena.allocator(), u8, &.{ real[0..i], real[i + LEAF.len ..] });
    w.put("missing.cdx.json", cut);
    const r = try w.check("missing.cdx.json", "missing.out.json", &CLOSURE);
    try t.expectEqual(std.process.Child.Term{ .Exited = 1 }, r.term);
    const want = try std.fmt.allocPrint(w.arena.allocator(), "sbom_check: {s}: the package `sbom_leaf` of the closure is not a component\n", .{w.p("missing.cdx.json")});
    try t.expectEqualStrings(want, r.stderr);
    try t.expect(!w.exists("missing.out.json"));
}

test "the SBOM held to a closure without one of its components is refused, naming the component" {
    var w = try Work.init();
    defer w.deinit();
    const r = try w.check("sbomprog.cdx.json", "extra.out.json", &.{ "sbom_leaf", "sbom_mid" });
    try t.expectEqual(std.process.Child.Term{ .Exited = 1 }, r.term);
    const want = try std.fmt.allocPrint(w.arena.allocator(), "sbom_check: {s}: the component `sbom_side` is not a package of the closure\n", .{w.p("sbomprog.cdx.json")});
    try t.expectEqualStrings(want, r.stderr);
    try t.expect(!w.exists("extra.out.json"));
}
