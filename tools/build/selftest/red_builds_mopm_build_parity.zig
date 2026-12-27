//! red_builds_mopm_build_parity: the negative cases of `mopm_build_parity`
//! (tools/build/mojo/mopm_build_parity.bzl, tests//negative/mopm_build_parity).
//! Each red row's target must fail in its action on the farm with the line
//! that says why (lib/reds.zig):
//!
//!   - mopm builds the program for another place than its mojo_binary, so the
//!     two builds print different lines. Catches a check that does not
//!     compare the program mopm built with the mojo_binary's output;
//!   - a manifest with no [build]: mopm writes no define, and the program's
//!     `comptime assert` refuses the compile. Catches a build that puts the
//!     setting on the compile by another way than mopm reading [build], and
//!     a tool that passes a failed mopm build.
//!
//! What works: //tests/app_entry:mopm_aws_lambda, :mopm_cloud_run,
//! :mopm_machine_owned and :mopm_machine_shared, each of whose programs prints
//! what its mojo_binary printed. The tool's other outcomes (mopm that cannot
//! start or is killed, no program or two, its own failures) are its unit
//! tests' (tools/build/mojo:mopm_build_unit).
const std = @import("std");
const lib = @import("lib/lib.zig");

const N = "tests//negative/mopm_build_parity:";

const REDS = [_]lib.Row{
    .{
        .name = "program_for_another_place_fails",
        .target = N ++ "other_place",
        .text = "run_check: stdout of ",
        .also = &.{
            "--- expected",
            "runs-on=cloud-run",
            "--- actual",
            "runs-on=aws-lambda",
        },
    },
    .{
        .name = "manifest_without_build_fails",
        .target = N ++ "no_setting",
        .text = "mopm_build: " ++ N ++ "no_setting: mopm build exited 1 in the package ",
        .also = &.{"place.mojo needs the build setting"},
    },
};

fn body(c: *lib.Ctx) !void {
    try c.reds(&REDS);
}

pub fn main() u8 {
    return lib.main(body);
}
