"""mojo_compile_threads_probe: a C-ABI library's object compiled on every
thread, and which functions of a group it defines.

`ABI_LIB_COMPILE_THREADS` (compile.bzl) compiles every optimized C-ABI library
on one thread, because Mojo 1.3.0 drops a group of functions from libkomira's
object when it compiles on several. This rule holds that fault where it can
be seen: it compiles `main` over the closure of `deps` the way
mojo_shared_lib compiles its library (`--emit object` of the same file, at
`optimization_level`, with no `-D` defines: a library with a `runs_on`
setting has some), with no `--num-threads`, so the compiler takes its
default, every thread; and `tools/threads_probe.zig` reads the object's
symbol table for each of `functions`.

    expect = "dropped"  green while the object references the group and
                        defines none of it (the fault, today); red once every
                        function is defined, with what to change: the count
                        to 0 and this attribute to "defined".
    expect = "defined"  green when every function is defined: the guard that
                        a raised count stays safe.

Either is red when the object neither defines nor references any of the
functions (a stale name); an empty `functions` is the tool's usage error.
The report, one `<function>\t<state>` line each, is the default output;
`[object]` is the object.
"""

load(":compile.bzl", _TOOLCHAIN_ATTR = "toolchain_attr", _build_executable = "build_executable", _check_deps = "check_deps", _dep_closure = "dep_closure", _main_src = "main_src", _toolchain = "toolchain")
load(":opt_level.bzl", "SHIPPED_OPT_LEVEL")
load("@komira//tools/build/bench_salt:bench_salt.bzl", "salted")
load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")

def _probe_impl(ctx):
    tc = _toolchain(ctx)
    main = _main_src(ctx)
    srcs = ctx.attrs.srcs if main in ctx.attrs.srcs else ctx.attrs.srcs + [main]
    _check_deps(ctx)
    obj = _build_executable(
        ctx,
        tc,
        "{}.o".format(ctx.label.name),
        srcs,
        main,
        _dep_closure(ctx),
        ctx.attrs.optimization_level,
        "mojo_build_threads_probe",
        None,
        None,
        abi_lib = True,
        emit_object = True,
        # The compiler's own default: every thread.
        compile_threads = 0,
    )
    report = ctx.actions.declare_output("{}.threads_probe.txt".format(ctx.label.name))
    ctx.actions.run(
        cmd_args(
            ctx.attrs._threads_probe[RunInfo],
            "--object",
            obj,
            "--expect",
            ctx.attrs.expect,
            [["--function", f] for f in ctx.attrs.functions],
            "--out",
            report.as_output(),
        ),
        env = salted(),
        category = "mojo_threads_probe_check",
    )
    return [DefaultInfo(default_output = report, sub_targets = {"object": [DefaultInfo(default_output = obj)]})]

mojo_compile_threads_probe_rule = rule(
    impl = _probe_impl,
    attrs = {
        "deps": attrs.list(attrs.dep(), default = []),
        "expect": attrs.enum(["defined", "dropped"]),
        "functions": attrs.list(attrs.string()),
        "main": attrs.option(attrs.source(), default = None),
        "optimization_level": attrs.string(default = SHIPPED_OPT_LEVEL),
        "srcs": attrs.list(attrs.source()),
        "_threads_probe": attrs.exec_dep(default = "komira//tools/build/mojo:threads_probe"),
    } | _TOOLCHAIN_ATTR,
)

mojo_compile_threads_probe = declares_docs(mojo_compile_threads_probe_rule)
