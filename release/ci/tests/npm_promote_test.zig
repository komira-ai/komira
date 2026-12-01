//! The cases of the promotion (release/ci/npm_smoke/promote.zig), part of //release/ci/tests:test_npm_smoke, with
//! an npm in memory (npm_testing.zig): the exact commands and their order, a package `latest` names already, a
//! `latest` newer than the set's (never moved back), a version the registry does not hold or holds with other
//! bytes, dist-tags that are not what npm prints, and a failed `npm dist-tag add`, with what was and was not
//! promoted.
const std = @import("std");
const lib = @import("npm_smoke_lib");
const h = @import("npm_testing.zig");
const t = std.testing;

const NODE = "/tools/node/bin/node";
const NPM = "/tools/npm";

const Case = struct {
    arena: std.heap.ArenaAllocator,
    tmp: t.TmpDir,
    set: lib.set.Set = undefined,
    work: []const u8 = "",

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
    c.work = try std.fs.path.join(c.a(), &.{ try h.path(c.a(), &c.tmp, "."), "work" });
    return c;
}

fn promoteWith(c: *Case, fake: *h.FakeNpm, log: *std.Io.Writer.Allocating) !?[]const u8 {
    var why: []const u8 = "";
    lib.promote.run(c.a(), &why, fake.runner(), .{ .node = NODE, .npm = NPM, .work = c.work }, c.set, &log.writer) catch |e| switch (e) {
        error.Refused => return why,
        else => return e,
    };
    return null;
}

const CLI = NODE ++ " " ++ NPM ++ "/bin/npm-cli.js ";
const VIEW_LINUX = CLI ++ "view @komira-ai/komira-linux-x64-gnu@0.1.7 dist.integrity --json " ++ h.NPM_FLAGS;
const VIEW_MAIN = CLI ++ "view @komira-ai/komira@0.1.7 dist.integrity --json " ++ h.NPM_FLAGS;
const TAGS_LINUX = CLI ++ "view @komira-ai/komira-linux-x64-gnu dist-tags --json " ++ h.NPM_FLAGS;
const TAGS_MAIN = CLI ++ "view @komira-ai/komira dist-tags --json " ++ h.NPM_FLAGS;
const ADD_LINUX = CLI ++ "dist-tag add @komira-ai/komira-linux-x64-gnu@0.1.7 latest " ++ h.NPM_FLAGS;
const ADD_MAIN = CLI ++ "dist-tag add @komira-ai/komira@0.1.7 latest " ++ h.NPM_FLAGS;

/// The registry holds both packages at the set's version with the set's integrity.
fn published(c: *Case) ![2]h.Rule {
    return .{
        .{ .contains = "view @komira-ai/komira-linux-x64-gnu@0.1.7 dist.integrity", .code = 0, .stdout = try std.fmt.allocPrint(c.a(), "\"{s}\"\n", .{c.set.find(h.LINUX).?.integrity}) },
        .{ .contains = "view @komira-ai/komira@0.1.7 dist.integrity", .code = 0, .stdout = try std.fmt.allocPrint(c.a(), "\"{s}\"\n", .{c.set.find(h.MAIN).?.integrity}) },
    };
}

test "every platform package is promoted before the main package, each after the registry was asked for its version and its latest" {
    var c = try newCase();
    defer c.deinit();
    const rules = try published(&c);
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &rules };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expect((try promoteWith(&c, &fake, &log)) == null);
    try h.expectCalls(&.{ VIEW_LINUX, TAGS_LINUX, ADD_LINUX, VIEW_MAIN, TAGS_MAIN, ADD_MAIN }, fake.calls.items);
    for (fake.cwds.items) |cwd| try t.expectEqualStrings("W", cwd);
    try t.expectEqualStrings("", try h.readAll(c.a(), &c.tmp, "work/npmrc"));
    try t.expectEqualStrings("npm_smoke: @komira-ai/komira-linux-x64-gnu@0.1.7 is latest now\nnpm_smoke: @komira-ai/komira@0.1.7 is latest now\n", log.written());
}

test "a package whose latest is the set's version already is not tagged again, and one with no latest is tagged" {
    var c = try newCase();
    defer c.deinit();
    const p = try published(&c);
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{
        p[0],
        p[1],
        // a re-run: the earlier attempt promoted the platform package
        .{ .contains = "view @komira-ai/komira-linux-x64-gnu dist-tags", .code = 0, .stdout = "{\"latest\": \"0.1.7\", \"next\": \"0.1.7\"}\n" },
        // a package with no latest tag at all
        .{ .contains = "view @komira-ai/komira dist-tags", .code = 0, .stdout = "{\"next\": \"0.1.7\"}\n" },
    } };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expect((try promoteWith(&c, &fake, &log)) == null);
    try h.expectCalls(&.{ VIEW_LINUX, TAGS_LINUX, VIEW_MAIN, TAGS_MAIN, ADD_MAIN }, fake.calls.items);
    try t.expectEqualStrings("npm_smoke: @komira-ai/komira-linux-x64-gnu@0.1.7 is latest already: not tagged again\nnpm_smoke: @komira-ai/komira@0.1.7 is latest now\n", log.written());
}

test "latest is never moved back: a newer latest stops the promotion before anything is tagged, versions compared by number, part by part" {
    var c = try newCase();
    defer c.deinit();
    const p = try published(&c);
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{
        p[0],
        .{ .contains = "view @komira-ai/komira-linux-x64-gnu dist-tags", .code = 0, .stdout = "{\"latest\": \"0.1.10\"}\n" },
    } };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expectEqualStrings("@komira-ai/komira-linux-x64-gnu: the tag latest names 0.1.10, newer than 0.1.7: latest never moves back to an older version", (try promoteWith(&c, &fake, &log)).?);
    try h.expectCalls(&.{ VIEW_LINUX, TAGS_LINUX }, fake.calls.items);

    // the comparison is by number, part by part
    try t.expect(lib.promote.newer(.{ 0, 1, 10 }, .{ 0, 1, 9 }));
    try t.expect(lib.promote.newer(.{ 1, 0, 0 }, .{ 0, 9, 9 }));
    try t.expect(lib.promote.newer(.{ 0, 2, 0 }, .{ 0, 1, 99 }));
    try t.expect(!lib.promote.newer(.{ 0, 1, 7 }, .{ 0, 1, 7 }));
    try t.expect(!lib.promote.newer(.{ 0, 0, 0 }, .{ 0, 1, 7 }));
    try t.expect(!lib.promote.newer(.{ 0, 1, 6 }, .{ 0, 1, 7 }));
    try t.expectEqual([3]u64{ 0, 1, 10 }, lib.promote.parseVersion("0.1.10").?);
    try t.expect(lib.promote.parseVersion("0.0.0-stage") == null);
    try t.expect(lib.promote.parseVersion("0.1") == null);
    try t.expect(lib.promote.parseVersion("0.1.99999999999999999999999") == null);
}

test "a latest that is not three numbers is not moved" {
    var c = try newCase();
    defer c.deinit();
    const p = try published(&c);
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{
        p[0],
        .{ .contains = "view @komira-ai/komira-linux-x64-gnu dist-tags", .code = 0, .stdout = "{\"latest\": \"0.0.0-stage\"}\n" },
    } };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expectEqualStrings("@komira-ai/komira-linux-x64-gnu: the tag latest names 0.0.0-stage, which is not three numbers: the promotion does not move it", (try promoteWith(&c, &fake, &log)).?);
    try h.expectCalls(&.{ VIEW_LINUX, TAGS_LINUX }, fake.calls.items);
}

test "a version the registry does not hold, or holds with other bytes, is refused before its latest is asked" {
    var c = try newCase();
    defer c.deinit();
    // the fake's npm view answers nothing: the version is absent
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expectEqualStrings("@komira-ai/komira-linux-x64-gnu@0.1.7 is not on the registry: only a published version is promoted", (try promoteWith(&c, &fake, &log)).?);
    try h.expectCalls(&.{VIEW_LINUX}, fake.calls.items);

    var other = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{
        .{ .contains = "view @komira-ai/komira-linux-x64-gnu@0.1.7 dist.integrity", .code = 0, .stdout = "\"sha512-AA==\"\n" },
    } };
    const why = (try promoteWith(&c, &other, &log)).?;
    try t.expect(std.mem.startsWith(u8, why, "@komira-ai/komira-linux-x64-gnu@0.1.7 is on the registry with the integrity \"sha512-AA==\", not the set's "));
    try h.expectCalls(&.{VIEW_LINUX}, other.calls.items);
}

test "dist-tags the registry cannot give, or that are not what npm prints, are refused" {
    var c = try newCase();
    defer c.deinit();
    const p = try published(&c);
    const cases = [_]struct { rule: h.Rule, want: []const u8 }{
        .{ .rule = .{ .contains = " dist-tags ", .code = 0, .stdout = "not json" }, .want = "asking the registry for the dist-tags of @komira-ai/komira-linux-x64-gnu: the answer is not JSON (SyntaxError)" },
        .{ .rule = .{ .contains = " dist-tags ", .code = 0, .stdout = "[\"0.1.7\"]" }, .want = "asking the registry for the dist-tags of @komira-ai/komira-linux-x64-gnu: the answer is not an object" },
        .{ .rule = .{ .contains = " dist-tags ", .code = 0, .stdout = "{\"latest\": 7}" }, .want = "asking the registry for the dist-tags of @komira-ai/komira-linux-x64-gnu: the tag latest is not a version" },
        .{ .rule = .{ .contains = " dist-tags ", .code = 1, .stderr = "npm error code E500\n" }, .want = "asking the registry for the dist-tags of @komira-ai/komira-linux-x64-gnu failed: " ++ TAGS_LINUX ++ " ended with exit status 1:\nnpm error code E500" },
        .{ .rule = .{ .contains = " dist-tags ", .code = null }, .want = "asking the registry for the dist-tags of @komira-ai/komira-linux-x64-gnu failed: " ++ TAGS_LINUX ++ " ended with no exit status (a signal):\n(nothing on stderr)" },
    };
    for (cases) |k| {
        var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{ p[0], k.rule } };
        var log = std.Io.Writer.Allocating.init(c.a());
        try t.expectEqualStrings(k.want, try std.mem.replaceOwned(u8, c.a(), (try promoteWith(&c, &fake, &log)).?, c.work, "W"));
        try h.expectCalls(&.{ VIEW_LINUX, TAGS_LINUX }, fake.calls.items);
    }
}

test "a dist-tag add that fails stops the promotion: the packages before it are promoted, the main package is not" {
    var c = try newCase();
    defer c.deinit();
    const p = try published(&c);
    // the trusted publisher of the main package does not allow dist-tag
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work, .rules = &.{
        p[0],
        p[1],
        .{ .contains = "dist-tag add @komira-ai/komira@", .code = 1, .stderr = "npm error code E403\nnpm error 403 Forbidden - PUT https://registry.npmjs.org/-/package/@komira-ai%2fkomira/dist-tags/latest\n" },
    } };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expectEqualStrings("tagging @komira-ai/komira@0.1.7 latest failed: " ++ ADD_MAIN ++ " ended with exit status 1:\nnpm error code E403\nnpm error 403 Forbidden - PUT https://registry.npmjs.org/-/package/@komira-ai%2fkomira/dist-tags/latest", try std.mem.replaceOwned(u8, c.a(), (try promoteWith(&c, &fake, &log)).?, c.work, "W"));
    try h.expectCalls(&.{ VIEW_LINUX, TAGS_LINUX, ADD_LINUX, VIEW_MAIN, TAGS_MAIN, ADD_MAIN }, fake.calls.items);
    try t.expectEqualStrings("npm_smoke: @komira-ai/komira-linux-x64-gnu@0.1.7 is latest now\n", log.written());
}

test "a set whose version is not three numbers is refused before any command" {
    var c = try newCase();
    defer c.deinit();
    c.set.version = "0.1.7-rc";
    var fake = h.FakeNpm{ .alloc = c.a(), .work = c.work };
    var log = std.Io.Writer.Allocating.init(c.a());
    try t.expectEqualStrings("the set's version 0.1.7-rc is not three numbers", (try promoteWith(&c, &fake, &log)).?);
    try t.expectEqual(@as(usize, 0), fake.calls.items.len);
}
