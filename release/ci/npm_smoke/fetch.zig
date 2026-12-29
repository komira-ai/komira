//! The fetch: every package of the set at the set's version, downloaded from the registry by its name, as npm
//! resolves a name for a user, and held to the set byte for byte. npm.yml's `staged-test` and
//! `staged-test-macos-arm64` jobs run it on the runner, which has the network a farm action lacks, after the
//! publish staged the version under the tag `next` (publish.zig), and then build the TypeScript examples against
//! what it wrote on the farm (//node/docs/tasks:install_from_npmjs and its macOS twin): the examples run against
//! the bytes npmjs.com serves for that version, before the promotion moves `latest` to it.
//!
//! The registry serves a version some minutes after its publish, and can list it before its tarball answers, so
//! first the fetch waits as the smoke does (`smoke.waitForRegistry`): every package of the set is asked for with
//! `npm view <name>@<version> version` and then, once listed, its tarball with `npm pack <name>@<version>
//! --dry-run` (an npm cache of its own, nothing written), every `delay_ms`, for at most `wait_ms` (10 minutes
//! unless the cases give another bound), until each has answered both; one that has not by then is refused,
//! naming it and npm's last answer, and nothing is downloaded. Then, for each package of the set, in the set's
//! order, `npm pack <name>@<version> --pack-destination <work>/packed` in `<work>`: npm asks the registry for the
//! name, resolves the exact version (not a tag: the staged version is not `latest` yet) and downloads its
//! tarball, holding it to the registry's `dist.integrity` itself. The command is tried up to `attempts` times,
//! `delay_ms` apart, should a download still fail after the wait's own one passed. Then the
//! file npm wrote, `<file>` of the set, must have the set's SHA-256 and integrity: the registry serves the bytes
//! that were built and tested before the publish. Only when every package held is anything written to `out`:
//! each tarball under its set name. `out` must not exist or be empty, and so must `work`.
const std = @import("std");
const common = @import("common.zig");
const npm = @import("npm.zig");
const set_mod = @import("set.zig");
const smoke = @import("smoke.zig");

const Allocator = common.Allocator;
const Error = common.Error;
const refuse = common.refuse;

pub const Options = struct {
    tools: npm.Tools,
    /// The directory the tarballs are written to.
    out: []const u8,
    attempts: u32,
    delay_ms: u64,
    /// The bound of the wait for the registry before the downloads (`smoke.registry_wait_ms`; the cases give
    /// another).
    wait_ms: u64 = smoke.registry_wait_ms,
    /// The pause between two polls of the registry and between two attempts (the cases pass one that only
    /// counts).
    pause: smoke.Pause,
};

/// The bytes the registry serves for `p`, downloaded into `packed` with `npm pack` (tried again while the
/// registry lags), refused unless they are the set's.
fn download(a: Allocator, why: *[]const u8, runner: npm.Runner, opts: Options, packed_dir: []const u8, p: set_mod.Package, log: *std.Io.Writer) ![]const u8 {
    const spec = try std.fmt.allocPrint(a, "{s}@{s}", .{ p.name, p.version });
    const argv = try opts.tools.argv(a, &.{ "pack", spec, "--pack-destination", packed_dir });
    const what = try std.fmt.allocPrint(a, "downloading {s} from the registry", .{spec});
    var attempt: u32 = 1;
    while (true) : (attempt += 1) {
        const r = try npm.run(a, why, runner, what, argv, opts.tools.work);
        if (r.code != null and r.code.? == 0) break;
        if (attempt >= opts.attempts) return npm.failed(a, why, try std.fmt.allocPrint(a, "{s} (attempt {d} of {d})", .{ what, attempt, opts.attempts }), argv, r);
        try log.print("npm_smoke: {s}: attempt {d} of {d} failed, trying again in {d} s\n", .{ what, attempt, opts.attempts, opts.delay_ms / 1000 });
        try log.flush();
        opts.pause.wait(opts.delay_ms);
    }
    const file = try std.fs.path.join(a, &.{ packed_dir, p.file });
    const bytes = try common.readFile(a, why, try std.fmt.allocPrint(a, "the tarball npm downloaded for {s}", .{spec}), file);
    const sha = common.sha256Hex(bytes);
    const sri = common.integrity(bytes);
    if (!std.mem.eql(u8, &sha, p.sha256) or !std.mem.eql(u8, &sri, p.integrity))
        return refuse(a, why, "the registry serves {s} with the sha256 {s} and the integrity {s}, not the set's {s} and {s}: other bytes than were built and tested", .{ spec, &sha, &sri, p.sha256, p.integrity });
    return bytes;
}

/// Downloads every package of `set` and writes them to `opts.out` once all of them held.
pub fn run(a: Allocator, why: *[]const u8, runner: npm.Runner, opts: Options, set: set_mod.Set, log: *std.Io.Writer) !void {
    try common.requireFreeDir(a, why, "--work", opts.tools.work);
    try common.requireFreeDir(a, why, "--out", opts.out);
    try opts.tools.prepare(a, why);
    try smoke.waitForRegistry(a, why, runner, .{ .tools = opts.tools, .attempts = opts.attempts, .delay_ms = opts.delay_ms, .wait_ms = opts.wait_ms, .pause = opts.pause }, set, log);
    const packed_dir = try std.fs.path.join(a, &.{ opts.tools.work, "packed" });
    std.fs.cwd().makePath(packed_dir) catch |e| return refuse(a, why, "cannot make {s}: {s}", .{ packed_dir, @errorName(e) });
    const got = try a.alloc([]const u8, set.packages.len);
    for (set.packages, got) |p, *bytes| bytes.* = try download(a, why, runner, opts, packed_dir, p, log);
    std.fs.cwd().makePath(opts.out) catch |e| return refuse(a, why, "cannot make --out {s}: {s}", .{ opts.out, @errorName(e) });
    for (set.packages, got) |p, bytes| {
        try common.writeFile(a, why, try std.fs.path.join(a, &.{ opts.out, p.file }), bytes);
        try log.print("npm_smoke: {s}@{s} from the registry: the set's sha256 and integrity ({s})\n", .{ p.name, p.version, p.integrity });
    }
    try log.print("npm_smoke: {s} holds the {d} tarballs the registry serves at {s}\n", .{ opts.out, set.packages.len, set.version });
    try log.flush();
}
