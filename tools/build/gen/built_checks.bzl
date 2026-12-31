"""built_from_generator: the check of every library of BUILT (built.bzl), one test each.

    built_from_generator(name = "built_from_generator", zig = ..., busybox = ...)

declares, for each library `<x>` of BUILT, `<x>_built_from_generator` (output_test.zig: the
library is compiled from its generator's output, with a layout probe exactly when it is a cloud
client, that output pins the bytes of the inputs the build has now, and it is the same for each
Linux release platform it is built for) and `<x>_per_platform`, the
output for each of those platforms (platforms.bzl); and `name`, which builds all of them. A
library with a new line in BUILT is checked with no other edit.
"""

load("@komira//tools/build/lint:defs.bzl", "target_suite")
load("@komira//tools/build/mojo:toolchain.bzl", "zig_test")
load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")
load(":built.bzl", "BUILT")
load(":platforms.bzl", "generated_per_platform")

def built_from_generator(name, zig, busybox, visibility):
    tests = []
    for label in BUILT:
        lib = label.rsplit(":", 1)[-1]
        generated_per_platform(
            name = lib + "_per_platform",
            gen = label + "_gen",
            # An AWS client is generated for both Linux platforms, a library of `.proto` files
            # for linux-x86_64 only (platforms.bzl). output_test.zig requires both of an AWS
            # client, whatever its package is called.
            linux_arm64 = label.startswith("komira//src/aws_"),
        )
        # A cloud client's generator writes a layout probe beside its modules (its first test);
        # a library of `.proto` messages and the row types of a database table have none.
        client = {"client": "client_marker.txt"} if label.startswith("komira//src/aws_") or label.startswith("komira//src/gcp_") else {}
        zig_test(
            name = lib + "_built_from_generator",
            busybox = busybox,
            data = {
                "compiled": label + "[src]",
                "gen": label + "[gen]",
                "inputs": label + "_gen[inputs]",
                "platforms": ":{}_per_platform".format(lib),
            } | client,
            exec_compatible_with = LINUX_X86_64,
            src = "output_test.zig",
            zig = zig,
        )
        tests.append(":{}_built_from_generator".format(lib))
    target_suite(name = name, targets = tests, visibility = visibility)
