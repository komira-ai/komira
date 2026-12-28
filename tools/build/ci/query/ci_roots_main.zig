//! ci_roots' entry point: it only forwards to twinkit.run with the twin of roots.zig, which the
//! tests run; so this file is not among the sources the coverage counts (BUCK).
const std = @import("std");
const ci_roots = @import("ci_roots");
const twinkit = @import("twinkit");

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    var obuf: [4096]u8 = undefined;
    var ebuf: [4096]u8 = undefined;
    var ow = std.fs.File.stdout().writer(&obuf);
    var ew = std.fs.File.stderr().writer(&ebuf);
    const code = try twinkit.run(a, std.fs.cwd(), ci_roots.twin, argv[1..], &ow.interface, &ew.interface);
    try ow.interface.flush();
    try ew.interface.flush();
    return code;
}
