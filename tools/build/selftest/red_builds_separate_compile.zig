//! red_builds_separate_compile: the negative cases of `separate_compile_probe`
//! (tests//functional/separate_compile/defs.bzl,
//! tests//negative/separate_compile). Each red row's target must fail in its
//! action on the farm with the text it names (lib/reds.zig):
//!
//!   - a program in `links` that does not link. Catches a probe that builds
//!     green without linking its second programs against the object, so a
//!     route that stops linking goes unnoticed;
//!   - a program in `link_refusals` that links. Catches a probe that passes a
//!     link the pinned Mojo accepts, so a Mojo release that can link a
//!     package's compiled code leaves the README's "Not yet" line standing.
//!
//! Each refusal row's target must fail analysis with the rule's message
//! (lib/refusals.zig): a dep that is not a Mojo library, an empty message.
//!
//! What works: tests//functional/separate_compile:probe. The refusal tool's
//! other verdicts (a crash, a failure of the wrapper) are its unit tests'
//! (tools/build/mojo:mojo_compile_refusals_unit).
const std = @import("std");
const lib = @import("lib/lib.zig");

const N = "tests//negative/separate_compile:";
const NOT_PRINTED = "separate_compile negative: a message no link prints";

const REDS = [_]lib.Row{
    .{
        .name = "link_that_fails_fails",
        .target = N ++ "link_fails",
        .text = "ld.lld: error: undefined symbol: neg_missing",
    },
    .{
        .name = "refusal_that_links_fails",
        .target = N ++ "refusal_links",
        .text = "mojo_compile_refusals: " ++ N ++ "refusal_links: calls_once.mojo compiled, but it must be refused with `" ++ NOT_PRINTED ++ "`",
    },
};

const REFUSALS = [_]lib.Row{
    .{
        .name = "dep_not_mojo_refused",
        .target = N ++ "dep_not_mojo",
        .text = "separate_compile_probe " ++ N ++ "dep_not_mojo: dep " ++ N ++ "not_mojo_files is not a Mojo library (it provides no MojoInfo)",
    },
    .{
        .name = "empty_message_refused",
        .target = N ++ "empty_message",
        .text = "separate_compile_probe " ++ N ++ "empty_message: calls_once.mojo has an empty message; every failure holds the empty text",
    },
};

fn body(c: *lib.Ctx) !void {
    try c.refusals(&REFUSALS);
    try c.reds(&REDS);
}

pub fn main() u8 {
    return lib.main(body);
}
