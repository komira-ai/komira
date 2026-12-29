//! readme_e2e_cases_check's entry point: it only forwards to twinkit.run with the twin of
//! readme_cases.zig, which the tests run; so this file is not among the sources the coverage counts
//! (BUCK).
const std = @import("std");
const twinkit = @import("twinkit");
const readme_cases = @import("readme_cases.zig");

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    var obuf: [4096]u8 = undefined;
    var ebuf: [4096]u8 = undefined;
    var ow = std.fs.File.stdout().writer(&obuf);
    var ew = std.fs.File.stderr().writer(&ebuf);
    const code = try twinkit.run(a, std.fs.cwd(), readme_cases.twin, argv[1..], &ow.interface, &ew.interface);
    try ow.interface.flush();
    try ew.interface.flush();
    return code;
}
