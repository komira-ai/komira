//! The check of a mojo_binary's `[sbom]` against the link inputs (BUCK,
//! `sbom_check_refuses_an_unlisted_library`), the tool the rule runs
//! (tools/build/mojo/tools/sbom_check.zig), over the TLS program's real SBOM:
//!
//!   - held to its closure and to link inputs of aws-lc and s2n-tls, it passes and is copied unchanged;
//!   - with the component of aws-lc taken out, it is refused (exit 1): stderr names aws-lc and the link
//!     input it is linked from, and nothing else, and no output is written;
//!   - held to link inputs that also take a zstd archive, it is refused, naming zstd as linked and not listed;
//!   - held to link inputs without s2n-tls, it is refused, naming its component as not linked;
//!   - held to link inputs with an archive of a third_party package that has no pin, it is refused, naming it.
const std = @import("std");
const t = std.testing;

const AWSLC = "buck-out/v2/gen/komira/0123/third_party/aws-lc/__crypto_prefixed__/libcrypto_prefixed.pic.a";
const S2N = "buck-out/v2/gen/komira/0123/third_party/s2n-tls/__s2n_prefixed__/libs2n_prefixed.pic.a";
const ZSTD = "buck-out/v2/gen/komira/0123/third_party/zstd/__zstd_prefixed__/libzstd_prefixed.pic.a";
const ZLIB = "buck-out/v2/gen/komira/0123/third_party/zlib/__z__/libz.pic.a";

const VENDORS = [_][]const u8{
    "--vendor=src/awslc=aws-lc",
    "--vendor=third_party/aws-lc=aws-lc",
    "--vendor=third_party/s2n-tls=s2n-tls",
    "--vendor=third_party/zstd=zstd",
};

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

    /// The tool over the document `sbom`, held to the TLS program's closure (sbom_side), the vendors and
    /// the link inputs `links`, writing `out`.
    fn check(self: *Work, sbom: []const u8, out: []const u8, links: []const []const u8) !Run {
        const a = self.arena.allocator();
        const tool = try std.process.getEnvVarOwned(a, "SBOM_CHECK");
        var argv = std.ArrayList([]const u8).empty;
        try argv.appendSlice(a, &.{ tool, "--program", "sbomtls", "--sbom", self.p(sbom), "--out", self.p(out), "--pkg=buck-out/sbom_side/pkg/sbom_side.mojoc" });
        try argv.appendSlice(a, &VENDORS);
        try argv.append(a, "--link-input=-lpthread");
        for (links) |l| try argv.append(a, try std.fmt.allocPrint(a, "--link-input={s}", .{l}));
        const r = try std.process.Child.run(.{ .allocator = a, .argv = argv.items });
        return .{ .term = r.term, .stderr = r.stderr };
    }

    /// Fails unless the run was refused with exactly the findings `want` about `sbom`, and wrote no `out`.
    fn expectRefused(self: *Work, r: Run, sbom: []const u8, out: []const u8, want: []const []const u8) !void {
        const a = self.arena.allocator();
        var text = std.ArrayList(u8).empty;
        for (want) |f| try text.appendSlice(a, try std.fmt.allocPrint(a, "sbom_check: {s}: {s}\n", .{ self.p(sbom), f }));
        try t.expectEqualStrings(text.items, r.stderr);
        try t.expectEqual(std.process.Child.Term{ .Exited = 1 }, r.term);
        try t.expect(!self.exists(out));
    }
};

test "the TLS program's SBOM held to its link inputs passes and is copied unchanged" {
    var w = try Work.init();
    defer w.deinit();
    const r = try w.check("sbomtls.cdx.json", "passed.cdx.json", &.{ S2N, AWSLC });
    try t.expectEqualStrings("", r.stderr);
    try t.expectEqual(std.process.Child.Term{ .Exited = 0 }, r.term);
    try t.expectEqualStrings(w.read("sbomtls.cdx.json"), w.read("passed.cdx.json"));
}

test "the SBOM without a library the program links is refused, naming the library and its input" {
    var w = try Work.init();
    defer w.deinit();
    const real = w.read("sbomtls.cdx.json");
    const from = std.mem.indexOf(u8, real, "{\"type\":\"library\",\"bom-ref\":\"native:aws-lc\"") orelse return error.TestUnexpectedResult;
    const to = std.mem.indexOf(u8, real, "{\"type\":\"library\",\"bom-ref\":\"native:s2n-tls\"") orelse return error.TestUnexpectedResult;
    w.put("unlisted.cdx.json", try std.mem.concat(w.arena.allocator(), u8, &.{ real[0..from], real[to..] }));
    const r = try w.check("unlisted.cdx.json", "unlisted.out.json", &.{ S2N, AWSLC });
    try w.expectRefused(r, "unlisted.cdx.json", "unlisted.out.json", &.{"the library `aws-lc` is linked (" ++ AWSLC ++ ") but is not a component"});
}

test "the SBOM held to a link that also takes another vendored library is refused, naming it" {
    var w = try Work.init();
    defer w.deinit();
    const r = try w.check("sbomtls.cdx.json", "zstd.out.json", &.{ S2N, AWSLC, ZSTD });
    try w.expectRefused(r, "sbomtls.cdx.json", "zstd.out.json", &.{"the library `zstd` is linked (" ++ ZSTD ++ ") but is not a component"});
}

test "the SBOM held to a link without one of its libraries is refused, naming the component" {
    var w = try Work.init();
    defer w.deinit();
    const r = try w.check("sbomtls.cdx.json", "unlinked.out.json", &.{AWSLC});
    try w.expectRefused(r, "sbomtls.cdx.json", "unlinked.out.json", &.{"the component `native:s2n-tls` is not linked: no link input is of its packages"});
}

test "the SBOM held to a link that takes an archive of an unpinned third_party package is refused" {
    var w = try Work.init();
    defer w.deinit();
    const r = try w.check("sbomtls.cdx.json", "unpinned.out.json", &.{ S2N, AWSLC, ZLIB });
    try w.expectRefused(r, "sbomtls.cdx.json", "unpinned.out.json", &.{"the link input " ++ ZLIB ++ " is of third_party/zlib, which no --vendor names: it has no pin"});
}
