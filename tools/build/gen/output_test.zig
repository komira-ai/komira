//! A library built from its generator's output (built_checks.bzl stages the pieces, for each
//! library of BUILT): `compiled/` is the source directory its `.mojoc` is compiled from,
//! `gen/` the generator's output, `platforms/<platform>/` that output for each Linux release
//! platform the library is built for, `inputs/` what the generator read, and `client` (only for a cloud client,
//! whose generator writes the layout probe beside its modules) a marker. `inputs/` holds the model
//! (`<service>/<api version>`), `endpoint-ruleset` and `partitions` of an AWS client, and `descriptors.binpb` of a library
//! generated from `.proto` files: protoc's FileDescriptorSet of them and their imports.
const std = @import("std");
const t = std.testing;

const probe = "_layout_probe.mojo";

fn workDir() !std.fs.Dir {
    const work = try std.process.getEnvVarOwned(t.allocator, "KOMIRA_TEST_WORK");
    defer t.allocator.free(work);
    return std.fs.openDirAbsolute(work, .{});
}

/// The files under `path` (relative path to bytes), links followed.
fn readTree(a: std.mem.Allocator, root: std.fs.Dir, path: []const u8) !std.StringArrayHashMap([]const u8) {
    var files = std.StringArrayHashMap([]const u8).init(a);
    try collect(a, root, path, "", &files);
    return files;
}

fn collect(a: std.mem.Allocator, root: std.fs.Dir, path: []const u8, rel: []const u8, files: *std.StringArrayHashMap([]const u8)) !void {
    var dir = try root.openDir(path, .{ .iterate = true });
    defer dir.close();
    var it = dir.iterate();
    while (try it.next()) |e| {
        const sub = try std.fs.path.join(a, &.{ path, e.name });
        const name = if (rel.len == 0) try a.dupe(u8, e.name) else try std.fs.path.join(a, &.{ rel, e.name });
        if ((try root.statFile(sub)).kind == .directory) {
            try collect(a, root, sub, name, files);
        } else {
            try files.put(name, try root.readFileAlloc(a, sub, 1 << 26));
        }
    }
}

/// Holds `got` to exactly the files of `want`, byte for byte.
fn expectSame(want: std.StringArrayHashMap([]const u8), got: std.StringArrayHashMap([]const u8)) !void {
    for (want.keys(), want.values()) |name, bytes| {
        const other = got.get(name) orelse {
            std.debug.print("missing: {s}\n", .{name});
            return error.Missing;
        };
        if (!std.mem.eql(u8, bytes, other)) {
            std.debug.print("differs: {s}\n", .{name});
            return error.Differs;
        }
    }
    try t.expectEqual(want.count(), got.count());
}

/// An input a module's header names: with its digest, or by name only (a library built with
/// `one_declaration_per_file`, whose headers name the `.proto` without its digest).
const Pin = struct { name: []const u8, sha256: ?[]const u8 };

/// The next `# input <name> sha256:<digest>` or `# input <name>` line of a module's header (its
/// leading comment lines), or null after the last.
const Pins = struct {
    lines: std.mem.SplitIterator(u8, .scalar),

    fn of(module: []const u8) Pins {
        return .{ .lines = std.mem.splitScalar(u8, module, '\n') };
    }

    fn next(self: *Pins) ?Pin {
        while (self.lines.next()) |l| {
            if (!std.mem.startsWith(u8, l, "#")) return null;
            const prefix = "# input ";
            if (!std.mem.startsWith(u8, l, prefix)) continue;
            const sep = std.mem.indexOf(u8, l, " sha256:") orelse {
                if (l.len == prefix.len or std.mem.indexOfScalar(u8, l[prefix.len..], ' ') != null) continue;
                return .{ .name = l[prefix.len..], .sha256 = null };
            };
            if (sep < prefix.len) continue;
            return .{ .name = l[prefix.len..sep], .sha256 = l[sep + " sha256:".len ..] };
        }
        return null;
    }
};

const descriptors = "descriptors.binpb";
const Digests = std.StringArrayHashMap([]const u8);

fn sha256Hex(a: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return a.dupe(u8, &std.fmt.bytesToHex(digest, .lower));
}

/// The payload of the length-delimited field at the start of `rest.*`, which moves past it.
/// Any other wire type is refused: the two fields read here (FileDescriptorSet.file and
/// FileDescriptorProto.name, each number 1 and written first) are length-delimited.
fn delimited(rest: *[]const u8) ![]const u8 {
    if (rest.len == 0 or rest.*[0] != 0x0a) return error.NotFieldOne;
    var len: usize = 0;
    var shift: u6 = 0;
    var i: usize = 1;
    while (true) : (i += 1) {
        if (i >= rest.len or shift > 28) return error.BadLength;
        const c = rest.*[i];
        len |= @as(usize, c & 0x7f) << shift;
        if (c < 0x80) break;
        shift += 7;
    }
    const start = i + 1;
    if (len > rest.len - start) return error.BadLength;
    const payload = rest.*[start..][0..len];
    rest.* = rest.*[start + len ..];
    return payload;
}

/// The digest of each input a header can name, from the files of `inputs/`: a file of an AWS
/// client by its name, and each descriptor of the set by its import path.
fn digestsOf(a: std.mem.Allocator, inputs: std.StringArrayHashMap([]const u8)) !Digests {
    var out = Digests.init(a);
    for (inputs.keys(), inputs.values()) |name, bytes| {
        if (!std.mem.eql(u8, name, descriptors)) {
            try out.put(name, try sha256Hex(a, bytes));
            continue;
        }
        var rest = bytes;
        while (rest.len > 0) {
            const file = try delimited(&rest);
            var fields = file;
            try out.put(try delimited(&fields), try sha256Hex(a, file));
        }
    }
    return out;
}

/// Whether the input the pin names is an input of this build, at the pinned digest when it pins one.
fn current(inputs: Digests, pin: Pin) bool {
    const have = inputs.get(pin.name) orelse return false;
    return std.mem.eql(u8, have, pin.sha256 orelse return true);
}

/// Whether `rel` is a file the build writes with no input to pin: a package's `__init__.mojo`,
/// or the layout probe.
fn pinsNothing(rel: []const u8) bool {
    return std.mem.eql(u8, std.fs.path.basename(rel), "__init__.mojo") or std.mem.eql(u8, rel, probe);
}

/// Whether the check was told that the library is a cloud client (built_checks.bzl stages the
/// marker `client` for one), whose generator writes the layout probe beside its modules.
fn isClient(root: std.fs.Dir) !bool {
    root.access("client", .{}) catch |e| switch (e) {
        error.FileNotFound => return false,
        else => return e,
    };
    return true;
}

/// Takes the layout probe out of `gen`: a client's output has one, and no other library's does
/// (a library of `.proto` messages or the row types of a database table).
fn takeProbe(gen: *std.StringArrayHashMap([]const u8), client: bool) !void {
    const had = gen.orderedRemove(probe);
    if (client and !had) return error.NoProbe;
    if (!client and had) return error.ProbeOfNoClient;
}

/// Holds every generated module of `gen` to pin at least `least` inputs, each at the digest
/// `inputs` has of it. Returns how many modules there are.
fn expectCurrent(gen: std.StringArrayHashMap([]const u8), inputs: Digests, least: usize) !usize {
    var modules: usize = 0;
    for (gen.keys(), gen.values()) |rel, text| {
        // A hand-written module the generator copies beside its own has no marker.
        if (pinsNothing(rel) or !std.mem.startsWith(u8, text, "# @generated ")) continue;
        modules += 1;
        var pinned: usize = 0;
        var pins = Pins.of(text);
        while (pins.next()) |pin| {
            pinned += 1;
            if (!current(inputs, pin)) {
                if (pin.sha256) |sha| {
                    std.debug.print("{s}: pins {s} at sha256:{s}, which is not an input of this build\n", .{ rel, pin.name, sha });
                } else {
                    std.debug.print("{s}: names the input {s}, which is not an input of this build\n", .{ rel, pin.name });
                }
                return error.Stale;
            }
        }
        if (pinned < least) {
            std.debug.print("{s}: pins {d} inputs, not {d}\n", .{ rel, pinned, least });
            return error.Unpinned;
        }
    }
    return modules;
}

test "the library is compiled from its generator's output: every file but a client's layout probe, which is its first test, and no other" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try workDir();
    defer root.close();
    var gen = try readTree(a, root, "gen");
    try takeProbe(&gen, try isClient(root));
    try t.expect(gen.contains("__init__.mojo"));
    try expectSame(gen, try readTree(a, root, "compiled"));
}

test "every generated module pins the digests of the inputs the build has now, so it is no copy of an older generation" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try workDir();
    defer root.close();
    const staged = try readTree(a, root, "inputs");
    const inputs = try digestsOf(a, staged);
    // An AWS client pins its model, its ruleset and the partitions, each a file of `inputs/`.
    const least: usize = if (staged.contains(descriptors)) 1 else inputs.count();
    try t.expect(try expectCurrent(try readTree(a, root, "gen"), inputs, least) > 0);
}

test "a module that pins an input at other bytes, names an input the build does not have, or pins too few inputs is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // sha256("a\n") and sha256("b\n").
    const sha_a = "87428fc522803d31065e7bce3cf03fe475096631e5e07bbd7a0fde60c4cf25c7";
    const sha_b = "0263829989b6fd954f72baaf2fc64bc2e2f01d692d4de72986ea808f6e99813f";
    const head = "# @generated by g version 1\n# input ";
    // One descriptor, named x/y.proto.
    const descriptor = "\x0a\x09x/y.proto\x12\x01p";
    var files = std.StringArrayHashMap([]const u8).init(a);
    try files.put("svc/2020-01-01", "a\n");
    try files.put("partitions", "b\n");
    try files.put(descriptors, "\x0a\x0e" ++ descriptor);
    const inputs = try digestsOf(a, files);
    try t.expectEqual(@as(usize, 3), inputs.count());
    const sha_d = try sha256Hex(a, descriptor);
    const Case = struct { header: []const u8, least: usize, want: anyerror!usize };
    const cases = [_]Case{
        .{ .header = head ++ "svc/2020-01-01 sha256:" ++ sha_a ++ "\n# input partitions sha256:" ++ sha_b ++ "\n", .least = 2, .want = 1 },
        .{ .header = try std.mem.concat(a, u8, &.{ head, "x/y.proto sha256:", sha_d, "\n" }), .least = 1, .want = 1 },
        // The bytes of another input, an input at other bytes, and a file nothing staged.
        .{ .header = head ++ "partitions sha256:" ++ sha_a ++ "\n", .least = 1, .want = error.Stale },
        // The model's bytes under another service or api version.
        .{ .header = head ++ "other/2020-01-01 sha256:" ++ sha_a ++ "\n", .least = 1, .want = error.Stale },
        .{ .header = head ++ "svc/2000-01-01 sha256:" ++ sha_a ++ "\n", .least = 1, .want = error.Stale },
        .{ .header = head ++ "svc/2020-01-01 sha256:" ++ sha_b ++ "\n", .least = 1, .want = error.Stale },
        .{ .header = try std.mem.concat(a, u8, &.{ head, "z.proto sha256:", sha_d, "\n" }), .least = 1, .want = error.Stale },
        .{ .header = head ++ "z.proto sha256:" ++ sha_a ++ "\n", .least = 1, .want = error.Stale },
        .{ .header = head ++ "partitions sha256:" ++ sha_b ++ "\n", .least = 2, .want = error.Unpinned },
        // An input named without its digest (one_declaration_per_file): one of this build's, or not.
        .{ .header = head ++ "x/y.proto\n", .least = 1, .want = 1 },
        .{ .header = head ++ "z.proto\n", .least = 1, .want = error.Stale },
        .{ .header = head ++ "x/y.proto other\n", .least = 1, .want = error.Unpinned },
        // A pin below the header is text of the module, not a pin.
        .{ .header = "# @generated by g version 1\nvar x = 1\n# input partitions sha256:" ++ sha_b ++ "\n", .least = 1, .want = error.Unpinned },
        // A hand-written module and a package's __init__ are not held.
        .{ .header = "\"\"\"Written.\"\"\"\n", .least = 1, .want = 0 },
    };
    for (cases) |c| {
        var gen = std.StringArrayHashMap([]const u8).init(a);
        try gen.put("__init__.mojo", "# @generated by g version 1\n");
        try gen.put("m.mojo", c.header);
        try t.expectEqual(c.want, expectCurrent(gen, inputs, c.least));
    }
}

test "a client's output has a layout probe and no other library's does" {
    const cases = [_]struct { client: bool, probe: bool, want: ?anyerror }{
        .{ .client = true, .probe = true, .want = null },
        .{ .client = true, .probe = false, .want = error.NoProbe },
        .{ .client = false, .probe = false, .want = null },
        .{ .client = false, .probe = true, .want = error.ProbeOfNoClient },
    };
    for (cases) |c| {
        var gen = std.StringArrayHashMap([]const u8).init(t.allocator);
        defer gen.deinit();
        try gen.put("__init__.mojo", "# @generated by the Mojo proto rules version 1\n");
        try gen.put("m.mojo", "# @generated by protoc-gen-mojo version 1\n");
        if (c.probe) try gen.put(probe, "# @generated by protoc-gen-mojo version 1\n");
        if (c.want) |e| {
            try t.expectError(e, takeProbe(&gen, c.client));
        } else {
            try takeProbe(&gen, c.client);
            try t.expect(!gen.contains(probe));
            try t.expect(gen.contains("m.mojo"));
        }
    }
}

test "a descriptor set that is cut short, or is no descriptor set, is refused rather than read as fewer inputs" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { []const u8, anyerror }{
        .{ "\x0a", error.BadLength },
        .{ "\x0a\x05\x0a\x01x", error.BadLength },
        .{ "\x0a\xff\xff\xff\xff\xff\x01", error.BadLength },
        .{ "\x12\x00", error.NotFieldOne },
        // A descriptor with no name.
        .{ "\x0a\x00", error.NotFieldOne },
    };
    for (cases) |c| {
        var files = std.StringArrayHashMap([]const u8).init(a);
        try files.put(descriptors, c[0]);
        try t.expectError(c[1], digestsOf(a, files));
    }
}

test "the generator writes the same files, byte for byte, for the platform of this build and for each Linux platform the library is built for" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try workDir();
    defer root.close();
    const gen = try readTree(a, root, "gen");
    try t.expect(gen.count() > 0);
    try expectSame(gen, try readTree(a, root, "platforms/linux-x86_64"));
    // The protoc toolchain does not serve linux-arm64 (platforms.bzl); every AWS client is built for it.
    const aws = !(try readTree(a, root, "inputs")).contains(descriptors);
    const arm64 = readTree(a, root, "platforms/linux-arm64") catch |e| {
        try t.expect(e == error.FileNotFound and !aws);
        return;
    };
    try expectSame(gen, arm64);
}

test "expectSame refuses a file that differs, one that is missing and one too many" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var want = std.StringArrayHashMap([]const u8).init(a);
    try want.put("a.mojo", "a\n");
    var got = std.StringArrayHashMap([]const u8).init(a);
    try t.expectError(error.Missing, expectSame(want, got));
    try got.put("a.mojo", "b\n");
    try t.expectError(error.Differs, expectSame(want, got));
    try got.put("a.mojo", "a\n");
    try expectSame(want, got);
    try got.put("b.mojo", "b\n");
    try t.expectError(error.TestExpectedEqual, expectSame(want, got));
}
