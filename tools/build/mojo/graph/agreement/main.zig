//! The agreement command (agreement.zig): gathers the process's arguments and stderr and calls the library.
const std = @import("std");
const agreement = @import("agreement.zig");

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = std.process.argsAlloc(a) catch return 1;
    var buf: [4096]u8 = undefined;
    var err = std.fs.File.stderr().writer(&buf);
    const code = agreement.command(a, argv[1..], agreement.realGit, agreement.realIndexer, &err.interface) catch 1;
    err.interface.flush() catch {};
    return code;
}
