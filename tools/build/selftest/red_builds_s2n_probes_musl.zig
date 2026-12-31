//! red_builds_s2n_probes_musl: the s2n-tls feature probes that must fail to
//! compile for the closure of a static program (musl, configured by
//! tools/build/mojo/static.bzl), each in an action on the farm
//! (lib/reds.zig), with the compiler's text.
//!
//! The probes that pass for musl are third_party/s2n-tls/features_musl.bzl,
//! built by tests//functional/s2n_probes:musl; each row here is a probe that
//! list leaves out (tests//negative/s2n_probes:musl_<name>):
//!   - S2N_EXECINFO_AVAILABLE: musl has no <execinfo.h>. Catches the probe
//!     compiled against glibc's headers (the static configuration not reaching
//!     the C toolchain), under which it passes;
//!   - S2N_MINHERIT_SUPPORTED: Linux has no minherit, musl or glibc. Catches
//!     the musl probes built in a configuration where every probe compiles.
const std = @import("std");
const lib = @import("lib/lib.zig");

const N = "tests//negative/s2n_probes:";

const REDS = [_]lib.Row{
    .{
        .name = "s2n_probe_musl_execinfo_fails",
        .target = N ++ "musl_S2N_EXECINFO_AVAILABLE",
        .text = "'execinfo.h' file not found",
    },
    .{
        .name = "s2n_probe_musl_minherit_fails",
        .target = N ++ "musl_S2N_MINHERIT_SUPPORTED",
        .text = "call to undeclared function 'minherit'",
    },
};

fn body(c: *lib.Ctx) !void {
    try c.reds(&REDS);
}

pub fn main() u8 {
    return lib.main(body);
}
