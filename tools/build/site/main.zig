//! The site generator (cli.zig has the command; site.zig the pages it writes;
//! subset.zig the Markdown it reads; render.zig how a page is written and
//! checked). `//python/site:dist` runs it on the Python docs.

const std = @import("std");
const cli = @import("cli.zig");

pub fn main() void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const raw = std.process.argsAlloc(a) catch @panic("out of memory");
    const argv = a.alloc([]const u8, raw.len) catch @panic("out of memory");
    for (raw, 0..) |arg, i| argv[i] = arg;
    const o = cli.run(a, std.fs.cwd(), argv);
    std.fs.File.stdout().writeAll(o.stdout) catch {};
    std.process.exit(o.code);
}
