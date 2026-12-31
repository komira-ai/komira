//! threads_probe: which of a group of functions a C-ABI library's object,
//! compiled on every thread, defines (threads_probe.bzl,
//! `mojo_compile_threads_probe`).
//!
//!   threads_probe --object <file.o> --expect defined|dropped
//!                 --function <name>... --out <report>
//!
//! A symbol is one of function `F` when its name is `F`, or `F` followed by
//! `(` or `[` (Mojo names a function's symbol by its path and then its
//! signature or parameters). Each function is `defined` (a symbol of it is
//! defined in the object), `referenced` (only referenced, never defined) or `absent`.
//!
//! `--expect defined` is green when every function is defined. `--expect
//! dropped` is green when none is defined and at least one is referenced:
//! the object calls into the group and holds no body for it, the fault the
//! probe stands for. A group that is absent altogether is red under both, so
//! a renamed function cannot keep the probe green.
//!
//! The logic is `judge` (symbols in, a verdict out); `run` reads the object
//! with the object reader of native_so (`native_objects`,
//! tools/build/native/native_elf.zig). Exit codes: 0 green (the report is
//! written), 1 red (printed, nothing written), 2 a usage error or an input
//! that cannot be read or written.

const std = @import("std");
const objects = @import("native_objects");

const Alloc = std.mem.Allocator;

pub const Expect = enum { defined, dropped };
pub const State = enum { defined, referenced, absent };

pub const Verdict = struct {
    green: bool,
    /// One line per function, `<name>\t<state>`, in the order given; then,
    /// when red, what the state means and what to do.
    text: []const u8,
};

/// True when `sym` is a symbol of function `f`.
pub fn isOf(sym: []const u8, f: []const u8) bool {
    if (!std.mem.startsWith(u8, sym, f)) return false;
    if (sym.len == f.len) return true;
    return sym[f.len] == '(' or sym[f.len] == '[';
}

/// The state of `f` among `syms`.
pub fn stateOf(syms: []const objects.Sym, f: []const u8) State {
    var seen = false;
    for (syms) |s| {
        if (!isOf(s.name, f)) continue;
        if (s.defined) return .defined;
        seen = true;
    }
    return if (seen) .referenced else .absent;
}

const raise_hint =
    "Mojo now defines this group when it compiles on every thread: set ABI_LIB_COMPILE_THREADS " ++
    "to 0 in tools/build/mojo/compile.bzl and this probe's `expect` to \"defined\"; the RTLD_NOW " ++
    "gates of the library then hold the new value.";
const keep_hint =
    "Compiled on every thread, the object does not define the whole group: keep " ++
    "ABI_LIB_COMPILE_THREADS (tools/build/mojo/compile.bzl) at 1.";
const stale_hint =
    "The object neither defines nor references any of these functions: the names no longer " ++
    "name the group (renamed or moved?); name the functions the library's object calls.";
const partial_hint =
    "Some of the group is defined and some is not: the fault has changed shape. Keep " ++
    "ABI_LIB_COMPILE_THREADS at 1 and look at the object before changing this probe.";

/// The verdict on `functions` (at least one) in an object whose symbols are
/// `syms`.
pub fn judge(a: Alloc, syms: []const objects.Sym, functions: []const []const u8, expect: Expect) !Verdict {
    var text = std.ArrayList(u8).empty;
    var defined: usize = 0;
    var referenced: usize = 0;
    for (functions) |f| {
        const s = stateOf(syms, f);
        switch (s) {
            .defined => defined += 1,
            .referenced => referenced += 1,
            .absent => {},
        }
        try text.writer(a).print("{s}\t{s}\n", .{ f, @tagName(s) });
    }
    const all = defined == functions.len;
    const stale = defined == 0 and referenced == 0;
    const green = switch (expect) {
        .defined => all,
        .dropped => defined == 0 and referenced > 0,
    };
    if (!green) {
        const hint = if (stale)
            stale_hint
        else if (expect == .dropped and all)
            raise_hint
        else if (expect == .dropped)
            partial_hint
        else
            keep_hint;
        try text.writer(a).print("expected {s}: {s}\n", .{ @tagName(expect), hint });
    }
    return .{ .green = green, .text = text.items };
}

pub const Outcome = struct { code: u8, stderr: []const u8 };

const usage_text = "usage: threads_probe --object <file.o> --expect defined|dropped --function <name>... --out <report>";

fn fail(a: Alloc, code: u8, comptime fmt: []const u8, args: anytype) !Outcome {
    return .{ .code = code, .stderr = try std.fmt.allocPrint(a, fmt ++ "\n", args) };
}

const Args = struct {
    object: ?[]const u8 = null,
    expect: ?Expect = null,
    out: ?[]const u8 = null,
    functions: []const []const u8 = &.{},
};

fn parseArgs(a: Alloc, argv: []const []const u8) !?Args {
    var args = Args{};
    var functions = std.ArrayList([]const u8).empty;
    var i: usize = 0;
    while (i < argv.len) : (i += 2) {
        if (i + 1 >= argv.len) return null;
        const flag = argv[i];
        const value = argv[i + 1];
        if (std.mem.eql(u8, flag, "--object")) {
            args.object = value;
        } else if (std.mem.eql(u8, flag, "--out")) {
            args.out = value;
        } else if (std.mem.eql(u8, flag, "--function")) {
            try functions.append(a, value);
        } else if (std.mem.eql(u8, flag, "--expect")) {
            args.expect = std.meta.stringToEnum(Expect, value) orelse return null;
        } else return null;
    }
    if (args.object == null or args.expect == null or args.out == null or functions.items.len == 0) return null;
    args.functions = functions.items;
    return args;
}

/// Runs the command in `argv` (without the program name).
pub fn run(a: Alloc, argv: []const []const u8) !Outcome {
    const args = (try parseArgs(a, argv)) orelse return fail(a, 2, "{s}", .{usage_text});
    const path = args.object.?;
    const bytes = std.fs.cwd().readFileAlloc(a, path, std.math.maxInt(usize)) catch |e|
        return fail(a, 2, "threads_probe: cannot read {s}: {s}", .{ path, @errorName(e) });
    const syms = objects.readProgram(a, bytes) catch |e| switch (e) {
        error.BadObject => return fail(a, 2, "threads_probe: {s}: {s}", .{ path, objects.why }),
        else => return e,
    };
    const v = try judge(a, syms, args.functions, args.expect.?);
    if (!v.green) return fail(a, 1, "threads_probe: {s}:\n{s}", .{ path, std.mem.trimRight(u8, v.text, "\n") });
    std.fs.cwd().writeFile(.{ .sub_path = args.out.?, .data = v.text }) catch |e|
        return fail(a, 2, "threads_probe: cannot write {s}: {s}", .{ args.out.?, @errorName(e) });
    return .{ .code = 0, .stderr = "" };
}

pub fn main() !void {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena_state.allocator();
    const argv = try std.process.argsAlloc(a);
    const o = try run(a, argv[1..]);
    std.fs.File.stderr().writeAll(o.stderr) catch {};
    std.process.exit(o.code);
}
