//! Unit tests of node_act registry-install's parts: the loopback registry
//! (npm_registry.zig: the package read from its tarball, the digests, the
//! routes, the package document, and the server over 127.0.0.1 with port 0)
//! and the verb's install arguments, verdicts, task list and pass text
//! (registry_install.zig). npm and node run in the targets of
//! //node/docs/tasks (`:install_from_registry` and its refusals).
const std = @import("std");
const R = @import("npm_registry.zig");
const I = @import("registry_install.zig");
const tartest = @import("node_tartest");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

test "integrityOf and shasumOf: npm's sha512 SRI and sha1 hex of the bytes" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings("sha512-z4PhNX7vuL3xVChQ1m2AB9Yg5AULVxXcg/SpIdNs6c5H0NE8XYXysP+DGNKHfuwvY7kxvUdBeoGlODJ6+SfaPg==", try R.integrityOf(a, ""));
    try t.expectEqualStrings("sha512-3a81oZNherrMQXNJriBBMRLm+k6JqX6iCp7u5ktV05ohkpkqJ0/BqDa6PCOj/uu9RU1EI2Q86A4qmslPpUyknw==", try R.integrityOf(a, "abc"));
    try t.expectEqualStrings("da39a3ee5e6b4b0d3255bfef95601890afd80709", try R.shasumOf(a, ""));
    try t.expectEqualStrings("a9993e364706816aba3e25717850c26c9cd0d89d", try R.shasumOf(a, "abc"));
}

test "readPackage: name, version and manifest from the tarball's top package.json" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const bytes = try tartest.tgz(a, "@komira-ai/komira", "0.1.7", &.{.{ .name = "package/dist/index.js", .data = "export {};\n" }});
    const p = try R.readPackage(a, "komira-ai-komira-0.1.7.tgz", bytes);
    try t.expectEqualStrings("@komira-ai/komira", p.name);
    try t.expectEqualStrings("0.1.7", p.version);
    try t.expectEqualStrings("komira-ai-komira-0.1.7.tgz", p.file);
    try t.expectEqualStrings("{\"name\":\"@komira-ai/komira\",\"version\":\"0.1.7\"}", p.manifest);
    try t.expectEqualStrings(try R.integrityOf(a, bytes), p.integrity);
    try t.expectEqualStrings(try R.shasumOf(a, bytes), p.shasum);
    try t.expectEqual(bytes.ptr, p.bytes.ptr);
}

test "readPackage refuses a tarball with no top package.json, no name or no version" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const nested = try tartest.gzip(a, try tartest.tar(a, &.{.{ .name = "a/b/package.json", .data = "{\"name\":\"x\",\"version\":\"1.0.0\"}" }}));
    try t.expectError(error.NoManifest, R.readPackage(a, "x.tgz", nested));
    const nameless = try tartest.gzip(a, try tartest.tar(a, &.{.{ .name = "package/package.json", .data = "{\"version\":\"1.0.0\"}" }}));
    try t.expectError(error.NoName, R.readPackage(a, "x.tgz", nameless));
    const versionless = try tartest.gzip(a, try tartest.tar(a, &.{.{ .name = "package/package.json", .data = "{\"name\":\"x\"}" }}));
    try t.expectError(error.NoVersion, R.readPackage(a, "x.tgz", versionless));
    const empty_version = try tartest.gzip(a, try tartest.tar(a, &.{.{ .name = "package/package.json", .data = "{\"name\":\"x\",\"version\":\"\"}" }}));
    try t.expectError(error.NoVersion, R.readPackage(a, "x.tgz", empty_version));
    const number_version = try tartest.gzip(a, try tartest.tar(a, &.{.{ .name = "package/package.json", .data = "{\"name\":\"x\",\"version\":1}" }}));
    try t.expectError(error.NoVersion, R.readPackage(a, "x.tgz", number_version));
    const array = try tartest.gzip(a, try tartest.tar(a, &.{.{ .name = "package/package.json", .data = "[]" }}));
    try t.expectError(error.NoName, R.readPackage(a, "x.tgz", array));
    try t.expect(std.meta.isError(R.readPackage(a, "x.tgz", "not gzip")));
}

fn pkg(name: []const u8, version: []const u8, file: []const u8) R.Package {
    return .{ .name = name, .version = version, .file = file, .manifest = "", .integrity = "", .shasum = "", .bytes = "" };
}

test "clash: one package per name and one tarball per file name" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const have = [_]R.Package{ pkg("@komira-ai/komira", "0.1.7", "main.tgz"), pkg("apache-arrow", "21.2.0", "arrow.tgz") };
    try t.expectEqual(@as(?[]const u8, null), try R.clash(a, &have, pkg("tslib", "2.8.1", "tslib.tgz")));
    try t.expectEqualStrings("main.tgz and other.tgz are both the package @komira-ai/komira", (try R.clash(a, &have, pkg("@komira-ai/komira", "0.1.8", "other.tgz"))).?);
    try t.expectEqualStrings("two tarballs are named arrow.tgz", (try R.clash(a, &have, pkg("tslib", "2.8.1", "arrow.tgz"))).?);
}

test "percentDecode: each %XX decoded, either case; a short or non-hex escape is null" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings("/@komira-ai/komira", (try R.percentDecode(a, "/@komira-ai%2fkomira")).?);
    try t.expectEqualStrings("/@komira-ai/komira", (try R.percentDecode(a, "/@komira-ai%2Fkomira")).?);
    try t.expectEqualStrings("/plain", (try R.percentDecode(a, "/plain")).?);
    try t.expectEqualStrings("", (try R.percentDecode(a, "")).?);
    try t.expectEqual(@as(?[]const u8, null), try R.percentDecode(a, "/x%2"));
    try t.expectEqual(@as(?[]const u8, null), try R.percentDecode(a, "/x%"));
    try t.expectEqual(@as(?[]const u8, null), try R.percentDecode(a, "/x%zz"));
    // parseInt would take a sign or an underscore; an escape is two hex digits
    try t.expectEqual(@as(?[]const u8, null), try R.percentDecode(a, "/x%+f"));
    try t.expectEqual(@as(?[]const u8, null), try R.percentDecode(a, "/x%-0"));
    try t.expectEqual(@as(?[]const u8, null), try R.percentDecode(a, "/x%_1"));
}

test "route: the package document by name, the tarball by file, a name of absent, and every other request refused" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const set = [_]R.Package{ pkg("@komira-ai/komira", "0.1.7", "komira-ai-komira-0.1.7.tgz"), pkg("apache-arrow", "21.2.0", "apache-arrow-21.2.0.tgz") };
    const absent = [_][]const u8{"@komira-ai/komira-linux-x64-gnu"};
    try t.expectEqual(R.Route{ .packument = 0 }, try R.route(a, &set, &absent, "GET", "/@komira-ai%2fkomira"));
    try t.expectEqual(R.Route{ .packument = 0 }, try R.route(a, &set, &absent, "GET", "/@komira-ai%2Fkomira"));
    try t.expectEqual(R.Route{ .packument = 1 }, try R.route(a, &set, &absent, "GET", "/apache-arrow"));
    try t.expectEqual(R.Route{ .tarball = 1 }, try R.route(a, &set, &absent, "GET", "/-/tarballs/apache-arrow-21.2.0.tgz"));
    try t.expectEqual(R.Route.absent, try R.route(a, &set, &absent, "GET", "/@komira-ai%2fkomira-linux-x64-gnu"));
    // A package outside the set, a tarball the set lacks, another method,
    // an audit, the root, a path of no package and a bad escape.
    try t.expectEqual(R.Route.refused, try R.route(a, &set, &absent, "GET", "/tslib"));
    try t.expectEqual(R.Route.refused, try R.route(a, &set, &absent, "GET", "/-/tarballs/tslib-2.8.1.tgz"));
    try t.expectEqual(R.Route.refused, try R.route(a, &set, &absent, "PUT", "/apache-arrow"));
    try t.expectEqual(R.Route.refused, try R.route(a, &set, &absent, "POST", "/-/npm/v1/security/advisories/bulk"));
    try t.expectEqual(R.Route.refused, try R.route(a, &set, &absent, "GET", "/"));
    try t.expectEqual(R.Route.refused, try R.route(a, &set, &absent, "GET", "apache-arrow"));
    try t.expectEqual(R.Route.refused, try R.route(a, &set, &absent, "GET", "/apache-arrow%"));
}

test "packument: name, latest, and the one version as the manifest with _id and dist" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var p = pkg("@komira-ai/komira", "0.1.7", "komira-ai-komira-0.1.7.tgz");
    p.manifest = "{\"name\":\"@komira-ai/komira\",\"version\":\"0.1.7\",\"optionalDependencies\":{\"@komira-ai/komira-linux-x64-gnu\":\"0.1.7\"}}";
    p.integrity = "sha512-AAAA";
    p.shasum = "00ff";
    const doc = try R.packument(a, "http://127.0.0.1:4873", p);
    try t.expectEqualStrings(
        "{\"name\":\"@komira-ai/komira\",\"dist-tags\":{\"latest\":\"0.1.7\"},\"versions\":{\"0.1.7\":{\"name\":\"@komira-ai/komira\",\"version\":\"0.1.7\"," ++
            "\"optionalDependencies\":{\"@komira-ai/komira-linux-x64-gnu\":\"0.1.7\"},\"_id\":\"@komira-ai/komira@0.1.7\"," ++
            "\"dist\":{\"tarball\":\"http://127.0.0.1:4873/-/tarballs/komira-ai-komira-0.1.7.tgz\",\"integrity\":\"sha512-AAAA\",\"shasum\":\"00ff\"}}}}",
        doc,
    );
    p.manifest = "[1]";
    try t.expectError(error.NotAnObject, R.packument(a, "http://127.0.0.1:4873", p));
}

/// `GET target` from the registry at `port`: the status and the body.
fn get(a: std.mem.Allocator, port: u16, method: []const u8, target: []const u8) !struct { status: u16, body: []const u8 } {
    const stream = try std.net.tcpConnectToAddress(try std.net.Address.parseIp4("127.0.0.1", port));
    defer stream.close();
    try stream.writeAll(try std.fmt.allocPrint(a, "{s} {s} HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", .{ method, target }));
    var all = std.ArrayList(u8).empty;
    var buf: [4096]u8 = undefined;
    while (true) {
        const got = try stream.read(&buf);
        if (got == 0) break;
        try all.appendSlice(a, buf[0..got]);
    }
    const text = all.items;
    const body_at = std.mem.indexOf(u8, text, "\r\n\r\n") orelse return error.BadAnswer;
    return .{ .status = try std.fmt.parseInt(u16, text[9..12], 10), .body = text[body_at + 4 ..] };
}

test "Registry: serves the document and the tarball, answers absent with 404, and remembers every other request" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const bytes = try tartest.tgz(a, "apache-arrow", "21.2.0", &.{});
    const set = [_]R.Package{try R.readPackage(a, "apache-arrow-21.2.0.tgz", bytes)};
    const absent = [_][]const u8{"@komira-ai/komira-darwin-arm64"};
    const reg = try R.Registry.start(&set, &absent);
    try t.expect(std.mem.startsWith(u8, reg.base, "http://127.0.0.1:"));
    try t.expect(reg.port != 0);

    const doc = try get(a, reg.port, "GET", "/apache-arrow");
    const tarball = try get(a, reg.port, "GET", "/-/tarballs/apache-arrow-21.2.0.tgz");
    const missing = try get(a, reg.port, "GET", "/@komira-ai%2fkomira-darwin-arm64");
    const other = try get(a, reg.port, "GET", "/tslib");
    const put = try get(a, reg.port, "PUT", "/apache-arrow");
    reg.stop();

    try t.expectEqual(@as(u16, 200), doc.status);
    try t.expectEqualStrings(try R.packument(a, reg.base, set[0]), doc.body);
    try t.expectEqual(@as(u16, 200), tarball.status);
    try t.expectEqualSlices(u8, bytes, tarball.body);
    try t.expectEqual(@as(u16, 404), missing.status);
    try t.expectEqual(@as(u16, 404), other.status);
    try t.expectEqual(@as(u16, 404), put.status);
    const refused = try reg.refused(a);
    try t.expectEqual(@as(usize, 2), refused.len);
    try t.expectEqualStrings("GET /tslib", refused[0]);
    try t.expectEqualStrings("PUT /apache-arrow", refused[1]);
}

test "installArgv: npm install <package>, the command a user types, against the given registry with its files in scratch" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const argv = try I.installArgv(a, "/n/bin/node", "/npm", "/s", "http://127.0.0.1:4873", "@komira-ai/komira");
    const want = [_][]const u8{
        "/n/bin/node",          "/npm/bin/npm-cli.js",      "install",              "@komira-ai/komira",
        "--registry=http://127.0.0.1:4873/", "--no-audit", "--no-fund",            "--no-update-notifier",
        "--loglevel=warn",      "--cache=/s/npm-cache",     "--userconfig=/s/npmrc", "--globalconfig=/s/npmrc-global",
    };
    try t.expectEqual(want.len, argv.len);
    for (want, argv) |w, g| try t.expectEqualStrings(w, g);
}

test "moduleArgv: npm pkg set type=module, with the install's files in scratch" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const argv = try I.moduleArgv(a, "/n/bin/node", "/npm", "/s");
    const want = [_][]const u8{ "/n/bin/node", "/npm/bin/npm-cli.js", "pkg", "set", "type=module", "--loglevel=warn", "--cache=/s/npm-cache", "--userconfig=/s/npmrc", "--globalconfig=/s/npmrc-global" };
    try t.expectEqual(want.len, argv.len);
    for (want, argv) |w, g| try t.expectEqualStrings(w, g);
}

test "installVerdict: a refused request first, then npm's exit, an install script, and the installed version" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const ok = I.Install{ .code = 0, .refused = &.{}, .scripts = &.{}, .installed = "0.1.7" };
    try t.expectEqual(@as(?[]const u8, null), try I.installVerdict(a, "@komira-ai/komira", "0.1.7", ok));

    var got = ok;
    got.code = 1;
    got.refused = &.{ "GET /@komira-ai%2fkomira-linux-x64-gnu", "GET /tslib", "GET /@komira-ai%2fkomira-linux-x64-gnu", "GET /tslib" };
    try t.expectEqualStrings("install: the registry was asked for what the set does not hold: GET /@komira-ai%2fkomira-linux-x64-gnu, GET /tslib", (try I.installVerdict(a, "@komira-ai/komira", "0.1.7", got)).?);

    got = ok;
    got.code = 1;
    got.installed = null;
    try t.expectEqualStrings("install: npm install @komira-ai/komira exited 1", (try I.installVerdict(a, "@komira-ai/komira", "0.1.7", got)).?);

    got = ok;
    got.scripts = &.{ "node_modules/a", "node_modules/b" };
    try t.expectEqualStrings("install: npm reports an install script in node_modules/a node_modules/b, and npm install is the only step: a package runs nothing at install", (try I.installVerdict(a, "@komira-ai/komira", "0.1.7", got)).?);

    got = ok;
    got.installed = null;
    try t.expectEqualStrings("install: npm installed no @komira-ai/komira, and the registry serves 0.1.7", (try I.installVerdict(a, "@komira-ai/komira", "0.1.7", got)).?);

    got = ok;
    got.installed = "0.1.6";
    try t.expectEqualStrings("install: npm installed @komira-ai/komira 0.1.6, and the registry serves 0.1.7", (try I.installVerdict(a, "@komira-ai/komira", "0.1.7", got)).?);
}

test "distinct: each request once, in the order first asked" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const got = try I.distinct(a, &.{ "GET /b", "GET /a", "GET /b", "GET /b", "GET /a", "GET /c" });
    try t.expectEqual(@as(usize, 3), got.len);
    try t.expectEqualStrings("GET /b", got[0]);
    try t.expectEqualStrings("GET /a", got[1]);
    try t.expectEqualStrings("GET /c", got[2]);
    try t.expectEqual(@as(usize, 0), (try I.distinct(a, &.{})).len);
}

test "versionIn: the set's version of a name, null for a name it lacks" {
    const set = [_]R.Package{ pkg("@komira-ai/komira", "0.1.7", "a.tgz"), pkg("apache-arrow", "21.2.0", "b.tgz") };
    try t.expectEqualStrings("21.2.0", I.versionIn(&set, "apache-arrow").?);
    try t.expectEqual(@as(?[]const u8, null), I.versionIn(&set, "tslib"));
}

test "taskNames: the folders holding example.ts, sorted; files and folders without one are left out" {
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try tmp.dir.makePath("9-b");
    try tmp.dir.makePath("10-a");
    try tmp.dir.makePath("11-no-example");
    try tmp.dir.writeFile(.{ .sub_path = "9-b/example.ts", .data = "" });
    try tmp.dir.writeFile(.{ .sub_path = "10-a/example.ts", .data = "" });
    try tmp.dir.writeFile(.{ .sub_path = "11-no-example/page.md", .data = "" });
    try tmp.dir.writeFile(.{ .sub_path = "example.ts", .data = "" });
    const names = try I.taskNames(a, tmp.dir);
    try t.expectEqual(@as(usize, 2), names.len);
    try t.expectEqualStrings("10-a", names[0]);
    try t.expectEqualStrings("9-b", names[1]);

    var empty = t.tmpDir(.{ .iterate = true });
    defer empty.cleanup();
    try t.expectEqual(@as(usize, 0), (try I.taskNames(a, empty.dir)).len);
}

test "passText: the command, the version and each task" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings(
        "PASS: npm install @komira-ai/komira installed 0.1.7, and each example printed its expected output:\n  10-a\n  9-b\n",
        try I.passText(a, "@komira-ai/komira", "0.1.7", &.{ "10-a", "9-b" }),
    );
}
