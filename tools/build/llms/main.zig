//! The llms tool: the site's text for machines (llms.txt, llms-full.txt,
//! the Markdown copy of each task page, the sitemap and robots.txt;
//! site_text.zig) and the check of the record of assistants' answers to the
//! fixed data-task questions (answers.zig). cli.zig has the commands.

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

// The unit tests, run by `zig test` on this file (BUCK: `:llms_unit`).
test {
    _ = @import("site_text_test.zig");
    _ = @import("answers_test.zig");
    _ = @import("cli_test.zig");
}
