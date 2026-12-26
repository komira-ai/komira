//! The entry point of the twin in darwin_analysis.zig: it only forwards to twinkit.run, which the tests run
//! through the twin's own cases; so this file is not among the sources the coverage counts (BUCK).
const std = @import("std");
const tk = @import("twinkit");
const twin = @import("darwin_analysis.zig").twin;

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    var obuf: [4096]u8 = undefined;
    var ebuf: [4096]u8 = undefined;
    var ow = std.fs.File.stdout().writer(&obuf);
    var ew = std.fs.File.stderr().writer(&ebuf);
    const code = try tk.run(a, std.fs.cwd(), twin, argv[1..], &ow.interface, &ew.interface);
    try ow.interface.flush();
    try ew.interface.flush();
    return code;
}
