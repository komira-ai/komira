"""Which library of a BUCK file takes the package's README.md (mojo_library's `readme`), and the README gate.

A library takes its directory's README.md: the README's ```mojo examples run
as its welded `[tests][readme]` test and its conda package installs the file
(readme_gate below; tools/build/package/conda.bzl). A BUCK file that
declares one library needs to say nothing. One that declares several says
which of them the README is about, with the macro's `readme` keyword:

    readme omitted   the README.md of the directory if there is one (one
                     library: nothing to say)
    readme = True    the README.md of the directory, refused if there is none
    readme = False   no README: no `[tests][readme]`, none in the conda package

A README attached to a library that does not reach what it imports fails
that library's `[tests][readme]` compile, and a README attached to several
ships in each of their packages, so a package of several libraries gives
`readme = False` to every library its README is not about.

This module loads providers.bzl, compile.bzl, test_runtime.bzl,
test_limit.bzl, opt_level.bzl, system_libs.bzl, the doc tree and rerun
modules: none of them loads defs.bzl, so defs.bzl can load it.
"""

load(":compile.bzl", "build_executable", "c_link", "dep_closure", "link_tail")
load(":opt_level.bzl", "TEST_OPT_LEVEL")
load(":providers.bzl", "MojoInfo", "MojoPkgTSet", "MojoToolchainInfo", "ZigExeInfo")
load(":system_libs.bzl", "dep_system_libs", "run_args")
load(":test_limit.bzl", "HANG_LIMIT_ATTRS", "hang_limit_flags")
load(":test_runtime.bzl", "ACTION_DIR_TOKEN", "data_map", "gate_mojo", "test_root")
load("@komira//tools/build/bench_salt:bench_salt.bzl", "salted")
load("@komira//tools/build/docs_readmes:providers.bzl", "DocblocksMojoInfo")
load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/rerun:rerun.bzl", "RERUN_ATTRS", "rerun_env", "rerun_info")

# The README examples tool, a Zig executable: no Mojo library, so any
# package, its own included, may hold a README.
_README_TOOL = "komira//tools/build/readme_examples:tool"

def readme_kwargs(kwargs):
    """Replaces the macro's `readme` keyword in `kwargs` by the rule's
    `readme` (the README.md source) and `readme_tool` attributes, or by
    neither when the library takes no README. `readme_data` is passed
    through, and refused without a README;
    `readme_data` is also refused in a package with a `mopm.toml`, whose
    README the release runs against the installed package, where no
    repository file is."""
    name = kwargs.get("name", "mojo_library")
    if "readme_tool" in kwargs:
        fail("{}: `readme_tool` is set by mojo_library with the README; do not pass it".format(name))
    want = kwargs.pop("readme", None)
    if want != None and type(want) != "bool":
        fail("{}: `readme` takes True, False or nothing (the package's README.md, if any), not {}".format(name, repr(want)))
    data = kwargs.get("readme_data")
    if want == False:
        if data:
            fail("{}: `readme_data` lists the files a README's examples run with, and `readme = False` takes no README".format(name))
        return
    found = glob(["README.md"])
    if not found:
        if want == True:
            fail("{}: `readme = True` and //{} holds no README.md".format(name, package_name()))
        if data:
            fail("{}: `readme_data` lists the files a README's examples run with, and //{} holds no README.md".format(name, package_name()))
        return
    if data and glob(["mopm.toml"]):
        fail("{}: `readme_data` lists files of the repository, and //{} holds a mopm.toml: the release runs this README against the installed package, where they are not".format(name, package_name()))
    kwargs["readme"] = found[0]
    kwargs["readme_tool"] = _README_TOOL

# ---- The gate -----------------------------------------------------------------
#
# A library whose package holds a README.md runs the README's ```mojo
# examples as one more welded test, `[tests][readme]`: the docs cannot rot.
# The macro passes the README (declaring is gating: a README is declared by
# existing; a library of a several-library package can refuse it with
# `readme = False`, readme_kwargs above) and the tool, //tools/build/readme_examples:tool, whose
# `generate` writes one program per example, `readme_<import name>_<line>.mojo`
# (and the runner of them all, which coverage builds), into a directory, and
# the README line of each example to `examples`. The convention (what an
# example is, its two modes, hidden lines, the refusals) is in that package
# and in README.md here.
#
# Whether a README holds an example is in its bytes, which analysis cannot
# read, so a dynamic action reads `examples`: for each example it compiles
# that example's program alone against the UNGATED package and runs it
# through the gate (gate_mojo) exactly as a `test_srcs` entry, labelled
# `<target>:README.md:<line>`, and the marker joins their markers; with none it compiles and runs nothing, and
# the marker records that no example exists (never a PASS line). A refused
# README (an info string such as `mojo skip`, a stray hidden-lines comment)
# fails `generate`, naming README.md:<line>. `[tests][readme][docblocks]` is
# the arguments file of the program docblocks runs this README's ```mojo blocks
# with (_docblocks_mojo below; tools/build/docs_readmes).

# zig's os of each toolchain os (MojoToolchainInfo.os): a triple names it as
# its second dash-separated part (`x86_64-linux-musl`, `aarch64-macos.11.0`).
_ZIG_OS = {"darwin": "macos", "linux": "linux"}

def _tool_os_refusal(tool, os):
    """Why the exec_dep `tool` cannot run in an action of a toolchain whose
    os is `os`, or None. A zig_exe states its triple (ZigExeInfo); the
    `generate` action runs on the execution platform of the library, so a
    tool built for another operating system fails there (`exec format error`)
    after its inputs were sent. This refuses it at analysis instead. Only the
    os is compared: MojoToolchainInfo names no cpu as zig does."""
    info = tool.get(ZigExeInfo)
    if info == None:
        return None
    parts = info.target.split("-")
    want = _ZIG_OS.get(os)
    if len(parts) < 2 or want == None or parts[1].split(".")[0] != want:
        return ("the README tool {} is built for {} but runs on the {} execution platform; " +
                "an exec_dep must be built for the platform its action runs on").format(tool.label.raw_target(), info.target, os)
    return None

def _display(ctx, src):
    """`src` as a message names it: its path from the cell root."""
    return (ctx.label.package + "/" + src.short_path) if ctx.label.package else src.short_path

def readme_file_test(ctx, tc, tool, example, stem, closure, link_tail_args, env_args, rerun, hang_flags, opt_level, expect, data = {}):
    """One README example file as a welded test that must FAIL: `example`
    (a source of the package) compiled against `closure` (a MojoPkgTSet) and
    run through the gate as `<target>:<its short path>`. The file is staged at
    its path from the cell root, so the compiler, and an assertion's location,
    name it so. The run must fail with `expect` in its output: the marker,
    which this returns, is written only then (the tool's `expect-failure`;
    mojo_readme_example_failure below). `data` ({dest: artifact}, the
    library's `readme_data`) is staged in the run's tree as a test's data is
    (test_runtime.bzl)."""
    prefix = (ctx.label.package + "/") if ctx.label.package else ""
    exe = build_executable(ctx, tc, "tests/readme/bin/" + stem, [example], example, [closure], opt_level, "mojo_build_test", "readme_" + stem, None, link_extra = link_tail_args, src_prefix = prefix)
    root, staged = test_root(ctx, "tests/readme/root/" + stem, exe, data)
    marker = ctx.actions.declare_output("tests/readme/{}.passed".format(stem))
    label = "{}:{}".format(ctx.label.raw_target(), example.short_path)

    # The gate writes its marker only for a run that passed; this one must
    # not pass, so its marker goes nowhere and the tool writes this one.
    cmd = cmd_args(tool, "expect-failure", "--text", expect, "--out", marker.as_output(), "--", gate_mojo(tc, label, staged, "/dev/null", hang_flags, env_args))
    ctx.actions.run(
        cmd_args(cmd, hidden = root),
        env = salted(rerun),
        category = "mojo_readme_expect_failure",
        identifier = "readme_" + stem,
    )
    return marker

def readme_gate(ctx, tc, import_name, ungated_tset, link_args, env_args, ships, readme_test, owner = False, rerun = {}, data = {}):
    """The README gate, or None without a README: a struct of `marker` (the
    `[tests][readme]` marker), `generated` (the directory `generate` wrote),
    `objects` and `sub_targets` (those of `[tests][readme]`). With `owner`
    (the library lists a C library among its `deps`: native_facts.bzl
    `c_direct`), the objects directory holds each example's program as an
    object file, `readme_<import name>_<line or name>.o`, whose undefined
    symbols are the C it calls: `[tests][readme][objects]`, which the
    library's own shared library reads for its README check
    (tools/build/native/shared.bzl, `readme_calls`). It is empty for any
    other library and with no example.
    `ships`: the library's conda package installs the README, so a
    relative link in it is refused.
    `link_args`: the link arguments of the library's C closure (defs.bzl's
    _link_tail); `readme_test`: defs.bzl's dynamic action that builds and
    runs each example of an inline README; `rerun`: the environment each
    example's run adds (rerun.bzl's rerun_env); `data`: the files every
    example runs with ({dest: artifact}, the library's `readme_data`), staged
    in each example's tree as a test's data is, so an example opens them by
    the same relative paths (test_runtime.bzl), and handed to the coverage
    run and to docblocks' runs (`data` of the result)."""
    readme = ctx.attrs.readme
    if readme == None:
        if ctx.attrs.readme_tool != None:
            fail("{}: readme_tool is set and readme is not".format(ctx.label))
        return None
    if ctx.attrs.readme_tool == None:
        fail("{}: readme is set and readme_tool is not; the mojo_library macro sets both".format(ctx.label))
    refusal = _tool_os_refusal(ctx.attrs.readme_tool, tc.os)
    if refusal:
        fail("{}: {}".format(ctx.label, refusal))
    display = _display(ctx, readme)
    tool = ctx.attrs.readme_tool[RunInfo]
    src = ctx.actions.declare_output("tests/readme/src", dir = True)
    examples = ctx.actions.declare_output("tests/readme/examples")
    ctx.actions.run(
        cmd_args(
            tool,
            "generate",
            "--readme",
            readme,
            "--display",
            display,
            "--package",
            import_name,
            "--links",
            "refuse" if ships else "allow",
            "--out-dir",
            src.as_output(),
            "--examples",
            examples.as_output(),
        ),
        env = salted(),
        category = "mojo_readme_generate",
    )
    hang = hang_limit_flags(str(ctx.label.raw_target()), ctx.attrs.test_hang_limit_s)
    subs = {
        "file": [DefaultInfo(default_output = readme)],
        "generated": [DefaultInfo(default_output = src)],
    }
    marker = ctx.actions.declare_output("tests/readme.passed")
    objects = ctx.actions.declare_output("tests/readme/objects", dir = True)
    programs = ctx.actions.declare_output("tests/readme/programs", dir = True)
    ctx.actions.dynamic_output_new(readme_test(
        label = ctx.label,
        gate_label = "{}:{}".format(ctx.label.raw_target(), readme.short_path),
        examples = examples,
        package = import_name,
        programs = programs.as_output(),
        src = src,
        marker = marker.as_output(),
        objects = objects.as_output(),
        owner = owner,
        tc = tc,
        closure = ungated_tset,
        opt_level = ctx.attrs.test_optimization_level,
        link_tail = link_args,
        env_args = env_args,
        rerun = rerun,
        hang_flags = hang,
        data = data,
    ))
    subs["docblocks"] = _docblocks_mojo(ctx, tc, programs, env_args, data)
    subs["objects"] = [DefaultInfo(default_output = objects)]
    return struct(marker = marker, generated = src, objects = objects, sub_targets = subs, data = data)

def _docblocks_mojo(ctx, tc, programs, env_args, data):
    """`[tests][readme][docblocks]`: the arguments file of the Mojo program docblocks runs this README's ```mojo blocks with
    (tools/build/docs_readmes, shim.zig), so `:docs_readmes` runs a block as this gate's build of that example.
    `@programs` is the directory `_readme_test` of defs.bzl writes: each example's program, `<stem>.mojo`, and its build,
    `<stem>`, the one the gate runs. The Mojo program builds nothing: docblocks' program of a block is the README examples
    tool's program of the example, and one action that compiled every block of a README after another would outlast the
    time an action may run on the build farm for a package of a large closure. `@runtime-lib` is the Mojo runtime's library
    directory and `@run` the `--env` and `--lib-dir` arguments, as `gate mojo` takes them (test_runtime.bzl, gate_mojo). With
    `data` (the library's `readme_data`), `@share` before `@run` names a directory holding it, as an example's `share/` holds
    it, which a block's run starts in, as the gate starts an example in its `share/`. One argument per line, each path under
    ACTION_DIR_TOKEN, since a block runs in a directory of its own."""
    share = ["@share", ctx.actions.copied_dir("tests/readme/docblocks_share", data)] if data else []
    args, inputs = ctx.actions.write(
        "tests/readme/docblocks_mojo.args",
        cmd_args(
            "@programs",
            programs,
            "@runtime-lib",
            cmd_args(tc.compiler, format = "{}/lib"),
            share,
            "@run",
            env_args,
            absolute_prefix = ACTION_DIR_TOKEN + "/",
        ),
        allow_args = True,
        with_inputs = True,
    )
    return [DefaultInfo(default_output = args), DocblocksMojoInfo(args = args, inputs = inputs)]

# ---- A README example that must fail ----------------------------------------------

def _example_failure_impl(ctx):
    tc = ctx.attrs.toolchain[MojoToolchainInfo]
    refusal = _tool_os_refusal(ctx.attrs._tool, tc.os)
    if refusal:
        fail("{}: {}".format(ctx.label, refusal))
    for d in ctx.attrs.deps:
        if MojoInfo not in d:
            fail("{}: dep {} provides no MojoInfo (a mojo_library or an adopted library)".format(ctx.label, d.label))
    if ctx.attrs.expect == "":
        fail("{}: `expect` is empty, which every output holds".format(ctx.label))
    where = str(ctx.label.raw_target())
    closure = ctx.actions.tset(MojoPkgTSet, children = dep_closure(ctx))
    if not ctx.attrs.example.basename.endswith(".mojo"):
        fail("{}: `example` {} is not a .mojo file".format(ctx.label, ctx.attrs.example.short_path))
    stem = ctx.attrs.example.basename[:-len(".mojo")]
    marker = readme_file_test(
        ctx,
        tc,
        ctx.attrs._tool[RunInfo],
        ctx.attrs.example,
        stem,
        closure,
        link_tail(c_link(ctx)),
        run_args([], dep_system_libs(ctx.attrs.deps)),
        rerun_env(ctx),
        hang_limit_flags(where, ctx.attrs.test_hang_limit_s),
        TEST_OPT_LEVEL,
        expect = ctx.attrs.expect,
        data = data_map(ctx, where + ": readme_data", ctx.attrs.readme_data),
    )
    return [DefaultInfo(default_output = marker), rerun_info(ctx)]

_example_failure = rule(
    impl = _example_failure_impl,
    doc = "A README example that must fail: `example` compiled against `deps` and run as a README example's welded test is (tools/build/mojo/readme.bzl, readme_file_test); the target builds only when the run fails with `expect` in its output (the README tool's `expect-failure`), so a broken example is shown to go red naming its file and line. `readme_data` is staged as a mojo_library's is.",
    attrs = {
        "deps": attrs.list(attrs.dep(), default = []),
        "example": attrs.source(),
        "expect": attrs.string(),
        "readme_data": attrs.one_of(attrs.list(attrs.source()), attrs.dict(attrs.string(), attrs.source()), default = []),
        "toolchain": attrs.toolchain_dep(default = "toolchains//:mojo", providers = [MojoToolchainInfo]),
        "_tool": attrs.exec_dep(default = _README_TOOL, providers = [RunInfo]),
    } | HANG_LIMIT_ATTRS | RERUN_ATTRS,
)

mojo_readme_example_failure = declares_docs(_example_failure)
