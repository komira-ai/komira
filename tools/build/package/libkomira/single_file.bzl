"""`libkomira_single_file_test`: a native directory held to one shared library.

    libkomira_single_file_test(
        name = "libkomira_single_file_test",
        dir = "//src/so:libkomira[mojo_host_dist]",
        lib = "libkomira.so",
        expect = [],                  # the refusals a red fixture must give
        max_bytes = 37000000,         # the size ceiling of `lib`, in bytes
    )

One action runs `single_file` (tools/build/native/single_file.zig) on the
directory: green when `lib` is the only file in it and its NEEDED entries are
glibc's (`libc.so.6`, `libm.so.6`, `libdl.so.2`, `libpthread.so.0`,
`ld-linux-*`) or the Mojo runtime's (the platform row's `runtime_libs` less
the C++ runtime, `HOST_CXX_RUNTIME`: the libraries a Mojo host has loaded
already, which `[mojo_host_dist]` leaves out). Every other file, and every
other NEEDED entry, is a refusal line, and so is a `lib` of more than
`max_bytes` bytes (`<lib>: <N> bytes, over the limit of <M>`, last). A fixture
that holds a library over a limit it has no size for gives
`max_bytes_below_size = 1` instead: the limit is then the file's own size less
one byte, so it is over by exactly one and no measured number is committed;
`max_bytes` and `max_bytes_below_size` are never both given. With `expect`, the
action is green only when the refusals are exactly those lines in order, so a
fixture holding the defect is a build that passes only while the check names
it; a line of `expect` may hold `{size}` and `{limit}`, which stand for the
size of `lib` and the limit in bytes. Linux x86_64 only
(an ELF file): another target platform skips it.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/mojo:shared_lib.bzl", "HOST_CXX_RUNTIME")
load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")
load("@komira//tools/build/platforms:table.bzl", "row")
load("@komira//tools/build/bench_salt:bench_salt.bzl", "salted")

def mojo_runtime_sonames():
    """The Mojo runtime libraries a library may be NEEDED on: the linux row's
    `runtime_libs` less the C++ runtime the host provides."""
    return [n for n in row("linux-x86_64")["runtime_libs"] if n not in HOST_CXX_RUNTIME]

def _impl(ctx):
    if ctx.attrs.max_bytes != None and ctx.attrs.max_bytes_below_size != None:
        fail("{}: give max_bytes or max_bytes_below_size, not both".format(ctx.label))
    out = ctx.actions.declare_output(ctx.label.name + ".passed")
    ctx.actions.run(
        cmd_args(
            ctx.attrs._single_file[RunInfo],
            "--result",
            out.as_output(),
            "--dir",
            ctx.attrs.dir[DefaultInfo].default_outputs[0],
            "--lib",
            ctx.attrs.lib,
            [cmd_args("--runtime", n) for n in mojo_runtime_sonames()],
            [cmd_args("--expect", e) for e in ctx.attrs.expect],
            cmd_args("--max-bytes", str(ctx.attrs.max_bytes)) if ctx.attrs.max_bytes != None else [],
            cmd_args("--max-bytes-below-size", str(ctx.attrs.max_bytes_below_size)) if ctx.attrs.max_bytes_below_size != None else [],
        ),
        env = salted(),
        category = "libkomira_single_file",
    )
    return [DefaultInfo(default_output = out)]

_libkomira_single_file_test = rule(
    impl = _impl,
    attrs = {
        "dir": attrs.dep(),
        "expect": attrs.list(attrs.string(), default = []),
        "lib": attrs.string(),
        "max_bytes": attrs.option(attrs.int(), default = None),
        "max_bytes_below_size": attrs.option(attrs.int(), default = None),
        "_single_file": attrs.exec_dep(default = "komira//tools/build/native:single_file", providers = [RunInfo]),
    },
)

def libkomira_single_file_test(**kwargs):
    _libkomira_single_file_test(
        exec_compatible_with = LINUX_X86_64,
        target_compatible_with = LINUX_X86_64,  # komira-limit:libkomira-elf-linux-x86-64
        **kwargs
    )

libkomira_single_file_test = declares_docs(libkomira_single_file_test)
