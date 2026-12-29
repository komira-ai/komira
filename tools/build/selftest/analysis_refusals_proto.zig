//! analysis_refusals_proto: mojo_proto_library's analysis refusals
//! (tools/build/mojo/proto.bzl), each with its exact message:
//!
//!   - a `bundle_only` entry outside the proto_deps closure. Catches the
//!     membership check deleted;
//!   - two `.proto` files with one basename and no `module_names`
//!     (tests//negative/proto/module_names). Catches the flat-package check
//!     dropped, which `module_names` exists to answer;
//!   - a `module_names` entry for a file the target does not generate, a
//!     module with a `.`, and the module `_parts` (the directory of a split
//!     module's parts), each in mojo_gcp_client's wording. Catches
//!     mojo_proto_library not calling the check it shares with
//!     mojo_gcp_client, or the shared check's wording drifting from the rows
//!     of analysis_refusals_gcp_client;
//!   - a source outside `strip_import_prefix`, and one under a directory whose
//!     name only starts with the prefix (tests//negative/proto/strip_import_prefix),
//!     each naming the file and the prefix. Catches a source outside the
//!     prefix staged at its whole path, and the prefix compared as a string
//!     rather than as a directory.
//!
//! No target of the rows commits generated sources, so each is one target, built
//! from its generator's output (tools/build/gen/README.md), and is refused under
//! its own name.
//!
//! What works is tests//functional/proto, its subpackages included, which the
//! pull request check builds.
const std = @import("std");
const lib = @import("lib/lib.zig");

const MN = "tests//negative/proto/module_names:";
const SP = "tests//negative/proto/strip_import_prefix:";

const ROWS = [_]lib.Row{
    .{
        .name = "proto_bad_selection",
        .target = "tests//negative/proto:roster_bad_selection",
        .text = "`bundle_only` names `example/v1/persons.proto`, which is not a .proto of the proto_deps closure: example/v1/person.proto, komira/db/options.proto",
        .also = &.{ "tests//negative/proto:roster_bad_selection (" },
    },
    .{
        .name = "proto_module_names_needed",
        .target = MN ++ "maintenance_unrenamed",
        .text = "two .proto files generate `maintenance.mojo`; the generated package is flat",
        .also = &.{ MN ++ "maintenance_unrenamed (" },
    },
    .{
        .name = "proto_module_names_stray",
        .target = MN ++ "maintenance_stray",
        .text = "`module_names` names `operator/v2/maintenance.proto`, which this target does not generate",
        .also = &.{ MN ++ "maintenance_stray (" },
    },
    .{
        .name = "proto_module_names_not_a_module",
        .target = MN ++ "maintenance_not_a_module",
        .text = "`module_names` gives `agent/v1/maintenance.proto` the module `agent.maintenance`, which is not a Mojo module name the generated package can hold",
        .also = &.{ MN ++ "maintenance_not_a_module (" },
    },
    .{
        .name = "proto_module_names_parts",
        .target = MN ++ "maintenance_parts",
        .text = "`module_names` gives `agent/v1/maintenance.proto` the module `_parts`, which is not a Mojo module name the generated package can hold",
        .also = &.{ MN ++ "maintenance_parts (" },
    },
    .{
        .name = "proto_strip_import_prefix_outside",
        .target = SP ++ "outside_prefix",
        .text = "`other/stray.proto` does not lie under `strip_import_prefix` `proto`; every `.proto` of `srcs` must",
        .also = &.{ SP ++ "outside_prefix (" },
    },
    .{
        .name = "proto_strip_import_prefix_is_a_directory",
        .target = SP ++ "prefix_not_a_directory",
        .text = "`protos/near.proto` does not lie under `strip_import_prefix` `proto`; every `.proto` of `srcs` must",
        .also = &.{ SP ++ "prefix_not_a_directory (" },
    },
};

fn body(c: *lib.Ctx) !void {
    try c.refusals(&ROWS);
}

pub fn main() u8 {
    return lib.main(body);
}
