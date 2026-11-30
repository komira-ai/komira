"""The rule that runs a Python script and keeps a file or a directory it writes:
`python_run` (python/docs/reference/BUCK).

`python_run(name, script, srcs, deps, inputs, args, out, out_is_dir, env)` runs
`script` with the hermetic interpreter (`python`, CPython 3.13 on Linux) as a
build action, through `pyrun.py` like a `py_test`
(tools/build/python/defs.bzl): `-I -S`, no environment variable but
`LC_ALL=C` and `TZ=UTC0` and `env`, the standard library, the script's own
directory (`srcs` are staged beside it) and the directories of `deps` (wheels
and their closure) as the only importable code, and the dist's `preload`
libraries loaded first. The script's arguments are `args`, then `--<flag>
<path>` for each of `inputs` ({flag: source}, a build output allowed), then
`--out <path>`: the place it writes `out`, a file, or a directory when
`out_is_dir`. The target's output is that path, and it exists only if the
script exited 0 (a `py_test` keeps nothing but its pass marker; this keeps
what the script wrote). The macro marks the target linux-x86_64 only, as the
wheels it installs are.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")
load("@komira//tools/build/python:defs.bzl", "PythonDistInfo", "PythonWheelInfo")

def _python_run_impl(ctx):
    dist = ctx.attrs.python[PythonDistInfo]
    srcs = {ctx.attrs.script.short_path: ctx.attrs.script}
    for s in ctx.attrs.srcs:
        if s.short_path in srcs:
            fail("{}: {} is listed twice".format(ctx.label, s.short_path))
        srcs[s.short_path] = s
    staged = ctx.actions.copied_dir("srcs", srcs)
    closure = {}
    for d in ctx.attrs.deps:
        for k, v in d[PythonWheelInfo].closure.items():
            if k in closure and closure[k][0] != v[0]:
                fail("{}: {} is pinned at {} and at {} in its deps".format(ctx.label, k, closure[k][0], v[0]))
            closure[k] = v
    out = ctx.actions.declare_output(ctx.attrs.out, dir = ctx.attrs.out_is_dir)
    marker = ctx.actions.declare_output(ctx.label.name + ".pass")
    tmp = ctx.actions.declare_output(ctx.label.name + ".tmp", dir = True)
    cmd = cmd_args(
        cmd_args(dist.root, format = "{}/" + dist.exe),
        "-I",
        "-S",
        ctx.attrs._runner,
        "--out",
        marker.as_output(),
        "--tmpdir",
        tmp.as_output(),
    )
    for lib in dist.preload:
        cmd.add("--preload", cmd_args(dist.native_libs, format = "{}/" + lib))
    for k in sorted(closure.keys()):
        cmd.add("--site", closure[k][1])
    cmd.add("--", cmd_args(staged, format = "{}/" + ctx.attrs.script.short_path), ctx.attrs.args)
    for flag, f in sorted(ctx.attrs.inputs.items()):
        if not flag.startswith("--"):
            fail("{}: inputs key {} is not a flag".format(ctx.label, flag))
        cmd.add(flag, f)
    cmd.add("--out", out.as_output())
    env = {"LC_ALL": "C", "TZ": "UTC0"}
    env.update(ctx.attrs.env)
    ctx.actions.run(cmd, env = env, category = "python_run")
    return [DefaultInfo(default_output = out, other_outputs = [marker, tmp])]

_python_run = rule(
    impl = _python_run_impl,
    doc = "Runs `script` with the hermetic interpreter through pyrun.py and outputs the file or directory (`out_is_dir`) it wrote at its `--out` argument, only if it exited 0. `srcs` are staged next to it, `deps` are wheels (`python_wheel`) with their own deps, `args` come first, then each of `inputs` as `<flag> <path>`.",
    attrs = {
        "args": attrs.list(attrs.string(), default = []),
        "deps": attrs.list(attrs.exec_dep(providers = [PythonWheelInfo]), default = []),
        "env": attrs.dict(attrs.string(), attrs.string(), default = {}),
        "inputs": attrs.dict(attrs.string(), attrs.source(), default = {}),
        "out": attrs.string(),
        "out_is_dir": attrs.bool(default = False),
        "python": attrs.exec_dep(providers = [PythonDistInfo], default = "komira//third_party/python:cpython"),
        "script": attrs.source(),
        "srcs": attrs.list(attrs.source(), default = []),
        "_runner": attrs.source(default = "komira//tools/build/python:pyrun.py"),
    },
)

def _python_run_macro(**kwargs):
    # The wheels it installs are Linux wheels: another target platform skips it.
    kwargs.setdefault("target_compatible_with", LINUX_X86_64)  # komira-limit:manylinux-wheel-linux-x86-64
    kwargs.setdefault("exec_compatible_with", LINUX_X86_64)
    _python_run(**kwargs)

python_run = declares_docs(_python_run_macro)
