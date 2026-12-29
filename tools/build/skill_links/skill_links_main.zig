//! skill_links' entry point: it only forwards to skill_links.run (skill_links.zig), which the tests
//! run; so this file is not among the sources the coverage counts (BUCK).
const std = @import("std");
const skill_links = @import("skill_links.zig");

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    var ebuf: [4096]u8 = undefined;
    var ew = std.fs.File.stderr().writer(&ebuf);
    const code = try skill_links.run(a, std.fs.cwd(), argv[1..], &ew.interface);
    try ew.interface.flush();
    return code;
}
