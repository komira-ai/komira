"""The runs of the Mojo task examples (docs/design/task_examples_languages.md, section 4).

`mojo_task_examples(name, files, display, package, stores = {})` declares one
`mojo_task_example` per task directory of `files` (the tree package's
`glob(["*/**"], ...)`), named as the directory, and one per probe,
`<task>__probe_<name>`. A run reads only its own task directory: the
filegroup `<task>__files`, the files of `files` under it, so a change to one
task directory reaches that directory's runs and no other (the whole tree is
the pages check's). It also declares `name`, a `ci_aggregate`
(tools/build/ci/aggregate.bzl) of them all, so none is a root of the check
set and adding or removing a task directory adds or deletes no root file.

`package` names the Mojo package the examples import, `komira`: each run
compiles against `//src/<package>:<package>`, the package as the build holds
it once its own tests passed, with the shared library it opens beside it
(its `lib_dirs`). A package that is not one of the release's
(`PACKAGES` of release/readme_e2e/packages.bzl) is refused when the BUCK
file loads, so no tree shows examples of a library a reader cannot install.

Each run has a macOS twin, the same run built and run on a farm Mac, named
`<run>_macos_arm64` (`macos_twin`), configured for darwin-arm64 alone and
reading the same `<task>__files`; `<name>_macos_arm64` is the `ci_aggregate`
of the twins. The twins are left out of the check set
(tools/build/ci/rules.bzl, EXCLUDED): no pull request builds them, and
release-macos.yml builds the aggregate after the merge.

`mojo_task_example` is one run: the program of `task` (`example.mojo`) or of
`probe` (`<task>/<name>`, `probe_<name>.mojo`) in `tree` (a target whose
output is a directory of task directories), compiled and run by the README
examples tool's `run-task-example` (tools/build/readme_examples,
task_example.zig) in one build action:

  - the compile: `mojo build` of the program against `deps` (their closure on
    `-I`, their C libraries linked), at the optimization level of the welded
    tests, as a README example of a library is built (readme.bzl);
  - the run: the gate that runs every welded test (`gate mojo`,
    tools/build/run), which starts the program in an empty folder, with each
    `--lib-dir` of the packages' shared libraries;
  - the judgement: the example's output held to its `expected_output.txt`
    byte for byte; a probe's raised message held to its
    `probe_<name>.error.txt`; a program that does not compile named by the
    compiler's first error.

With `store`, an executable (a target with a `RunInfo`) that serves S3 and Azure
Blob from the files under a root folder, the run starts it beside the program:
Mojo has no HTTP server, so an example that reads from an object store cannot
start one itself. The tool starts it as `<store> --root <the folder the gate
runs the program from>`, reads the one line of space-separated endpoints it
prints, and passes each endpoint to the program as one argument, in order;
the store is killed when the run ends. A store that does not print its
endpoints is the run's verdict. On macOS such a run binds sockets on a farm job that
may (access.bzl, `macos_loopback`), as a library with `access = ["loopback"]`
does. `stores` of `mojo_task_examples` maps a task
directory's name to the target of its store: each run of that task, its
example and each probe, Linux and macOS, gets it; a name that is no task
directory is refused when the BUCK file loads.

Its output, `<name>.pass`, exists only when the run passed. With
`expect_failure`, it passes only when the run's verdict is exactly that line:
the package's `refuses_*` targets, which prove the run can fail.
"""

load(":access.bzl", "macos_loopback")
load(":compile.bzl", "c_link", "dep_closure", "link_tail", "mojo_compile_cmd")
load(":opt_level.bzl", "TEST_OPT_LEVEL", "opt_level_args")
load(":providers.bzl", "MojoInfo", "MojoPkgTSet", "MojoToolchainInfo")
load(":system_libs.bzl", "dep_system_libs", "lib_dir_args")
load(":test_limit.bzl", "HANG_LIMIT_ATTRS", "hang_limit_flags")
load("@komira//release/readme_e2e:packages.bzl", "PACKAGES")
load("@komira//tools/build/bench_salt:bench_salt.bzl", "salted")
load("@komira//tools/build/ci:aggregate.bzl", "ci_aggregate")
load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/platforms:defs.bzl", "DARWIN_ARM64", "LINUX_X86_64")
load("@komira//tools/build/readme_examples:task_pages.bzl", "probe_target", "task_dirs", "task_probes")

# The suffix of a run's macOS twin.
MACOS_TWIN_SUFFIX = "_macos_arm64"

def macos_twin(run):
    """The name of the macOS twin of the run named `run`."""
    return run + MACOS_TWIN_SUFFIX

def _impl(ctx):
    label = str(ctx.label.raw_target())
    if ctx.attrs.access_refusal:
        fail(ctx.attrs.access_refusal)
    if (ctx.attrs.task == None) == (ctx.attrs.probe == None):
        fail("{}: name exactly one of task and probe".format(label))
    if ctx.attrs.expect_failure == "":
        fail("{}: `expect_failure` is empty; a verdict is one line naming a file".format(label))
    for d in ctx.attrs.deps:
        if MojoInfo not in d:
            fail("{}: dep {} provides no MojoInfo (a mojo_library or an adopted library)".format(label, d.label.raw_target()))
    tc = ctx.attrs.toolchain[MojoToolchainInfo]
    closure = ctx.actions.tset(MojoPkgTSet, children = dep_closure(ctx))

    # The compile of a README example (readme.bzl, compile.bzl's
    # _build_executable), up to the program and its output: the tool adds the
    # source root, the program and `-o`.
    build = mojo_compile_cmd(
        tc,
        [
            "build",
            opt_level_args(ctx.label, TEST_OPT_LEVEL, "mojo_build_test", None),
            "--target-cpu",
            tc.target_cpu,
            closure.project_as_args("include"),
        ],
        link_tail = link_tail(c_link(ctx)),
    )
    compile, compile_in = ctx.actions.write("compile.cmd", build, allow_args = True, with_inputs = True)

    # The object store stand-in's command, as words (task_example.zig --store).
    store_flag = []
    store_in = []
    if ctx.attrs.store != None:
        store_cmd, store_hidden = ctx.actions.write("store.cmd", cmd_args(ctx.attrs.store[RunInfo]), allow_args = True, with_inputs = True)
        store_flag = ["--store", store_cmd]
        store_in = [store_hidden]

    # The gate of every welded test (test_runtime.bzl, gate_mojo), up to the
    # label: the tool adds the label, the test, its marker and --stdout.
    gate = cmd_args(
        tc.gate,
        "mojo",
        "--busybox",
        tc.busybox,
        "--runtime-lib",
        cmd_args(tc.compiler, format = "{}/lib"),
        hang_limit_flags(label, ctx.attrs.test_hang_limit_s),
    )
    run, run_in = ctx.actions.write("run.cmd", gate, allow_args = True, with_inputs = True)

    work = ctx.actions.declare_output("work", dir = True)
    out = ctx.actions.declare_output(ctx.label.name + ".pass")
    which = ["--task", ctx.attrs.task] if ctx.attrs.task != None else ["--probe", ctx.attrs.probe]
    ctx.actions.run(
        cmd_args(
            ctx.attrs._tool[RunInfo],
            "run-task-example",
            "--tree",
            ctx.attrs.tree[DefaultInfo].default_outputs[0],
            "--display",
            ctx.attrs.display,
            which,
            "--compile",
            compile,
            "--run",
            run,
            "--work",
            work.as_output(),
            "--out",
            out.as_output(),
            lib_dir_args(dep_system_libs(ctx.attrs.deps)),
            ["--expect-failure", ctx.attrs.expect_failure] if ctx.attrs.expect_failure != None else [],
            store_flag,
            hidden = [compile_in, run_in] + store_in,
        ),
        env = salted(),
        category = "mojo_task_example",
    )
    return [DefaultInfo(default_output = out, sub_targets = {"work": [DefaultInfo(default_output = work)]})]

_mojo_task_example = rule(
    impl = _impl,
    doc = "One Mojo task example, or one of its probes, compiled against `deps`, run through the gate from an empty folder and held to its expected output (task_examples.bzl). Its output exists only when the run passed; with `expect_failure`, only when it failed with exactly that line.",
    attrs = {
        "access_refusal": attrs.string(default = "", doc = "Why the run cannot be placed on a macOS job that may bind sockets, which a run with a store needs (access.bzl); the analysis fails with it."),
        "deps": attrs.list(attrs.dep(), doc = "The Mojo packages the program may import."),
        "display": attrs.string(doc = "The tree's directory from the repository root, which every verdict names the files under."),
        "expect_failure": attrs.option(attrs.string(), default = None, doc = "The one verdict line the run must fail with."),
        "probe": attrs.option(attrs.string(), default = None, doc = "`<rank>-<slug>/<name>`: the probe `probe_<name>.mojo` of the task directory."),
        "store": attrs.option(attrs.exec_dep(providers = [RunInfo]), default = None, doc = "An executable that serves S3 and Azure Blob from the files under the run directory, for a program with no HTTP server of its own: it is started as `<store> --root <run directory>`, prints one line of space-separated endpoints and serves until killed, and each endpoint reaches the program as one argument, in order."),
        "task": attrs.option(attrs.string(), default = None, doc = "`<rank>-<slug>`: the task directory whose `example.mojo` runs."),
        "toolchain": attrs.toolchain_dep(default = "toolchains//:mojo", providers = [MojoToolchainInfo]),
        "tree": attrs.dep(doc = "A target whose output is a directory holding the task directory."),
        "_tool": attrs.exec_dep(default = "komira//tools/build/readme_examples:tool", providers = [RunInfo]),
    } | HANG_LIMIT_ATTRS,
)

def _example(macos = False, **kwargs):
    if macos:
        # A run with a store binds sockets on loopback: on macOS it runs on
        # a farm job that may (access.bzl, `macos_loopback`).
        extra = []
        if kwargs.get("store") != None:
            loopback = macos_loopback("//{}:{}".format(native.package_name(), kwargs["name"]))
            extra = loopback.constraints
            kwargs["access_refusal"] = loopback.refusal
        _mojo_task_example(
            exec_compatible_with = DARWIN_ARM64 + extra,
            target_compatible_with = DARWIN_ARM64,  # komira-limit:mojo-task-examples-macos-arm64
            **kwargs
        )
    else:
        _mojo_task_example(exec_compatible_with = LINUX_X86_64, **kwargs)

def _mojo_task_example_macro(name, macos_twin_too = False, **kwargs):
    """One run named `name`; with `macos_twin_too`, its macOS twin as well."""
    _example(name = name, **kwargs)
    if macos_twin_too:
        _example(name = macos_twin(name), macos = True, **kwargs)

mojo_task_example = declares_docs(_mojo_task_example_macro)

def package_deps(package):
    """The Mojo package a tree's examples import, as `deps`; refused unless
    the release publishes it (release/readme_e2e/packages.bzl)."""
    if package not in PACKAGES:
        fail("mojo_task_examples: `{}` is not a package of release/readme_e2e/packages.bzl, so a reader cannot install what its examples import".format(package))
    return ["//src/{0}:{0}".format(package)]

def _mojo_task_examples_macro(name, files, display, package, stores = {}):
    """One run per task directory and per probe of `files`, their macOS
    twins, and the aggregates of each (see the module's doc). `stores` maps a
    task directory's name to the object store stand-in its runs start."""
    dirs = task_dirs(files)
    for s in stores:
        if s not in dirs:
            fail("mojo_task_examples: `stores` names `{}`, which is no task directory of `files`".format(s))
    deps = package_deps(package)
    runs = []
    for t in dirs:
        native.filegroup(
            name = t + "__files",
            srcs = [f for f in files if f.split("/")[0] == t],
        )
        runs.append(struct(name = t, task = t, probe = None, tree = ":" + t + "__files", store = stores.get(t)))
    for p in task_probes(files, ".mojo"):
        runs.append(struct(name = probe_target(p), task = None, probe = p, tree = ":" + p.split("/")[0] + "__files", store = stores.get(p.split("/")[0])))
    for r in runs:
        for macos in (False, True):
            _example(
                name = macos_twin(r.name) if macos else r.name,
                macos = macos,
                deps = deps,
                display = display,
                task = r.task,
                probe = r.probe,
                tree = r.tree,
                store = r.store,
            )
    ci_aggregate(name = name, deps = [":" + r.name for r in runs])
    ci_aggregate(
        name = macos_twin(name),
        deps = [":" + macos_twin(r.name) for r in runs],
        target_compatible_with = DARWIN_ARM64,  # komira-limit:mojo-task-examples-macos-arm64
    )

mojo_task_examples = declares_docs(_mojo_task_examples_macro)
