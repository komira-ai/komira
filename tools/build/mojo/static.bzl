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

The C libraries of the closure (the prelude's `cxx_library` targets, and the
archives of libraries built with buildrules) are built a second time, for musl:
`_static_deps`, which `mojo_binary` sets to the program's `deps` when `static`
is True, is the same targets configured by `static_transition`, which adds the
prelude's `abi` constraint at `musl` (`STATIC_ABI` of the platform table). The
C/C++ toolchain compiles for the row's `static_zig_triple` in that
configuration (tools/build/mojo/cxx.bzl). Only the C link is read from it: the
program's Mojo packages are the ordinary `.mojoc` files of `deps`, so the Mojo
compiles of the closure are those of an ordinary program, and a library's C is
compiled for musl only when a static program's closure holds it.

What a static target refuses at analysis, each by name: a target configured
for another operating system than Linux, or for a row with no
`static_zig_triple`; a closure that declares `dlopen` (a static program
cannot load a shared library); and `static` given by a `select`, for which
`mojo_binary` cannot know at load whether to configure the closure for musl.

`static` defaults to False: an ordinary target keeps its commands and action
keys. The attributes below that start with `_` are the tools and the static
runtime; they are dependencies of every mojo_binary, used only by a static one.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/platforms:table.bzl", "STATIC_ABI", "static_triple")
load(":compile.bzl", "c_link", "link_tail")
load(":dlopen.bzl", "merge_opens")
load(":providers.bzl", "MojoInfo")

def _static_transition_impl(platform, refs):
    """`platform` with the prelude's `abi` at musl: the configuration of a static program's closure.
    Idempotent, as Buck2 requires of a transition."""
    musl = refs.musl[ConstraintValueInfo]
    constraints = platform.configuration.constraints
    if constraints.get(musl.setting.label) == musl:
        return platform
    constraints[musl.setting.label] = musl
    return PlatformInfo(
        label = platform.label + "-static",
        configuration = ConfigurationInfo(constraints = constraints, values = platform.configuration.values),
    )

# The configuration of a static program's closure (module docstring).
static_transition = transition(impl = _static_transition_impl, refs = {"musl": STATIC_ABI})

# The runtime libraries of the toolchain (`MojoToolchainInfo.runtime`) whose
# exported names a static program may not import unless the static runtime
# defines them: Modular's three. The C++ runtime the toolchain also carries
# (libstdc++, libgcc_s) is not Mojo's: a name of theirs that the object imports
# (a compiler helper such as `__udivti3`) is zig's compiler runtime's to define.
_MODULAR_RUNTIME_LIBS = [
    "libAsyncRTRuntimeGlobals.so",
    "libKGENCompilerRTShared.so",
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
    # `deps` again, configured for musl (`static_transition`), when `static` is
    # True; set by `with_static_deps`, never in a BUCK file. The link reads
    # the C libraries from it.
    "_static_deps": attrs.list(attrs.transition_dep(cfg = static_transition), default = []),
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

def with_static_deps(rule):
    """`rule` (mojo_binary), given `_static_deps`: its `deps` when `static` is True, else nothing.

    A static program's closure is configured for musl through that attribute,
    so an ordinary program's graph holds no musl configuration. `static` given
    by a `select` is not known here: `static_refusal` refuses it when it
    selects True for a program with deps."""
    def call(**kwargs):
        if "_static_deps" in kwargs:
            fail("{}: `_static_deps` is set by mojo_binary from `deps`; a BUCK file sets `static`".format(kwargs.get("name", "?")))
        static = kwargs.get("static", False)
        if type(static) == "bool" and static:
            kwargs["_static_deps"] = kwargs.get("deps", [])
        rule(**kwargs)
    return call

def _cpu(tc):
    return tc.cc_target.split("-")[0]

def static_refusal(ctx, tc):
    """Fails analysis when `ctx`, a mojo_binary with `static = True`, cannot be
    linked static; returns the musl triple it links for otherwise."""
    where = str(ctx.label.raw_target())
    if tc.os != "linux":
        fail("{}: static = True: a static program is a Linux ELF file, and this target is configured for {}".format(where, tc.os))
    triple = static_triple(tc.cc_target)
    if triple == None:
        fail("{}: static = True: no row of the platform table links {} with a `static_zig_triple`, so this target's toolchain has no static link".format(where, tc.cc_target))
    opens = merge_opens("", [], [d[MojoInfo].opens for d in ctx.attrs.deps if MojoInfo in d])
    if opens:
        rows = ["{} (declared by {})".format(s, ", ".join(owners)) for s, owners in opens.items()]
        fail("{}: static = True: its closure opens shared libraries at run time (`dlopen`): {}; a static program cannot load a shared library".format(where, "; ".join(rows)))
    if len(ctx.attrs._static_deps) != len(ctx.attrs.deps):
        fail("{}: static = True comes from a `select`, so mojo_binary could not configure its closure for musl at load; write `static = True` in the BUCK file".format(where))
    return triple

def static_c_link(ctx):
    """The MergedLinkInfo of the C libraries of the closure built for musl
    (`_static_deps`, read as compile.bzl's c_link reads `deps`), or None."""
    return c_link(ctx, ctx.attrs._static_deps)

def static_link(ctx, tc, triple, obj, c_libs):
    """Steps 2 to 4 for the program's object `obj` and `c_libs`, the C
    libraries of its closure built for musl (`static_c_link`), or None:
    returns (the executable, [the ValidationSpec of static_elf])."""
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
            # The closure's archives, dependents first, and the flags they
            # export (`-lc++` for a C++ library: zig's libc++, for musl).
            link_tail(c_libs) or [],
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

def _static_built_impl(ctx):
    return [DefaultInfo(default_outputs = [o for d in ctx.attrs.deps for o in d[DefaultInfo].default_outputs])]

# The default outputs of `deps`, each configured as the closure of a static
# program is (`static_transition`): what a C library's compile does for musl,
# without a program. tests//functional/s2n_probes builds s2n-tls's feature
# probes this way, and tests//negative/s2n_probes the ones that fail.
static_built_rule = rule(
    impl = _static_built_impl,
    attrs = {"deps": attrs.list(attrs.transition_dep(cfg = static_transition))},
)

# Each rule and macro a BUCK file calls declares its package's doc_tree
# (tools/build/lint/doc_tree.bzl), so no BUCK file names one.
static_built = declares_docs(static_built_rule)
