"""Hermetic Node.js for tests: `node_dist`, `npm_package`, `node_test`,
`esbuild_bundle`, `c_shared_lib`, `node_binding_test`, `npm_install_test` and
`node_addon` (README.md).

`node_dist` unpacks a sha256-pinned Node.js release archive (linux-x64, or
darwin-arm64 run by the macOS `act`) into a directory holding `bin/node`,
`include/node` (the Node-API headers) and the licence, and fails unless that
`node` runs and reports the pinned version. With `foreign` (an archive for
another platform, which no action here can run) it does not run `node`: it
fails unless `bin/node` is an executable of that format and
`include/node/node_version.h` states the pinned version.
`npm_package` unpacks one sha256-pinned npm tarball after checking its
registry integrity (`sha512-<base64>`) and the top-level `name` and `version`
of its `package.json`, which the pinned `node` parses. `node_test` runs one script with the pinned `node` as a build
action; its output exists only if the script passed, so building the target
is running the test. `node_binding_test`, which runs `node --test` the same
way, also returns NodeTestInfo (providers.bzl), so a rule that must tell a
test from another target without building it can. `npm_install_test` installs built npm tarballs with
the pinned npm into an empty project, offline and with no install script,
and runs `node --test` there, once per pinned Node.js line. `esbuild_bundle` bundles an entry module, its sibling
sources and npm packages into one file with the pinned esbuild.
`c_shared_lib` builds C sources into a shared library with the pinned zig:
symbols it does not define (a Node-API addon's `napi_*`) stay undefined, and
the program that loads it resolves them; its loader check fails the build
when a symbol other than a Node-API addon's `napi_*` and `node_api_*` is
left so. It links for the linux x86_64 row,
or with `target_os = True` for the target platform's OS (Mach-O on macOS; a
Node addon's `.node` keeps its name there).

`node` runs with `LD_LIBRARY_PATH` naming the dist's `native_libs` (the C++
runtime it links, from the pinned conda-forge packages) and an environment of
`LC_ALL=C`, `TZ=UTC0`, `HOME` and `TMPDIR` in the action's scratch directory,
and nothing else (`env -i`): no `NODE_OPTIONS`, no `NODE_PATH`. esbuild runs
with an empty environment.

Every action runs on the linux x86_64 execution platform (the macros set
`exec_compatible_with`) but a macOS `node_dist` and a macOS
`npm_install_test`, which name the darwin-arm64 one and the macOS build of
`node_act` (`act`), since they run the macOS `node`; none runs a shell: the actions are `node_act`
(tools/build/node_tools) and, for `c_shared_lib`, the pinned zig through
`zig_launch` and `native_so` (tools/build/native). Sources an action reads are
copied under buck-out first: a source file's path differs between a standalone
checkout and a repository mounting komira as a cell, and so would the action's
digest.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/mojo:test_runtime.bzl", "data_map")
load("@komira//tools/build/node:providers.bzl", "NodeTestInfo")
load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")
load("@komira//tools/build/platforms:table.bzl", "row")
load("@komira//tools/build/rerun:rerun.bzl", "RERUN_ATTRS", "rerun_env", "rerun_info")

NodeDistInfo = provider(
    doc = "An unpacked Node.js: its root directory (`bin/node`, `include/node`) and the libraries `node` loads beyond glibc.",
    fields = {
        "root": provider_field(Artifact),
        "version": provider_field(str),
        # A directory whose `lib/` holds libstdc++.so.6 and libgcc_s.so.1 (none
        # for a macOS node, which links only the system's libraries); an empty
        # directory for a dist of another platform (`foreign`).
        "native_libs": provider_field(Artifact),
    },
)

NpmPackageInfo = provider(
    doc = "An unpacked npm package and the closure of its deps, by package name.",
    fields = {
        "name": provider_field(str),
        "version": provider_field(str),
        # {package name: (version, unpacked directory)}, this package included.
        "closure": provider_field(dict),
    },
)

def _out(dep):
    return dep[DefaultInfo].default_outputs[0]

def _closure(where, deps):
    """{package name: (version, directory)} over `deps` and theirs; a package at two versions fails analysis."""
    closure = {}
    for d in deps:
        for k, v in d[NpmPackageInfo].closure.items():
            if k in closure and closure[k][0] != v[0]:
                fail("{}: {} is pinned at {} and at {} in its deps".format(where, k, closure[k][0], v[0]))
            closure[k] = v
    return closure

# ---- node_dist ---------------------------------------------------------------

# `node_act dist` keeps bin/node, include/node and LICENSE of the archive's top
# directory (npm, npx, corepack and their lib/node_modules are left out: no
# action installs with them), then runs that node, which must print v<version>.
# With `foreign` it runs nothing: it reads bin/node's executable header and the
# version include/node/node_version.h states.

# The default `act`: the linux node_act, whose dist needs `native_libs`.
_LINUX_ACT = "komira//tools/build/node_tools:node_act"

def _node_dist_impl(ctx):
    where = str(ctx.label.raw_target())
    foreign = ctx.attrs.foreign
    if foreign and ctx.attrs.native_libs:
        fail("{}: native_libs is for the node that runs here; a foreign dist is not run and has none".format(where))
    if not foreign and not ctx.attrs.native_libs and str(ctx.attrs.act.label.raw_target()) == _LINUX_ACT:
        fail("{}: native_libs is empty: name the directory whose lib/ holds the libraries node links, or set foreign".format(where))
    out = ctx.actions.declare_output("node", dir = True)
    cmd = cmd_args(
        ctx.attrs.act[RunInfo],
        "dist",
        "--archive",
        _out(ctx.attrs.archive),
        "--out",
        out.as_output(),
        "--top",
        ctx.attrs.top,
        "--version",
        ctx.attrs.version,
    )
    if foreign:
        cmd.add("--foreign", foreign)
        libs = ctx.actions.copied_dir("native_libs", {})
    else:
        if ctx.attrs.native_libs != None:
            libs = _out(ctx.attrs.native_libs)
        else:
            # A macOS node run by the macOS act: the action names a library
            # directory all the same, one whose lib/ holds no library.
            none = ctx.actions.write("no_native_libs.txt", "this node links only the system's libraries\n")
            libs = ctx.actions.copied_dir("no_native_libs", {"lib/README": none})
        cmd.add("--libs", libs)
    ctx.actions.run(cmd, category = "node_dist")
    return [
        DefaultInfo(
            default_output = out,
            sub_targets = {"include": [DefaultInfo(default_output = out.project("include/node"))]},
        ),
        NodeDistInfo(root = out, version = ctx.attrs.version, native_libs = libs),
    ]

_node_dist = rule(
    impl = _node_dist_impl,
    doc = "A Node.js release archive (`.tar.gz`, linux-x64 or darwin-arm64) reduced to `bin/node`, `include/node` and `LICENSE`; fails unless that `node` runs and prints `v<version>`. The sub-target `[include]` is the Node-API header directory. A macOS archive run on macOS names the darwin-arm64 execution platform and `act` the macOS build of node_act, and has no `native_libs`. With `foreign = \"macho-arm64\"` (a darwin-arm64 archive unpacked on linux, where no action runs it) it takes no `native_libs`, runs nothing, and fails unless `bin/node` is a Mach-O 64-bit arm64 executable and `include/node/node_version.h` states `version`.",
    attrs = {
        # node_act built for the execution platform: the macOS build for a macOS archive.
        "act": attrs.exec_dep(default = "komira//tools/build/node_tools:node_act", providers = [RunInfo]),
        # A pinned_file holding the `.tar.gz`.
        "archive": attrs.dep(),
        # The executable format of an archive built for another platform
        # (`macho-arm64`); the dist is checked, not run.
        "foreign": attrs.option(attrs.enum(["macho-arm64"]), default = None),
        # A directory whose lib/ holds the libraries node links beyond glibc;
        # required unless `foreign` is set or `act` is not the linux node_act
        # (a macOS node links only the system's).
        "native_libs": attrs.option(attrs.dep(), default = None),
        # The archive's single top directory.
        "top": attrs.string(),
        "version": attrs.string(),
    },
)

# ---- npm_package -------------------------------------------------------------

# Reads package.json with JSON.parse, as npm does, and requires its top-level
# `name` and `version` to be the pinned strings: a nested key, another type
# (`"version": 1`) or a missing key is refused. argv: the file, the text that
# starts the error, the name, the version.
_PACKAGE_JSON_JS = """
const [file, where, name, version] = process.argv.slice(1);
const top = JSON.parse(require('fs').readFileSync(file, 'utf8'));
for (const [key, want] of [['name', name], ['version', version]]) {
    if (top[key] !== want) {
        console.error(`${where} does not state "${key}":"${want}" at its top level; its top-level "${key}" is ${JSON.stringify(top[key]) ?? 'absent'}`);
        process.exit(1);
    }
}
"""

# `node_act npm-package` checks the tarball's sha512 against the integrity,
# unpacks its `package/` directory, checks the name and version its
# package.json states (with the pinned node and _PACKAGE_JSON_JS; the node's
# failure fails the action) and, with an executable named, that it runs and
# prints the version.

def _npm_package_impl(ctx):
    if ctx.attrs.exe == "":
        fail("{}: exe is empty: name the package's executable, or leave exe out".format(ctx.label.raw_target()))
    out = ctx.actions.declare_output("package", dir = True)
    dist = ctx.attrs._node[NodeDistInfo]
    ctx.actions.run(
        cmd_args(
            ctx.attrs._node_act[RunInfo],
            "npm-package",
            "--tarball",
            _out(ctx.attrs.tarball),
            "--out",
            out.as_output(),
            "--name",
            ctx.attrs.package,
            "--version",
            ctx.attrs.version,
            "--integrity",
            ctx.attrs.integrity,
            "--exe",
            ctx.attrs.exe or "-",
            "--node",
            dist.root,
            "--libs",
            dist.native_libs,
            "--js",
            _PACKAGE_JSON_JS,
        ),
        category = "npm_package",
    )
    closure = _closure(str(ctx.label.raw_target()), ctx.attrs.deps)
    if ctx.attrs.package in closure:
        fail("{}: {} is in its own deps".format(ctx.label.raw_target(), ctx.attrs.package))
    closure[ctx.attrs.package] = (ctx.attrs.version, out)
    return [
        DefaultInfo(default_output = out),
        NpmPackageInfo(name = ctx.attrs.package, version = ctx.attrs.version, closure = closure),
    ]

_npm_package = rule(
    impl = _npm_package_impl,
    doc = "One npm tarball's `package/` directory, unpacked after its sha512 is checked against `integrity` (the registry's `dist.integrity`); fails unless its package.json's top-level `name` and `version` are `package` and `version` (parsed by the pinned `node`), and, with `exe`, unless that file of the package runs and prints `version`. `deps` are the packages it imports.",
    attrs = {
        "deps": attrs.list(attrs.dep(providers = [NpmPackageInfo]), default = []),
        # A path in the package of an executable whose `--version` is `version`.
        "exe": attrs.option(attrs.string(), default = None),
        "integrity": attrs.string(),
        # The npm package name, scope included (`@esbuild/linux-x64`).
        "package": attrs.string(),
        # A pinned_file holding the `.tgz`.
        "tarball": attrs.dep(),
        "version": attrs.string(),
        "_node_act": attrs.exec_dep(default = "komira//tools/build/node_tools:node_act", providers = [RunInfo]),
        "_node": attrs.exec_dep(providers = [NodeDistInfo], default = "komira//third_party/node:node"),
    },
)

# ---- node_test ---------------------------------------------------------------

def _stage(ctx, where, sources):
    """The directory a node test runs from: `sources` at their package paths, `data` at its destinations, the npm closure of `deps` under node_modules."""
    staged = {}
    for s in sources:
        if s.short_path in staged:
            fail("{}: {} is listed twice".format(where, s.short_path))
        staged[s.short_path] = s
    for dest, a in data_map(ctx, where + ": data", ctx.attrs.data).items():
        if dest in staged:
            fail("{}: data destination {} is also a source".format(where, dest))
        staged[dest] = a
    for k, v in _closure(where, ctx.attrs.deps).items():
        if "node_modules/" + k in staged:
            fail("{}: data destination node_modules/{} is also a package of deps".format(where, k))
        staged["node_modules/" + k] = v[1]
    return ctx.actions.copied_dir(ctx.label.name + ".srcs", staged)

# `node_act node-test` runs node on the staged script. With `expect` "pass"
# the script must exit 0; with "fail" it must exit non-zero with the expected
# text on stderr.

def _node_test_impl(ctx):
    dist = ctx.attrs.node[NodeDistInfo]
    where = str(ctx.label.raw_target())
    if ctx.attrs.expect_error == "":
        fail("{}: expect_error is empty: name the text the script must print on stderr, or leave expect_error out".format(where))
    root = _stage(ctx, where, [ctx.attrs.src] + ctx.attrs.srcs)
    out = ctx.actions.declare_output(ctx.label.name + ".pass")
    ctx.actions.run(
        cmd_args(
            ctx.attrs._node_act[RunInfo],
            "node-test",
            "--node",
            dist.root,
            "--libs",
            dist.native_libs,
            "--out",
            out.as_output(),
            # The staged directory, not a projection of the script in it: a
            # projection would bring only the script to the worker.
            "--dir",
            root,
            "--script",
            ctx.attrs.src.short_path,
            "--expect",
            "pass" if ctx.attrs.expect_error == None else "fail",
            "--error",
            ctx.attrs.expect_error if ctx.attrs.expect_error != None else "-",
            "--",
            ctx.attrs.args,
        ),
        env = rerun_env(ctx),
        category = "node_test",
    )
    return [DefaultInfo(default_output = out), rerun_info(ctx)]

_node_test = rule(
    impl = _node_test_impl,
    doc = "Runs `src` with the pinned `node` as a build action; the output (`<name>.pass`) exists only if it passed: exit 0, or, with `expect_error`, a non-zero exit whose stderr holds that text. `srcs` are staged next to `src` at their package paths, `data` ({dest: source}) at `dest`, and the closure of the npm packages in `deps` under `node_modules/<package>`, where node resolves a bare import from the script; `args` are the script's arguments.",
    attrs = {
        "args": attrs.list(attrs.arg(), default = []),
        "data": attrs.dict(attrs.string(), attrs.source(), default = {}),
        "deps": attrs.list(attrs.dep(providers = [NpmPackageInfo]), default = []),
        "expect_error": attrs.option(attrs.string(), default = None),
        "node": attrs.exec_dep(providers = [NodeDistInfo], default = "komira//third_party/node:node"),
        "src": attrs.source(),
        "srcs": attrs.list(attrs.source(), default = []),
        "_node_act": attrs.exec_dep(default = "komira//tools/build/node_tools:node_act", providers = [RunInfo]),
    } | RERUN_ATTRS,
)

# ---- node_binding_test -------------------------------------------------------

# `node_act binding-test` runs `node --test` over the staged test files and
# requires a TAP summary of tests that ran, all passed, none skipped; with
# `covered_srcs`, also an lcov record of each, and 99% of their lines and of
# their branches covered.

def _node_binding_test_impl(ctx):
    dist = ctx.attrs.node[NodeDistInfo]
    where = str(ctx.label.raw_target())
    if len(ctx.attrs.srcs) == 0:
        fail("{}: srcs is empty: name the test files node --test runs".format(where))
    root = _stage(ctx, where, ctx.attrs.srcs + ctx.attrs.covered_srcs)
    out = ctx.actions.declare_output(ctx.label.name + ".pass")
    covers = []
    for s in ctx.attrs.covered_srcs:
        covers += ["--cover", s.short_path]
    ctx.actions.run(
        cmd_args(
            ctx.attrs._node_act[RunInfo],
            "binding-test",
            "--node",
            dist.root,
            "--libs",
            dist.native_libs,
            "--out",
            out.as_output(),
            "--dir",
            root,
            covers,
            "--",
            [s.short_path for s in ctx.attrs.srcs],
        ),
        env = rerun_env(ctx),
        category = "node_binding_test",
    )
    return [DefaultInfo(default_output = out), rerun_info(ctx), NodeTestInfo(srcs = ctx.attrs.srcs)]

_node_binding_test = rule(
    impl = _node_binding_test_impl,
    doc = "Runs the test files `srcs` (`.mjs`, `.js`, `.ts` or `.mts` using `node:test`; node strips a TypeScript file's types) with the pinned `node --test` as a build action; the output (`<name>.pass`) exists only if node exited 0 and its TAP summary reports tests that all passed with none skipped or todo. `covered_srcs` are the sources the tests import, staged at their package paths beside them and measured: every one must be loaded, and their lines and branches together must each be at least 99% covered. `data` ({dest: source}, a build output allowed, a built `.node` addon for one) is staged at `dest` and the closure of the npm packages in `deps` under `node_modules/<package>`.",
    attrs = {
        "covered_srcs": attrs.list(attrs.source(), default = []),
        "data": attrs.dict(attrs.string(), attrs.source(), default = {}),
        "deps": attrs.list(attrs.dep(providers = [NpmPackageInfo]), default = []),
        "node": attrs.exec_dep(providers = [NodeDistInfo], default = "komira//third_party/node:node"),
        "srcs": attrs.list(attrs.source()),
        "_node_act": attrs.exec_dep(default = "komira//tools/build/node_tools:node_act", providers = [RunInfo]),
    } | RERUN_ATTRS,
)

# ---- npm_install_test --------------------------------------------------------

# `node_act install-test` copies the staged `data` into an empty project in
# its scratch directory and the tarballs into its tarballs/; writes the
# project's package.json, which depends on `install` alone and makes every
# other tarball an override of the package its package.json names; runs the
# pinned npm there (`install --offline --ignore-scripts --engine-strict`);
# refuses a package that npm's package-lock.json says has an install script;
# then runs `node --test` over `test_files` in the project and passes as a
# node_binding_test does. One action per Node.js line of `nodes`.

def _npm_install_test_impl(ctx):
    where = str(ctx.label.raw_target())
    if len(ctx.attrs.test_files) == 0:
        fail("{}: test_files is empty: name the test files node --test runs".format(where))
    if len(ctx.attrs.nodes) == 0:
        fail("{}: nodes is empty: name the Node.js lines the package is installed on".format(where))
    staged = data_map(ctx, where + ": data", ctx.attrs.data)
    for t in ctx.attrs.test_files:
        if t not in staged:
            fail("{}: test {} is not a destination of data".format(where, t))
    for dest in staged:
        if dest in ("package.json", "package-lock.json", ".npmrc") or dest.split("/")[0] in ("node_modules", "tarballs"):
            fail("{}: data destination {} is the project's own: install-test writes package.json and tarballs/, npm writes package-lock.json and node_modules/ and would read .npmrc".format(where, dest))
    root = ctx.actions.copied_dir(ctx.label.name + ".srcs", staged)
    npm = ctx.attrs.npm[NpmPackageInfo]
    tarballs = []
    for t in ctx.attrs.tarballs:
        tarballs += ["--tarball", t]
    markers = {}
    for n in ctx.attrs.nodes:
        dist = n[NodeDistInfo]
        line = "node_" + dist.version.split(".")[0]
        if line in markers:
            fail("{}: nodes names two Node.js {} releases".format(where, dist.version.split(".")[0]))
        out = ctx.actions.declare_output("{}.{}.pass".format(ctx.label.name, line))
        ctx.actions.run(
            cmd_args(
                ctx.attrs.act[RunInfo],
                "install-test",
                "--node",
                dist.root,
                "--libs",
                dist.native_libs,
                "--npm",
                npm.closure[npm.name][1],
                "--out",
                out.as_output(),
                # The staged directory, not projections of the files in it.
                "--dir",
                root,
                "--install",
                ctx.attrs.install,
                tarballs,
                "--",
                ctx.attrs.test_files,
            ),
            env = rerun_env(ctx),
            category = "npm_install_test",
            identifier = line,
        )
        markers[line] = out
    return [
        DefaultInfo(
            default_outputs = markers.values(),
            sub_targets = {k: [DefaultInfo(default_output = v)] for k, v in markers.items()},
        ),
        rerun_info(ctx),
    ]

_npm_install_test = rule(
    impl = _npm_install_test_impl,
    doc = "Installs the npm tarball `install` with the pinned npm (`npm install --offline --ignore-scripts --engine-strict`) into an empty project that depends on it alone, with `tarballs` as the packages npm resolves the names their package.json give to (every other dependency, a platform package or a peer, comes from them, so nothing reaches a registry), then runs the test files `test_files` (destinations of `data`, staged in the project with the fixtures, `.mjs`, `.cjs`, `.js`, `.ts`, `.cts` or `.mts`) with `node --test` from the project, so they import the package by its name. One build action per Node.js of `nodes`, each with its output `<name>.node_<major>.pass` (the sub-target `[node_<major>]`), which exists only if the npm install exited 0, no installed package has an install script (as npm's package-lock.json says, `hasInstallScript`; --ignore-scripts kept it from running), and the TAP summary reports tests that all passed with none skipped or todo. On macOS the test names the darwin-arm64 execution platform, macOS `nodes` and the macOS build of node_act as `act`.",
    attrs = {
        # node_act built for the execution platform: the macOS build on macOS.
        "act": attrs.exec_dep(default = "komira//tools/build/node_tools:node_act", providers = [RunInfo]),
        "data": attrs.dict(attrs.string(), attrs.source(), default = {}),
        "install": attrs.source(),
        "nodes": attrs.list(attrs.exec_dep(providers = [NodeDistInfo])),
        "npm": attrs.exec_dep(providers = [NpmPackageInfo], default = "komira//third_party/node:npm"),
        "tarballs": attrs.list(attrs.source(), default = []),
        "test_files": attrs.list(attrs.string()),
    } | RERUN_ATTRS,
)

# ---- esbuild_bundle ----------------------------------------------------------

# `node_act esbuild-bundle` runs esbuild from the staged directory, so the
# bundle's path comments are paths in it (`main.mjs`, `node_modules/<package>/...`).

def _esbuild_bundle_impl(ctx):
    where = str(ctx.label.raw_target())
    staged = {ctx.attrs.entry.short_path: ctx.attrs.entry}
    for s in ctx.attrs.srcs:
        if s.short_path in staged:
            fail("{}: {} is listed twice".format(where, s.short_path))
        staged[s.short_path] = s
    for k, v in _closure(where, ctx.attrs.deps).items():
        staged["node_modules/" + k] = v[1]
    root = ctx.actions.copied_dir(ctx.label.name + ".srcs", staged)
    esbuild = ctx.attrs.esbuild[NpmPackageInfo]
    exe = cmd_args(esbuild.closure[esbuild.name][1], format = "{}/bin/esbuild")
    out = ctx.actions.declare_output(ctx.attrs.out or ctx.label.name + ".js")
    ctx.actions.run(
        cmd_args(
            ctx.attrs._node_act[RunInfo],
            "esbuild-bundle",
            "--esbuild",
            exe,
            "--dir",
            root,
            "--entry",
            ctx.attrs.entry.short_path,
            "--out",
            out.as_output(),
            "--format",
            ctx.attrs.format,
        ),
        category = "esbuild_bundle",
    )
    return [DefaultInfo(default_output = out)]

_esbuild_bundle = rule(
    impl = _esbuild_bundle_impl,
    doc = "`entry` bundled by the pinned esbuild (`--bundle --platform=node`) into one file (`out`, default `<name>.js`) in `format` (`cjs` or `esm`). `srcs` (JavaScript or TypeScript) are staged next to `entry` at their package paths, the closure of the npm packages in `deps` under `node_modules/<package>`; an import of anything else fails the build.",
    attrs = {
        "deps": attrs.list(attrs.dep(providers = [NpmPackageInfo]), default = []),
        "entry": attrs.source(),
        "esbuild": attrs.exec_dep(providers = [NpmPackageInfo], default = "komira//third_party/node:esbuild_linux-x64"),
        "format": attrs.enum(["cjs", "esm"], default = "cjs"),
        "out": attrs.option(attrs.string(), default = None),
        "srcs": attrs.list(attrs.source(), default = []),
        "_node_act": attrs.exec_dep(default = "komira//tools/build/node_tools:node_act", providers = [RunInfo]),
    },
)

# ---- c_shared_lib ------------------------------------------------------------

_MACOS = "prelude//os/constraints:macos"

def _macho(zig_triple):
    """Whether `zig_triple` links Mach-O: its OS part, before any `.<os floor>` (`aarch64-macos.11.0`), is `macos`."""
    return zig_triple.split("-")[1].split(".")[0] == "macos"

def _undefs(zig_triple, basename):
    """The link flags that leave a symbol the sources do not define for the loading program: `-z undefs` for ELF; for Mach-O, `-undefined dynamic_lookup`, and an install name that holds no build path.

    Mach-O allows no undefined symbol unless the link says so, and the pinned
    zig (0.12.0) has one way to say it: `-undefined dynamic_lookup`, which
    binds every symbol no loaded dylib defines to flat lookup. It takes no
    per-symbol `-U` and no `-bundle_loader`, and ignores `-z undefs` for
    Mach-O. node-gyp (addon.gypi) and cmake-js (lib/toolset.js) link a macOS
    addon with the same flag. Which names may be left so is held after the
    link by the loader check (`_loader_check`)."""
    if _macho(zig_triple):
        return ["-Wl,-undefined,dynamic_lookup", "-Wl,-install_name,@rpath/" + basename]
    return ["-Wl,-z,undefs"]

def _triple_and_out(ctx):
    """The zig triple and the output name. By default the linux x86_64 row's
    triple (the glibc floor every link of that platform targets) and `out`.
    With `target_os`, for the target platform's OS: on a macOS target the
    darwin-arm64 row's triple (Mach-O, its macOS floor) and `out` with
    `.dylib` for its `.so`; `out` must then be a `.so` name, or a Node addon's
    `.node`, which is its name on every OS, and `zig_triple` is not given."""
    where = ctx.label.raw_target()
    out = ctx.attrs.out or "lib{}.so".format(ctx.label.name)
    if not ctx.attrs.target_os:
        return ctx.attrs.zig_triple or row("linux-x86_64")["zig_triple"], out
    if ctx.attrs.zig_triple != None:
        fail("{}: target_os takes the triple from the target platform; leave zig_triple out".format(where))
    if not out.endswith(".so") and not out.endswith(".node"):
        fail("{}: with target_os, out names the linux file and ends in .so, or is a Node addon's .node; it is {}".format(where, out))
    if ctx.attrs._on_macos:
        return row("darwin-arm64")["zig_triple"], (out[:-len(".so")] + ".dylib" if out.endswith(".so") else out)
    return row("linux-x86_64")["zig_triple"], out

# The names a Node-API addon leaves to `node`, which loads it and defines
# them (Node-API's functions are all `napi_*` or `node_api_*`), and the one it
# exports for `node` to call (NAPI_MODULE_INIT defines it).
_NODE_API_LEFT = ["napi_", "node_api_"]
_NODE_API_EXPORTS = ["napi_register_module_v1"]

def _loader_check(ctx, lib):
    """The loader check of `lib` (native_so loader, tools/build/native): every
    strong undefined symbol is bound to a library it loads (glibc's versioned
    names; on Mach-O a loaded dylib's ordinal), or, for a Node-API addon,
    starts with `napi_` or `node_api_`; and an addon exports
    `napi_register_module_v1`. Its result is a validation, so building the
    library fails when the check is red."""
    result = ctx.actions.declare_output(ctx.label.name + ".loader.json")
    leave = _NODE_API_LEFT if ctx.attrs.node_api else []
    exports = _NODE_API_EXPORTS if ctx.attrs.node_api else []
    ctx.actions.run(
        cmd_args(
            ctx.attrs._native_so[RunInfo],
            "loader",
            "--result",
            result.as_output(),
            "--so",
            lib,
            [["--leave", p] for p in leave],
            [["--export", e] for e in exports],
        ),
        category = "c_shared_lib_loader",
    )
    return result

def _c_shared_lib_impl(ctx):
    staged = ctx.actions.copied_dir(ctx.label.name + ".srcs", {s.short_path: s for s in ctx.attrs.srcs + ctx.attrs.headers})
    zig_triple, out_name = _triple_and_out(ctx)
    out = ctx.actions.declare_output(out_name)
    args = [cmd_args(staged, format = "-I{}")]
    for d in ctx.attrs.include_dirs:
        args.append(cmd_args(_out(d), format = "-I{}"))
    args.extend(ctx.attrs.copts)
    for s in ctx.attrs.srcs:
        args.append(staged.project(s.short_path))

    # zig_launch (no shell) gives zig a scratch directory for its caches and
    # HOME, and the busybox applets as PATH.
    ctx.actions.run(
        cmd_args(
            ctx.attrs._zig_launch[RunInfo],
            "zig",
            "--busybox",
            _out(ctx.attrs._busybox),
            "--zig",
            _out(ctx.attrs._zig),
            "--",
            "cc",
            "-target",
            zig_triple,
            "-shared",
            "-fPIC",
            "-O2",
            "-fvisibility=hidden",
            "-Wall",
            "-Werror",
            _undefs(zig_triple, out.basename),
            "-o",
            out.as_output(),
            args,
        ),
        category = "c_shared_lib",
    )
    loader = _loader_check(ctx, out)
    return [
        DefaultInfo(default_output = out, sub_targets = {"loader": [DefaultInfo(default_output = loader)]}),
        ValidationInfo(validations = [ValidationSpec(name = "loader", validation_result = loader)]),
    ]

_c_shared_lib = rule(
    impl = _c_shared_lib_impl,
    doc = "C `srcs` compiled and linked by the pinned zig (`zig cc -shared -fPIC -O2 -fvisibility=hidden -Wall -Werror`) for `zig_triple` (default the linux x86_64 row's) into one shared library (`out`, default `lib<name>.so`). With `target_os`, for the target platform's OS instead: on a macOS target the darwin-arm64 row's triple and `out` with `.dylib` for its `.so` (a Node addon's `.node` keeps its name); analysis refuses `target_os` with a `zig_triple`, or with an `out` that is neither a `.so` nor a `.node` name. Symbols it does not define stay undefined (`-z undefs`; for a macOS triple `-undefined dynamic_lookup`, with the install name `@rpath/<out>`) for the loading program to resolve; only symbols marked with default visibility are exported. The loader check (`native_so loader`, a validation, `[loader]`) fails the build when a strong undefined symbol is bound to no library the library loads, unless `node_api` is set (node_addon sets it) and the name starts with `napi_` or `node_api_`; with `node_api` the library must also export `napi_register_module_v1`. `headers` are staged with the sources (`-I` their directory); each of `include_dirs` (a directory output) is an `-I`.",
    attrs = {
        "copts": attrs.list(attrs.string(), default = []),
        "headers": attrs.list(attrs.source(), default = []),
        "include_dirs": attrs.list(attrs.dep(), default = []),
        "node_api": attrs.bool(default = False),
        "out": attrs.option(attrs.string(), default = None),
        "srcs": attrs.list(attrs.source()),
        "target_os": attrs.bool(default = False),
        "zig_triple": attrs.option(attrs.string(), default = None),
        "_on_macos": attrs.bool(default = select({_MACOS: True, "DEFAULT": False})),
        "_busybox": attrs.exec_dep(default = "komira//tools/build/toolchains:busybox"),
        "_native_so": attrs.exec_dep(default = "komira//tools/build/native:native_so", providers = [RunInfo]),
        "_zig": attrs.exec_dep(default = "komira//tools/build/toolchains:zig"),
        "_zig_launch": attrs.exec_dep(default = "komira//tools/build/mojo:zig_launch", providers = [RunInfo]),
    },
)

def _linux(kwargs):
    if "exec_compatible_with" not in kwargs:
        kwargs["exec_compatible_with"] = LINUX_X86_64
    return kwargs

def _dist_macro(**kwargs):
    _node_dist(**_linux(kwargs))

def _npm_macro(**kwargs):
    _npm_package(**_linux(kwargs))

def _binding_macro(**kwargs):
    _node_binding_test(**_linux(kwargs))

def _test_macro(**kwargs):
    _node_test(**_linux(kwargs))

def _install_macro(**kwargs):
    _npm_install_test(**_linux(kwargs))

def _bundle_macro(**kwargs):
    _esbuild_bundle(**_linux(kwargs))

def _shared_macro(**kwargs):
    # The triple and the output name are chosen at analysis (_triple_and_out),
    # so a target_os refusal names its own target only.
    _c_shared_lib(**_linux(kwargs))

def _addon_macro(**kwargs):
    # A Node-API addon: a c_shared_lib named `<name>.node` that compiles
    # against the pinned node's headers. `node_include` is the directory
    # target of those headers (a repository using komira as a cell passes its
    # own dist's `[include]`).
    include = kwargs.pop("node_include", "komira//third_party/node:node[include]")
    if "include_dirs" in kwargs:
        fail("{}: node_addon takes node_include, not include_dirs".format(kwargs["name"]))
    kwargs["include_dirs"] = [include]
    kwargs["node_api"] = True
    if "out" not in kwargs:
        kwargs["out"] = kwargs["name"] + ".node"
    _shared_macro(**kwargs)

# Each rule and macro a BUCK file calls declares its package's doc_tree
# (tools/build/lint/doc_tree.bzl), so no BUCK file names one.
node_dist = declares_docs(_dist_macro)
npm_package = declares_docs(_npm_macro)
node_test = declares_docs(_test_macro)
node_binding_test = declares_docs(_binding_macro)
npm_install_test = declares_docs(_install_macro)
esbuild_bundle = declares_docs(_bundle_macro)
c_shared_lib = declares_docs(_shared_macro)
node_addon = declares_docs(_addon_macro)
