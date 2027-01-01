//! graph_check_refusals_libkomira: the graph checks over the loaders of
//! libkomira and what it is built from (graph/libkomira_loads.zig), over the
//! fixture graph tests//negative/libkomira_loads. Each row runs `buck2 bxl
//! //tools/build/selftest/graph/checks.bxl:check -- --check <target>`: a
//! refused row passes when the command fails, its output holds each text of
//! the row exactly and none of `absent`; an accepted row passes when it
//! succeeds.
//!
//!   - engine_free: a target whose runs are given the library and that links
//!     the engine is refused, however the directory reaches it (its own
//!     `lib_dirs`, a dep's, a test_dep's) and however the engine does (`deps`,
//!     `test_deps`, the data of a test), a mojo_test too. Of two tests, only
//!     the one that imports the engine is named, and a loader that links none
//!     is not.
//!   - engine_free_allowed: the same finding, named by the allowlist, passes.
//!   - engine_free_dependent: a target that depends on a loader whose own test
//!     links the engine passes, and counts as a loader (it is the only one).
//!   - engine_free_stale: an allowlist row that names no finding is refused.
//!   - engine_free_no_loader: a check that finds no loader is refused.
//!   - no_cycle: a library the stand-in is built from, reached through
//!     `test_deps`, that loads it in the macOS branch of a `select` only.
//!   - no_cycle_ok: a stand-in that others load and nothing below it does.
//!   - forbidden_direct, forbidden_transitive: a library whose `deps`, or the
//!     `deps` of a package below it, hold the forbidden package is refused,
//!     naming the way to it.
//!   - forbidden_test_deps: a library whose only way to the forbidden package
//!     is the `test_deps` of a package below it passes.
//!   - forbidden_none: a check that forbids nothing is refused.
const std = @import("std");
const lib = @import("lib/lib.zig");

const CHECK = "//tools/build/selftest/graph/checks.bxl:check";
const P = "tests//negative/libkomira_loads:";
const LIGHT = "tools/build/tests/negative/libkomira_loads/tests/test_light.mojo";
const ORACLE = "tools/build/tests/negative/libkomira_loads/tests/test_oracle.mojo";

const Case = struct {
    name: []const u8,
    /// Empty: the check must pass.
    texts: []const []const u8 = &.{},
    absent: []const []const u8 = &.{},
};

const CASES = [_]Case{
    .{
        .name = "engine_free",
        .texts = &.{
            "libkomira_engine_free: " ++ P ++ "carried " ++ ORACLE ++ ": imports `fix_engine` from `test_deps`, which links the engine: " ++ P ++ "carried -> " ++ P ++ "engine",
            "libkomira_engine_free: " ++ P ++ "carried_by_test_deps " ++ ORACLE ++ ": imports `fix_engine` from `test_deps`, which links the engine: " ++ P ++ "carried_by_test_deps -> " ++ P ++ "engine",
            "libkomira_engine_free: " ++ P ++ "loads_data: an input that is no package of `deps` or `test_deps` links the engine: " ++ P ++ "loads_data -> " ++ P ++ "engine_tool -> " ++ P ++ "engine",
            "libkomira_engine_free: " ++ P ++ "loads_deps " ++ LIGHT ++ ": is compiled against `deps` that link the engine: " ++ P ++ "loads_deps -> " ++ P ++ "mid -> " ++ P ++ "engine",
            "libkomira_engine_free: " ++ P ++ "loads_program " ++ ORACLE ++ ": is compiled against `deps` that link the engine: " ++ P ++ "loads_program -> " ++ P ++ "engine",
            "libkomira_engine_free: " ++ P ++ "loads_test_deps " ++ ORACLE ++ ": imports `fix_engine` from `test_deps`, which links the engine: " ++ P ++ "loads_test_deps -> " ++ P ++ "mid -> " ++ P ++ "engine",
        },
        .absent = &.{
            P ++ "loads_test_deps " ++ LIGHT,
            "libkomira_engine_free: " ++ P ++ "loads ",
            "libkomira_engine_free: " ++ P ++ "loads:",
        },
    },
    .{ .name = "engine_free_allowed" },
    .{ .name = "engine_free_dependent" },
    .{ .name = "engine_free_stale", .texts = &.{"libkomira_engine_free: the allowlist row `" ++ P ++ "loads " ++ LIGHT ++ "` names nothing the check finds: delete it"} },
    .{ .name = "engine_free_no_loader", .texts = &.{"libkomira_engine_free: no target loads " ++ P ++ "door, so it checked nothing"} },
    .{ .name = "no_cycle", .texts = &.{"libkomira_no_cycle: " ++ P ++ "cycle_helper depends on " ++ P ++ "cycle_door, which is built from it: " ++ P ++ "cycle_door -> " ++ P ++ "cycle_engine -> " ++ P ++ "cycle_helper -> " ++ P ++ "cycle_door"} },
    .{ .name = "no_cycle_ok" },
    .{ .name = "forbidden_direct", .texts = &.{"libkomira_forbidden_dep: " ++ P ++ "forbidden_direct_door depends on " ++ P ++ "sql, which it may not: " ++ P ++ "forbidden_direct_door -> " ++ P ++ "sql"} },
    .{ .name = "forbidden_transitive", .texts = &.{"libkomira_forbidden_dep: " ++ P ++ "forbidden_transitive_door depends on " ++ P ++ "sql, which it may not: " ++ P ++ "forbidden_transitive_door -> " ++ P ++ "sql_user -> " ++ P ++ "sql"} },
    .{ .name = "forbidden_test_deps" },
    .{ .name = "forbidden_none", .texts = &.{"libkomira_forbidden_dep: it names no forbidden label, so it checked nothing"} },
};

fn holds(res: lib.runner.Result, want: []const u8) bool {
    return lib.text.contains(res.stderr, want) or lib.text.contains(res.stdout, want);
}

fn runCase(c: *lib.Ctx, k: Case) !void {
    const target = try std.fmt.allocPrint(c.a, "{s}{s}", .{ P, k.name });
    const res = try c.run(&.{ "bxl", CHECK, "--", "--check", target }, .{});
    if (k.texts.len == 0) {
        if (res.ok()) {
            c.pass("{s} passes", .{target});
        } else {
            c.fail("{s} must pass (see {s}); its last lines:\n{s}", .{ target, res.log, lib.text.tail(res.stderr, 12) });
        }
        return;
    }
    if (res.ok()) {
        c.fail("{s}: the check passed, but it must refuse `{s}` (see {s})", .{ target, k.texts[0], res.log });
        return;
    }
    for (k.texts) |want| if (!holds(res, want)) {
        c.fail("{s} failed without `{s}` (see {s}); its last lines:\n{s}", .{ target, want, res.log, lib.text.tail(res.stderr, 12) });
        return;
    };
    for (k.absent) |a| if (holds(res, a)) {
        c.fail("{s} must not name `{s}` (see {s})", .{ target, a, res.log });
        return;
    };
    c.pass("{s} is refused with its {d} text(s)", .{ target, k.texts.len });
}

fn body(c: *lib.Ctx) !void {
    for (CASES) |k| try runCase(c, k);
}

pub fn main() u8 {
    return lib.main(body);
}
