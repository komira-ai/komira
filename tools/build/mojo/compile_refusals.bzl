"""mojo_compile_refusals: Mojo programs that must not compile, each with the
message the compiler must refuse it with.

    mojo_compile_refusals(
        name = "probe",
        srcs = ["probe.mojo"],
        fixtures = {
            "fixtures/no_such_column.mojo": "constraint failed: komira_direct: the schema has no column of this name",
        },
    )

Each fixture is one action: the pinned compiler's `mojo build --emit object`
of the fixture, through the compile wrapper (`mojo_compile_cmd`: the hermetic
environment and the compile watchdog), run by the Zig tool
tools/mojo_compile_refusals.zig. The fixture and `srcs` are staged at their
paths in the package, and that tree is on `-I`, so a fixture imports a module
of `srcs` by its name. `deps` are Mojo libraries the fixtures import: the full
transitive closure of their packages is on `-I` too, one directory per
`.mojoc`, as on a mojo_binary's compile. The action passes only when the compiler refuses the
fixture and its output holds the fixture's message byte for byte; a fixture
that compiles, a refusal with another message, a compile the watchdog stopped
(exit 124), a compiler crash and a failure of the wrapper each fail it, naming
the target and the fixture. The target's output is a directory per fixture
holding `refused.txt`.

A fixture is a source the passing action reads, not a target that fails, so a
package of fixtures builds green in the pull request's check. The rule's own
negative case, a fixture that compiles, is tests//negative/mojo_compile_refusals.
"""

load(":compile.bzl", "dep_closure", "mojo_compile_cmd")
load(":providers.bzl", "MojoInfo", "MojoPkgTSet", "MojoToolchainInfo")
load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/bench_salt:bench_salt.bzl", "salted")

def _impl(ctx):
    label = str(ctx.label.raw_target())
    if not ctx.attrs.fixtures:
        fail("mojo_compile_refusals {}: `fixtures` is empty; a target that checks nothing would build green".format(label))
    tc = ctx.attrs.toolchain[MojoToolchainInfo]
    for d in ctx.attrs.deps:
        if MojoInfo not in d:
            fail("mojo_compile_refusals {}: dep {} is not a Mojo library (it provides no MojoInfo)".format(label, d.label.raw_target()))
    closure = ctx.actions.tset(MojoPkgTSet, children = dep_closure(ctx))
    srcs = {s.short_path: s for s in ctx.attrs.srcs}
    outs = []
    for i in range(len(ctx.attrs.fixtures)):
        f = ctx.attrs.fixtures[i]
        msg = ctx.attrs.messages[i]
        if not f.short_path.endswith(".mojo"):
            fail("mojo_compile_refusals {}: fixture {} is not a .mojo file".format(label, f.short_path))
        if not msg:
            fail("mojo_compile_refusals {}: fixture {} has an empty message; every refusal holds the empty text".format(label, f.short_path))
        if f.short_path in srcs:
            fail("mojo_compile_refusals {}: {} is both a fixture and in `srcs`".format(label, f.short_path))
        staged = ctx.actions.copied_dir("staged/" + f.short_path, srcs | {f.short_path: f})
        out = ctx.actions.declare_output("refused/" + f.short_path, dir = True)
        ctx.actions.run(
            cmd_args(
                ctx.attrs._tool[RunInfo],
                "--label",
                label,
                "--fixture",
                f.short_path,
                "--expect",
                msg,
                "--out",
                out.as_output(),
                "--",
                mojo_compile_cmd(tc, [
                    "build",
                    "--emit",
                    "object",
                    "--target-cpu",
                    tc.target_cpu,
                    closure.project_as_args("include"),
                    cmd_args(staged, format = "-I{}"),
                    staged.project(f.short_path),
                ]),
            ),
            env = salted(),
            category = "mojo_compile_refusal",
            identifier = f.short_path,
        )
        outs.append(out)
    return [DefaultInfo(default_outputs = outs)]

_mojo_compile_refusals_rule = rule(
    impl = _impl,
    doc = "Mojo programs that must not compile: each fixture is compiled in an action that passes only when the compiler refuses it with its message. See compile_refusals.bzl.",
    attrs = {
        "deps": attrs.list(attrs.dep(), default = [], doc = "Mojo libraries the fixtures import; their full closure is on `-I`."),
        "fixtures": attrs.list(attrs.source(), doc = "The programs, one action each; the macro takes them as the keys of a dict."),
        "messages": attrs.list(attrs.string(), doc = "The text each fixture's refusal must hold, in the order of `fixtures`."),
        "srcs": attrs.list(attrs.source(), default = [], doc = "Modules the fixtures import, staged beside them."),
        "toolchain": attrs.toolchain_dep(default = "toolchains//:mojo", providers = [MojoToolchainInfo]),
        "_tool": attrs.exec_dep(default = "komira//tools/build/mojo:mojo_compile_refusals", providers = [RunInfo]),
    },
)

def _mojo_compile_refusals(name, fixtures, **kwargs):
    """`fixtures`: {path in the package: the text its refusal must hold}."""
    paths = sorted(fixtures.keys())
    _mojo_compile_refusals_rule(
        name = name,
        fixtures = paths,
        messages = [fixtures[p] for p in paths],
        **kwargs
    )

mojo_compile_refusals = declares_docs(_mojo_compile_refusals)
