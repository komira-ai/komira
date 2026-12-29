//! red_builds_mojo_compile_refusals: the negative cases of
//! `mojo_compile_refusals` (tools/build/mojo/compile_refusals.bzl,
//! tests//negative/mojo_compile_refusals). Each red row's target must fail in
//! its fixture's action on the farm with the tool's line naming the target and
//! the fixture (lib/reds.zig):
//!
//!   - a fixture that compiles. Catches a tool or rule that passes a fixture
//!     the compiler accepts, so that a compile check which stops refusing goes
//!     unnoticed;
//!   - a fixture refused with another message than its own. Catches a check
//!     of the exit status alone, which any compile error would satisfy.
//!
//! Each refusal row's target must fail analysis with the rule's message
//! (lib/refusals.zig): a dep that is not a Mojo library, no fixture, an empty
//! message, a fixture that is not a `.mojo` file, a fixture also in `srcs`.
//!
//! What works: //tools/build/mojo/compile_refusals_testdata:probe, each of
//! whose fixtures is refused with its message. The tool's other verdicts (a
//! watchdog stop, a crash, a failure of the wrapper) are its unit tests'
//! (tools/build/mojo:mojo_compile_refusals_unit).
const std = @import("std");
const lib = @import("lib/lib.zig");

const N = "tests//negative/mojo_compile_refusals:";
const NOT_PRINTED = "mojo_compile_refusals negative: a message no compile prints";

const REDS = [_]lib.Row{
    .{
        .name = "fixture_that_compiles_fails",
        .target = N ++ "compiles",
        .text = "mojo_compile_refusals: " ++ N ++ "compiles: compiles.mojo compiled, but it must be refused with `" ++ NOT_PRINTED ++ "`",
    },
    .{
        .name = "refusal_with_another_message_fails",
        .target = N ++ "other_message",
        .text = "but its output does not hold `" ++ NOT_PRINTED ++ "`",
        .also = &.{
            "mojo_compile_refusals: " ++ N ++ "other_message: other_message.mojo is refused (exit ",
            "mojo_compile_refusals negative: the message this fixture is refused with",
        },
    },
};

const REFUSALS = [_]lib.Row{
    .{
        .name = "dep_not_mojo_refused",
        .target = N ++ "dep_not_mojo",
        .text = "mojo_compile_refusals " ++ N ++ "dep_not_mojo: dep " ++ N ++ "not_mojo_files is not a Mojo library (it provides no MojoInfo)",
    },
    .{
        .name = "no_fixtures_refused",
        .target = N ++ "no_fixtures",
        .text = "mojo_compile_refusals " ++ N ++ "no_fixtures: `fixtures` is empty; a target that checks nothing would build green",
    },
    .{
        .name = "empty_message_refused",
        .target = N ++ "empty_message",
        .text = "mojo_compile_refusals " ++ N ++ "empty_message: fixture other_message.mojo has an empty message; every refusal holds the empty text",
    },
    .{
        .name = "not_mojo_refused",
        .target = N ++ "not_mojo",
        .text = "mojo_compile_refusals " ++ N ++ "not_mojo: fixture not_a_fixture.txt is not a .mojo file",
    },
    .{
        .name = "fixture_in_srcs_refused",
        .target = N ++ "fixture_in_srcs",
        .text = "mojo_compile_refusals " ++ N ++ "fixture_in_srcs: compiles.mojo is both a fixture and in `srcs`",
    },
};

fn body(c: *lib.Ctx) !void {
    try c.refusals(&REFUSALS);
    try c.reds(&REDS);
}

pub fn main() u8 {
    return lib.main(body);
}
