//! red_builds_proto: mojo_proto_library builds that must fail in an action on
//! the farm (lib/reds.zig), each with the text its failure prints.
//!
//!   - svc_full_proto (tests//negative/proto/messages_only): a `.proto` that
//!     declares a service, generated without `messages_only` and with only
//!     the message runtime in `deps`. Its client imports the transport, so
//!     the package fails to compile on `grpc`. It is the control of
//!     tests//functional/proto/messages_only:svc_messages_proto, the same file
//!     and `deps` with `messages_only = True`, which builds: catches
//!     `messages_only` not reaching the plugin (the functional package would
//!     then fail the same way) and this target building for another reason
//!     than the option, such as a file with no service.
const std = @import("std");
const lib = @import("lib/lib.zig");

const REDS = [_]lib.Row{
    .{
        .name = "proto_without_messages_only_needs_transport",
        .target = "tests//negative/proto/messages_only:svc_full_proto",
        .text = "unable to locate module 'grpc'",
    },
};

fn body(c: *lib.Ctx) !void {
    try c.reds(&REDS);
}

pub fn main() u8 {
    return lib.main(body);
}
