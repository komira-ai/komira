"""separate_compile_probe: whether the pinned Mojo can compile a package's code
once and have a second program link it for Mojo calls.

    separate_compile_probe(
        name = "probe",
        deps = [":sepkg"],
        compiled_once = "compiled_once.mojo",
        links = ["calls_export.mojo"],
        link_refusals = {"calls_package_symbol.mojo": "ld.lld: error: undefined symbol: ..."},
        ir = ["compiled_once.mojo"],
    )

Every action runs the pinned compiler through the compile wrapper
(`mojo_compile_cmd`), at the test level (`TEST_OPT_LEVEL`), with the closure of
`deps` on `-I`: the `.mojoc` files only, since each file is staged alone in a
directory of its own.

- `compiled_once`: `mojo build --emit object` of the file, once. The object is
  `[object]`.
- `links`: each a second program, `mojo build` to an executable with that object
  at the end of its link line. The action fails if the program does not
  compile or link. The executables are default outputs; they are not run.
- `link_refusals`: each a second program built the same way, through
  `mojo_compile_refusals` (tools/build/mojo/tools/mojo_compile_refusals.zig): the
  action passes only when the build fails, without a crash, and its output
  holds the text byte for byte. `refused/<stem>/refused.txt` is a default output.
- `ir`: `mojo build --emit llvm` of each file, as the sub-target
  `[<stem>_ll]`. Nothing reads these files: they are what a person reads to see
  a symbol's linkage, and they are not built by default.
"""

load("@komira//tools/build/bench_salt:bench_salt.bzl", "salted")
load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/mojo:compile.bzl", "dep_closure", "mojo_compile_cmd", "stem")
load("@komira//tools/build/mojo:opt_level.bzl", "TEST_OPT_LEVEL", "opt_level_args")
load("@komira//tools/build/mojo:providers.bzl", "MojoInfo", "MojoPkgTSet", "MojoToolchainInfo")

def _impl(ctx):
    label = str(ctx.label.raw_target())
    for d in ctx.attrs.deps:
        if MojoInfo not in d:
            fail("separate_compile_probe {}: dep {} is not a Mojo library (it provides no MojoInfo)".format(label, d.label.raw_target()))
    tc = ctx.attrs.toolchain[MojoToolchainInfo]
    includes = ctx.actions.tset(MojoPkgTSet, children = dep_closure(ctx)).project_as_args("include")
    # Each file is staged alone, so no source tree beside it can stand in for
    # a package's `.mojoc` (the compiler searches the file's own directory).
    staged = {}
    for p in [ctx.attrs.compiled_once] + ctx.attrs.links + ctx.attrs.link_refusals.keys() + ctx.attrs.ir:
        if p.short_path not in staged:
            staged[p.short_path] = ctx.actions.copied_dir("programs/" + p.short_path, {p.basename: p}).project(p.basename)

    def build_args(src, emit):
        return [
            "build",
            emit,
            opt_level_args(ctx.label, TEST_OPT_LEVEL, "separate_compile", None),
            "--target-cpu",
            tc.target_cpu,
            includes,
            staged[src.short_path],
        ]

    obj = ctx.actions.declare_output("compiled_once.o")
    ctx.actions.run(
        mojo_compile_cmd(tc, build_args(ctx.attrs.compiled_once, ["--emit", "object"]) + ["-o", obj.as_output()]),
        env = salted(),
        category = "separate_compile_object",
    )

    outs = []
    for src in ctx.attrs.links:
        exe = ctx.actions.declare_output("linked/" + stem(src))
        ctx.actions.run(
            mojo_compile_cmd(tc, build_args(src, []) + ["-o", exe.as_output()], link_tail = cmd_args(obj)),
            env = salted(),
            category = "separate_compile_link",
            identifier = src.short_path,
        )
        outs.append(exe)

    for src, msg in ctx.attrs.link_refusals.items():
        if not msg:
            fail("separate_compile_probe {}: {} has an empty message; every failure holds the empty text".format(label, src.short_path))
        out = ctx.actions.declare_output("refused/" + stem(src), dir = True)
        ctx.actions.run(
            cmd_args(
                ctx.attrs._refusals[RunInfo],
                "--label",
                label,
                "--fixture",
                src.short_path,
                "--expect",
                msg,
                "--out",
                out.as_output(),
                "--",
                # The tool adds `-o <out>/<stem>.o`: the executable's path, written only
                # when the link succeeds, which fails the action.
                mojo_compile_cmd(tc, build_args(src, []), link_tail = cmd_args(obj)),
            ),
            env = salted(),
            category = "separate_compile_link_refusal",
            identifier = src.short_path,
        )
        outs.append(out)

    subs = {"object": [DefaultInfo(default_output = obj)]}
    for src in ctx.attrs.ir:
        ll = ctx.actions.declare_output("ir/{}.ll".format(stem(src)))
        ctx.actions.run(
            mojo_compile_cmd(tc, build_args(src, ["--emit", "llvm"]) + ["-o", ll.as_output()]),
            env = salted(),
            category = "separate_compile_ir",
            identifier = src.short_path,
        )
        subs[stem(src) + "_ll"] = [DefaultInfo(default_output = ll)]

    return [DefaultInfo(default_outputs = outs, sub_targets = subs)]

_separate_compile_probe = rule(
    impl = _impl,
    doc = "Compiles a file of `@export` roots once to an object, then links second programs against it: those in `links` must link, those in `link_refusals` must fail with their text. See defs.bzl.",
    attrs = {
        "compiled_once": attrs.source(doc = "The file compiled once to `[object]`."),
        "deps": attrs.list(attrs.dep(), default = [], doc = "Mojo libraries the programs import; their closure is on `-I`."),
        "ir": attrs.list(attrs.source(), default = [], doc = "Files emitted as LLVM IR, each the sub-target `[<stem>_ll]`."),
        "link_refusals": attrs.dict(attrs.source(), attrs.string(), default = {}, doc = "Second programs whose build against `[object]` must fail, each with the text its output must hold."),
        "links": attrs.list(attrs.source(), default = [], doc = "Second programs that must compile and link against `[object]`."),
        "toolchain": attrs.toolchain_dep(default = "toolchains//:mojo", providers = [MojoToolchainInfo]),
        "_refusals": attrs.exec_dep(default = "komira//tools/build/mojo:mojo_compile_refusals", providers = [RunInfo]),
    },
)

separate_compile_probe = declares_docs(_separate_compile_probe)
