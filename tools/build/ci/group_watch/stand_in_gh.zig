//! A stand-in for `gh` in the cases of group_watch's executable (//tools/build/ci:group_watch_cli_cases).
//! Run in a case's directory, it appends its arguments, joined by one space, as one line to the file
//! `asked`, and answers the n-th command it is asked from the n-th line of the file `answers`:
//! `<exit code>\t<stdout>\t<stderr>`, where `\n` in either stands for a newline. A command past the
//! last line exits 99. It runs nothing.
const std = @import("std");

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const raw = try std.process.argsAlloc(a);
    const args = try a.alloc([]const u8, raw.len -| 1);
    for (args, 0..) |*o, i| o.* = raw[i + 1];

    // the commands asked before this one
    const before = std.fs.cwd().readFileAlloc(a, "asked", 1 << 20) catch |e| switch (e) {
        error.FileNotFound => "",
        else => return e,
    };
    const n = std.mem.count(u8, before, "\n");
    var asked = try std.fs.cwd().createFile("asked", .{ .truncate = false });
    defer asked.close();
    try asked.seekFromEnd(0);
    try asked.writeAll(try std.fmt.allocPrint(a, "{s}\n", .{try std.mem.join(a, " ", args)}));

    const answers = try std.fs.cwd().readFileAlloc(a, "answers", 1 << 20);
    var lines = std.mem.splitScalar(u8, answers, '\n');
    var i: usize = 0;
    while (lines.next()) |line| : (i += 1) {
        if (i != n) continue;
        if (line.len == 0) return 99;
        var cols = std.mem.splitScalar(u8, line, '\t');
        const code = cols.next() orelse return 99;
        const stdout = cols.next() orelse "";
        const stderr = cols.next() orelse "";
        try std.fs.File.stdout().writeAll(try std.mem.replaceOwned(u8, a, stdout, "\\n", "\n"));
        try std.fs.File.stderr().writeAll(try std.mem.replaceOwned(u8, a, stderr, "\\n", "\n"));
        return try std.fmt.parseInt(u8, code, 10);
    }
    return 99;
}
