"""`mojo_binary(static = True)`: a program that is one ELF file, with no program
interpreter and no shared library (docs/design/static_mojo_programs.md).

    mojo_binary(name = "hello", srcs = ["hello.mojo"], static = True)

A static program is built in four actions instead of one `mojo build`:

1. `mojo build --emit object` of the program, with the flags of an ordinary
   compile (compile.bzl, `emit_object`).
2. `rt_entries check` (tools/build/mojo/tools/rt_entries.zig): the object may
   import no Mojo runtime entry point that the static runtime
   (third_party/mojo_compiler_rt) does not define. The reference list is read
   from the pinned runtime libraries of the toolchain, so a compiler that emits
   a new entry point is refused here by name, before the link.
3. The link: the pinned zig links the object and the static runtime's archive
   against zig's musl, `-static`, through zig_launch (no shell). Its input
   holds the marker of step 2, so it never runs while step 2 refuses.
4. `static_elf` (tools/build/native/static_elf.zig), a validation of the file:
   an ELF executable for the platform's CPU with no `PT_INTERP`, no
   `PT_DYNAMIC` and so no `DT_NEEDED`.

What a static target refuses at analysis, each by name: a target configured
for another operating system than Linux or another CPU than x86_64 (the only
static triple so far), a closure that declares `dlopen` (a static program
cannot load a shared library), and a closure that links C libraries (they are
built for glibc only, until the design's step 2 builds them for musl).

`static` defaults to False: an ordinary target keeps its commands and action
keys. The attributes below that start with `_` are the tools and the static
runtime; they are dependencies of every mojo_binary, used only by a static one.
"""

load("@prelude//linking:link_info.bzl", "MergedLinkInfo")
load(":dlopen.bzl", "merge_opens")
load(":providers.bzl", "MojoInfo")

# The musl triple a static program links for, by the CPU of the toolchain's
# glibc triple (`cc_target`). linux-x86_64 only: the Mojo toolchain has no
# other Linux row yet (the design's step 5 adds linux-arm64).
_STATIC_TRIPLES = {
    "x86_64": "x86_64-linux-musl",
}

# The runtime libraries of the toolchain (`MojoToolchainInfo.runtime`) whose
# exported names a static program may not import unless the static runtime
# defines them: Modular's. The C++ runtime the toolchain also carries
# (libstdc++, libgcc_s) is not Mojo's: a name of theirs that the object imports
# (a compiler helper such as `__udivti3`) is zig's compiler runtime's to define.
_MODULAR_RUNTIME_LIBS = [
    "libAsyncRTRuntimeGlobals.so",
    "libKGENCompilerRTShared.so",
    "libLLVMSupport.so",
    "libMSupportGlobals.so",
]

# The stack size of a thread started with none (`-z stack-size`): 8 MiB, what
# glibc gives (RLIMIT_STACK). musl takes the size of PT_GNU_STACK as its
# default; stating it keeps it from changing with a zig pin (design, 4.2).
_THREAD_STACK_BYTES = 8388608

STATIC_ATTRS = {
    # True: link the program static (above). False: the ordinary program,
    # linked against Modular's runtime libraries and glibc.
    "static": attrs.bool(default = False),
    # The table of runtime entry points `rt_entries` names a refused one from.
    "_static_entries": attrs.source(default = "komira//third_party/mojo_compiler_rt:entries.tsv"),
    # tools/build/native/static_elf.zig, the validation of step 4.
    "_static_elf": attrs.exec_dep(default = "komira//tools/build/native:static_elf", providers = [RunInfo]),
    # The static runtime's archive (third_party/mojo_compiler_rt).
    "_static_runtime": attrs.exec_dep(default = "komira//third_party/mojo_compiler_rt:mojo_compiler_rt"),
    # tools/build/mojo/tools/rt_entries.zig, the check of step 2.
    "_rt_entries": attrs.exec_dep(default = "komira//tools/build/mojo:rt_entries", providers = [RunInfo]),
    # The runner of the link (tools/build/mojo/tools/zig_launch.zig).
    "_zig_launch": attrs.exec_dep(default = "komira//tools/build/mojo:zig_launch", providers = [RunInfo]),
}

def _cpu(tc):
    return tc.cc_target.split("-")[0]

def static_refusal(ctx, tc):
    """Fails analysis when `ctx`, a mojo_binary with `static = True`, cannot be
    linked static; returns the musl triple it links for otherwise."""
    where = str(ctx.label.raw_target())
    if tc.os != "linux":
        fail("{}: static = True: a static program is a Linux ELF file, and this target is configured for {}".format(where, tc.os))
    triple = _STATIC_TRIPLES.get(_cpu(tc))
    if triple == None:
        fail("{}: static = True: a static program links for {} only, and this target's toolchain links for {}".format(where, ", ".join(sorted(_STATIC_TRIPLES.keys())), tc.cc_target))
    opens = merge_opens("", [], [d[MojoInfo].opens for d in ctx.attrs.deps if MojoInfo in d])
    if opens:
        rows = ["{} (declared by {})".format(s, ", ".join(owners)) for s, owners in opens.items()]
        fail("{}: static = True: its closure opens shared libraries at run time (`dlopen`): {}; a static program cannot load a shared library".format(where, "; ".join(rows)))
    with_c = [str(d.label.raw_target()) for d in ctx.attrs.deps if (MojoInfo in d and d[MojoInfo].c_link != None) or (MojoInfo not in d and MergedLinkInfo in d)]
    if with_c:
        fail("{}: static = True: C libraries reach the program through {}, and they are built for glibc only; a static program's closure holds no C library until they are built for musl (docs/design/static_mojo_programs.md, step 2)".format(where, ", ".join(with_c)))
    return triple

def static_link(ctx, tc, triple, obj):
    """Steps 2 to 4 for the program's object `obj`: returns (the executable,
    [the ValidationSpec of static_elf])."""
    name = ctx.label.name
    where = str(ctx.label.raw_target())
    archive = ctx.attrs._static_runtime[DefaultInfo].default_outputs[0]
    marker = ctx.actions.declare_output("static/{}.rt_entries".format(name))
    ctx.actions.run(
        cmd_args(
            ctx.attrs._rt_entries[RunInfo],
            "check",
            "--program",
            where,
            "--object",
            obj,
            "--archive",
            archive,
            "--entries",
            ctx.attrs._static_entries,
            [cmd_args("--runtime", cmd_args(tc.runtime, format = "{}/" + lib)) for lib in _MODULAR_RUNTIME_LIBS],
            "--out",
            marker.as_output(),
        ),
        category = "mojo_static_rt_entries",
    )
    exe = ctx.actions.declare_output("static/" + name)
    ctx.actions.run(
        cmd_args(
            ctx.attrs._zig_launch[RunInfo],
            "zig",
            "--busybox",
            tc.busybox,
            "--zig",
            tc.link,
            "--",
            "cc",
            "-target",
            triple,
            "-static",
            "-Wl,--strip-debug",
            "-Wl,-z,stack-size={}".format(_THREAD_STACK_BYTES),
            "-o",
            exe.as_output(),
            obj,
            archive,
            hidden = marker,
        ),
        category = "mojo_static_link",
    )
    result = ctx.actions.declare_output("static/{}.static_elf.json".format(name))
    ctx.actions.run(
        cmd_args(ctx.attrs._static_elf[RunInfo], where, _cpu(tc), exe, result.as_output()),
        category = "mojo_static_elf",
    )
    return exe, [ValidationSpec(name = "static_elf", validation_result = result)]

def _static_runtime_impl(ctx):
    bb = ctx.attrs.busybox[DefaultInfo].default_outputs[0]
    zig = ctx.attrs.zig[DefaultInfo].default_outputs[0]
    obj = ctx.actions.declare_output(ctx.label.name + ".o")
    ctx.actions.run(
        cmd_args(
            ctx.attrs._zig_launch[RunInfo],
            "zig",
            "--busybox",
            bb,
            "--zig",
            zig,
            "--",
            "cc",
            "-target",
            ctx.attrs.target,
            "-O2",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-c",
            ctx.attrs.src,
            "-o",
            obj.as_output(),
        ),
        category = "mojo_static_runtime_cc",
    )
    out = ctx.actions.declare_output("lib{}.a".format(ctx.label.name))
    ctx.actions.run(
        cmd_args(ctx.attrs._zig_launch[RunInfo], "zig", "--busybox", bb, "--zig", zig, "--", "ar", "rcsD", out.as_output(), obj),
        category = "mojo_static_runtime_ar",
    )
    return [DefaultInfo(default_output = out, sub_targets = {"object": [DefaultInfo(default_output = obj)]})]

# The static runtime's archive: `src` (one C file) compiled by the pinned zig
# for the musl triple `target` and archived.
mojo_static_runtime = rule(
    impl = _static_runtime_impl,
    attrs = {
        "busybox": attrs.exec_dep(default = "komira//tools/build/toolchains:busybox"),
        "src": attrs.source(),
        "target": attrs.string(),
        "zig": attrs.exec_dep(default = "komira//tools/build/toolchains:zig"),
        "_zig_launch": attrs.exec_dep(default = "komira//tools/build/mojo:zig_launch", providers = [RunInfo]),
    },
)

def _rt_entries_golden_impl(ctx):
    out = ctx.actions.declare_output(ctx.label.name + ".golden")
    runtime = ctx.attrs.runtime[DefaultInfo].default_outputs[0]
    ctx.actions.run(
        cmd_args(
            ctx.attrs._rt_entries[RunInfo],
            "golden",
            "--entries",
            ctx.attrs.entries,
            "--archive",
            ctx.attrs.archive[DefaultInfo].default_outputs[0],
            [cmd_args("--runtime", cmd_args(runtime, format = "{}/" + lib)) for lib in _MODULAR_RUNTIME_LIBS],
            [cmd_args("--object", o[DefaultInfo].sub_targets["object"][DefaultInfo].default_outputs[0]) for o in ctx.attrs.programs],
            "--out",
            out.as_output(),
        ),
        category = "mojo_static_rt_entries_golden",
    )
    return [DefaultInfo(default_output = out)]

# The golden of entries.tsv (design, 3.3): its static rows equal the names the
# archive defines and the union of the names the `programs` (static
# mojo_binary targets, read through their `[object]`) import; its runtime rows
# equal the entry points the pinned runtime libraries define.
rt_entries_golden = rule(
    impl = _rt_entries_golden_impl,
    attrs = {
        "archive": attrs.exec_dep(),
        "entries": attrs.source(),
        "programs": attrs.list(attrs.dep()),
        # The pinned runtime libraries (a `mojo_runtime`), as the toolchain carries them.
        "runtime": attrs.exec_dep(default = "komira//tools/build/toolchains:mojo_runtime"),
        "_rt_entries": attrs.exec_dep(default = "komira//tools/build/mojo:rt_entries", providers = [RunInfo]),
    },
)
