//! analysis_refusals_static: what `mojo_binary(static = True)` refuses
//! (tools/build/mojo/static.bzl, tests//negative/static), each with its exact
//! message.
//!
//! At analysis (lib/refusals.zig):
//!   - a closure that declares `dlopen`: catches the closure's `opens` not
//!     read, so a static program is linked that fails at run time when it
//!     opens the library (musl's static dlopen returns null);
//!   - `static` given by a `select` that chooses True: catches a closure not
//!     configured for musl (mojo_binary reads `static` at load), whose C
//!     archives, built for glibc, would be linked into a musl program;
//!   - a target configured for macOS: catches a static program attempted
//!     with the macOS toolchain, which links no ELF file.
//!
//! In the build, on the farm (lib/reds.zig):
//!   - a program that uses the standard library's tasks fails at the
//!     entry-point check, before the link, naming
//!     KGEN_CompilerRT_AsyncRT_Execute and the file of Modular's source that
//!     defines it: catches a check that passes a program importing an entry
//!     point the static runtime lacks, or a link that runs while it fails.
//!
//! What works is //tools/build/examples/static, whose programs build, pass
//! `static_elf` and run, two of them with C and C++ libraries built for musl.
const std = @import("std");
const lib = @import("lib/lib.zig");

const N = "tests//negative/static:";

const REFUSALS = [_]lib.Row{
    .{
        .name = "static_dlopen_refused",
        .target = N ++ "dlopen",
        .text = N ++ "dlopen: static = True: its closure opens shared libraries at run time (`dlopen`): libz.so.1 (declared by static_opens_libz); a static program cannot load a shared library",
    },
    .{
        .name = "static_macos_refused",
        .target = N ++ "macos",
        .text = N ++ "macos: static = True: a static program is a Linux ELF file, and this target is configured for darwin",
    },
    .{
        .name = "static_select_refused",
        .target = N ++ "static_select",
        .text = N ++ "static_select: static = True comes from a `select`, so mojo_binary could not configure its closure for musl at load; write `static = True` in the BUCK file",
    },
};

const REDS = [_]lib.Row{
    .{
        .name = "static_tasks_refused_before_link",
        .target = N ++ "tasks",
        .text = "static: " ++ N ++ "tasks imports KGEN_CompilerRT_AsyncRT_Execute from the Mojo runtime; the static runtime (third_party/mojo_compiler_rt) does not define it (Mojo/lib/CompilerRT/AsyncRT.cpp at mojo/v1.1.0)",
    },
};

fn body(c: *lib.Ctx) !void {
    try c.refusals(&REFUSALS);
    try c.reds(&REDS);
}

pub fn main() u8 {
    return lib.main(body);
}
