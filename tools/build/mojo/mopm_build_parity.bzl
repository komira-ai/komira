"""mopm_build_parity: a program built by a real `mopm build` prints what its
mojo_binary prints.

    mopm_build_parity(
        name = "mopm_cloud_run",
        binary = ":cloud_run",
        manifest = "mopm/cloud_run.toml",
        srcs = ["show_choice.mojo"],
        deps = ["//src/app_entry:app_entry"],
        mopm = "toolchains//:mopm_0_0_168",
    )

`manifest` is a mopm.toml whose `[targets] bins` names one program, a path of
`srcs`, and whose `[build]` says where it runs. The manifest is staged as
`mopm.toml` beside `srcs` (at their paths in the package), and the pinned
`mopm` builds that package with `mopm build` (tools/mopm_build.zig): mopm reads
`[build]` and puts its defines (`-D MOPM_RUNS_ON`, `-D MOPM_HOST`) on the
program's `mojo build` itself. The compile runs through the environment the
tool gives mopm, whose `mojo` is the compile wrapper (`mojo_compile_cmd`, the
hermetic environment and the compile watchdog, and the C libraries of `deps`
at the end of the link) with `--target-cpu` and one `-I` per package of the
full closure of `deps` added after `build`, as on a mojo_binary's compile. Those `-I` paths and the wrapper are what differ from a
user's `mopm build`: an installed package is found in its environment's
`lib/mojo`, and this environment's `lib/mojo` is empty.

The program is run in an action as mojo_binary runs its own (`act run-check`,
in a directory beside the runtime libraries), with the stdout of `binary`'s
run check (`[run_check]`) as the stdout it must print. The target's output is
the program's stdout; it builds only when the two builds of the program
printed the same bytes. `[mopm_build]` is the runnable directory of the
program mopm built.

The rule's negative cases, a manifest that names another place than `binary`
and one with no `[build]`, are tests//negative/mopm_build_parity, built by the
scenario //tools/build/selftest:red_builds_mopm_build_parity.
"""

load(":compile.bzl", "c_link", "dep_closure", "link_tail", "mojo_compile_cmd")
load(":providers.bzl", "MojoPkgTSet", "MojoToolchainInfo")
load(":test_runtime.bzl", "ACTION_DIR_TOKEN")
load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/bench_salt:bench_salt.bzl", "salted")

def _impl(ctx):
    label = str(ctx.label.raw_target())
    tc = ctx.attrs.toolchain[MojoToolchainInfo]
    closure = ctx.actions.tset(MojoPkgTSet, children = dep_closure(ctx))
    package = ctx.actions.copied_dir(
        "package",
        {s.short_path: s for s in ctx.attrs.srcs} | {"mopm.toml": ctx.attrs.manifest},
    )

    # The environment's `mojo`: the compile wrapper's command up to its `--`,
    # then what the compile adds after `build`. Every path is under the action
    # directory token, which the tool replaces: mopm runs the compiler in the
    # package, not in the action's directory.
    mojo_args, mojo_inputs = ctx.actions.write(
        "mopm_build/mojo.args",
        cmd_args(
            "@command",
            mojo_compile_cmd(tc, [], link_tail = link_tail(c_link(ctx))),
            "@after-subcommand",
            "--target-cpu",
            tc.target_cpu,
            closure.project_as_args("include"),
            absolute_prefix = ACTION_DIR_TOKEN + "/",
        ),
        allow_args = True,
        with_inputs = True,
    )
    exe = ctx.actions.declare_output("mopm_build/" + ctx.label.name)
    ctx.actions.run(
        cmd_args(
            ctx.attrs._tool[RunInfo],
            "--label",
            label,
            "--package",
            package,
            "--mojo-args",
            mojo_args,
            "--out",
            exe.as_output(),
            "--",
            ctx.attrs.mopm[RunInfo],
            hidden = mojo_inputs,
        ),
        env = salted(),
        category = "mopm_build",
    )

    run_dir = ctx.actions.copied_dir(ctx.label.name + ".runnable", {
        "lib": tc.runtime,
        exe.basename: exe,
    })
    expected = ctx.attrs.binary[DefaultInfo].sub_targets["run_check"][DefaultInfo].default_outputs[0]
    stdout = ctx.actions.declare_output(ctx.label.name + ".stdout")
    ctx.actions.run(
        cmd_args(
            tc.act,
            "run-check",
            tc.busybox,
            cmd_args(run_dir.project(exe.basename), hidden = run_dir),
            stdout.as_output(),
            expected,
        ),
        env = salted(),
        category = "mopm_build_run_check",
    )
    return [DefaultInfo(
        default_output = stdout,
        sub_targets = {"mopm_build": [DefaultInfo(default_output = run_dir)]},
    )]

_mopm_build_parity_rule = rule(
    impl = _impl,
    doc = "A program built by a real `mopm build` from `manifest` and `srcs`, run, and required to print what `binary` (a mojo_binary of the same program) printed. See mopm_build_parity.bzl.",
    attrs = {
        "binary": attrs.dep(doc = "The mojo_binary of the same program; its `[run_check]` stdout is what the program mopm built must print."),
        "deps": attrs.list(attrs.dep(), default = [], doc = "Mojo libraries the program imports; their full closure is on `-I`."),
        "manifest": attrs.source(doc = "The package's mopm.toml: `[targets] bins` naming one program (a path of `srcs`), and its `[build]`."),
        "mopm": attrs.exec_dep(providers = [RunInfo], doc = "The mopm that builds, a `toolchains//:mopm_<version>` that has `[build]` (0.0.157 and later)."),
        "srcs": attrs.list(attrs.source(), doc = "The program's sources, staged beside mopm.toml at their paths in the package."),
        "toolchain": attrs.toolchain_dep(default = "toolchains//:mojo", providers = [MojoToolchainInfo]),
        "_tool": attrs.exec_dep(default = "komira//tools/build/mojo:mopm_build", providers = [RunInfo]),
    },
)

mopm_build_parity = declares_docs(_mopm_build_parity_rule)
