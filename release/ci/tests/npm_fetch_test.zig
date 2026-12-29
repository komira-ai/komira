//! The cases of the fetch (release/ci/npm_smoke/fetch.zig), part of //release/ci/tests:test_npm_smoke, with an
//! npm in memory (npm_testing.zig): the exact commands, the downloads only once the registry serves every
//! package of the set and its tarball (and none when it does not within the bound), the tarballs written only when every
//! package held, a download tried again while the registry lags, other bytes than the set's, a tarball npm did
//! not write, and a work or output directory that is not empty.
const std = @import("std");
const lib = @import("npm_smoke_lib");
const h = @import("npm_testing.zig");
const t = std.testing;

const NODE = "/tools/node/bin/node";
const NPM = "/tools/npm";

const Case = struct {
    arena: std.heap.ArenaAllocator,
    tmp: t.TmpDir,
    pause: h.CountingPause = .{},
    set: lib.set.Set = undefined,
    work: []const u8 = "",
    out: []const u8 = "",
    wait_ms: u64 = lib.smoke.registry_wait_ms,

    fn a(self: *Case) std.mem.Allocator {
        return self.arena.allocator();
    }

    fn deinit(self: *Case) void {
        self.tmp.cleanup();
        self.arena.deinit();
    }
};

fn newCase() !Case {
    var c = Case{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
    c.set = try h.writeSet(c.a(), &c.tmp, "set", h.VERSION);
    const root = try h.path(c.a(), &c.tmp, ".");
    c.work = try std.fs.path.join(c.a(), &.{ root, "work" });
    c.out = try std.fs.path.join(c.a(), &.{ root, "out" });
    return c;
}

fn fetchWith(c: *Case, fake: *h.FakeNpm, attempts: u32, log: *std.Io.Writer.Allocating) !?[]const u8 {
    var why: []const u8 = "";
    const opts = lib.fetch.Options{
        .tools = .{ .node = NODE, .npm = NPM, .work = c.work },
        .out = c.out,
        .attempts = attempts,
        .delay_ms = 30_000,
        .wait_ms = c.wait_ms,
        .pause = c.pause.pause(),
    };
    lib.fetch.run(c.a(), &why, fake.runner(), opts, c.set, &log.writer) catch |e| switch (e) {
        error.Refused => return why,
        else => return e,
    };
    return null;
}

const VIEW_LINUX = NODE ++ " " ++ NPM ++ "/bin/npm-cli.js view @komira-ai/komira-linux-x64-gnu@0.1.7 version --prefer-online " ++ h.NPM_FLAGS;
const VIEW_MAIN = NODE ++ " " ++ NPM ++ "/bin/npm-cli.js view @komira-ai/komira@0.1.7 version --prefer-online " ++ h.NPM_FLAGS;
const PACK_LINUX = NODE ++ " " ++ NPM ++ "/bin/npm-cli.js pack @komira-ai/komira-linux-x64-gnu@0.1.7 --pack-destination W/packed " ++ h.NPM_FLAGS;
const PACK_MAIN = NODE ++ " " ++ NPM ++ "/bin/npm-cli.js pack @komira-ai/komira@0.1.7 --pack-destination W/packed " ++ h.NPM_FLAGS;
const TARBALL_LINUX = NODE ++ " " ++ NPM ++ "/bin/npm-cli.js pack @komira-ai/komira-linux-x64-gnu@0.1.7 --dry-run " ++ h.WAIT_FLAGS;
const TARBALL_MAIN = NODE ++ " " ++ NPM ++ "/bin/npm-cli.js pack @komira-ai/komira@0.1.7 --dry-run " ++ h.WAIT_FLAGS;

/// The registry serving every package of the set at its version: `npm view <spec> version` prints it.
const SERVED = h.Rule{ .contains = " version --prefer-online ", .code = 0, .stdout = "0.1.7\n" };
/// The registry that does not serve the main package's version yet: npm view prints nothing, as npm does for a
/// version the registry does not list.
const MAIN_NOT_YET = h.Rule{ .contains = " view @komira-ai/komira@0.1.7 ", .code = 0 };
/// The first line of the log once the registry serves the set at the first poll.
const SERVED_LOG = "npm_smoke: the registry serves every package of the set at 0.1.7, each tarball too (poll 1)\n";

const LINUX_FILE = "komira-ai-komira-linux-x64-gnu-0.1.7.tgz";
const MAIN_FILE = "komira-ai-komira-0.1.7.tgz";
const LINUX_SRI = "sha512-LtT0FlofyOyx8ZU419cz0vQPyNS8ZUWlzzER6xuVTTdez86rozluCOo0/BLSn5V7ICBhDTcloiurJqftGbCDMg==";
const MAIN_SRI = "sha512-diE/OX+DUO12yAHC8R03P9djzFzztm5Y92fG02tCjCA5v8RWpN7l3clwyS1G+pVXnBur05tx+c6AInN/wVbEPA==";

test "every package of the set is downloaded by its name at the set's version, in the set's order, and written out as the set's bytes" {
    var c = try newCase();
    defer c.deinit();
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{SERVED} };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expect((try fetchWith(&c, &fake, 5, &log)) == null);
    try h.expectCalls(&.{ VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN, TARBALL_MAIN, PACK_LINUX, PACK_MAIN }, fake.calls.items);
    try t.expectEqual(@as(usize, 0), c.pause.times);
    try h.expectCalls(&.{ "W", "W/registry-wait", "W", "W/registry-wait", "W", "W" }, fake.cwds.items);
    try t.expectEqualStrings(try h.tarball(c.a(), h.LINUX), try h.readAll(c.a(), &c.tmp, "out/" ++ LINUX_FILE));
    try t.expectEqualStrings(try h.tarball(c.a(), h.MAIN), try h.readAll(c.a(), &c.tmp, "out/" ++ MAIN_FILE));
    // the output holds the tarballs and nothing else
    var dir = try c.tmp.dir.openDir("out", .{ .iterate = true });
    defer dir.close();
    var it = dir.iterate();
    var n: usize = 0;
    while (try it.next()) |_| n += 1;
    try t.expectEqual(@as(usize, 2), n);
    try t.expectEqualStrings("", try h.readAll(c.a(), &c.tmp, "work/npmrc"));
    try t.expectEqualStrings(try std.fmt.allocPrint(c.a(),
        \\npm_smoke: the registry serves every package of the set at 0.1.7, each tarball too (poll 1)
        \\npm_smoke: @komira-ai/komira-linux-x64-gnu@0.1.7 from the registry: the set's sha256 and integrity ({s})
        \\npm_smoke: @komira-ai/komira@0.1.7 from the registry: the set's sha256 and integrity ({s})
        \\npm_smoke: {s} holds the 2 tarballs the registry serves at 0.1.7
        \\
    , .{ LINUX_SRI, MAIN_SRI, c.out }), log.written());
}

test "a download that fails while the registry catches up is tried again, the pause between attempts, and refused after the last with nothing written" {
    var c = try newCase();
    defer c.deinit();
    const lag = h.Rule{ .contains = " pack @komira-ai/komira@0.1.7 --pack-destination ", .code = 1, .stderr = "npm error code ETARGET\nnpm error notarget No matching version found for @komira-ai/komira@0.1.7.\n", .times = 2 };
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{ lag, SERVED } };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expect((try fetchWith(&c, &fake, 3, &log)) == null);
    try h.expectCalls(&.{ VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN, TARBALL_MAIN, PACK_LINUX, PACK_MAIN, PACK_MAIN, PACK_MAIN }, fake.calls.items);
    try t.expectEqual(@as(usize, 2), c.pause.times);
    try t.expectEqual(@as(u64, 60_000), c.pause.ms);
    try t.expect(std.mem.startsWith(u8, log.written(), SERVED_LOG ++ "npm_smoke: downloading @komira-ai/komira@0.1.7 from the registry: attempt 1 of 3 failed, trying again in 30 s\n" ++
        "npm_smoke: downloading @komira-ai/komira@0.1.7 from the registry: attempt 2 of 3 failed, trying again in 30 s\n"));

    // a registry that never serves the main package: refused after the last attempt, no pause after it, and the
    // platform package that did download is not written out either
    var c2 = try newCase();
    defer c2.deinit();
    var never = h.FakeNpm{ .alloc = c2.a(), .work = c2.work, .rules = &.{ .{ .contains = lag.contains, .code = 1, .stderr = lag.stderr }, SERVED } };
    var log2 = std.Io.Writer.Allocating.init(c2.a());
    try t.expectEqualStrings("downloading @komira-ai/komira@0.1.7 from the registry (attempt 2 of 2) failed: " ++ PACK_MAIN ++ " ended with exit status 1:\nnpm error code ETARGET\nnpm error notarget No matching version found for @komira-ai/komira@0.1.7.", try std.mem.replaceOwned(u8, c2.a(), (try fetchWith(&c2, &never, 2, &log2)).?, c2.work, "W"));
    try h.expectCalls(&.{ VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN, TARBALL_MAIN, PACK_LINUX, PACK_MAIN, PACK_MAIN }, never.calls.items);
    try t.expectEqual(@as(usize, 1), c2.pause.times);
    try t.expect(!h.exists(&c2.tmp, "out"));
}

test "the downloads wait until the registry serves every package of the set: a package served only from the fourth poll is then downloaded" {
    var c = try newCase();
    defer c.deinit();
    // the registry lists the platform package at once and the main package only from the fourth time it is asked
    const lag = h.Rule{ .contains = MAIN_NOT_YET.contains, .code = 0, .times = 3 };
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{ lag, SERVED } };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expect((try fetchWith(&c, &fake, 5, &log)) == null);
    try h.expectCalls(&.{ VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN, VIEW_MAIN, VIEW_MAIN, VIEW_MAIN, TARBALL_MAIN, PACK_LINUX, PACK_MAIN }, fake.calls.items);
    try t.expectEqual(@as(usize, 3), c.pause.times);
    try t.expectEqual(@as(u64, 90_000), c.pause.ms);
    try t.expectEqualStrings(try h.tarball(c.a(), h.MAIN), try h.readAll(c.a(), &c.tmp, "out/" ++ MAIN_FILE));
    try t.expect(std.mem.startsWith(u8, log.written(), "npm_smoke: the registry does not serve @komira-ai/komira@0.1.7 yet (poll 1 of 21), asking again in 30 s\n" ++
        "npm_smoke: the registry does not serve @komira-ai/komira@0.1.7 yet (poll 2 of 21), asking again in 30 s\n" ++
        "npm_smoke: the registry does not serve @komira-ai/komira@0.1.7 yet (poll 3 of 21), asking again in 30 s\n" ++
        "npm_smoke: the registry serves every package of the set at 0.1.7, each tarball too (poll 4)\n" ++
        "npm_smoke: @komira-ai/komira-linux-x64-gnu@0.1.7 from the registry: "));
}

test "a version the registry lists before its tarball answers: the downloads wait for every tarball, and none of them fails" {
    // the registry lists both packages at once and answers 404 for the platform package's tarball the first six
    // times it is downloaded: more than the five attempts of a download, fewer than the polls of the wait
    var c = try newCase();
    defer c.deinit();
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .missing_tarball = h.LINUX, .tarball_404s = 6, .rules = &.{SERVED} };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expect((try fetchWith(&c, &fake, 5, &log)) == null);
    try h.expectCalls(&.{ VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN, TARBALL_MAIN, TARBALL_LINUX, TARBALL_LINUX, TARBALL_LINUX, TARBALL_LINUX, TARBALL_LINUX, TARBALL_LINUX, PACK_LINUX, PACK_MAIN }, fake.calls.items);
    try t.expectEqual(@as(usize, 6), c.pause.times);
    try t.expectEqual(@as(u64, 180_000), c.pause.ms);
    try t.expectEqualStrings(try h.tarball(c.a(), h.LINUX), try h.readAll(c.a(), &c.tmp, "out/" ++ LINUX_FILE));
    try t.expect(std.mem.indexOf(u8, log.written(), "downloading ") == null);
    try t.expect(std.mem.startsWith(u8, log.written(), "npm_smoke: the registry does not serve the tarball of @komira-ai/komira-linux-x64-gnu@0.1.7 yet (poll 1 of 21), asking again in 30 s\n"));
    try t.expect(std.mem.indexOf(u8, log.written(), "npm_smoke: the registry serves every package of the set at 0.1.7, each tarball too (poll 7)\n") != null);

    // a tarball that never answers: refused at the bound with npm's 404 for it, nothing downloaded or written
    var c2 = try newCase();
    defer c2.deinit();
    c2.wait_ms = 60_000;
    var never = h.FakeNpm{ .alloc = c2.a(), .work = c2.work, .missing_tarball = h.LINUX, .tarball_404s = std.math.maxInt(usize), .rules = &.{SERVED} };
    var log2 = std.Io.Writer.Allocating.init(c2.a());
    try t.expectEqualStrings("the registry did not serve @komira-ai/komira-linux-x64-gnu@0.1.7 after a wait of 60 s (polls: 3, 30 s apart); npm's last answers: " ++
        "@komira-ai/komira-linux-x64-gnu@0.1.7: npm pack --dry-run: exit status 1: npm error code E404\n" ++
        "npm error 404 Not Found - GET https://registry.npmjs.org/@komira-ai/komira-linux-x64-gnu/-/komira-linux-x64-gnu-0.1.7.tgz - Not found", (try fetchWith(&c2, &never, 5, &log2)).?);
    for (never.calls.items) |call| try t.expect(std.mem.indexOf(u8, call, " --pack-destination ") == null);
    try t.expect(!h.exists(&c2.tmp, "out"));
    try t.expect(!h.exists(&c2.tmp, "work/packed"));
}

test "a package the registry never serves within the bound is refused, naming it and npm's last answer, with nothing downloaded or written" {
    // the bound of the cases: 60 s, so three polls 30 s apart, and no download after the last
    var c = try newCase();
    defer c.deinit();
    c.wait_ms = 60_000;
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{ MAIN_NOT_YET, SERVED } };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expectEqualStrings("the registry did not serve @komira-ai/komira@0.1.7 after a wait of 60 s (polls: 3, 30 s apart); npm's last answers: @komira-ai/komira@0.1.7: npm view: no version", (try fetchWith(&c, &fake, 5, &log)).?);
    try h.expectCalls(&.{ VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN, VIEW_MAIN, VIEW_MAIN }, fake.calls.items);
    try t.expectEqual(@as(usize, 2), c.pause.times);
    try t.expectEqual(@as(u64, 60_000), c.pause.ms);
    try t.expect(!h.exists(&c.tmp, "out"));
    try t.expect(!h.exists(&c.tmp, "work/packed"));

    // the bound the fetch has unless one is given: ten minutes, 21 polls 30 s apart
    var c2 = try newCase();
    defer c2.deinit();
    var never = h.FakeNpm{ .alloc = c2.a(), .work = c2.work, .rules = &.{ MAIN_NOT_YET, SERVED } };
    var log2 = std.Io.Writer.Allocating.init(c2.a());
    try t.expectEqualStrings("the registry did not serve @komira-ai/komira@0.1.7 after a wait of 600 s (polls: 21, 30 s apart); npm's last answers: @komira-ai/komira@0.1.7: npm view: no version", (try fetchWith(&c2, &never, 5, &log2)).?);
    // the platform package listed and its tarball answered once each, the main package asked 21 times
    try t.expectEqual(@as(usize, 23), never.calls.items.len);
    for (never.calls.items) |call| try t.expect(std.mem.indexOf(u8, call, " --pack-destination ") == null);
    try t.expectEqual(@as(usize, 20), c2.pause.times);
    try t.expect(!h.exists(&c2.tmp, "out"));
}

test "a tarball the registry serves with other bytes than the set's is refused, naming both digests, and nothing is written" {
    var c = try newCase();
    defer c.deinit();
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .pack_bytes = "abc", .rules = &.{SERVED} };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expectEqualStrings(try std.fmt.allocPrint(c.a(), "the registry serves @komira-ai/komira-linux-x64-gnu@0.1.7 with the sha256 ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad and the integrity " ++
        "sha512-3a81oZNherrMQXNJriBBMRLm+k6JqX6iCp7u5ktV05ohkpkqJ0/BqDa6PCOj/uu9RU1EI2Q86A4qmslPpUyknw==" ++
        ", not the set's {s} and " ++ LINUX_SRI ++ ": other bytes than were built and tested", .{c.set.find(h.LINUX).?.sha256}), (try fetchWith(&c, &fake, 5, &log)).?);
    try h.expectCalls(&.{ VIEW_LINUX, TARBALL_LINUX, VIEW_MAIN, TARBALL_MAIN, PACK_LINUX }, fake.calls.items);
    try t.expect(!h.exists(&c.tmp, "out"));
}

test "a set record whose integrity is not its sha256's is refused although the sha256 matches" {
    var c = try newCase();
    defer c.deinit();
    // the record of the main package with the platform package's integrity: the same sha256, another integrity
    var packages = try c.a().dupe(lib.set.Package, c.set.packages);
    packages[1].integrity = LINUX_SRI;
    c.set.packages = packages;
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{SERVED} };
    var log = std.Io.Writer.Allocating.init(c.a());
    const why = (try fetchWith(&c, &fake, 5, &log)).?;
    try t.expect(std.mem.startsWith(u8, why, "the registry serves @komira-ai/komira@0.1.7 with the sha256 "));
    try t.expect(std.mem.endsWith(u8, why, " and " ++ LINUX_SRI ++ ": other bytes than were built and tested"));
    try t.expect(!h.exists(&c.tmp, "out"));
}

test "a download after which npm wrote no tarball under the set's file name is refused, naming the file" {
    var c = try newCase();
    defer c.deinit();
    // npm exits 0 and writes nothing (a rule answers in place of the fake's pack)
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{ .{ .contains = " pack ", .code = 0 }, SERVED } };
    var log = std.Io.Writer.Allocating.init(c.a());
    const why = (try fetchWith(&c, &fake, 5, &log)).?;
    try t.expectEqualStrings(try std.fmt.allocPrint(c.a(), "cannot read the tarball npm downloaded for @komira-ai/komira-linux-x64-gnu@0.1.7 {s}/packed/" ++ LINUX_FILE ++ ": FileNotFound", .{c.work}), why);
}

test "a work or output directory that is not empty is refused before any command" {
    var c = try newCase();
    defer c.deinit();
    try c.tmp.dir.makePath("work");
    try c.tmp.dir.writeFile(.{ .sub_path = "work/left.txt", .data = "x" });
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{SERVED} };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expectEqualStrings(try std.fmt.allocPrint(c.a(), "--work {s} is not empty", .{c.work}), (try fetchWith(&c, &fake, 5, &log)).?);

    // an earlier fetch's tarball in the output: the examples would read it beside this one's
    var c2 = try newCase();
    defer c2.deinit();
    try c2.tmp.dir.makePath("out");
    try c2.tmp.dir.writeFile(.{ .sub_path = "out/komira-ai-komira-0.1.6.tgz", .data = "x" });
    var fake2 = h.FakeNpm{ .alloc = c2.a(), .work = c2.work, .rules = &.{SERVED} };
    try t.expectEqualStrings(try std.fmt.allocPrint(c2.a(), "--out {s} is not empty", .{c2.out}), (try fetchWith(&c2, &fake2, 5, &log)).?);
    try t.expectEqual(@as(usize, 0), fake.calls.items.len + fake2.calls.items.len);
}

test "an output directory that cannot be opened is refused, naming it, before any command" {
    var c = try newCase();
    defer c.deinit();
    // a file where a parent directory would be
    try c.tmp.dir.writeFile(.{ .sub_path = "file", .data = "x" });
    const root = try h.path(c.a(), &c.tmp, ".");
    c.out = try std.fs.path.join(c.a(), &.{ root, "file", "out" });
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{SERVED} };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expectEqualStrings(try std.fmt.allocPrint(c.a(), "cannot open --out {s}: NotDir", .{c.out}), (try fetchWith(&c, &fake, 5, &log)).?);
    try t.expectEqual(@as(usize, 0), fake.calls.items.len);
}
