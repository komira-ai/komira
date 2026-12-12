//! The `[sbom]` of a program that links vendored C libraries (BUCK, `sbom_names_the_native_libraries`):
//!
//!   - the SBOM of `sbomtls`, which links s2n-tls (and through it aws-lc) and imports sbom_side, is its
//!     golden byte for byte;
//!   - it names aws-lc, reached only through s2n-tls's own deps, and s2n-tls, each once as a `native:`
//!     component with the version, the SHA-256 of the source archive and the download URL of its pin,
//!     before the package sbom_side and the toolchain;
//!   - every SBOM, the TLS program's, the fixture program's and that of the program with no dependency,
//!     names the Mojo compiler last as `toolchain:mojo-compiler`, with one version, SHA-256 and URL.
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

/// Fails unless `c` is the pinned component `ref` with this version, SHA-256 and URL.
fn expectPinned(c: Component, ref: []const u8, version: []const u8, sha256: []const u8, url: []const u8) !void {
    try t.expectEqualStrings(ref, c.@"bom-ref");
    try t.expectEqualStrings("library", c.@"type");
    try t.expectEqualStrings(ref[std.mem.indexOfScalar(u8, ref, ':').? + 1 ..], c.name);
    try t.expectEqualStrings(version, c.version.?);
    try t.expectEqual(@as(usize, 1), c.hashes.?.len);
    try t.expectEqualStrings("SHA-256", c.hashes.?[0].alg);
    try t.expectEqualStrings(sha256, c.hashes.?[0].content);
    try t.expectEqual(@as(usize, 1), c.externalReferences.?.len);
    try t.expectEqualStrings("distribution", c.externalReferences.?[0].@"type");
    try t.expectEqualStrings(url, c.externalReferences.?[0].url);
}

test "the TLS program's SBOM is its golden byte for byte" {
    var w = try Work.init();
    defer w.deinit();
    try t.expectEqualStrings(w.read("golden.cdx.json"), w.read("sbomtls.cdx.json"));
}

test "the TLS program's SBOM names aws-lc and s2n-tls with their pinned version and source archive SHA-256" {
    var w = try Work.init();
    defer w.deinit();
    const s = try parse(&w, "sbomtls.cdx.json");
    try t.expectEqualStrings("sbomtls", s.metadata.component.name);
    try t.expectEqual(@as(usize, 4), s.components.len);
    try expectPinned(
        s.components[0],
        "native:aws-lc",
        "1.39.0",
        "37f5a379081b97adba3e1316017e09484d6c4ed6dc336d57fae6f0b7b27472fc",
        "https://github.com/aws/aws-lc/archive/refs/tags/v1.39.0.tar.gz",
    );
    try expectPinned(
        s.components[1],
        "native:s2n-tls",
        "1.5.6",
        "85602d0ad672cb233052504624dec23b47fc6d324bb82bd6eaff13b8f652dec3",
        "https://github.com/aws/s2n-tls/archive/refs/tags/v1.5.6.tar.gz",
    );
    try t.expectEqualStrings("package:sbom_side", s.components[2].@"bom-ref");
    try t.expect(s.components[2].version == null);
}

test "every SBOM names the Mojo compiler of the toolchain pin last" {
    var w = try Work.init();
    defer w.deinit();
    for ([_][]const u8{ "sbomtls.cdx.json", "sbomprog.cdx.json", "alone.cdx.json" }) |name| {
        const s = try parse(&w, name);
        try expectPinned(
            s.components[s.components.len - 1],
            "toolchain:mojo-compiler",
            "1.2.0",
            "a746d7db173a9882e7073ae6d905acfe383a754faecb4a53710b7b90db377e6b",
            "https://conda.modular.com/max/linux-64/mojo-compiler-1.2.0-release.conda",
        );
    }
}
