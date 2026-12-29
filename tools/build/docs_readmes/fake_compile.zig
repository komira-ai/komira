//! A stand-in for the README gate's build of an example (tools/build/mojo/tools/mojo_compile.zig), for the driver test of
//! docs_readmes (driver_test.zig): it builds each program the README examples tool writes for a fixture README into the
//! gate's programs, which the Mojo program's arguments file names there.
//!
//!     fake_compile ... <file>.mojo ... [-o <out>]
//!         Reads the block's program, the last argument that ends in `.mojo`. When it holds `build-error`, prints
//!         `<file>:<line>:1: error: the fixture's build error` for the line and exits 1. Otherwise writes, to <out> when given,
//!         this program, made executable, with the block's program beside it as `<out>.src`, and exits 0.
//!     <out>
//!         This program, started by the name of the program it wrote: prints the text of each `print("...")` of `<out>.src`
//!         on its own line, and exits 1 after them, printing `raised` to stderr, when the program holds `fail-at-run`.
//!
//! Its exit status is 2 when it cannot read or write what it needs.

const std = @import("std");

const MAX = 1 << 20;

fn die(comptime f: []const u8, a: anytype) noreturn {
    std.debug.print("fake_compile: " ++ f ++ "\n", a);
    std.process.exit(2);
}

fn ran(alloc: std.mem.Allocator, self: []const u8) noreturn {
    const src_path = std.fmt.allocPrint(alloc, "{s}.src", .{self}) catch die("out of memory", .{});
    const src = std.fs.cwd().readFileAlloc(alloc, src_path, MAX) catch |e| die("cannot read {s}: {s}", .{ src_path, @errorName(e) });
    var out = std.ArrayList(u8).empty;
    var lines = std.mem.splitScalar(u8, src, '\n');
    while (lines.next()) |line| {
        const open = std.mem.indexOf(u8, line, "print(\"") orelse continue;
        const rest = line[open + 7 ..];
        const close = std.mem.indexOf(u8, rest, "\")") orelse continue;
        out.appendSlice(alloc, rest[0..close]) catch die("out of memory", .{});
        out.append(alloc, '\n') catch die("out of memory", .{});
    }
    std.fs.File.stdout().writeAll(out.items) catch {};
    if (std.mem.indexOf(u8, src, "fail-at-run") != null) {
        std.fs.File.stderr().writeAll("raised\n") catch {};
        std.process.exit(1);
    }
    std.process.exit(0);
}

pub fn main() void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const alloc = arena.allocator();
    const argv = std.process.argsAlloc(alloc) catch die("out of memory", .{});
    if (!std.mem.eql(u8, std.fs.path.basename(argv[0]), "fake_compile")) ran(alloc, argv[0]);
    var file: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        if (std.mem.eql(u8, argv[i], "-o") and i + 1 < argv.len) {
            i += 1;
            out = argv[i];
        } else if (std.mem.endsWith(u8, argv[i], ".mojo")) {
            file = argv[i];
        }
    }
    const path = file orelse die("no .mojo file among the arguments", .{});
    const src = std.fs.cwd().readFileAlloc(alloc, path, MAX) catch |e| die("cannot read {s}: {s}", .{ path, @errorName(e) });
    var lines = std.mem.splitScalar(u8, src, '\n');
    var n: usize = 0;
    while (lines.next()) |line| {
        n += 1;
        if (std.mem.indexOf(u8, line, "build-error") != null) {
            std.debug.print("{s}:{d}:1: error: the fixture's build error\n", .{ path, n });
            std.process.exit(1);
        }
    }
    const o = out orelse std.process.exit(0);
    const self = std.fs.selfExePathAlloc(alloc) catch |e| die("cannot find this program: {s}", .{@errorName(e)});
    std.fs.cwd().copyFile(self, std.fs.cwd(), o, .{}) catch |e| die("cannot write {s}: {s}", .{ o, @errorName(e) });
    const f = std.fs.cwd().openFile(o, .{}) catch |e| die("cannot open {s}: {s}", .{ o, @errorName(e) });
    f.chmod(0o755) catch |e| die("cannot make {s} executable: {s}", .{ o, @errorName(e) });
    f.close();
    const src_path = std.fmt.allocPrint(alloc, "{s}.src", .{o}) catch die("out of memory", .{});
    std.fs.cwd().writeFile(.{ .sub_path = src_path, .data = src }) catch |e| die("cannot write {s}: {s}", .{ src_path, @errorName(e) });
    std.process.exit(0);
}
