//! The cases of the smoke (release/ci/npm_smoke/smoke.zig), part of //release/ci/tests:test_npm_smoke, with an
//! npm and a node in memory (npm_testing.zig) that write the lock npm would: the project it makes, the exact
//! commands, the wait until the registry serves every package of the set and its tarball, the install tried
//! again while the registry lags, every check of the lock, and the query's answer.
const std = @import("std");
const lib = @import("npm_smoke_lib");
const h = @import("npm_testing.zig");
const t = std.testing;

const NODE = "/tools/node/bin/node";
const NPM = "/tools/npm";
const INSTALL = NODE ++ " " ++ NPM ++ "/bin/npm-cli.js install --ignore-scripts --engine-strict --prefer-online " ++ h.NPM_FLAGS;
const QUERY = NODE ++ " smoke.mjs";
const VIEW_LINUX = NODE ++ " " ++ NPM ++ "/bin/npm-cli.js view " ++ h.LINUX ++ "@0.1.7 version --prefer-online " ++ h.NPM_FLAGS;
const VIEW_MAIN = NODE ++ " " ++ NPM ++ "/bin/npm-cli.js view " ++ h.MAIN ++ "@0.1.7 version --prefer-online " ++ h.NPM_FLAGS;
const TARBALL_LINUX = NODE ++ " " ++ NPM ++ "/bin/npm-cli.js pack " ++ h.LINUX ++ "@0.1.7 --dry-run " ++ h.WAIT_FLAGS;
const TARBALL_MAIN = NODE ++ " " ++ NPM ++ "/bin/npm-cli.js pack " ++ h.MAIN ++ "@0.1.7 --dry-run " ++ h.WAIT_FLAGS;
/// The first line of the log once the registry serves the set and its tarballs at the first poll.
const SERVED_LOG = "npm_smoke: the registry serves every package of the set at 0.1.7, each tarball too (poll 1)\n";

/// The registry serving every package of the set at its version: `npm view <spec> version` prints it.
const SERVED = h.Rule{ .contains = " version --prefer-online ", .code = 0, .stdout = "0.1.7\n" };
/// The registry that does not serve the main package's version yet: npm view prints nothing, as npm does for a
/// version the registry does not list.
const MAIN_NOT_YET = h.Rule{ .contains = " view " ++ h.MAIN ++ "@0.1.7 ", .code = 0 };

const MANIFEST =
    \\{
    \\  "name": "komira-npm-smoke",
    \\  "private": true,
    \\  "dependencies": {
    \\    "@komira-ai/komira": "0.1.7"
    \\  }
    \\}
    \\
;

const Case = struct {
    arena: std.heap.ArenaAllocator,
    tmp: t.TmpDir,
    set: lib.set.Set = undefined,
    work: []const u8 = "",
    pause: h.CountingPause = .{},

    fn a(self: *Case) std.mem.Allocator {
        return self.arena.allocator();
    }

    fn opts(self: *Case, attempts: u32) lib.smoke.Options {
        return .{ .tools = .{ .node = NODE, .npm = NPM, .work = self.work }, .attempts = attempts, .delay_ms = 30_000, .pause = self.pause.pause() };
    }

    fn deinit(self: *Case) void {
        self.tmp.cleanup();
        self.arena.deinit();
    }
};

fn setUp(c: *Case) !void {
    c.set = try h.writeSet(c.a(), &c.tmp, "set", "0.1.7");
    c.work = try std.fs.path.join(c.a(), &.{ try h.path(c.a(), &c.tmp, "."), "work" });
}

/// Runs the smoke with `fake`; the refusal, or null when it held.
fn smokeWith(c: *Case, fake: *h.FakeNpm, attempts: u32, log: *std.Io.Writer.Allocating) !?[]const u8 {
    var why: []const u8 = "";
    lib.smoke.run(c.a(), &why, fake.runner(), c.opts(attempts), c.set, &log.writer) catch |e| switch (e) {
        error.Refused => return why,
        else => return e,
    };
    return null;
}

fn expectLockRefused(c: *Case, lock: []const u8, want: []const u8) !void {
    var why: []const u8 = "";
    try t.expectError(error.Refused, lib.smoke.checkLock(c.a(), &why, c.set, lock));
    try t.expectEqualStrings(want, why);
}

test "the smoke installs the set's version into an empty project from the registry, holds the lock to the set and runs SELECT 1" {
    var c = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c.arena.deinit();
    defer c.tmp.cleanup();
    try setUp(&c);
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .lock = try h.goodLock(c.a(), c.set), .rules = &.{SERVED} };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expect((try smokeWith(&c, &fake, 5, &log)) == null);
    // the registry asked for each package and its tarball in the set's order (the tarball with the wait's own
    // config and cache), then the install and the query, with nothing between them, both in the project
    try h.expectCalls(&.{ VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN, TARBALL_MAIN, INSTALL, QUERY }, fake.calls.items);
    try h.expectCalls(&.{ "W", "W/registry-wait", "W", "W/registry-wait", "W/project", "W/project" }, fake.cwds.items);
    try t.expectEqualStrings(MANIFEST, try h.readAll(c.a(), &c.tmp, "work/project/package.json"));
    try t.expectEqualStrings(lib.smoke.program, try h.readAll(c.a(), &c.tmp, "work/project/smoke.mjs"));
    try t.expectEqualStrings("", try h.readAll(c.a(), &c.tmp, "work/npmrc"));
    try t.expectEqualStrings("", try h.readAll(c.a(), &c.tmp, "work/registry-wait/npmrc"));
    try t.expectEqualStrings("", try h.readAll(c.a(), &c.tmp, "work/registry-wait/npmrc-global"));
    try t.expectEqual(@as(usize, 0), c.pause.times);
    try t.expectEqualStrings(SERVED_LOG ++
        "npm_smoke: @komira-ai/komira@0.1.7 from the registry: the lock holds the set's integrity, and SELECT 1 answered 1\n", log.written());
}

test "the program imports the package by its name and prints its version, the column names and the value" {
    try t.expect(std.mem.startsWith(u8, lib.smoke.program, "import { Session, version } from \"@komira-ai/komira\";\n"));
    try t.expect(std.mem.indexOf(u8, lib.smoke.program, "session.sql(\"SELECT 1 AS n\")") != null);
    try t.expect(std.mem.indexOf(u8, lib.smoke.program, "console.log(`${version} ${names} ${table.getChild(\"n\")?.get(0)}`);") != null);
    try t.expect(std.mem.indexOf(u8, lib.smoke.program, "await session[Symbol.asyncDispose]();") != null);
}

test "an install that fails while the registry catches up is tried again, the pause between attempts, and refused after the last" {
    var c = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c.arena.deinit();
    defer c.tmp.cleanup();
    try setUp(&c);
    const lag = h.Rule{ .contains = " install ", .code = 1, .stderr = "npm error code ETARGET\nnpm error notarget No matching version found for @komira-ai/komira@0.1.7.\n", .times = 2 };
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .lock = try h.goodLock(c.a(), c.set), .rules = &.{ lag, SERVED } };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expect((try smokeWith(&c, &fake, 5, &log)) == null);
    try h.expectCalls(&.{ VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN, TARBALL_MAIN, INSTALL, INSTALL, INSTALL, QUERY }, fake.calls.items);
    try t.expectEqual(@as(usize, 2), c.pause.times);
    try t.expectEqual(@as(u64, 60_000), c.pause.ms);
    try t.expect(std.mem.startsWith(u8, log.written(), SERVED_LOG ++
        "npm_smoke: installing @komira-ai/komira@0.1.7 from the registry: attempt 1 of 5 failed, trying again in 30 s\n" ++
        "npm_smoke: installing @komira-ai/komira@0.1.7 from the registry: attempt 2 of 5 failed, trying again in 30 s\n"));

    // a registry that never serves the version: refused after the last attempt, with no pause after it and no query
    var c2 = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c2.arena.deinit();
    defer c2.tmp.cleanup();
    try setUp(&c2);
    var never = h.FakeNpm{ .alloc = c2.a(), .work = c2.work, .rules = &.{ .{ .contains = " install ", .code = 1, .stderr = lag.stderr }, SERVED } };
    var log2 = std.Io.Writer.Allocating.init(c2.a());
    const why = (try smokeWith(&c2, &never, 3, &log2)).?;
    try t.expect(std.mem.startsWith(u8, why, "installing @komira-ai/komira@0.1.7 from the registry (attempt 3 of 3) failed: "));
    try t.expect(std.mem.endsWith(u8, why, " ended with exit status 1:\nnpm error code ETARGET\nnpm error notarget No matching version found for @komira-ai/komira@0.1.7."));
    try h.expectCalls(&.{ VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN, TARBALL_MAIN, INSTALL, INSTALL, INSTALL }, never.calls.items);
    try t.expectEqual(@as(usize, 2), c2.pause.times);
}

test "a work directory that is not empty is refused before any command" {
    var c = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c.arena.deinit();
    defer c.tmp.cleanup();
    try setUp(&c);
    try c.tmp.dir.makePath("work");
    try c.tmp.dir.writeFile(.{ .sub_path = "work/left.txt", .data = "x" });
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work };
    var log = std.Io.Writer.Allocating.init(c.a());
    const why = (try smokeWith(&c, &fake, 5, &log)).?;
    try t.expectEqualStrings(try std.fmt.allocPrint(c.a(), "--work {s} is not empty", .{c.work}), why);
    try t.expectEqual(@as(usize, 0), fake.calls.items.len);
}

test "a query that fails or prints anything but the set's version, n and 1 is refused, both texts shown" {
    var c = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c.arena.deinit();
    defer c.tmp.cleanup();
    try setUp(&c);
    var older = h.FakeNpm{ .alloc = c.a(), .work = c.work, .lock = try h.goodLock(c.a(), c.set), .query_output = "0.1.6 n 1\n", .rules = &.{SERVED} };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expectEqualStrings("the query printed \"0.1.6 n 1\n\", not \"0.1.7 n 1\n\"", (try smokeWith(&c, &older, 5, &log)).?);

    var c2 = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c2.arena.deinit();
    defer c2.tmp.cleanup();
    try setUp(&c2);
    var throws = h.FakeNpm{ .alloc = c2.a(), .work = c2.work, .lock = try h.goodLock(c2.a(), c2.set), .rules = &.{
        .{ .contains = " smoke.mjs", .code = 1, .stderr = "LibraryLoadError: libkomira.so: cannot open shared object file\n" },
        SERVED,
    } };
    try t.expectEqualStrings("the query failed: " ++ QUERY ++ " ended with exit status 1:\nLibraryLoadError: libkomira.so: cannot open shared object file", (try smokeWith(&c2, &throws, 5, &log)).?);
}

test "a lock that npm did not write as the set says is refused: no main, no platform, other bytes, another version, another scope package, a nested copy, an install script" {
    var c = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c.arena.deinit();
    defer c.tmp.cleanup();
    try setUp(&c);
    const a = c.a();
    const main_sri = c.set.find(h.MAIN).?.integrity;
    const linux_sri = c.set.find(h.LINUX).?.integrity;
    var why: []const u8 = "";
    // the lock of a user's install holds: the main package, this host's platform package, apache-arrow
    try lib.smoke.checkLock(a, &why, c.set, try h.goodLock(a, c.set));
    try expectLockRefused(&c, try h.lockJson(a, &.{.{ .path = "node_modules/" ++ h.LINUX, .integrity = linux_sri }}), "package-lock.json does not hold @komira-ai/komira");
    try expectLockRefused(&c, try h.lockJson(a, &.{.{ .path = "node_modules/" ++ h.MAIN, .integrity = main_sri }}), "npm installed no platform package of the set for this host (1 in the set)");
    try expectLockRefused(&c, try h.lockJson(a, &.{
        .{ .path = "node_modules/" ++ h.MAIN, .integrity = main_sri },
        .{ .path = "node_modules/" ++ h.LINUX, .integrity = main_sri },
    }), "npm installed @komira-ai/komira-linux-x64-gnu with the integrity " ++
        "sha512-diE/OX+DUO12yAHC8R03P9djzFzztm5Y92fG02tCjCA5v8RWpN7l3clwyS1G+pVXnBur05tx+c6AInN/wVbEPA==" ++
        ", not the set's " ++ "sha512-LtT0FlofyOyx8ZU419cz0vQPyNS8ZUWlzzER6xuVTTdez86rozluCOo0/BLSn5V7ICBhDTcloiurJqftGbCDMg==" ++
        ": the registry serves other bytes than were built");
    try expectLockRefused(&c, try h.lockJson(a, &.{
        .{ .path = "node_modules/" ++ h.MAIN, .integrity = main_sri, .version = "0.1.6" },
        .{ .path = "node_modules/" ++ h.LINUX, .integrity = linux_sri },
    }), "npm installed @komira-ai/komira at 0.1.6, not the set's 0.1.7");
    try expectLockRefused(&c, try h.lockJson(a, &.{
        .{ .path = "node_modules/" ++ h.MAIN, .integrity = main_sri },
        .{ .path = "node_modules/" ++ h.LINUX, .integrity = linux_sri },
        .{ .path = "node_modules/@komira-ai/komira-extra", .integrity = linux_sri },
    }), "npm installed @komira-ai/komira-extra (node_modules/@komira-ai/komira-extra), which is no package of the set");
    try expectLockRefused(&c, try h.lockJson(a, &.{
        .{ .path = "node_modules/" ++ h.MAIN, .integrity = main_sri },
        .{ .path = "node_modules/" ++ h.MAIN ++ "/node_modules/" ++ h.LINUX, .integrity = linux_sri },
    }), "npm installed @komira-ai/komira-linux-x64-gnu at node_modules/@komira-ai/komira/node_modules/@komira-ai/komira-linux-x64-gnu, not at the top of node_modules");
    try expectLockRefused(&c, try h.lockJson(a, &.{
        .{ .path = "node_modules/" ++ h.MAIN, .integrity = main_sri },
        .{ .path = "node_modules/" ++ h.LINUX, .integrity = linux_sri, .install_script = true },
    }), "package-lock.json: node_modules/@komira-ai/komira-linux-x64-gnu has an install script: the packages need none");
    // not a lock at all
    try expectLockRefused(&c, "[]", "package-lock.json is not an object");
    try expectLockRefused(&c, "{}", "package-lock.json has no packages");
    try expectLockRefused(&c, "{\"packages\": []}", "the packages of package-lock.json are not an object");
    try expectLockRefused(&c, "{\"packages\": {\"node_modules/x\": 1}}", "package-lock.json: node_modules/x is not an object");
    try expectLockRefused(&c, "{", "package-lock.json is not JSON (UnexpectedEndOfInput)");
}

test "an install that wrote no lock is refused, naming the file" {
    var c = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c.arena.deinit();
    defer c.tmp.cleanup();
    try setUp(&c);
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{SERVED} };
    var log = std.Io.Writer.Allocating.init(c.a());
    const why = (try smokeWith(&c, &fake, 5, &log)).?;
    try t.expectEqualStrings(try std.fmt.allocPrint(c.a(), "cannot read the lock file {s}/project/package-lock.json: FileNotFound", .{c.work}), why);
    try h.expectCalls(&.{ VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN, TARBALL_MAIN, INSTALL }, fake.calls.items);
}

test "the install waits until the registry serves every package of the set: a package not served yet is asked again after the pause, one served is not" {
    var c = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c.deinit();
    try setUp(&c);
    // the registry lists the platform package at once and the main package only from the fourth time it is asked
    const lag = h.Rule{ .contains = MAIN_NOT_YET.contains, .code = 0, .times = 3 };
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .lock = try h.goodLock(c.a(), c.set), .rules = &.{ lag, SERVED } };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expect((try smokeWith(&c, &fake, 5, &log)) == null);
    try h.expectCalls(&.{ VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN, VIEW_MAIN, VIEW_MAIN, VIEW_MAIN, TARBALL_MAIN, INSTALL, QUERY }, fake.calls.items);
    try t.expectEqual(@as(usize, 3), c.pause.times);
    try t.expectEqual(@as(u64, 90_000), c.pause.ms);
    try t.expectEqualStrings("npm_smoke: the registry does not serve @komira-ai/komira@0.1.7 yet (poll 1 of 21), asking again in 30 s\n" ++
        "npm_smoke: the registry does not serve @komira-ai/komira@0.1.7 yet (poll 2 of 21), asking again in 30 s\n" ++
        "npm_smoke: the registry does not serve @komira-ai/komira@0.1.7 yet (poll 3 of 21), asking again in 30 s\n" ++
        "npm_smoke: the registry serves every package of the set at 0.1.7, each tarball too (poll 4)\n" ++
        "npm_smoke: @komira-ai/komira@0.1.7 from the registry: the lock holds the set's integrity, and SELECT 1 answered 1\n", log.written());
}

test "a registry that does not serve the set within ten minutes is refused before any install, naming each package and npm's last answer" {
    // nothing served: every package asked 21 times, 30 s apart (20 pauses, 600 s), then refused, no install
    var c = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c.deinit();
    try setUp(&c);
    const e404 = h.Rule{ .contains = " view " ++ h.LINUX ++ "@", .code = 1, .stderr = "npm error code E404\nnpm error 404 Not Found - GET https://registry.npmjs.org/@komira-ai%2fkomira-linux-x64-gnu - Not found\nnpm error 404\n" };
    var never = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{ e404, MAIN_NOT_YET } };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expectEqualStrings("the registry did not serve @komira-ai/komira-linux-x64-gnu@0.1.7, @komira-ai/komira@0.1.7 after a wait of 600 s (polls: 21, 30 s apart); " ++
        "npm's last answers: @komira-ai/komira-linux-x64-gnu@0.1.7: npm view: exit status 1: npm error 404 Not Found - GET https://registry.npmjs.org/@komira-ai%2fkomira-linux-x64-gnu - Not found\nnpm error 404; " ++
        "@komira-ai/komira@0.1.7: npm view: no version", (try smokeWith(&c, &never, 5, &log)).?);
    try t.expectEqual(@as(usize, 42), never.calls.items.len);
    for (never.calls.items) |call| try t.expect(std.mem.indexOf(u8, call, " view ") != null);
    try t.expectEqual(@as(usize, 20), c.pause.times);
    try t.expectEqual(@as(u64, 600_000), c.pause.ms);
    try t.expect(!h.exists(&c.tmp, "work/project/package-lock.json"));
    try t.expect(std.mem.endsWith(u8, log.written(), "(poll 20 of 21), asking again in 30 s\n"));

    // a package that answers after a signal is not named or asked again; another version printed is named as is
    var c2 = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c2.deinit();
    try setUp(&c2);
    var odd = h.FakeNpm{ .alloc = c2.a(), .work = c2.work, .rules = &.{
        .{ .contains = MAIN_NOT_YET.contains, .code = 0, .stdout = "0.1.6\n" },
        .{ .contains = " view " ++ h.LINUX ++ "@", .code = null, .stderr = "", .times = 1 },
        SERVED,
    } };
    var log2 = std.Io.Writer.Allocating.init(c2.a());
    var opts = c2.opts(5);
    opts.wait_ms = 60_000;
    var why: []const u8 = "";
    try t.expectError(error.Refused, lib.smoke.run(c2.a(), &why, odd.runner(), opts, c2.set, &log2.writer));
    try t.expectEqualStrings("the registry did not serve @komira-ai/komira@0.1.7 after a wait of 60 s (polls: 3, 30 s apart); npm's last answers: @komira-ai/komira@0.1.7: npm view: \"0.1.6\"", why);
    try h.expectCalls(&.{ VIEW_LINUX, VIEW_MAIN, VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN, VIEW_MAIN }, odd.calls.items);
    try t.expectEqualStrings("npm_smoke: the registry does not serve @komira-ai/komira-linux-x64-gnu@0.1.7, @komira-ai/komira@0.1.7 yet (poll 1 of 3), asking again in 30 s\n" ++
        "npm_smoke: the registry does not serve @komira-ai/komira@0.1.7 yet (poll 2 of 3), asking again in 30 s\n", log2.written());
}

test "a signal ends npm view: named in the refusal; a delay of 0 asks the registry once; an npm that cannot start is refused at once" {
    var c = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c.deinit();
    try setUp(&c);
    var killed = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{ .{ .contains = MAIN_NOT_YET.contains, .code = null, .stderr = "Killed\n" }, SERVED } };
    var log = std.Io.Writer.Allocating.init(c.a());
    var opts = c.opts(5);
    opts.delay_ms = 0;
    var why: []const u8 = "";
    try t.expectError(error.Refused, lib.smoke.run(c.a(), &why, killed.runner(), opts, c.set, &log.writer));
    try t.expectEqualStrings("the registry did not serve @komira-ai/komira@0.1.7 after a wait of 0 s (polls: 1, 0 s apart); npm's last answers: @komira-ai/komira@0.1.7: npm view: no exit status (a signal): Killed", why);
    try h.expectCalls(&.{ VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN }, killed.calls.items);
    try t.expectEqual(@as(usize, 0), c.pause.times);
    try t.expectEqualStrings("", log.written());

    var c2 = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c2.deinit();
    try setUp(&c2);
    var gone = h.FakeNpm{ .alloc = c2.a(), .work = c2.work, .rules = &.{.{ .contains = " view ", .spawn = error.FileNotFound }} };
    var log2 = std.Io.Writer.Allocating.init(c2.a());
    const view = try std.mem.replaceOwned(u8, c2.a(), VIEW_LINUX, "W", c2.work);
    try t.expectEqualStrings(try std.fmt.allocPrint(c2.a(), "asking the registry for @komira-ai/komira-linux-x64-gnu@0.1.7: cannot run {s}: FileNotFound", .{view}), (try smokeWith(&c2, &gone, 5, &log2)).?);
    try t.expectEqual(@as(usize, 1), gone.calls.items.len);
    try t.expectEqual(@as(usize, 0), c2.pause.times);
}

test "a version the registry lists before its tarball answers: the install waits for the tarball, and the listing is not asked again" {
    // the registry lists both packages at once and answers 404 for the platform package's tarball the first four
    // times it is downloaded; an install in that time would skip the platform package and the query would fail
    var c = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c.deinit();
    try setUp(&c);
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .lock = try h.goodLock(c.a(), c.set), .missing_tarball = h.LINUX, .tarball_404s = 4, .rules = &.{SERVED} };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expect((try smokeWith(&c, &fake, 5, &log)) == null);
    try h.expectCalls(&.{ VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN, TARBALL_MAIN, TARBALL_LINUX, TARBALL_LINUX, TARBALL_LINUX, TARBALL_LINUX, INSTALL, QUERY }, fake.calls.items);
    try t.expect(!fake.skipped);
    try t.expectEqual(@as(usize, 4), c.pause.times);
    try t.expectEqual(@as(u64, 120_000), c.pause.ms);
    try t.expectEqualStrings("npm_smoke: the registry does not serve the tarball of @komira-ai/komira-linux-x64-gnu@0.1.7 yet (poll 1 of 21), asking again in 30 s\n" ++
        "npm_smoke: the registry does not serve the tarball of @komira-ai/komira-linux-x64-gnu@0.1.7 yet (poll 2 of 21), asking again in 30 s\n" ++
        "npm_smoke: the registry does not serve the tarball of @komira-ai/komira-linux-x64-gnu@0.1.7 yet (poll 3 of 21), asking again in 30 s\n" ++
        "npm_smoke: the registry does not serve the tarball of @komira-ai/komira-linux-x64-gnu@0.1.7 yet (poll 4 of 21), asking again in 30 s\n" ++
        "npm_smoke: the registry serves every package of the set at 0.1.7, each tarball too (poll 5)\n" ++
        "npm_smoke: @komira-ai/komira@0.1.7 from the registry: the lock holds the set's integrity, and SELECT 1 answered 1\n", log.written());

    // one package not listed and another listed without its tarball, in one poll: each named as it stands
    var c2 = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c2.deinit();
    try setUp(&c2);
    var both = h.FakeNpm{ .alloc = c2.a(), .work = c2.work, .lock = try h.goodLock(c2.a(), c2.set), .missing_tarball = h.LINUX, .tarball_404s = 1, .rules = &.{ .{ .contains = MAIN_NOT_YET.contains, .code = 0, .times = 1 }, SERVED } };
    var log2 = std.Io.Writer.Allocating.init(c2.a());
    try t.expect((try smokeWith(&c2, &both, 5, &log2)) == null);
    try h.expectCalls(&.{ VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN, TARBALL_LINUX, VIEW_MAIN, TARBALL_MAIN, INSTALL, QUERY }, both.calls.items);
    try t.expect(std.mem.startsWith(u8, log2.written(), "npm_smoke: the registry does not serve the tarball of @komira-ai/komira-linux-x64-gnu@0.1.7, @komira-ai/komira@0.1.7 yet (poll 1 of 21), asking again in 30 s\n" ++
        "npm_smoke: the registry serves every package of the set at 0.1.7, each tarball too (poll 2)\n"));
}

test "a tarball that does not answer within the bound is refused before any install, naming npm's error for it and not the path of npm's log" {
    var c = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c.deinit();
    try setUp(&c);
    var never = h.FakeNpm{ .alloc = c.a(), .work = c.work, .missing_tarball = h.LINUX, .tarball_404s = std.math.maxInt(usize), .rules = &.{SERVED} };
    var log = std.Io.Writer.Allocating.init(c.a());
    var opts = c.opts(5);
    opts.wait_ms = 60_000;
    var why: []const u8 = "";
    try t.expectError(error.Refused, lib.smoke.run(c.a(), &why, never.runner(), opts, c.set, &log.writer));
    try t.expectEqualStrings("the registry did not serve @komira-ai/komira-linux-x64-gnu@0.1.7 after a wait of 60 s (polls: 3, 30 s apart); npm's last answers: " ++
        "@komira-ai/komira-linux-x64-gnu@0.1.7: npm pack --dry-run: exit status 1: npm error code E404\n" ++
        "npm error 404 Not Found - GET https://registry.npmjs.org/@komira-ai/komira-linux-x64-gnu/-/komira-linux-x64-gnu-0.1.7.tgz - Not found", why);
    try h.expectCalls(&.{ VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN, TARBALL_MAIN, TARBALL_LINUX, TARBALL_LINUX }, never.calls.items);
    try t.expectEqual(@as(usize, 2), c.pause.times);
    try t.expect(!h.exists(&c.tmp, "work/project/package-lock.json"));

    // a download of the tarball ended by a signal, with nothing on stderr, is named so
    var c2 = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c2.deinit();
    try setUp(&c2);
    var killed = h.FakeNpm{ .alloc = c2.a(), .work = c2.work, .rules = &.{ .{ .contains = " pack " ++ h.MAIN ++ "@", .code = null }, SERVED } };
    var log2 = std.Io.Writer.Allocating.init(c2.a());
    var opts2 = c2.opts(5);
    opts2.delay_ms = 0;
    try t.expectError(error.Refused, lib.smoke.run(c2.a(), &why, killed.runner(), opts2, c2.set, &log2.writer));
    try t.expectEqualStrings("the registry did not serve @komira-ai/komira@0.1.7 after a wait of 0 s (polls: 1, 0 s apart); npm's last answers: @komira-ai/komira@0.1.7: npm pack --dry-run: no exit status (a signal): (nothing on stderr)", why);

    // an npm that cannot start for the download is refused at once, naming the command
    var c3 = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    defer c3.deinit();
    try setUp(&c3);
    var gone = h.FakeNpm{ .alloc = c3.a(), .work = c3.work, .rules = &.{ .{ .contains = " --dry-run ", .spawn = error.FileNotFound }, SERVED } };
    var log3 = std.Io.Writer.Allocating.init(c3.a());
    const pack = try std.mem.replaceOwned(u8, c3.a(), TARBALL_LINUX, "W", c3.work);
    try t.expectEqualStrings(try std.fmt.allocPrint(c3.a(), "downloading the tarball of @komira-ai/komira-linux-x64-gnu@0.1.7: cannot run {s}: FileNotFound", .{pack}), (try smokeWith(&c3, &gone, 5, &log3)).?);
    try t.expectEqual(@as(usize, 0), c3.pause.times);
}
