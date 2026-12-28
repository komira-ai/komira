//! side_by_side's entry point: it forwards to side_by_side.run (side_by_side.zig), which the tests
//! run with commands they answer, and gives it the one thing they cannot: the runner that spawns
//! the commands (buck2, buildrules and the twins). So this file is not among the sources the
//! coverage counts (BUCK); the pull request's check runs it for real.
const std = @import("std");
const side_by_side = @import("side_by_side.zig");

fn spawn(_: *anyopaque, a: std.mem.Allocator, argv: []const []const u8) error{ OutOfMemory, CannotRun }!side_by_side.Exec {
    // A graph's uquery output is tens of megabytes.
    const r = std.process.Child.run(.{ .allocator = a, .argv = argv, .max_output_bytes = 1 << 31 }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.CannotRun,
    };
    const code: ?u8 = switch (r.term) {
        .Exited => |c| c,
        else => null,
    };
    return .{ .code = code, .stdout = r.stdout, .stderr = r.stderr };
}

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    var obuf: [4096]u8 = undefined;
    var ow = std.fs.File.stdout().writer(&obuf);
    var unused: u8 = 0;
    const runner: side_by_side.Runner = .{ .ctx = &unused, .runFn = spawn };
    const code = try side_by_side.run(a, argv[1..], runner, &ow.interface);
    try ow.interface.flush();
    return code;
}
