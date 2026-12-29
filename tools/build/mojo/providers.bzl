"""Providers shared by the Mojo rules."""

def _include_arg(pkg):
    # One `-I` per precompiled package: the directory that holds exactly that
    # `.mojoc`. The artifact itself becomes an input of the action.
    return cmd_args(pkg, format = "-I{}", parent = 1)

def _pkg_arg(pkg):
    # The package file itself, one `--pkg=` each: what a check of the closure
    # reads (sbom.bzl). The artifact becomes an input of the action.
    return cmd_args(pkg, format = "--pkg={}")

# The transitive closure of precompiled packages a consumer must see. The
# compiler needs the FULL closure on `-I`, not only direct deps.
MojoPkgTSet = transitive_set(args_projections = {
    "include": _include_arg,
    "pkg": _pkg_arg,
})

MojoInfo = provider(fields = {
    # The definition `pkgs` was built with: this module as buck2 loaded it for
    # the BUILD file's cell. See mojo_pkg_children.
    "pkgs_def": provider_field(typing.Any, default = None),
    # C/C++ libraries (the prelude's MergedLinkInfo, e.g. from `cxx_library`)
    # that code in this package calls, with those of every package it depends
    # on: what a binary linking this package must also link. None when there
    # are none.
    "c_link": provider_field(typing.Any, default = None),
    # The import names of the packages this one lists in `deps`, sorted: its
    # direct dependencies, which a published package names in its run
    # requirements (tools/build/package/conda.bzl). Required, not defaulted:
    # a rule that forgot it would publish a package with no dependencies.
    "direct": provider_field(typing.Any),
    # What the library's conda package is (tools/build/package/conda.bzl):
    # `conda_name` is the published name, None when the library opted out
    # (`conda = False`) or is not a mojo_library; `conda_refusal` is why the
    # package cannot be built (native code, a `dlopen` system_libs.bzl lacks,
    # no tests, a dependency with no package), None when it can. `direct_conda` maps the import name of each
    # direct dependency to a struct(name, refusal) of the same two facts, which
    # is how a package names its requirements by their PUBLISHED names.
    "conda_name": provider_field(typing.Any, default = None),
    "conda_refusal": provider_field(typing.Any, default = None),
    "direct_conda": provider_field(typing.Any, default = {}),
    # The shared libraries the library opens at run time (`dlopen`,
    # tools/build/mojo/dlopen.bzl): a (soname, conda requirement) pair per
    # declared soname that tools/build/package/system_libs.bzl names, in
    # soname order. Its conda package requires each requirement.
    "dlopen": provider_field(typing.Any, default = []),
    # The sonames the library and every library of its closure open at run
    # time (their `dlopen`), each mapped to the sorted import names of the
    # libraries that declare it: {soname: [import name]}, {} for a closure
    # that opens none (dlopen.bzl, dlopen_closure).
    "opens": provider_field(typing.Any, default = {}),
    "import_name": provider_field(str),
    # The directories of the pinned shared libraries the library's code opens at run time, with those of every package it depends on
    # (tools/build/mojo/system_libs.bzl): what a test run that loads this package must find on its library path. Artifacts (directories) in the order
    # they were met, none twice; [] for a package with none.
    "system_libs": provider_field(typing.Any, default = []),
    # The native code of the library and its closure, a struct from
    # native_facts (tools/build/mojo/native_facts.bzl); None for a rule that
    # is not a mojo_library.
    "native": provider_field(typing.Any, default = None),
    "pkgs": provider_field(typing.Any),  # MojoPkgTSet
    # The package's README.md (the source artifact), None without one. Its
    # conda package installs it at share/doc/<conda name>/README.md
    # (tools/build/package/conda.bzl).
    "readme": provider_field(typing.Any, default = None),
})

MojoToolchainInfo = provider(fields = {
    # Static busybox: the shell and file utilities every action uses.
    "busybox": provider_field(typing.Any),
    # Directory: the unpacked compiler closure (bin/mojo, lib/, share/max,
    # CLOSURE_MANIFEST).
    "compiler": provider_field(typing.Any),
    # Directory: what the compile's link step runs, on linux: the unpacked
    # zig distribution (the C link driver). None on macOS, where the wrapper's
    # own `cc` mode runs the host's /usr/bin/cc.
    "link": provider_field(typing.Any),
    # macOS only: the host identities a compile may run on (`[komira_re]
    # darwin_macos_hosts`), each passed as `--macos-host=`; the wrapper
    # refuses any other host. Empty on linux.
    "macos_hosts": provider_field(typing.Any, default = []),
    # The link target: a zig -target triple on linux, the deployment target
    # (MACOSX_DEPLOYMENT_TARGET) on macOS.
    "cc_target": provider_field(str),
    # `--target-cpu` for every compile. Pinned, because the compiler's default
    # is the CPU of the machine the action runs on, which is not part of the
    # action key.
    "target_cpu": provider_field(str),
    # The compile wrapper every Mojo compile runs through (defs.bzl,
    # mojo_compile_cmd): the mojo_compile executable, tools/mojo_compile.zig
    # on Linux, tools/mojo_compile_macos.zig on macOS.
    "wrapper": provider_field(typing.Any),
    # The compile watchdog of the wrapper: kill a compile
    # whose process tree used no CPU for this long (0: off), sampling every
    # `watchdog_sample_secs`. None where the wrapper has no watchdog.
    "watchdog_idle_secs": provider_field(typing.Any, default = None),
    "watchdog_sample_secs": provider_field(typing.Any, default = None),
    # The gate (tools/build/run): `gate mojo` runs every gated test, `gate
    # step` every mutation step. An executable of the execution platform,
    # built by zig_exe behind its unit tests: run:gate on linux (static),
    # run:gate_darwin on darwin-arm64 (libSystem, as every macOS program).
    "gate": provider_field(typing.Any, default = None),
    # tools/build/mojo:act: copies the gated artifact, joins markers, runs the
    # run check of a binary and starts a built binary from outside its runnable
    # directory (`launch`) (act.zig).
    "act": provider_field(typing.Any),
    # Directory: only the shared libraries a built binary loads (a
    # `mojo_runtime`). A runnable binary carries a copy of it as lib/.
    "runtime": provider_field(typing.Any),
    # The operating system the compiled code runs on: "linux" or "darwin".
    # Rules that differ by platform (mojo_shared_lib: .so or .dylib, the link
    # flags that name and limit its symbols) read it here, so the target
    # platform is decided by the toolchain, never by a second attribute.
    "os": provider_field(str, default = "linux"),
    # The Mojo compiler package `compiler` and `runtime` are cut from, as its
    # pin in tools/build/platforms/table.bzl gives it (`mojo_compiler_pin`):
    # its version, the sha256 of the conda package and the URL it is
    # downloaded from. A program's SBOM names it (sbom.bzl).
    "mojo_sha256": provider_field(str),
    "mojo_url": provider_field(str),
    "mojo_version": provider_field(str),
})

# What a `zig_exe` was built for: zig's -target triple of the executable
# (`x86_64-linux-musl`, `aarch64-macos.11.0`). A rule that runs the
# executable in an action reads it to refuse, at analysis, one built for
# another operating system than the action's execution platform
# (readme.bzl, readme_gate).
ZigExeInfo = provider(fields = {
    "target": provider_field(str),
})

# A built binary that starts on its own: `run_dir` holds the binary and lib/,
# its runtime libraries, and `command` runs it from there with no launcher.
MojoRunnableInfo = provider(fields = {
    "binary": provider_field(str),  # the binary's file name inside run_dir
    "command": provider_field(typing.Any),  # cmd_args
    "run_dir": provider_field(typing.Any),  # artifact (directory)
})

# A mojo_binary's program as a shared library, for packaging (komira//tools/build/package).
MojoProgramInfo = provider(fields = {
    "name": provider_field(str),  # the program's name: bin/<name>, lib<name>.so
    "shared": provider_field(typing.Any),  # artifact lib<name>.so
    "runtime": provider_field(typing.Any),  # artifact: directory of runtime libraries
    "target_cpu": provider_field(str),  # the CPU the program was compiled for
    "helpers": provider_field(typing.Any, default = {}),  # {file name: artifact}, bin/<name> in a bundle (helpers.bzl)
})


def mojo_pkg_children(ctx, infos):
    """The `pkgs` of each MojoInfo in `infos`, as children of a MojoPkgTSet of this module.

    buck2 keys a .bzl module by the cell of the BUILD file that loads it, so a
    target in a consuming repository's own cell and a target in the `komira`
    cell get two MojoPkgTSet definitions, and a transitive set refuses
    children of another definition. The packages of a closure built with
    another definition are re-wrapped here as a chain of this definition, in
    their original order and without repeating one already taken from an
    earlier dependency; a closure built with this definition is passed
    through, so a build where every package is in one cell creates exactly the
    sets it always did.
    """
    children = []
    seen = {}
    for info in infos:
        if info.pkgs_def == MojoPkgTSet:
            children.append(info.pkgs)
            continue
        pkgs = []
        for pkg in info.pkgs.traverse():
            key = str(pkg)
            if key not in seen:
                seen[key] = True
                pkgs.append(pkg)
        chain = None
        for pkg in reversed(pkgs):
            chain = ctx.actions.tset(MojoPkgTSet, value = pkg, children = [chain] if chain else [])
        if chain:
            children.append(chain)
    return children

# The test files a target runs as tests, as the build graph resolved them: a
# mojo_library's `test_srcs` (each built and run alone) and a mojo_test's
# `main` (its binary runs `main` only: the other `srcs` are modules `main`
# imports). The source artifacts themselves, not paths: the test_weld lint
# (tools/build/lint/test_weld.bzl) asks Buck2 where each file is, so an entry
# naming a file of another package (a label, e.g. an export_file) counts for
# that file and never for a same-named one of this package. A generated
# source (a target's output) is no file of the tree and is left out. A test
# counts as welded by what the rule received, however the BUCK file spelt it.
WeldedTestsInfo = provider(fields = {
    "srcs": provider_field(list[Artifact]),
})

# The directories of shared libraries the runs of a target are given as
# `--lib-dir` (system_libs.bzl), as the rule resolved them: for a mojo_library
# its own `lib_dirs`, those its `deps` carry and those its `test_deps` carry,
# which its MojoInfo.system_libs leaves out; for a mojo_test and a
# mojo_shared_lib those of `deps`; for an adopted library those of `lib` and
# `deps`. The graph check libkomira_engine_free
# (tools/build/selftest/graph/libkomira_loads.zig) reads it.
MojoRunLibsInfo = provider(fields = {
    "dirs": provider_field(list[Artifact]),
})

# The hand-written and generated sources of a Mojo library and of every
# library its `deps` reach, as {import name: struct}: `dir`, the staged
# directory whose name is the import name (a compile names the sources
# `<import name>/<file>` in its line tables); `gen`, the paths in it of the
# generated ones; `repo`, its repository directory (ending in `/`, or empty);
# `package`, the repository directory of the package that owns them. A linked
# coverage run (coverage_linked.bzl) reads it. A library with no source of the
# repository (a bare proto library) returns none.
MojoSourcesInfo = provider(fields = {
    "libs": provider_field(typing.Any),
})

def welded_tests_info(srcs):
    """WeldedTestsInfo of `srcs`, the test source artifacts a target runs."""
    return WeldedTestsInfo(srcs = [s for s in srcs if s.is_source])
