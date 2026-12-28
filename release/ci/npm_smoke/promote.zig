//! The promotion: the staged version becomes the one `npm install @komira-ai/komira` resolves. npm.yml's
//! `promote` job runs it in the environment `npm` with `id-token: write` and no token, only after the smoke and
//! the TypeScript examples passed against the version as the registry serves it, on Linux and on a Mac: npm's
//! trusted publishing exchanges the job's OIDC token for `npm dist-tag add` (npm 11.21.0 or later, and the
//! trusted publisher's "Allow npm dist-tag" set on each package).
//!
//! For each package of the set, in the set's order (every platform package, then the main package):
//!  - the registry must hold the version with the set's integrity (`publish.state`): a version it does not hold
//!    is refused (nothing to promote), and one it holds with other bytes too;
//!  - `npm view <name> dist-tags --json` gives the tag `latest`; when it names the set's version already, the
//!    package is not tagged again (a re-run of a job whose earlier attempt promoted some packages), and the log
//!    says so; when it names a newer version, the promotion stops: `latest` never moves back to an older version
//!    (a re-run of an older run after a newer one was promoted);
//!  - else `npm dist-tag add <name>@<version> latest`.
//! A failed command stops the run: the packages before it are promoted and the ones after it are not, so the
//! main package's `latest` never moves before its platform packages'. Nothing is published, unpublished or
//! deprecated here; the tag `next` is left where the publish put it.
const std = @import("std");
const common = @import("common.zig");
const npm = @import("npm.zig");
const publish = @import("publish.zig");
const set_mod = @import("set.zig");

const Allocator = common.Allocator;
const Error = common.Error;
const refuse = common.refuse;

/// The dist-tag the promotion moves.
pub const release_tag = "latest";

/// The three numbers of a version of three dot-separated numbers (set.zig `isVersion`); null for any other text.
pub fn parseVersion(v: []const u8) ?[3]u64 {
    if (!set_mod.isVersion(v)) return null;
    var out: [3]u64 = undefined;
    var it = std.mem.splitScalar(u8, v, '.');
    for (&out) |*n| n.* = std.fmt.parseInt(u64, it.next().?, 10) catch return null;
    return out;
}

/// Whether the version `x` is newer than `y`; both are versions of three numbers.
pub fn newer(x: [3]u64, y: [3]u64) bool {
    for (x, y) |a, b| {
        if (a != b) return a > b;
    }
    return false;
}

/// The version the tag `latest` of `name` names on the registry, or null when the package has no such tag.
pub fn latestOf(a: Allocator, why: *[]const u8, runner: npm.Runner, tools: npm.Tools, name: []const u8) Error!?[]const u8 {
    const argv = try tools.argv(a, &.{ "view", name, "dist-tags", "--json" });
    const what = try std.fmt.allocPrint(a, "asking the registry for the dist-tags of {s}", .{name});
    const r = try npm.run(a, why, runner, what, argv, tools.work);
    if (r.code == null or r.code.? != 0) return npm.failed(a, why, what, argv, r);
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, r.stdout, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return refuse(a, why, "{s}: the answer is not JSON ({s})", .{ what, @errorName(e) }),
    };
    const tags = switch (root) {
        .object => |o| o,
        else => return refuse(a, why, "{s}: the answer is not an object", .{what}),
    };
    const latest = tags.get(release_tag) orelse return null;
    return switch (latest) {
        .string => |s| s,
        else => return refuse(a, why, "{s}: the tag {s} is not a version", .{ what, release_tag }),
    };
}

/// Moves `latest` of every package of `set` to the set's version, in the set's order.
pub fn run(a: Allocator, why: *[]const u8, runner: npm.Runner, tools: npm.Tools, set: set_mod.Set, log: *std.Io.Writer) !void {
    try tools.prepare(a, why);
    const want = parseVersion(set.version) orelse return refuse(a, why, "the set's version {s} is not three numbers", .{set.version});
    for (set.packages) |p| {
        const spec = try std.fmt.allocPrint(a, "{s}@{s}", .{ p.name, p.version });
        switch (try publish.state(a, why, runner, tools, p)) {
            .absent => return refuse(a, why, "{s} is not on the registry: only a published version is promoted", .{spec}),
            .same => {},
        }
        if (try latestOf(a, why, runner, tools, p.name)) |latest| {
            if (std.mem.eql(u8, latest, p.version)) {
                try log.print("npm_smoke: {s} is " ++ release_tag ++ " already: not tagged again\n", .{spec});
                continue;
            }
            const now = parseVersion(latest) orelse return refuse(a, why, "{s}: the tag " ++ release_tag ++ " names {s}, which is not three numbers: the promotion does not move it", .{ p.name, latest });
            if (newer(now, want)) return refuse(a, why, "{s}: the tag " ++ release_tag ++ " names {s}, newer than {s}: " ++ release_tag ++ " never moves back to an older version", .{ p.name, latest, p.version });
        }
        const argv = try tools.argv(a, &.{ "dist-tag", "add", spec, release_tag });
        const what = try std.fmt.allocPrint(a, "tagging {s} " ++ release_tag, .{spec});
        const r = try npm.run(a, why, runner, what, argv, tools.work);
        if (r.code == null or r.code.? != 0) return npm.failed(a, why, what, argv, r);
        try log.print("npm_smoke: {s} is " ++ release_tag ++ " now\n", .{spec});
    }
    try log.flush();
}
