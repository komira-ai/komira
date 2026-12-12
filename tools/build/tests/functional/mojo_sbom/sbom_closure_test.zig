//! The `[sbom]` of a mojo_binary over the build graph (BUCK, `sbom_names_the_closure`):
//!
//!   - the SBOM of `sbomprog`, whose deps are sbom_mid (over sbom_leaf) and sbom_side, is its golden
//!     byte for byte: CycloneDX 1.5, the program as `metadata.component`, no timestamp or serial number;
//!   - its packages are exactly sbom_leaf, sbom_mid and sbom_side, in name order, each once: the
//!     transitive package is there, and sbom_unused, a package of the same directory that the program does
//!     not depend on, and the program itself are not; it links no C library, so it names no native one;
//!   - the SBOM of `sbomalone`, a program with no dependency, names the program and only the toolchain.
const std = @import("std");
const t = std.testing;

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

    fn read(self: *Work, name: []const u8) []const u8 {
        const a = self.arena.allocator();
        const path = std.fs.path.join(a, &.{ self.dir, name }) catch @panic("oom");
        return std.fs.cwd().readFileAlloc(a, path, 1 << 24) catch |e| std.debug.panic("cannot read {s}: {s}", .{ name, @errorName(e) });
    }
};

const Hash = struct { alg: []const u8, content: []const u8 };
const Ref = struct { @"type": []const u8, url: []const u8 };

const Component = struct {
    @"type": []const u8,
    @"bom-ref": []const u8,
    name: []const u8,
    version: ?[]const u8 = null,
    hashes: ?[]const Hash = null,
    externalReferences: ?[]const Ref = null,
};

const Sbom = struct {
    bomFormat: []const u8,
    specVersion: []const u8,
    version: u32,
    metadata: struct { component: Component },
    components: []const Component,
};

fn parse(w: *Work, name: []const u8) !Sbom {
    return std.json.parseFromSliceLeaky(Sbom, w.arena.allocator(), w.read(name), .{});
}

test "the fixture program's SBOM is its golden byte for byte" {
    var w = try Work.init();
    defer w.deinit();
    try t.expectEqualStrings(w.read("golden.cdx.json"), w.read("sbomprog.cdx.json"));
}

test "the fixture program's SBOM names every package of its closure once, then the toolchain, and nothing else" {
    var w = try Work.init();
    defer w.deinit();
    const s = try parse(&w, "sbomprog.cdx.json");
    try t.expectEqualStrings("CycloneDX", s.bomFormat);
    try t.expectEqualStrings("1.5", s.specVersion);
    try t.expectEqualStrings("application", s.metadata.component.@"type");
    try t.expectEqualStrings("sbomprog", s.metadata.component.name);
    const want = [_][]const u8{ "sbom_leaf", "sbom_mid", "sbom_side" };
    try t.expectEqual(want.len + 1, s.components.len);
    for (want, s.components[0..want.len]) |n, c| {
        try t.expectEqualStrings(n, c.name);
        try t.expectEqualStrings("library", c.@"type");
        const ref = try std.fmt.allocPrint(w.arena.allocator(), "package:{s}", .{n});
        try t.expectEqualStrings(ref, c.@"bom-ref");
        try t.expect(c.version == null and c.hashes == null);
    }
    try t.expectEqualStrings("toolchain:mojo-compiler", s.components[want.len].@"bom-ref");
}

test "a program with no dependency has an SBOM naming only the toolchain" {
    var w = try Work.init();
    defer w.deinit();
    const s = try parse(&w, "alone.cdx.json");
    try t.expectEqualStrings("sbomalone", s.metadata.component.name);
    try t.expectEqual(@as(usize, 1), s.components.len);
    try t.expectEqualStrings("toolchain:mojo-compiler", s.components[0].@"bom-ref");
}
