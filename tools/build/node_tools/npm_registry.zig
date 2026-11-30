// Why Zig: build tools are Zig (tools/build/README.md). The registry is the
// half of `node_act registry-install` (registry_install.zig) that stands where
// registry.npmjs.org stands for a user, so that npm resolves the package by its
// name, as it does for anyone who types `npm install @komira-ai/komira`.
//! A loopback npm registry over a fixed set of tarballs.
//!
//! `Registry.start` listens on an unused port of 127.0.0.1 and answers, on a
//! thread of its own, the two requests npm makes of a registry to install:
//!
//!   GET /<name>                 the package document (the "packument") of a
//!                               package of the set, `@scope%2fname` for a
//!                               scoped one (npm's escape; `%2F` too): the
//!                               name, `dist-tags.latest` and the one version
//!                               the set holds, which is the tarball's own
//!                               package.json with `_id` and `dist` (the
//!                               tarball's URL here, its sha512 `integrity`
//!                               and its sha1 `shasum`) added;
//!   GET /-/tarballs/<file>      the bytes of that tarball.
//!
//! A request for a name in `absent` is answered 404, as the public registry
//! answers a package it does not hold, and not remembered. Every other request
//! is answered 404 and remembered (`refused`): a package outside the set, a
//! second version, an audit, anything npm would otherwise fetch from the
//! network, so the caller fails on it even when npm swallowed the 404.

const std = @import("std");
const N = @import("node_act.zig");

/// The registry's own allocations (the request log, the answers it builds)
/// use the page allocator: the server thread runs while the caller, which
/// allocates from an arena, waits for npm.
const server_alloc = std.heap.page_allocator;

/// The package.json at the top of the npm tarball `bytes` (gzip over tar), as
/// its text. `error.NoManifest` when it has none (`N.isTopManifest`).
pub fn tarballManifest(a: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    var in: std.Io.Reader = .fixed(bytes);
    var dec = std.compress.flate.Decompress.init(&in, .gzip, &.{});
    var tar_bytes = std.Io.Writer.Allocating.init(a);
    _ = dec.reader.streamRemaining(&tar_bytes.writer) catch |e| return if (e == error.ReadFailed) (dec.err orelse e) else e;
    var tar: std.Io.Reader = .fixed(tar_bytes.written());
    var name_buf: [4096]u8 = undefined;
    var link_buf: [4096]u8 = undefined;
    var it = std.tar.Iterator.init(&tar, .{ .file_name_buffer = &name_buf, .link_name_buffer = &link_buf });
    while (try it.next()) |f| {
        if (f.kind != .file or !N.isTopManifest(f.name)) continue;
        var text = std.Io.Writer.Allocating.init(a);
        try it.streamRemaining(f, &text.writer);
        return text.written();
    }
    return error.NoManifest;
}

/// One package of the registry: its name and version (its package.json's),
/// the tarball's file name (where it is served, `/-/tarballs/<file>`), its
/// package.json as text, its integrity and shasum, and its bytes.
pub const Package = struct {
    name: []const u8,
    version: []const u8,
    file: []const u8,
    manifest: []const u8,
    integrity: []const u8,
    shasum: []const u8,
    bytes: []const u8,
};

/// The `version` a package.json states at its top level; `error.NoVersion`
/// when it states none (absent, not a string, or empty).
pub fn manifestVersion(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    const parsed = try std.json.parseFromSlice(std.json.Value, a, text, .{});
    if (parsed.value != .object) return error.NoVersion;
    const v = parsed.value.object.get("version") orelse return error.NoVersion;
    if (v != .string or v.string.len == 0) return error.NoVersion;
    return v.string;
}

/// `sha512-<base64>` of `bytes`, the integrity npm records.
pub fn integrityOf(a: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    var digest: [std.crypto.hash.sha2.Sha512.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha512.hash(bytes, &digest, .{});
    const enc = std.base64.standard.Encoder;
    const out = try a.alloc(u8, N.sri_prefix.len + enc.calcSize(digest.len));
    @memcpy(out[0..N.sri_prefix.len], N.sri_prefix);
    _ = enc.encode(out[N.sri_prefix.len..], &digest);
    return out;
}

/// The lower-case hex sha1 of `bytes`, the `shasum` of a version's `dist`.
pub fn shasumOf(a: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    var digest: [std.crypto.hash.Sha1.digest_length]u8 = undefined;
    std.crypto.hash.Sha1.hash(bytes, &digest, .{});
    return std.fmt.allocPrint(a, "{x}", .{&digest});
}

/// The package of the tarball `bytes`, whose file name is `file`.
pub fn readPackage(a: std.mem.Allocator, file: []const u8, bytes: []const u8) !Package {
    const manifest = try tarballManifest(a, bytes);
    return .{
        .name = try N.manifestName(a, manifest),
        .version = try manifestVersion(a, manifest),
        .file = file,
        .manifest = manifest,
        .integrity = try integrityOf(a, bytes),
        .shasum = try shasumOf(a, bytes),
        .bytes = bytes,
    };
}

/// Why `next` cannot join `have`, or null: a package of the same name (the
/// set holds one version of each, the one `latest` names) or a tarball of the
/// same file name (one URL would serve two).
pub fn clash(a: std.mem.Allocator, have: []const Package, next: Package) !?[]const u8 {
    for (have) |h| {
        if (std.mem.eql(u8, h.name, next.name)) return try std.fmt.allocPrint(a, "{s} and {s} are both the package {s}", .{ h.file, next.file, next.name });
        if (std.mem.eql(u8, h.file, next.file)) return try std.fmt.allocPrint(a, "two tarballs are named {s}", .{next.file});
    }
    return null;
}

/// `target` with each `%XX` decoded; null when an escape is not two hex
/// digits.
pub fn percentDecode(a: std.mem.Allocator, target: []const u8) !?[]const u8 {
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i < target.len) {
        if (target[i] != '%') {
            try out.append(a, target[i]);
            i += 1;
            continue;
        }
        if (i + 3 > target.len) return null;
        const hi = std.fmt.charToDigit(target[i + 1], 16) catch return null;
        const lo = std.fmt.charToDigit(target[i + 2], 16) catch return null;
        try out.append(a, hi * 16 + lo);
        i += 3;
    }
    return try out.toOwnedSlice(a);
}

pub const tarball_prefix = "/-/tarballs/";

/// What the registry answers a request with.
pub const Route = union(enum) {
    /// the package document of the package at this index
    packument: usize,
    /// the tarball of the package at this index
    tarball: usize,
    /// 404, not remembered: a name of `absent`
    absent,
    /// 404, remembered
    refused,
};

/// The answer to `METHOD target` over `packages`, with `absent` the names
/// answered 404 and not remembered.
pub fn route(a: std.mem.Allocator, packages: []const Package, absent: []const []const u8, method: []const u8, target: []const u8) !Route {
    if (!std.mem.eql(u8, method, "GET")) return .refused;
    const path = (try percentDecode(a, target)) orelse return .refused;
    if (std.mem.startsWith(u8, path, tarball_prefix)) {
        const file = path[tarball_prefix.len..];
        for (packages, 0..) |p, i| if (std.mem.eql(u8, p.file, file)) return .{ .tarball = i };
        return .refused;
    }
    if (path.len < 2 or path[0] != '/') return .refused;
    const name = path[1..];
    for (packages, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) return .{ .packument = i };
    for (absent) |n| if (std.mem.eql(u8, n, name)) return .absent;
    return .refused;
}

/// The package document of `p`, served by the registry at `base` (no
/// trailing slash): `name`, `dist-tags.latest`, and `versions` holding
/// `p.version`, which is the tarball's package.json with `_id`
/// (`<name>@<version>`) and `dist` (`tarball`, `integrity`, `shasum`).
pub fn packument(a: std.mem.Allocator, base: []const u8, p: Package) ![]const u8 {
    const parsed = try std.json.parseFromSlice(std.json.Value, a, p.manifest, .{});
    if (parsed.value != .object) return error.NotAnObject;
    var version = parsed.value;
    try version.object.put("_id", .{ .string = try std.fmt.allocPrint(a, "{s}@{s}", .{ p.name, p.version }) });
    var dist = std.json.ObjectMap.init(a);
    try dist.put("tarball", .{ .string = try std.fmt.allocPrint(a, "{s}{s}{s}", .{ base, tarball_prefix, p.file }) });
    try dist.put("integrity", .{ .string = p.integrity });
    try dist.put("shasum", .{ .string = p.shasum });
    try version.object.put("dist", .{ .object = dist });

    var buf = std.Io.Writer.Allocating.init(a);
    var w: std.json.Stringify = .{ .writer = &buf.writer };
    try w.beginObject();
    try w.objectField("name");
    try w.write(p.name);
    try w.objectField("dist-tags");
    try w.beginObject();
    try w.objectField("latest");
    try w.write(p.version);
    try w.endObject();
    try w.objectField("versions");
    try w.beginObject();
    try w.objectField(p.version);
    try w.write(version);
    try w.endObject();
    try w.endObject();
    return buf.written();
}

/// The registry: a listening socket of 127.0.0.1, its thread, and what it was
/// asked that it does not serve.
pub const Registry = struct {
    server: std.net.Server,
    thread: ?std.Thread = null,
    stopping: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    mutex: std.Thread.Mutex = .{},
    /// `METHOD target` of each request refused, in the order received.
    refused_list: std.ArrayList([]const u8) = .empty,
    /// The set and the names answered 404, read by the thread; the caller
    /// keeps both alive until `stop` returns.
    packages: []const Package,
    absent: []const []const u8,
    port: u16,
    base: []const u8,

    /// Starts serving `packages` on an unused port of 127.0.0.1, with
    /// `absent` the names answered 404 and not remembered. `stop` ends it.
    pub fn start(packages: []const Package, absent: []const []const u8) !*Registry {
        const addr = try std.net.Address.parseIp4("127.0.0.1", 0);
        var server = try addr.listen(.{ .reuse_address = true });
        errdefer server.deinit();
        const port = server.listen_address.getPort();
        const self = try server_alloc.create(Registry);
        errdefer server_alloc.destroy(self);
        self.* = .{
            .server = server,
            .packages = packages,
            .absent = absent,
            .port = port,
            .base = try std.fmt.allocPrint(server_alloc, "http://127.0.0.1:{d}", .{port}),
        };
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
        return self;
    }

    /// Stops serving and waits for the thread. Call it once; `refused` is
    /// read after it.
    pub fn stop(self: *Registry) void {
        self.stopping.store(true, .release);
        // accept() is blocked: a connection of our own wakes it.
        if (std.net.tcpConnectToAddress(self.server.listen_address)) |s| s.close() else |_| {}
        if (self.thread) |t| t.join();
        self.thread = null;
        self.server.deinit();
    }

    /// The requests refused so far, as `METHOD target`.
    pub fn refused(self: *Registry, a: std.mem.Allocator) ![]const []const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        return a.dupe([]const u8, self.refused_list.items);
    }

    fn remember(self: *Registry, method: []const u8, target: []const u8) void {
        const line = std.fmt.allocPrint(server_alloc, "{s} {s}", .{ method, target }) catch return;
        self.mutex.lock();
        defer self.mutex.unlock();
        self.refused_list.append(server_alloc, line) catch {};
    }
};

fn serve(self: *Registry) void {
    while (true) {
        // A failed accept (a client that reset before it was taken) is not the
        // end of the registry: the next request is served.
        const conn = self.server.accept() catch {
            if (self.stopping.load(.acquire)) return;
            continue;
        };
        defer conn.stream.close();
        if (self.stopping.load(.acquire)) return;
        var arena = std.heap.ArenaAllocator.init(server_alloc);
        defer arena.deinit();
        answer(self, arena.allocator(), conn.stream);
    }
}

/// Reads one request's head from `stream` and answers it.
fn answer(self: *Registry, a: std.mem.Allocator, stream: std.net.Stream) void {
    var buf: [16384]u8 = undefined;
    var n: usize = 0;
    while (n < buf.len) {
        const got = stream.read(buf[n..]) catch return;
        if (got == 0) break;
        n += got;
        if (std.mem.indexOf(u8, buf[0..n], "\r\n\r\n") != null) break;
    }
    const head_end = std.mem.indexOf(u8, buf[0..n], "\r\n") orelse return;
    var words = std.mem.tokenizeScalar(u8, buf[0..head_end], ' ');
    const method = words.next() orelse return;
    const target = words.next() orelse return;
    const r = route(a, self.packages, self.absent, method, target) catch return;
    switch (r) {
        .packument => |i| {
            const body = packument(a, self.base, self.packages[i]) catch return;
            reply(stream, "200 OK", "application/json", body);
        },
        .tarball => |i| reply(stream, "200 OK", "application/octet-stream", self.packages[i].bytes),
        .absent => reply(stream, "404 Not Found", "application/json", not_found),
        .refused => {
            self.remember(method, target);
            reply(stream, "404 Not Found", "application/json", not_found);
        },
    }
}

const not_found = "{\"error\":\"Not found\"}";

fn reply(stream: std.net.Stream, status: []const u8, content_type: []const u8, body: []const u8) void {
    var head: [256]u8 = undefined;
    const text = std.fmt.bufPrint(&head, "HTTP/1.1 {s}\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{ status, content_type, body.len }) catch return;
    stream.writeAll(text) catch return;
    stream.writeAll(body) catch return;
}
