//! The Mojo program docblocks runs a README's ```mojo blocks with (`docblocks run --mojo PROGRAM`), as komira's README gate builds
//! and runs an example: the plan of one call. Pure: no I/O.
//!
//! docblocks starts the program as `PROGRAM run -I . FILE` (run a block) or `PROGRAM build -I . -o OUT FILE` (check one), in the
//! block's directory, FILE the block's program (absolute) in which line n is README line n. Mojo's `-I .` reaches only that
//! directory, and a README's example imports its own package and the packages that one depends on. So the program is this tool
//! started by that name, and it does what the README gate does with the example (tools/build/mojo/readme.bzl, `readme_gate`):
//!
//! - `build`: `mojo build` of FILE through `mojo_compile` (tools/build/mojo/tools/mojo_compile.zig), with the gate's optimization
//!   level, target cpu, every package of the closure on the include path (`-I`) and the link arguments of its C closure, then
//!   docblocks' own arguments as given;
//! - `run`: the same build, its output `docblocks-run.out` in the block's directory, then that program run in place of this one
//!   (exec), with the gate's environment: the Mojo runtime's library directory and each `--lib-dir` on LD_LIBRARY_PATH, then each
//!   `--env NAME=VALUE`. What the build prints goes to stderr, so the program's stdout is its own.
//!
//! The file beside the program, `PROGRAM.args`, says how (`args` below). The build writes it (readme.bzl, the
//! `[tests][readme][docblocks]` sub-target) one argument per line, each path under the action directory token, which `docs_readmes
//! page` replaces by the action's directory before docblocks starts (cli.zig): the block's directory is not the action's.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The prefix of every path the build writes into the arguments file (tools/build/mojo/test_runtime.bzl, ACTION_DIR_TOKEN).
pub const TOKEN = "@KOMIRA_ACTION_DIR@";

/// What `run` builds, in the block's directory.
pub const RUN_OUT = "docblocks-run.out";

/// The sections of the arguments file, each a line of its own, in this order.
pub const COMPILE = "@compile";
pub const RUNTIME_LIB = "@runtime-lib";
pub const RUN = "@run";

/// The arguments file, read.
pub const Args = struct {
    /// `mojo_compile <its flags> -- build <the gate's flags and includes>`: what a build of an example starts with.
    compile: []const []const u8,
    /// The Mojo runtime's library directory.
    runtime_lib: []const u8,
    /// The gate's `--env NAME=VALUE` and `--lib-dir DIR` arguments, in order.
    run: []const []const u8,
};

/// `text` with every TOKEN replaced by `dir`.
pub fn substitute(alloc: Allocator, text: []const u8, dir: []const u8) Allocator.Error![]const u8 {
    return std.mem.replaceOwned(u8, alloc, text, TOKEN, dir);
}

/// The arguments file `text`, or why it is not one: `@compile`, its arguments (at least one), `@runtime-lib`, exactly one
/// directory, `@run`, its arguments; one per line, the last line ending in a line feed or not.
pub fn args(alloc: Allocator, text: []const u8) Allocator.Error!union(enum) { args: Args, refused: []const u8 } {
    var lines = std.ArrayList([]const u8).empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| try lines.append(alloc, l);
    if (lines.items.len > 0 and lines.items[lines.items.len - 1].len == 0) _ = lines.pop();
    const all = lines.items;
    const at = struct {
        fn at(xs: []const []const u8, word: []const u8) ?usize {
            for (xs, 0..) |x, i| {
                if (std.mem.eql(u8, x, word)) return i;
            }
            return null;
        }
    }.at;
    const c = at(all, COMPILE) orelse return .{ .refused = "no `@compile` line" };
    const l = at(all, RUNTIME_LIB) orelse return .{ .refused = "no `@runtime-lib` line" };
    const r = at(all, RUN) orelse return .{ .refused = "no `@run` line" };
    if (c != 0 or !(c < l and l < r)) return .{ .refused = "the sections are not `@compile`, `@runtime-lib`, `@run`, in that order, from the first line" };
    if (l - c == 1) return .{ .refused = "`@compile` holds no argument" };
    if (r - l != 2) return .{ .refused = "`@runtime-lib` holds other than one directory" };
    return .{ .args = .{ .compile = all[c + 1 .. l], .runtime_lib = all[l + 1], .run = all[r + 1 ..] } };
}

/// One call of the program, planned.
pub const Plan = struct {
    /// The build: `mojo_compile ...`.
    compile: []const []const u8,
    /// The program to run after the build passed (`run`), or null (`build`: the build is the check).
    exec: ?[]const u8,
    /// NAME=VALUE pairs the program runs with on top of the environment it was given, a later one of a name winning.
    env: []const []const u8,
};

/// The plan of `argv` (argv[0] the program as docblocks started it) in the block's directory `dir`, or why the call is not
/// one docblocks makes.
pub fn plan(alloc: Allocator, a: Args, argv: []const []const u8, dir: []const u8) Allocator.Error!union(enum) { plan: Plan, refused: []const u8 } {
    if (argv.len < 3) return .{ .refused = "expected `run` or `build` and docblocks' arguments" };
    const verb = argv[1];
    const tail = argv[2..];
    var compile = std.ArrayList([]const u8).empty;
    try compile.appendSlice(alloc, a.compile);
    try compile.appendSlice(alloc, tail);
    if (std.mem.eql(u8, verb, "build")) return .{ .plan = .{ .compile = try compile.toOwnedSlice(alloc), .exec = null, .env = &.{} } };
    if (!std.mem.eql(u8, verb, "run")) return .{ .refused = try std.fmt.allocPrint(alloc, "`{s}` is not `run` or `build`", .{verb}) };
    const out = try std.fs.path.join(alloc, &.{ dir, RUN_OUT });
    try compile.appendSlice(alloc, &.{ "-o", out });
    var libs = std.ArrayList(u8).empty;
    try libs.appendSlice(alloc, "LD_LIBRARY_PATH=");
    try libs.appendSlice(alloc, a.runtime_lib);
    var env = std.ArrayList([]const u8).empty;
    var named = std.ArrayList([]const u8).empty;
    var i: usize = 0;
    while (i < a.run.len) : (i += 2) {
        if (i + 1 >= a.run.len) return .{ .refused = try std.fmt.allocPrint(alloc, "`{s}` of `@run` has no value", .{a.run[i]}) };
        const flag = a.run[i];
        const value = a.run[i + 1];
        if (std.mem.eql(u8, flag, "--lib-dir")) {
            try libs.append(alloc, ':');
            try libs.appendSlice(alloc, value);
        } else if (std.mem.eql(u8, flag, "--env")) {
            if (std.mem.indexOfScalar(u8, value, '=') == null) return .{ .refused = try std.fmt.allocPrint(alloc, "`--env {s}` is not NAME=VALUE", .{value}) };
            try named.append(alloc, value);
        } else return .{ .refused = try std.fmt.allocPrint(alloc, "`{s}` of `@run` is not `--env` or `--lib-dir`", .{flag}) };
    }
    try env.append(alloc, try libs.toOwnedSlice(alloc));
    try env.append(alloc, try std.fmt.allocPrint(alloc, "TMPDIR={s}", .{dir}));
    try env.appendSlice(alloc, named.items);
    return .{ .plan = .{ .compile = try compile.toOwnedSlice(alloc), .exec = out, .env = try env.toOwnedSlice(alloc) } };
}
