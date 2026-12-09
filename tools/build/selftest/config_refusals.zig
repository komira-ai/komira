//! config_refusals: buckconfig values refused at load, each with its exact
//! message: `komira.coverage` and `komira.mutation` other than true or false
//! (coverage.bzl, mutation.bzl), and `komira.test_timeout_s` that is not a
//! whole number or not over the 60 s margin (test_limit.bzl). Catches any
//! value but true read as false, and the margin's `<=` made `<`.
//!
//! And the command `buck2 test` runs for a time-limited `mojo_test`: under
//! `komira.test_timeout_s=90` its provider dump names `--deadline-s 30` and
//! `--runner-timeout-s 90` (test_limit.bzl). The test itself is never run:
//! that it is killed at its limit is the gate's tests (tools/build/run),
//! and that the gate is handed the limit is this. Catches `deadline_prefix`
//! returning nothing, or the margin not taken off.
//!
//! And the build setting's `-c mopm.runs_on` and `-c mopm.host`
//! (tools/build/mojo/runs_on.bzl), read by the macros of mojo_binary,
//! mojo_test and mojo_shared_lib: a value the table of mopm's
//! spec/build-settings.md refuses fails analysis with its message (a place
//! with no host, an unknown place, a host with no place); under
//! `-c mopm.runs_on=machine -c mopm.host=owned`, `buck2 aquery deps(...)` of a
//! program, a test and a shared library shows the two defines in their
//! commands, and that of two libraries (their `mojo precompile`, a welded
//! test) shows neither. Catches the macros not reading the keys, and the
//! setting reaching a library's precompile or its welded tests.
const std = @import("std");
const lib = @import("lib/lib.zig");

const ROWS = [_]lib.Row{
    .{
        .name = "coverage_switch_yes",
        .target = "tests//functional/coverage:covlib",
        .text = "[komira] coverage = \"yes\": it must be `true` or `false` (default false); it turns on the coverage build of every mojo_library (tools/build/mojo/README.md, Coverage builds)",
        .cfg = &.{ "komira.coverage=yes" },
    },
    .{
        .name = "test_deadline_bad_abc",
        .target = "tests//negative/test_deadline:test_slow",
        .text = "[komira] test_timeout_s = \"abc\" is not a whole number of seconds",
        .cfg = &.{ "komira.test_timeout_s=abc" },
    },
    .{
        .name = "test_deadline_bad_60",
        .target = "tests//negative/test_deadline:test_slow",
        .text = "[komira] test_timeout_s = 60 must be over 60 s: a mojo_test is stopped 60 s before it",
        .cfg = &.{ "komira.test_timeout_s=60" },
    },
    .{
        .name = "runs_on_cfg_host_alone",
        .target = "tests//functional/runs_on:test_none",
        .text = "tests//functional/runs_on:test_none: -c mopm.host=owned: host is only for runs_on = \"machine\"; this build names no place (pass -c mopm.runs_on=machine)",
        .cfg = &.{"mopm.host=owned"},
    },
    .{
        .name = "runs_on_cfg_machine_no_host",
        .target = "tests//functional/runs_on:bin_none",
        .text = "tests//functional/runs_on:bin_none: -c mopm.runs_on=machine: runs_on = \"machine\" needs -c mopm.host=shared or -c mopm.host=owned",
        .cfg = &.{"mopm.runs_on=machine"},
    },
    .{
        .name = "runs_on_cfg_unknown_place",
        .target = "tests//functional/runs_on:so_none",
        .text = "tests//functional/runs_on:so_none: -c mopm.runs_on=lambda: \"lambda\" is not a place mopm knows; use \"aws-lambda\", \"cloud-run\" or \"machine\"",
        .cfg = &.{"mopm.runs_on=lambda"},
    },
    .{
        .name = "mutation_switch_yes",
        .target = "tests//functional/coverage:covlib",
        .text = "[komira] mutation = \"yes\": it must be `true` or `false` (default false)",
        .cfg = &.{ "komira.mutation=yes" },
    },
};

const LIMITED = "tests//negative/test_deadline:test_slow";
const WANT = "\"--deadline-s\", \"30\", \"--runner-timeout-s\", \"90\"";

/// `text` with every run of white space (the dump wraps its lines) one space.
fn squeezed(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    var it = std.mem.tokenizeAny(u8, text, " \t\r\n");
    while (it.next()) |w| {
        if (out.items.len > 0) try out.append(a, ' ');
        try out.appendSlice(a, w);
    }
    return out.items;
}

/// The build setting given by `-c`, and the targets whose commands must show
/// it (`carries`) or must name neither define.
const SETTING_CFG = [_][]const u8{ "mopm.runs_on=machine", "mopm.host=owned" };

const Reach = struct { target: []const u8, carries: bool };

const REACH = [_]Reach{
    .{ .target = "tests//functional/runs_on:bin_none", .carries = true },
    .{ .target = "tests//functional/runs_on:entry_lib", .carries = false },
    .{ .target = "tests//functional/runs_on:plain_lib", .carries = false },
    .{ .target = "tests//functional/runs_on:so_none", .carries = true },
    .{ .target = "tests//functional/runs_on:test_none", .carries = true },
};

fn settingReach(c: *lib.Ctx) !void {
    for (REACH) |r| {
        const query = try std.fmt.allocPrint(c.a, "deps({s})", .{r.target});
        const res = try c.run(&.{ "aquery", query, "--output-attribute", "cmd", "--json" }, .{ .cfg = &SETTING_CFG });
        if (!res.ok()) {
            c.fail("runs_on_reach: buck2 aquery {s} failed (see {s}); its last lines:\n{s}", .{ r.target, res.log, lib.text.tail(res.stderr, 12) });
            continue;
        }
        const both = lib.text.contains(res.stdout, "MOPM_RUNS_ON=machine") and lib.text.contains(res.stdout, "MOPM_HOST=owned");
        const any = lib.text.contains(res.stdout, "MOPM_");
        if (r.carries and !both) {
            c.fail("runs_on_reach: under -c mopm.runs_on=machine -c mopm.host=owned the commands of {s} lack MOPM_RUNS_ON=machine or MOPM_HOST=owned (see {s})", .{ r.target, res.log });
        } else if (!r.carries and !lib.text.contains(res.stdout, "precompile")) {
            c.fail("runs_on_reach: buck2 aquery {s} shows no mojo precompile command, so it checks nothing (see {s})", .{ query, res.log });
        } else if (!r.carries and any) {
            c.fail("runs_on_reach: under -c mopm.runs_on=machine -c mopm.host=owned a command of {s} names MOPM_ (see {s})", .{ r.target, res.log });
        } else if (r.carries) {
            c.pass("runs_on_reach: under -c mopm.runs_on=machine -c mopm.host=owned the commands of {s} carry both defines", .{r.target});
        } else {
            c.pass("runs_on_reach: under -c mopm.runs_on=machine -c mopm.host=owned no command of {s} names MOPM_", .{r.target});
        }
    }
}

fn body(c: *lib.Ctx) !void {
    try c.refusals(&ROWS);
    try settingReach(c);
    const r = try c.run(&.{ "audit", "providers", LIMITED }, .{ .cfg = &.{"komira.test_timeout_s=90"} });
    if (!r.ok()) {
        c.fail("test_deadline_command: buck2 audit providers {s} failed (see {s})", .{ LIMITED, r.log });
        return;
    }
    if (std.mem.indexOf(u8, try squeezed(c.a, r.stdout), WANT) == null) {
        c.fail("test_deadline_command: the test command of {s} under komira.test_timeout_s=90 lacks {s} (see {s})", .{ LIMITED, WANT, r.log });
    } else {
        c.pass("test_deadline_command: {s} is run by `buck2 test` with {s}", .{ LIMITED, WANT });
    }
}

pub fn main() u8 {
    return lib.main(body);
}
