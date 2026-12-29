//! docs_readmes: runs docblocks (the docs tool of buildrules) over a package's README.md and holds what it finds and does to
//! what the README examples tool (//tools/build/readme_examples) finds and does, block by block (agree.zig); and, started as
//! docblocks' Mojo program, runs a README's ```mojo block as the README gate's build of that example (shim.zig).
//! cli.zig has the commands. The build runs `page` for each package with a README gate (defs.bzl, `:docs_readmes`).

const std = @import("std");
const cli = @import("cli.zig");
const Allocator = std.mem.Allocator;

fn spawn(_: ?*anyopaque, alloc: Allocator, argv: []const []const u8) anyerror!cli.Ran {
    const r = try std.process.Child.run(.{ .allocator = alloc, .argv = argv, .max_output_bytes = 1 << 26 });
    return .{ .term = r.term, .stdout = r.stdout, .stderr = r.stderr };
}

fn exec(_: ?*anyopaque, alloc: Allocator, argv: []const []const u8, env: []const []const u8, cwd: ?[]const u8) anyerror {
    if (cwd) |d| std.posix.chdir(d) catch |e| return e;
    var map = std.process.getEnvMap(alloc) catch |e| return e;
    for (env) |kv| {
        const eq = std.mem.indexOfScalar(u8, kv, '=') orelse continue;
        map.put(kv[0..eq], kv[eq + 1 ..]) catch |e| return e;
    }
    return std.process.execve(alloc, argv, &map);
}

pub fn main() void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const raw = std.process.argsAlloc(a) catch @panic("out of memory");
    const argv = a.alloc([]const u8, raw.len) catch @panic("out of memory");
    for (raw, 0..) |arg, i| argv[i] = arg;
    const cwd = std.fs.cwd().realpathAlloc(a, ".") catch |e| {
        std.debug.print("docs_readmes: cannot read the working directory: {s}\n", .{@errorName(e)});
        std.process.exit(2);
    };
    const self = std.fs.selfExePathAlloc(a) catch |e| {
        std.debug.print("docs_readmes: cannot find this program: {s}\n", .{@errorName(e)});
        std.process.exit(2);
    };
    const o = cli.run(a, std.fs.cwd(), argv, .{ .cwd = cwd, .self = self, .spawn = spawn, .exec = exec }) catch @panic("out of memory");
    std.fs.File.stdout().writeAll(o.stdout) catch {};
    std.fs.File.stderr().writeAll(o.stderr) catch {};
    std.process.exit(o.code);
}

// The unit tests, run by `zig test` on this file (BUCK: `:docs_readmes_unit`).
test {
    _ = @import("agree_test.zig");
    _ = @import("cli_test.zig");
    _ = @import("report_test.zig");
    _ = @import("shim_test.zig");
}
