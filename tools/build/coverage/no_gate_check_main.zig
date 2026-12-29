//! no_gate_check's entry point: it only forwards to no_gate_check.run (no_gate_check.zig), which the
//! tests run; so this file is not among the sources the coverage counts (BUCK).
const std = @import("std");
const no_gate_check = @import("no_gate_check.zig");

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    var obuf: [4096]u8 = undefined;
    var ebuf: [4096]u8 = undefined;
    var ow = std.fs.File.stdout().writer(&obuf);
    var ew = std.fs.File.stderr().writer(&ebuf);
    const code = try no_gate_check.run(a, std.fs.cwd(), argv[1..], &ow.interface, &ew.interface);
    try ow.interface.flush();
    try ew.interface.flush();
    return code;
}
