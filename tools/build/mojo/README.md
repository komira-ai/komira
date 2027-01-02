# Mojo rules

```python
load("@komira//tools/build/mojo:defs.bzl", "mojo_library", "mojo_binary", "mojo_test")
```

The rules are in [`defs.bzl`](defs.bzl) (`mojo_shared_lib` in [`shared_lib.bzl`](shared_lib.bzl),
the compile and link core they share in [`compile.bzl`](compile.bzl)); their providers in
[`providers.bzl`](providers.bzl). Every action runs the hermetic toolchain
([`toolchains//:mojo`](../toolchains/README.md)) through the compile wrapper,
[`tools/mojo_compile.zig`](tools/mojo_compile.zig) on Linux (its header is
where to read the environment the compiler sees) and
[`tools/mojo_compile_macos.zig`](tools/mojo_compile_macos.zig) on macOS. Worked uses of each rule are in
[`../examples/BUCK`](../examples/BUCK), and fixtures that must fail are in
[`../tests/`](../tests/README.md).

| rule | produces | example |
|---|---|---|
| `mojo_library(srcs, deps, test_srcs, import_name, test_optimization_level, readme)` | `<name>.mojoc` via `mojo precompile`. Each file in `test_srcs` is built against the package and run, and so are the ```` ```mojo ```` examples of the package's `README.md` (see [README examples](#readme-examples)); the package is published only if every one passes. `[ungated]` is the package file before its tests; it carries no `MojoInfo`, so it cannot be named in `deps`. | [`hellopkg`](../examples/BUCK), [`libgate_ok`](../examples/libgate_ok/BUCK) |
| `mojo_binary(srcs, deps, main, optimization_level, expected_stdout, helpers, static)` | an executable via `mojo build`, and `RunInfo` for `buck2 run`. `[runnable]` is the binary together with its runtime libraries and its `helpers` (programs it runs, beside it: [helpers.bzl](helpers.bzl)). `[run_check]` runs it remotely and, with `expected_stdout`, fails unless its stdout matches exactly. `[shared]` is the same program as `lib<name>.so`, for a bundle (see [Packaging](../package/README.md)). `[sbom]` is its CycloneDX SBOM, `<name>.cdx.json` ([below](#the-sbom-of-a-program-sbom)). With `static = True`, one ELF file with no program interpreter and no shared library ([Static programs](#static-programs)). | [`hello`, `hello_pkg_user`](../examples/BUCK), [`static`](../examples/static/BUCK) |
| `mojo_test(srcs, deps, main, optimization_level, data, env, args, labels)` | a test executable for `buck2 test`; `buck2 run` and `[runnable]` as for `mojo_binary`. | [`test_hellopkg`](../examples/BUCK) |
| `mopm_build_parity(manifest, srcs, deps, binary, mopm)` ([`mopm_build_parity.bzl`](mopm_build_parity.bzl)) | `<name>.stdout`: the stdout of the program a real `mopm build` makes of `manifest` and `srcs`, built only if it is what the mojo_binary `binary` printed (see [The same program from mopm build](#the-same-program-from-mopm-build-mopm_build_parity)). `[mopm_build]` is that program beside its runtime libraries. | [`mopm_machine_owned`](../../../tests/app_entry/BUCK) |
| `mojo_shared_lib(srcs, main, deps, out_name, exports, c_exports, unlisted_exports, exports_exact, gate_srcs, force_load, native_owners, extra_runpath, optimization_level, toolchain)` | `<out_name>.so` (Linux) or `<out_name>.dylib` (macOS arm64): a C-ABI shared library via `mojo build --emit shared-lib` from one file of `@export` functions, published only if its gate passes (see [C-ABI shared libraries](#c-abi-shared-libraries)). | [`spike`](../examples/shared_lib/BUCK), [`mid`](../examples/shared_lib_mid/BUCK), [`spike_native`](../examples/shared_lib_native/README.md) |
| `komira_abi_golden(src, golden, header_name, constants_src)` ([`abi_golden.bzl`](abi_golden.bzl)) | `<header_name>` (default `<name>.h`): the C header of a golden list of C-ABI symbols and constants, built only if the `@export abi("C")` functions of `src` are exactly its rows, with the same types, and the constants match `constants_src` (see [The ABI golden and the C header](#the-abi-golden-and-the-c-header)). | [`abi_header`](../examples/abi_golden/BUCK) |
| `komira_c_abi_check(driver, lib, native_owners, data)` ([`c_abi_check.bzl`](c_abi_check.bzl)) | `<name>.passed`: the marker of a C program (`driver`, a `cxx_binary` that includes the generated header, or a `mojo_binary` where no C program links, as on macOS arm64) run against the `mojo_shared_lib` `lib` from a staged tree, with the `data` files beside it; it exists only if the program exited 0. | [`c_abi_check`](../../../src/so/BUCK) |
| `mojo_doc_json(lib, golden, symbols)` ([`doc.bzl`](doc.bzl)) | `<name>.json`: the `mojo doc` JSON of the `mojo_library` `lib`, optionally checked against a golden file and for named declarations (see [API JSON](doc.md)). | [`hellopkg_doc`](../examples/BUCK) |
| `mojo_compile_refusals(fixtures, srcs, deps)` ([`compile_refusals.bzl`](compile_refusals.bzl)) | a directory per fixture holding `refused.txt`, built only if the compiler refuses each fixture with its message (see [Compile refusals](#compile-refusals-mojo_compile_refusals)). | [`probe`](compile_refusals_testdata/BUCK) |
| `mojo_compile_threads_probe(srcs, main, deps, functions, expect, optimization_level)` ([`threads_probe.bzl`](threads_probe.bzl)) | `<name>.threads_probe.txt`: the state of each of `functions` in the object of a C-ABI library compiled on every thread, built only if it is what `expect` says (see [The compile threads probe](#the-compile-threads-probe)). | [`libkomira_compile_threads_probe`](../../../src/so/BUCK) |

## Libraries and the `test_srcs` gate

```python
mojo_library(
    name = "libgate_ok",
    srcs = ["__init__.mojo", "payload.mojo"],
    test_srcs = ["tests/test_payload_passes.mojo"],
)
```

- **Package root.** The shallowest `__init__.mojo` in `srcs` is the package
  root; every other source must lie under it. A library without an
  `__init__.mojo` fails.
- **Import name.** The label name, or `import_name`; it must be a Mojo
  identifier. Consumers `import` that name.
- **`gen`** (optional) names the target that generated `srcs`; its
  DefaultInfo, sub-targets included, is re-exported as the `[gen]`
  sub-target, so a reader or an IDE finds the generated code (see [mojo_gcp_client](#generated-google-cloud-clients-mojo_gcp_client)).
- **`deps`** carries the full transitive closure of packages to the compiler,
  one `-I` directory per package, each holding exactly one `.mojoc`, so a
  staged source directory can never shadow a package. A package reaches the
  compiler only through `deps`
  ([`tests/negative/missing_dep`](../tests/negative/missing_dep/BUCK) fails to compile).
- **`closure_excludes`** (optional) lists import names of packages that
  must not be in the closure of `deps`, directly or through another
  package. Analysis fails when one is, so neither the library nor anything
  depending on it builds: a boundary the build graph holds, such as
  `optimized_plan_header`'s exclusion of `plan_wire`
  (docs/design/optimized_plan.md §4.1). It reads `deps` only; `test_deps`
  reach the welded tests, not consumers.
- **The gate.** Each file in `test_srcs` is built from that one file against
  the ungated package (at `test_optimization_level`, default `-O0`; see [Optimization levels](#optimization-levels)) and run;
  a failing test prints `GATED TEST FAILED: <label> (exit N)`. The public
  package `L/pkg/<I>.mojoc` is a copy of the ungated one that takes every
  test's PASS marker as an input, so it cannot exist unless every test passed,
  and neither can anything depending on it
  ([`tests/negative/libgate_bad`](../tests/negative/libgate_bad/BUCK): the library and its
  consumer go red, `[ungated]` builds, and a binary naming `[ungated]` in
  `deps` fails analysis).
- **Every welded test must pass.** There is no way to hold a red test: a
  `mojo_library` naming `tests_known_failing` is refused when its BUCK file
  loads.
- **`test_srcs`, not `tests`**: Buck2 reserves `tests`. `buck2 test` on a
  `mojo_library` therefore runs nothing; its tests run when the library (or
  anything depending on it) is built.
- **`test_deps`** (optional) lists Mojo packages the welded tests are
  compiled against besides the library and its `deps`: a test-support
  package, such as a fake service several tests share
  ([`test_deps.bzl`](test_deps.bzl)). They reach the tests only, never the
  library's compile, its package, its `MojoInfo`, its README examples or
  its conda package, so a test-only package (`conda = False`) can be one.
  An entry that is not a `mojo_library`, or that is also in `deps`, is
  refused; one that depends on the library is a cycle buck2 refuses
  ([`tests//functional/test_deps`](../tests/functional/test_deps/BUCK),
  [`tests//negative/test_deps`](../tests/negative/test_deps/BUCK)).
- **`dlopen`** (optional) lists the sonames the library opens at run time
  (`OwnedDLHandle`), each a row of
  [`system_libs.bzl`](../package/system_libs.bzl) ([`dlopen.bzl`](dlopen.bzl)).
  Only its conda package reads it: the package requires each row's
  conda-forge package, and the packer refuses it unless the sources open
  exactly those sonames
  ([Conda packages](../../../packaging/conda/README.md#a-library-that-opens-a-shared-library-at-run-time)).

- **`[graph]`** (every `mojo_library`, `mojo_test` and `mojo_adopted_library`): an index of the
  target's `.mojo` sources, the symbols they make public and a key over its inputs; `[tests][graph]` is
  that of a library's welded tests. `graph_indexer` (optional) names an indexer in place of the default
  one. See [graph.md](graph.md).

Output layout of a library `L` with import name `I`:

```
L/ungated/I.mojoc   the compiler's output (sub-target [ungated])
L/pkg/I.mojoc       the public package, gated on every test's PASS marker
L/src/I/...         the staged package sources
L/tests/<t>/...     one binary and one PASS marker per test
L/tests/readme/...  the README's generated program, binary and marker
L/L.graph/...       the library's [graph]: files/, public.syms, graph.key (graph.md)
L/L.tests.graph/... the tests' [tests][graph], when there are test_srcs
```

### README examples

A library whose package holds a `README.md` runs the README's examples as one
more welded test, `[tests][readme]`, so the documentation cannot rot. Nothing
declares it: the README is declared by existing. The program generator is
the Zig tool [`//tools/build/readme_examples:tool`](../readme_examples/BUCK)
(`generate`, `map` for a report's lines, `link` and `link-check` for a
packaged README's `sh komira-link` block, `tasks-check` for the
common-task pages, [docs/tasks/README.md](../../../docs/tasks/README.md), and
`run-task-example` for the Mojo ones, which `mojo_task_examples`
([task_examples.bzl](task_examples.bzl)) runs; its
unit tests are welded), built
for the execution platform of the action that runs it (macOS for a
darwin-arm64 library; analysis refuses a mismatch, `readme.bzl`). It
reads Markdown through the shared Zig module
[`//tools/build/markdown`](../markdown/BUCK) (CommonMark fences, code spans,
links). Only
`buildtools.doc_links` (the link check) still reads Markdown through a Mojo
reader, the `markdown` of the package's Mojo library `readme_examples`,
until it moves to the Zig module. For a package of `src/`, buildrules'
docblocks also runs the README's blocks, and `:docs_readmes` holds it to this
gate block by block ([tools/build/docs_readmes](../docs_readmes/README.md)).
For that it reads `[tests][readme][docblocks]`, the arguments file that
names the gate's programs (each example's program and the gate's build of
it, which `:docs_readmes` runs in place of building the block again) and
the gate's run of an example.

- **An example** is a fenced block whose info string is `mojo` or
  `mojo module` (```` ``` ```` or `~~~`; a closing fence is the same
  character, at least as long, so a ```` ```` ```` fence may quote
  ```` ``` ````). Every example runs: there is no skip word. A sketch that
  cannot run is fenced ```` ```text ````. Any other word after `mojo`
  (`mojo skip`) and any near miss (`Mojo`, `mojo,`, `.mojo`) is refused,
  naming `README.md:<line>`.
- **One program per example**, `readme_<I>_<line>.mojo` (`<line>`: its
  opening fence's README line), compiled and run on its own as a gated test
  labelled `<target>:README.md:<line>`. Examples share nothing: two may
  import the same names and declare the same ones, and a failure names one
  example. The fence tag is the mode; nothing is inferred from the code:
  - ```` ```mojo ````: statements. The lines are pasted as they are, each
    indented four spaces, into `def main() raises:`. Every line is indented,
    the continuation lines of a triple-quoted string too, so such a string's
    content gains those four spaces. Mojo allows an import inside a
    function, so nothing is hoisted or parsed. Assertions are visible
    `std.testing` calls.
  - ```` ```mojo module ````: a whole program, copied as it is, with its own
    `def main()`. Fence an example that declares a `struct` or `trait` (or
    anything else that must be module-level) this way.
- **Hidden lines**: an HTML comment `<!-- mojo-hidden ... -->` ending on the
  line just before an example's fence is prepended to it, and one starting on
  the line just after is appended (one line, or `<!-- mojo-hidden`, the code,
  then `-->`). GitHub's page does not render it; every raw view, and the
  installed copy, shows it. A `mojo-hidden` comment next to no example, one
  that would attach to two (it ends just before one fence and starts just
  after another: a blank line on one side says which), one inside another
  HTML comment, or a misspelled marker, is refused.
- **Lines**: line n of an example's program is README line n (the lines
  around the copied ones are blank, but for a header comment and the
  `def main() raises:` of a ```` ```mojo ```` example), so a compile error
  or an assertion at `readme_<I>_<line>.mojo:<n>` names README line n. The
  generator also writes `readme_<I>.mojo` (never `<I>.mojo`: a file named
  like the package beside the programs would shadow it), a runner that
  imports every example's program and runs each inside `try`, printing
  `<package>/README.md:<line>: FAILED: <error>` for each that raises, then
  `readme_<I> validation: P of E checks passed`: what a coverage build and
  an installed README's validation run, in one process.
- **No example**: whether a README holds one is in its bytes, which analysis
  cannot read, so a dynamic action reads the examples' lines. With none, nothing is
  compiled or run and the marker reads `NO EXAMPLE <label>`, never `PASS`. A
  README's examples do not count as the tests a conda package needs.
- **Which library**: a BUCK file of one library says nothing. Every library
  of a BUCK file takes the directory's `README.md` unless it says otherwise,
  so a BUCK file of several libraries names the one the README is about with
  `readme` ([`readme.bzl`](readme.bzl)): `readme = False` takes no README
  (no `[tests][readme]`, none in its conda package); `readme = True` takes
  `README.md` and is refused if there is none. Left on a library that does
  not reach what the README imports, the README fails that library's
  `[tests][readme]` compile; left on several, it ships in each of their
  packages. `mojo_gcp_client`, `mojo_aws_client` and the welded
  `mojo_proto_library` pass `readme` through.
- **A README that ships** (the library has a conda package the build can
  make, which installs it at `share/doc/<conda name>/README.md`; see
  [Conda packages](../../../packaging/conda/README.md#the-readme-in-the-package))
  refuses a relative link outside code, naming `README.md:<line>`: the
  installed copy has no neighbours. Link an absolute URL or an `#anchor`.
- **Data**: an example runs in a tree of its own, as a welded test does
  ([Test data, environment and scratch](#test-data-environment-and-scratch)),
  which holds no repository file unless the library lists it in
  `readme_data`, one value of the `test_data` form: a list of sources, each
  staged at its path from the cell root, or a dict `{dest: source}`.
  `readme_data = ["tests/fixtures/tls/leaf_cert.pem"]` in `src/http_core`
  lets every example open `src/http_core/tests/fixtures/tls/leaf_cert.pem`,
  the path the tests open it by. Every example of the README runs with the same files, and so do the coverage build's run
  of the README and `:docs_readmes`' runs of its blocks; a file the list
  leaves out is not in any of those trees. `readme_data` is refused without a
  README and in a package with a `mopm.toml`, whose README the release also
  runs against the installed package, where no repository file is.
- **A library that owns C** (a C library among its `deps`) also compiles
  each example's program to an object, `[tests][readme][objects]`: its
  shared library's README check (`[readme_calls]`,
  [`../native/README.md`](../native/README.md#each-librarys-shared-library))
  fails unless one of them references the library's C, so the installed
  README run calls the shared library it ships.

A README example that must fail is `mojo_readme_example_failure`
(`readme.bzl`): it builds one example file against the library's `deps`, and
only when the run fails with the text its `expect` gives, which is how the
tool's fixtures show a broken example going red, naming its file and line
(the tool's `expect-failure`).

Test 38 ([`tests/README.md`](../tests/README.md#38-readme-examples); its
`run_tests.sh` case is stale until komira-ai/komira#1281 replaces it) builds
a README that uses every form and two whose examples declare the same names,
and requires a raising example (and no other), a compile error, a struct in
a plain ```` ```mojo ```` example and a `mojo skip` fence each to fail
naming its README line; it also
builds a two-library package whose README is one library's, and requires
the same package without `readme = False` to fail.

### The compile watchdog

The compiler can deadlock (every thread parked, the process tree using no
CPU) and then never exits, which would hold a remote worker until the
executor's action timeout. The compile wrapper
([`tools/mojo_compile.zig`](tools/mojo_compile.zig)) runs it in a
session of its own and samples the CPU time of that session and the
compiler's whole process tree from `/proc` (a helper reparented away from the
compiler is still in the session, and counts; what is sampled is what is
killed) every `watchdog_sample_secs` (default 30); after `watchdog_idle_secs`
(default 300) of samples each gaining less than 1% of one CPU, it kills the
session and the tree and fails the action with exit 124:
`mojo-watchdog: killed deadlocked compiler after <n>s of zero process-tree
CPU`. Such an action is safe to retry. There is no wall-clock limit; a slow
compile uses CPU throughout and is never killed. Both knobs are
`mojo_toolchain` attributes (`komira_mojo_toolchains(watchdog_idle_secs = ...)`
in a toolchains cell); `watchdog_idle_secs = 0` turns the watchdog off.

The compiler dies with the wrapper. A HUP, INT or TERM to the wrapper kills
the tree before the wrapper exits (129, 130, 143). A KILL cannot be caught,
so a tether in the compiler's session blocks reading a pipe whose only
writer is the wrapper; when the wrapper dies the read returns and the tether
kills the session. The tether is not the compiler's child, so a compiler
that waits for all its children never waits for it. With the watchdog on,
the compiler's stdin is `/dev/null` and it ignores SIGINT and SIGQUIT. The
macOS wrapper
([`tools/mojo_compile_macos.zig`](tools/mojo_compile_macos.zig)) has the same
watchdog, session and tether and the same knobs (`mojo_darwin_toolchain`),
reading the tree through libproc instead of `/proc`; a child already reaped
no longer counts there, since macOS keeps no CPU time of reaped children
([`tests/functional/watchdog`](../tests/functional/watchdog/cases.zig):
`cases` on Linux, `cases_darwin` on a macOS worker).

## Libraries built with buildrules

[`src/json`](../../../src/json/) is built with buildrules' `mojo_package`, from a `mopm.toml`, and
not with `mojo_library`. The `buildrules` cell is a git external cell pinned in
[`.buckconfig`](../../../.buckconfig) to a release commit; the `toolchains` cell holds its pinned mopm and Mojo
toolchains (`tools/build/cells/toolchains/mopm_pins.bzl`, `mojo_pins.bzl`, written by `buildrules mojo sync`),
and `tools/build/platforms/default` registers the one execution platform its rules need
([`with_buildrules.bzl`](../platforms/with_buildrules.bzl)). Its rules are loaded from that cell only.

The package's `:lib` is the library file, made only after every test run passed. `mojo_adopted_library`
([`adopt.bzl`](adopt.bzl)) is the target the dependents name (`//src/json:json`): it gives komira's own rules the
`MojoInfo` they require of a dependency over that same file, and runs and compiles nothing. A dependent therefore
builds only once the library's tests have passed. With a `readme` it carries the README-example gate of a `mojo_library`
(`[tests][readme]`, with `[file]`, `[generated]` and `[objects]`; the same `readme_gate`, compiled against `:lib`, so the
package's tests are not run a second time). On a darwin-arm64 target the Mojo compile runs on macOS and the C toolchain on linux, so the rule takes the C toolchain's link facts through `//tools/build/mojo:adopt_cxx_link_facts` and not as a toolchain dependency of its own (`tools/build/ci/cases.bxl` reads that off the graph). It carries no branch coverage gate of a `mojo_library` and no mutation sub-targets. Its
coverage is the package's own: `:coverage` (line and branch counts per file), `:coverage[reports]` (one kcov report per test, in
repository paths), `:coverage[branches]` (one lcov file per test, the branch records from the compiler's IR) and, when
`coverage_floor.txt` (`lines NN.NN`, and `branches NN.NN` when the package has branches) sits beside the BUCK file,
`:coverage_floor`, which is a minimum: the build fails when the line or the branch coverage falls below its figure; above it, it passes and prints a hint to raise
the floor (the pull request check builds it, and with it the package's `:coverage`, branch records included). In a package with no
`coverage_floor.txt` nothing of the pull request check reads `:coverage`, so the check leaves it out, with each test's kcov run, -O0 compile
and branch-count targets (`<stem>__cov`, `__cov_bin`, `__bc`, `__pgo`, `__profdata`, `__ir`, `__info`): the row of
`unfloored_coverage_pattern` in rules.bzl EXCLUDED ([`../ci/README.md`](../ci/README.md#the-bxl-selector-affectedbxl)), as a `mojo_library`'s coverage
is out of it (it exists only with `-c komira.coverage=true`). `coverage.yml`, which runs after each merge, selects these packages as well as `mojo_library` targets, and feeds their reports and branch records to `covcheck`, which
counts the library's sources only, for lines and for branches (the tests' own sources are in the reports and left out); a `branch` line of the
package's `coverage_held` is checked against those branch records. `conda_package` takes the adopted library as it takes a
`mojo_library`, so the conda packages of the libraries that depend on it still name it. The mopm package's `.conda` is
the library's `:conda` (buildrules' `mojo_conda` over `:lib`), so it too exists only after the tests passed.

A package with Mojo dependencies is a `mojo_package` whose `mopm.toml` names each one under `[dependencies]` as a sibling
path dependency with a version (`runtime_paths = { path = "../runtime_paths", version = "0.1" }`, the form
that survives the beta stage's per-run version), and the adopted label lists the adopted targets of those packages in
`deps`. `buildrules mojo sync` is run with the package and its siblings staged; its `:lib` is then built from the
siblings' `:lib`, and the adopted rule refuses a `deps` list that is not that closure, in either direction, naming the
packages. A dependent of the label gets the closure on its `-I`, and `conda_package` requires the dependencies' packages.
`:conda` is `mojo_conda` with `dir` and `members` (the siblings' manifests, staged at their repository paths), so the
`.conda` records `mojo-<dependency> >=0.1,<0.2` and holds none of the dependency's files; `mojo_conda_holds` over it
(`sole = True`, `depends = [...]`) reads that back from the built file. `src/resources` is the example.

A package that opens a library by its bare name (`mode = "load"` in `[native-dependencies]`, `dlopen("libsnappy.so.1")`) has the file pinned in
its unit graph (`system_libs`), and buildrules gives its own tests the pinned files on their library path. Its `:lib` also hands the
directories of the pinned files on (`MojoSystemLibsInfo`), the adopted label turns them into `MojoInfo.system_libs`
([`system_libs.bzl`](system_libs.bzl)), and a `mojo_library`, `mojo_test` or adopted package that depends on it carries them on, through `deps`
and, for the welded tests only, `test_deps`. Every test run that loads the package is then given them: the welded tests, the README examples, the kcov and
branch coverage runs, the mutation runs, a `mojo_test` and a `mojo_shared_lib`'s drivers get `--lib-dir <directory>` arguments of the gate (`tools/build/run`), which appends them to
`LD_LIBRARY_PATH` after the compiler's lib on Linux and puts them first in `DYLD_FALLBACK_LIBRARY_PATH` on macOS. The directories are unpacked from
the sha256-pinned packages of the graph, so a run finds the pinned file and nothing of the worker's; a compile is never given them, a `mojo_binary`'s
run check is not (it runs with no library path at all), and a package that pins nothing changes no command. The proof is `tests//negative/adopt_system_libs`: its positive targets are ordinary builds (a library's welded test, its kcov run `[coverage][tests]` and branch run `[coverage][branch]`, a `mojo_test` under `buck2 test`, and a `mojo_shared_lib` whose driver calls an export that opens the library; a `mojo_shared_lib`'s gate and coverage drivers are given the directories of its `deps` too), and the scenario `planted_red_builds_adopt_system_libs` asserts that the same dependent of a `:lib` that forgot its pins fails its welded test and its `mojo_test` with the loader's refusal, that a library naming the adopted label in `test_deps` only builds, and that its dependent then fails its own welded test (it gets no directories). A library two levels below the adopted label (`:consumer2`) is an ordinary green target: the directories travel through `deps` of `deps`. The kcov, branch and shared-library runs are not asserted red.

A `mojo_library` whose code opens a shared library the build makes, rather than a pinned conda-forge one, names that library's directory in `lib_dirs` (`lib_dirs = ["//src/so:libkomira[mojo_host_dist]"]` in src/sql_shell). A `mojo_adopted_library` takes the same `lib_dirs`: src/komira, a mopm package whose `[native.komira]` is that library as a provided shared native, finds it beside its own test binaries, and names its directory in `lib_dirs` for its README examples and for the runs of every library that depends on it. The directories join the library's `MojoInfo.system_libs` ahead of those of its `deps`, so its welded tests, its README examples, its coverage and mutation runs, and those of every library or test that depends on it, get each as `--lib-dir`, as for the pinned files above. A compile is never given them.

This is how a test consumes a `.so` the build makes: it opens the library by its file name through the loader when it runs (`OwnedDLHandle`), and its
package names the directory in `lib_dirs`. The directory is an input of the run action alone. So the test waits for the library's gate, runs again
when the library's bytes change, with no compile, and does not run when the library does not build or its gate fails
(`tests//functional/lib_dirs`, held by the scenario [`lib_dirs_runs`](../selftest/lib_dirs_runs.zig)); and a change to a source of the library selects
the test in the pull request's check ([`lib_dirs_cases.bxl`](../ci/lib_dirs_cases.bxl)). Linking a `.so` from `deps` is not supported (the end of
[C-ABI shared libraries](#c-abi-shared-libraries)).

Graph checks hold a package that loads libkomira to that shape, and the library to what it is built from ([`libkomira_loads.zig`](../selftest/graph/libkomira_loads.zig)):

- `//tools/build/selftest/graph:libkomira_engine_free`: a target whose runs are given a directory of libkomira (its own `lib_dirs`, or one its
  `deps` or `test_deps` carry) links none of `//src/pipeline_exec`, `//src/sdk_exec` and `//src/so`; otherwise its tests compile the whole engine
  again, which loading the library is there to avoid. The tests that may link it are named, each with its reason, in
  [`libkomira_engine_allowed.tsv`](../selftest/graph/libkomira_engine_allowed.tsv); a row whose test links the engine no more is refused.
- `//tools/build/selftest/graph:libkomira_no_cycle`: no target libkomira is built from depends on it, `test_deps` and every branch of a `select`
  included. A test helper that a library of the engine names in `test_deps` therefore takes no `lib_dirs` on libkomira: that library's tests would
  wait for the libkomira built from it.
- `//tools/build/selftest/graph:libkomira_no_sql`: the build closure of libkomira, `//src/so:so` and `//src/sdk_exec:sdk_exec` (their `deps` and
  inputs, never `test_deps`) holds neither `//src/sql` nor `//src/sql_parquet_catalog`; a finding names the way from the library to the package.
  A test of those libraries that authors its plans from SQL text names the package in `test_deps`.

A release of libkomira runs those tests. They depend on the library, so building the wheel or an npm package does not run them:
`pypi.yml` and `npm.yml` list them from the build graph and run the list, and a failing test stops the release. A package that names libkomira in
`lib_dirs`, or depends on one that does, is on the list with nothing to edit
([`libkomira_tests.bxl`](../../../release/libkomira_tests.bxl), held by the scenario
[`libkomira_release_tests`](../selftest/libkomira_release_tests.zig)):

```sh
./buck2 bxl //release/libkomira_tests.bxl:labels > <file>
./buck2 test --build-default-info @<file>
```

**The CPU level a test loads.** Plain `//src/so:libkomira` is the build for the platform row's own `target_cpu`
([`table.bzl`](../platforms/table.bzl)): x86-64-v3 on linux x86_64, `apple-m1` on macOS arm64. A test that loads it exercises the Mojo code of that level and no other (the C archives in
every link are built for the row's floor).
On linux x86_64 it is not the floor: the floor is x86-64-v2, `//src/so:libkomira_x86_64_v2`, which a package installs at the plain path of its native directory
([`../package/libkomira`](../package/libkomira/README.md)).

## Binaries and tests

- **`main`**: the file holding `main()`. It defaults to the only file in
  `srcs`; with several, name it.
- **`optimization_level`**: `mojo_binary` default `3`, `mojo_test` default `1`;
  see [Optimization levels](#optimization-levels).
- **`[run_check]`** (`mojo_binary`): runs the binary remotely from its
  runnable directory, with no library path set, and with `expected_stdout`
  compares its stdout byte for byte
  ([`examples/BUCK`](../examples/BUCK) `hello`, `hello_pkg_user`). With
  `expected_stdout` the check is also a validation of the binary
  ([`run_check.bzl`](run_check.bzl)): every build whose graph holds the
  binary runs it, and fails when its stdout differs or it exits non-zero.
  A `run_check_wired` target ([`examples/BUCK`](../examples/BUCK),
  [`examples/rust/BUCK`](../examples/rust/BUCK)) fails analysis if a
  binary rule stops returning that validation.
- **`[sbom]`** (`mojo_binary`): see [The SBOM of a program](#the-sbom-of-a-program-sbom).
- **`buck2 run <target>`**: builds remotely and runs the binary on your
  machine (Linux x86_64) from its runnable directory, downloading the binary
  and its runtime libraries, never the compiler
  ([test 9](../tests/README.md#9-buck2-run)).
- **`buck2 test <mojo_test>`**: runs the test binary remotely through
  the gate ([`gate mojo`](../run/README.md); on darwin-arm64 its macOS build,
  `run:gate_darwin`). `buck2 run` of a `mojo_test` runs its
  binary directly, from the runnable directory.
- **Exit status.** A test passes only by exiting 0. Every other status fails,
  77 included: 77 means SKIP to automake and some test harnesses, but here
  it is a failure (`GATED TEST FAILED: <label> (exit 77)`), so a test cannot
  skip itself green, whether gated or run by `buck2 test`
  ([`tests//negative/test_data:skip_77`](../tests/negative/test_data/BUCK)).

### Time limits

- **`buck2 test`** runs a test through buck2's test runner, which gives it
  a timeout: the runner's `--timeout`, 600 s unless
  `buck2 test <targets> -- --timeout <s>` sets another. (`[test]
  timeout_default_s` does not reach these tests; it is the timeout of the
  other kind of test provider.) A remote executor stops the action there, and
  buck2 reports a plain `Fail` with `Timeout 0`: no word of the timeout, and
  a `mojo_test`'s output, which its runner holds until the test exits, is
  lost. So the gate ([`gate mojo --deadline-s`](../run/README.md), on linux
  and on darwin-arm64) kills a
  `mojo_test` 60 s earlier ([`test_limit.bzl`](test_limit.bzl)), reports it
  (`GATED TEST FAILED: <label> (exit 137)` with its output), and prints `TEST TIME LIMIT: killed <label> after <n> s, under the
  test runner's timeout of <m> s (komira.test_timeout_s)`. No rule can read
  the runner's command line, so the root `.buckconfig` states its timeout as
  `[komira] test_timeout_s` (komira's [`.buckconfig`](../../../.buckconfig)
  and [`consumer.buckconfig`](../consumer.buckconfig) set 600, the
  default): with `-- --timeout <s>`, pass `-c komira.test_timeout_s=<s>`
  too. The `mojo_test` macro reads the key when the BUCK file loads; a value
  that is not a whole number, or not over 60, is refused.
- **A library's `test_srcs`** (and its README's examples and a shared
  library's gate drivers) run as build actions, and buck2 gives a build
  action no timeout: neither the runner's timeout nor the limit above applies.
  A test never asserts on time or waits on a deadline (it waits on events), so
  one that loses an event would hold its worker until the executor's own
  default, if it has one. Each of these actions therefore runs under a **hang
  limit**: `gate mojo --hang-limit-s <N>` ([`run/mojo.zig`](../run/mojo.zig)),
  with `N` the target's `test_hang_limit_s`, 1800 s (30 minutes) unless the
  target sets another. A positive whole number; the same attribute is on
  `mojo_library`, `mojo_shared_lib` and `mojo_adopted_library`, and one value
  covers every test of the target. There is no buckconfig default: the
  attribute's default is the default.
  - Past the limit the test and every process below it are stopped, and its
    whole session if it is still alive 10 s later (the supervisor of the
    time limit above). The action fails with the gate's banner (`GATED TEST
    FAILED: <label> (exit 137)` and the test's last 200 lines of output), then
    the line `hang limit: <label> did not finish within <N> s and was stopped;
    a test never waits on time, so this means it hung (an event that never
    came)`, and exits **125**. A test's own status passes through the gate
    unchanged, so the line, not the status, is the verdict (a test that exits
    125 by itself prints no such line); 125 only keeps a hang apart from the
    compile watchdog's 124, which is retried. A hang is not retried: it is a
    lost event.
  - The limit is infrastructure, not an assertion. A test never lowers it to
    pass; a test that is slow and not hung raises it on its target. It is not
    the test timeout of `buck2 test` above: that one is the runner's, and
    `gate mojo` takes `--hang-limit-s` and `--deadline-s` only one at a time.
  - Setting it changes the command of every welded test action, so the first
    build after it lands re-runs every library's tests once (the compile
    actions keep their keys). `tests//negative/mojo_hang:lib_never_ends` is the
    planted hang, and `//tools/build/selftest:planted_red_builds_mojo_hang`
    requires its line and the default and override on the commands.
  - This limit is the hang guard: a new test does not arm an `alarm()`
    (SIGALRM) of its own to end a hang. One helper still does
    (`src/tests/helpers/komira_udf_spike_node_worker/watchdog.mojo`, 240 s,
    used by the udf spike tests). A test that needs a limit shorter than
    1800 s for a real reason sets `test_hang_limit_s` on its target.
  - **Packages built with buildrules** ([`mojo_package`](#libraries-built-with-buildrules))
    get the same limit from buildrules, not from `gate mojo`: every welded
    test run of such a package is limited to `test_hang_limit_s` seconds,
    1800 unless set, and a value of 0 or less is refused at analysis. The
    whole process group is stopped, the action prints the same `hang limit:
    <label> did not finish within <N> s and was stopped; ...` line, and exits
    125. `mojo_package` takes the attribute as a dict from test to seconds,
    `test_hang_limit_s = {"<test>": 600}`, where the key `"*"` sets the limit
    of every test not named. No test of such a package arms an `alarm()` of
    its own.

### Outputs and the runnable directory

Every compile targets the toolchain's `target_cpu` (`x86-64-v3`), not the CPU
of the worker that ran it; a target that names another toolchain in `toolchain`
(a CPU-level variant of libkomira, `tools/build/platforms/isa_variants.bzl`)
targets that toolchain's. Linked binaries carry one run path, DT_RUNPATH
`$ORIGIN/lib`, and no debug sections, and every compile action fails (exit 4)
if its output contains the action's working directory as a path
([test 6](../tests/README.md#6-outputs)); a longer name that starts with its
bytes (`runtime/worker.mojo` under the root `/work`) or the same name under
another directory (`/home/someone/work`) is not it
([dir_match.zig](../dir_match/dir_match.zig)).
The compiler records source file names in a linked program (for error
locations); they are recorded relative to the package (`hello.mojo`), not as
paths inside the action. A package (`.mojoc`) records them as
`<import name>/<file>.mojo`: `mojo precompile` ignores
`-strip-file-prefix`, so the wrapper runs it from the directory that holds
the staged package (`mojo_precompile_cmd`, [`tools/mojo_compile.zig`](tools/mojo_compile.zig)), and the same
sources give the same bytes under any buck-out path or isolation directory
([test 21](../tests/README.md#21-location-path)). The exit 4 check cannot
see into a `.mojoc`, whose payload is compressed; test 21 is what holds it.

A built binary loads a few shared libraries from the toolchain
(`komira//tools/build/toolchains:mojo_runtime`: the Mojo runtime and the pinned C++ runtime,
about 24 MB). The runnable directory of a binary (`[runnable]`) holds the
binary and a copy of those libraries in `lib/`, where its run path finds them,
so it starts from anywhere with no environment. `RunInfo` points at it. A
binary's `helpers` (`{file name: target}`, e.g. a `zig_exe`) sit beside it
there, and in `bin/` of its bundle, where it finds them next to its own
executable ([helpers.bzl](helpers.bzl)). A `mojo_helper_check` (same file)
runs a helper's copy in `[runnable]` as a build action, so a binary that lost
it, or a copy that does not start, is red.
(`act launch` ([`act.zig`](tools/act.zig)) starts a binary from outside its
runnable directory, pointing the loader at the toolchain's `lib/`.) The list of
libraries is checked against what the loader actually maps during a run
([test 8](../tests/README.md#8-host-floor-and-runtime-libraries)).

**Two runtime surfaces.** `buck2 run` and `[run_check]` start a binary from its runnable directory, whose
`lib/` holds only the libraries a run loads (`komira//tools/build/toolchains:mojo_runtime`).
Gated library tests and `buck2 test` of a `mojo_test` still run the binary
with `LD_LIBRARY_PATH` set to the compiler's `lib/`, a superset. A test that
passes there can therefore load a library the runnable directory lacks; the
runtime-library check keeps the subset equal to what a real run loads. Moving
the gated tests onto the runnable directory would change the command of every
gated test action, and so their cache keys.

## The SBOM of a program: `[sbom]`

`//p:prog[sbom]` is `prog.cdx.json`, a CycloneDX 1.5 JSON document of the
`mojo_binary` `prog`, made from its build graph ([`sbom.bzl`](sbom.bzl)):

- `metadata.component` is the program: type `application`, named by the target's name, `bom-ref`
  `program:<name>`.
- `components` holds, in `bom-ref` order:
  - `native:<library>`: each vendored C library the program's link takes an archive of, through its own
    C deps or those of its Mojo packages (aws-lc, s2n-tls, zstd, ...), with `version`, a `SHA-256` hash of
    the pinned source archive and its URL (`externalReferences`, type `distribution`). They come from
    `THIRD_PARTY_PINS` in [`one_definition/libraries.bzl`](../one_definition/libraries.bzl), the table
    each library's BUCK file downloads its archive from; an archive of a `third_party` package with no row
    there fails the analysis.
  - `package:<import name>`: each package of the closure of `deps`, every Mojo package the program's
    compile reads through `-I`, direct and transitive. A package outside the closure is never named, nor
    is the program.
  - `toolchain:mojo-compiler`: the Mojo compiler package the program is compiled with and its runtime
    libraries are cut from, with the version, SHA-256 and URL of its pin in
    [`platforms/table.bzl`](../platforms/table.bzl) (the toolchain's `mojo_version`, `mojo_sha256` and
    `mojo_url`).
- No timestamp and no serial number: one build graph gives the same bytes on every worker.

Not listed: a library a package opens at run time rather than links (zlib, see `dlopen`), the C
library of the host (a dynamic program links glibc of its `os_floor` at run time), and first-party C code
under `src/`, which is part of its package.

The document is written at analysis, then held by [`sbom_check`](tools/sbom_check.zig) to what the build
reads, not to the walk that wrote it: its packages to the closure's `.mojoc` files, the ones the compile
reads; its native libraries to the program's link inputs, the arguments the link of `mojo build` appends
(`link_tail`), each archive mapped to a library by the package its path lies in; and each native and
toolchain component to having a version and a SHA-256. A package or a library missing or extra, an
archive of a `third_party` package with no pin, a component listed twice, without a version or a hash,
a missing toolchain, or a document that is not CycloneDX 1.5 of the program fails the action, naming
each, and there is no `[sbom]`. Building `[sbom]` builds every package of the closure (behind its welded
tests) and the C archives the program links, not the program. Tests: `//tools/build/mojo:sbom_check_unit`,
and on real programs `tests//functional/mojo_sbom:sbom_names_the_closure`,
`tests//functional/mojo_sbom:sbom_names_the_native_libraries`,
`tests//functional/mojo_sbom:sbom_check_refuses_a_missing_package` and
`tests//functional/mojo_sbom:sbom_check_refuses_an_unlisted_library`.

### Static programs

`mojo_binary(static = True)` ([static.bzl](static.bzl);
[docs/design/static_mojo_programs.md](../../../docs/design/static_mojo_programs.md))
makes a program that is one ELF executable with no `PT_INTERP`, no `PT_DYNAMIC`
and so no `DT_NEEDED`: it starts on a host with any C library or none, and as
the first process of a container. It is built in four actions:

1. `mojo build --emit object` of the program, with the flags of an ordinary
   compile (`[object]` is that object file);
2. `rt_entries check` ([tools/rt_entries.zig](tools/rt_entries.zig)): the
   object imports no Mojo runtime entry point (a name the toolchain's runtime
   libraries define) that the static runtime
   ([third_party/mojo_compiler_rt](../../../third_party/mojo_compiler_rt/README.md))
   does not define. A refused program fails here, before the link, naming the
   entry point and the file of Modular's source that defines it;
3. the link, by the pinned zig through `zig_launch`: the object, the C
   libraries of the closure built for musl (below) and the static runtime's
   archive, `-static` against zig's musl (the platform row's
   `static_zig_triple`), with an 8 MiB default thread stack (`-z stack-size`);
   a C++ library's `-lc++` links zig's libc++ built for musl;
4. `static_elf` ([../native/static_elf.zig](../native/static_elf.zig)), a
   validation of every build that holds the program: an ELF executable for
   the toolchain's CPU, no interpreter, no dynamic section, and no program
   header a static executable does not carry.

`[runnable]` holds the program (and its `helpers`) with no `lib/`; `[run_check]`
runs it from there. `[sbom]` is the same as an ordinary program's. There is no `[shared]`.

The C libraries of a static program's closure (each `cxx_library` in `deps`,
and those a Mojo package's `MojoInfo.c_link` brings, the archives of libraries
built with buildrules among them) are compiled a second time, for musl.
`mojo_binary` gives a static target `_static_deps`, its `deps` again behind a
configuration transition (`static_transition`) that adds the prelude's `abi`
constraint at `musl`; in that configuration the C/C++ toolchain
(`toolchains//:cxx`, [cxx.bzl](cxx.bzl)) compiles for the platform row's
`static_zig_triple` instead of its glibc `zig_triple`, and s2n-tls takes its
musl feature list (third_party/s2n-tls/features_musl.bzl). Only the C link is
read from that copy: the Mojo packages of the program are the ordinary
`.mojoc` files of `deps`. So an ordinary program's graph has no musl
configuration, and a library's C is compiled for musl only when a static
program's closure holds it. `static_built` ([static.bzl](static.bzl)) builds
any targets in that configuration without a program (the s2n-tls probes for
musl, `tests//functional/s2n_probes:musl`).

Refused at analysis, each naming the target and the reason
([`analysis_refusals_static`](../selftest/analysis_refusals_static.zig)): a
target configured for macOS, or for a row with no `static_zig_triple`; a
closure that declares `dlopen` (a static program cannot load a shared library);
and `static` given by a `select` that chooses True for a program with `deps`
(`mojo_binary` reads `static = True` at load to configure the closure for musl,
and a `select` is not known there). The default, `static = False`, leaves an
ordinary target's commands and action keys as they were.

## Optimization levels

Tests compile at `-O0`; what ships compiles at `-O3`. A test is built, run
once and thrown away, so its compile is most of what it costs, while a binary
or shared library runs in production.

| what | level | override |
|---|---|---|
| `mojo_test` | `-O0` | `optimization_level` |
| each `test_srcs` file of a `mojo_library` (the gate) | `-O0` | `test_optimization_level` |
| a README's examples (`[tests][readme]`) | `-O0` | `test_optimization_level` |
| a `mojo_shared_lib`'s `gate_srcs` drivers | `-O0` | `driver_optimization_level` |
| `mojo_binary`, and its `[shared]` library | `-O3` | `optimization_level` |
| the shared libraries a bundle packs (a binary's `[shared]`) | `-O3` | the binary's `optimization_level` |

The level belongs to the target that compiles: nothing a consumer declares
changes it. A test linking a shared library or a C/C++ library links it as
that library's own target built it (a `.so` at `-O3`, a C library at its own
`compiler_flags`); a `.mojoc` holds no machine code, so a package has no
level of its own and is compiled into each binary at that binary's level. A
`[run_check]` runs the binary its target built. A test program declared as a
`mojo_binary` (for `expected_stdout`) states `optimization_level = "0"`
itself, as [`examples/aws_lc`](../examples/aws_lc/BUCK) and
[`examples/s2n_tls`](../examples/s2n_tls/BUCK) do. Levels are `0` to `3`;
anything else is refused at analysis. Each compile records the level it
puts on its command line, and the rules return the record as
`MojoOptLevelInfo` ([`opt_level.bzl`](opt_level.bzl)). A
`mojo_opt_level_check` target fails analysis unless each of its rows
(target, action category, level) holds: `:opt_levels` in
[`examples`](../examples/BUCK), [`examples/aws_lc`](../examples/aws_lc/BUCK)
and [`examples/s2n_tls`](../examples/s2n_tls/BUCK) hold the defaults and the
test programs' `-O0`, and
[`tests//functional/opt_level:levels`](../tests/functional/opt_level/BUCK)
the overrides.

Why `-O0`: a `.mojoc` holds no machine code, so each test program generates
the machine code of every function it reaches in its closure, and a test that
runs a plan compiles most of the engine. At `-O0` the compiler does that in
less wall time than at `-O1`, with more CPU time and more memory. Each test below compiled at both levels on the build farm, from
one commit, with every other action a cache hit (wall: the worker's execute
time from the build's event log; peak: the compile's largest process, as the
toolchain's `busybox time -v` printed it):

| test | compile `-O1` | compile `-O0` | CPU time `-O0` / `-O1` | peak `-O0` / `-O1` |
|---|---|---|---|---|
| `sdk_exec` `test_run_plan_remote` | 878 s | 508 s | 3.6 | 3.0 |
| `sdk_exec` README, the `run_plan_write` example | 682 s | 362 s | 3.1 | 3.0 |
| `so` `test_bound_source` | 1288 s | 617 s | 3.9 | 2.5 |
| `sql_run` `test_sql_run_beside_run_plan` | 833 s | 440 s | 3.6 | 2.7 |
| `bench_q6_phases` `test_probe_phases` | 762 s | 363 s | 2.7 | 2.9 |
| `pipeline_exec` `test_sink_count_distinct` | 423 s | 298 s | 2.3 | 3.0 |
| `unicode_norm` `test_nfkc_edges` | 20 s | 14 s | 1.1 | 1.4 |
| `unicode_norm` `test_password_forms` | 18 s | 13 s | 1.1 | 1.3 |

The runs of these tests (`mojo_gated_test`, from the same builds' event logs)
took longer at `-O0`, the longest 20 s against 4 s at `-O1`, far inside their
time limits.

## Assert level, defines and memory cap

```python
mojo_library(
    ...
    test_srcs = ["tests/test_hostile_input.mojo"],
    test_assert_level = "none",       # -D ASSERT=none for each test_srcs build
    test_defines = ["KOMIRA_X=1"],     # -D KOMIRA_X=1 for each test_srcs build
    test_memory_cap_mib = 2048,       # default at ASSERT=none: 4096; 0: no cap
)

mojo_test(..., assert_level = "all", defines = ["KOMIRA_X"], memory_cap_mib = 1024)
mojo_binary(..., assert_level = "none", defines = ["KOMIRA_X=1"])
```

The attributes are in [`defines.bzl`](defines.bzl). An unset one writes
nothing, so a target that sets none of them has the commands, and the action
keys, it had before they existed.

- **Assert level** (`test_assert_level` on `mojo_library`, `assert_level`
  on `mojo_test` and `mojo_binary`) is `-D ASSERT=<level>` on `mojo build`,
  the define Mojo's `debug_assert` reads: `none` turns every `debug_assert`
  off, `safe` (the compiler's default) keeps the ones declared
  `assert_mode="safe"`, `all` turns every one on, and `warn` turns every one on
  and prints a failure instead of aborting. Any other value is refused at
  analysis. It reaches the code of every package compiled into the program,
  not only the program's own file: a `.mojoc` holds no machine code, so its
  `debug_assert`s are settled in the `mojo build` that generates the code
  ([`tests//functional/assert_level`](../tests/functional/assert_level/BUCK):
  a library's asserts are off in its test at `none`; the twins in
  [`tests//negative/assert_level`](../tests/negative/assert_level/BUCK) fail
  at `all` and at the default level).
- **Defines** (`test_defines`, `defines`) are `-D <entry>` each, in order,
  after the assert level: `NAME` or `NAME=VALUE`, `NAME` an identifier, none
  twice, and never `ASSERT` (set the assert level instead). A define read in a
  function body (`std.sys.defines.get_defined_string`) sees the value in the
  program's file and in a package's code alike.
- **Memory cap** (`test_memory_cap_mib`, `memory_cap_mib` on `mojo_test`): the
  gate ([`gate mojo --mem-cap-mib`](../run/README.md)) sums the resident memory
  of the test's process tree from `/proc` every 0.1 s and, past the cap,
  kills the test and everything below it, reports it (`GATED TEST FAILED: <label>
  (exit 137)`) and adds `MEMORY CAP: killed <label> at <n> MiB
  resident, over its cap of <cap> MiB`. A test that allocates without bound
  therefore fails instead of exhausting the worker. Unset, a test at
  `ASSERT=none` (a hostile-input test, whose bounds checks are off) is capped
  at 4096 MiB and any other test is not; `0` turns the cap off. The cap is
  sampled: a test can pass it by what it touches in one interval. It caps
  resident memory, not address space: the Mojo runtime's allocator reserves
  address space in 1 GiB regions when it starts, and a test under an
  address-space limit of a few GiB (`ulimit -v`) aborts before its first line.
  The test leads a session and process group of its own, which its children
  join unless they leave it. The gate kills that process group (only the
  group, by number) once the test has exited, if `/proc` cannot be read, and
  if the gate is signalled (SIGHUP, SIGINT, SIGTERM) or killed (SIGKILL,
  through a tether process outside the group, which the cap's kill does not
  reach). That reaches a child reparented out of the test's process tree,
  which the cap's kill (by parent pid) misses, as long as it is still in the
  group. It does not reach a reparented process that has left the group (a
  new session, or `setpgid` into another group).
  On macOS the resident memory is read from libproc instead of /proc
  ([`proctab_darwin.zig`](../run/proctab_darwin.zig) says what differs).

The `mojo_library` attributes apply to each `test_srcs` build and run, and
the assert level and defines to its coverage builds (the coverage binary and
the branch coverage bitcode); not to the package's
`mojo precompile`, the README's examples, or a coverage run under kcov, which
is not capped. `mojo_binary`'s apply to its `[shared]` library too.
Test 49 ([`tests/README.md`](../tests/README.md#49-assert-level-defines-and-memory-cap))
reads the commands and runs the fixtures.

## Where a program runs: runs_on and host

```python
mojo_binary(..., runs_on = "aws-lambda")
mojo_binary(..., runs_on = "machine", host = "owned")   # one worker per core
mojo_test(..., runs_on = "cloud-run")
mojo_shared_lib(..., runs_on = "machine", host = "shared")

mojo_library(..., entry = True)   # an entry library: may read the setting
```

```sh
./buck2 build //path:program -c mopm.runs_on=cloud-run              # this build only
./buck2 build //path:program -c mopm.runs_on=machine -c mopm.host=shared
```

A program says where it runs, and is compiled for that place
(komira-ai/mopm, docs/design/build-settings.md). `runs_on` is
`"aws-lambda"`, `"cloud-run"` or `"machine"`; `host` is `"shared"` or
`"owned"`, only with `runs_on = "machine"` and required there. They are
attributes of `mojo_binary` (and its `[shared]`), `mojo_shared_lib` and
`mojo_test`, in [`runs_on.bzl`](runs_on.bzl): the setting belongs to the
target that compiles a program, as its optimization level does.

- **The defines.** The setting is `-D MOPM_RUNS_ON=<place>` and, on a
  machine, `-D MOPM_HOST=<host>`, on the target's own compiles (a binary and
  its `[shared]`, a test and its coverage build, a shared library and its
  coverage build; not a shared library's gate drivers), after the assert
  level and before `defines` ([Assert level, defines and memory
  cap](#assert-level-defines-and-memory-cap)). `defines` may not name
  `MOPM_RUNS_ON` or `MOPM_HOST`. A target that sets neither attribute,
  built without the `-c` keys, writes no define: its commands and action
  keys are what they were before the attributes existed. A library's
  `mojo precompile` and its welded tests are never given the setting, under
  `-c` too: a `.mojoc` is the same for every place.
- **`-c mopm.runs_on` and `-c mopm.host`** override the attributes for one
  build, as mopm's `--runs-on` and `--host` override `[build]`.
  `-c mopm.runs_on` replaces both attributes, so the host then comes from
  `-c mopm.host` alone; `-c mopm.host` alone keeps `runs_on` and replaces
  the host. The macros read the keys when the BUCK file is loaded and pass
  them as `mopm_runs_on` and `mopm_host`, which a BUCK file may not set
  (a fixture of the tests cell may, to stand for the keys). The keys apply
  to every program, test and shared library of the build:
  `-c mopm.runs_on=machine` without `-c mopm.host` refuses each of them.
  Buck2 reads an empty value (`-c mopm.runs_on=`) as no value.
- **The check.** The attributes are checked first, then the merged setting,
  at analysis, with mopm's messages in komira's words: `-c mopm.runs_on=<v>`
  for `--runs-on <v>`, `-c mopm.host=<v>` for `--host <v>`, the attribute
  `runs_on` for `[build] runs-on`. A program or shared library built for
  macOS may not run on `aws-lambda` or `cloud-run`; a test may. The table
  of every input, its defines or its message, is mopm's
  `spec/build-settings.md`; `tools/build/mojo/spec/build-settings.md`
  is a copy of it, byte for byte, as komira-ai/mopm#429 merged it, and
  [`tests//functional/runs_on:table`](../tests/functional/runs_on/BUCK)
  holds the rules to every row of it.
- **Only an entry reads the setting.** A `mojo_library` whose `srcs` name
  `MOPM_RUNS_ON` or `MOPM_HOST` is refused unless it sets `entry = True`,
  and an entry library is refused a read at the left margin (a module-level
  `comptime`): read it in the function body that uses it, where it is
  settled in the program's `mojo build`. The check is the library's
  validation `setting_reads` ([`setting_reads.bzl`](setting_reads.bzl)), a
  text search of its sources, so every build holding the library fails on
  it; no compile reads its result.

Each compile records the `-D` text it puts on its command line, and the rules
return the record as `MojoDefinesInfo`. A `mojo_defines_check` target fails
analysis unless each of its rows (target, action category, text) holds:
[`tests//functional/runs_on:defines`](../tests/functional/runs_on/BUCK).
The programs there print the setting their compile was given, held by
their `expected_stdout`; the refused inputs are in
[`tests//negative/runs_on`](../tests/negative/runs_on/BUCK), each message
held by the selftest scenarios
[`analysis_refusals_mojo`](../selftest/analysis_refusals_mojo.zig) and
[`config_refusals`](../selftest/config_refusals.zig).

### The same program from mopm build: mopm_build_parity

```python
load("@komira//tools/build/mojo:mopm_build_parity.bzl", "mopm_build_parity")

mopm_build_parity(
    name = "mopm_cloud_run",
    srcs = ["show_choice.mojo"],
    binary = ":cloud_run",
    deps = ["//src/app_entry:app_entry"],
    manifest = "mopm/cloud_run.toml",
    mopm = "toolchains//:mopm_0_0_168",
)
```

The other build path of a setting: `manifest` (a mopm.toml whose
`[targets] bins` names one program, a path of `srcs`, and whose `[build]`
says where it runs) is staged as `mopm.toml` beside `srcs`, and the pinned
`mopm` (a release with `[build]`, 0.0.157 or later) runs `mopm build` in that
package. mopm resolves the setting and writes its defines onto the program's
`mojo build` itself. The action, the Zig tool
[`tools/mopm_build.zig`](tools/mopm_build.zig), gives mopm an environment
(`--prefix`) whose `lib/mojo` is empty and whose `bin/mojo` is the compile
wrapper, with `--target-cpu` and one `-I` per package of the closure of `deps`
after `build`: those, and the wrapper, are what differ from a user's
`mopm build`, whose environment holds its installed packages. The program is
run as a mojo_binary's run check runs (`act run-check`), with the stdout of
`binary`'s `[run_check]` as the stdout it must print, so the target builds
only when both build paths gave a program that prints the same bytes.
[`tests/app_entry`](../../../tests/app_entry/BUCK) builds `show_choice.mojo`
both ways for each value of the setting. The rule's negative cases, a
manifest that names another place than `binary` and one with no `[build]`,
are [`tests//negative/mopm_build_parity`](../tests/negative/mopm_build_parity/BUCK),
built by the scenario
[`red_builds_mopm_build_parity`](../selftest/red_builds_mopm_build_parity.zig).

## Test data, environment and scratch

Every test, a `test_srcs` test of a `mojo_library` or a `mojo_test` run by
`buck2 test`, runs from a tree staged for that test alone:

```
root/bin/<test>       the test binary
root/share/<dest>     each declared data file
```

```python
mojo_library(
    ...
    test_srcs = ["tests/test_reader.mojo"],
    test_data = {
        # A list: each source is staged at its path from the cell root.
        "tests/test_reader.mojo": ["fixtures/a.parquet"],
    },
    test_env = {"READER_MODE": "strict"},
)

mojo_test(
    ...
    data = {"golden/out.txt": "fixtures/expected.txt"},  # a dict: {dest: source}
    env = {"READER_MODE": "strict"},
    args = ["--reader-binary=$(exe_target //tools:reader)", "--golden=$(location :golden)", "--strict"],
)
```

- **Current directory.** The gate ([`gate mojo`](../run/README.md)) starts the test
  in `root/share` (an empty directory when nothing is declared). A test in
  package `pkg` that declares `fixtures/a.parquet` opens it as
  `pkg/fixtures/a.parquet`, the path it has in the repository. A file the
  test did not declare is absent, whether or not it exists in the repository,
  and so are the action's other inputs.
- **`test_data`** is keyed by `test_srcs` entry, so a fixture edit re-runs
  only the tests that declared it. A value is a list of sources, or a dict
  `{dest: source}` (a build output must use the dict form). A destination
  must be a relative file path with no empty, `.` or `..` segment, and may
  not also be the directory of another destination. `mojo_test` takes the
  same value as `data`.
- **`test_env`** (`env` on `mojo_test`) adds variables. The runner owns
  `PATH`, `LD_LIBRARY_PATH`, `LD_PRELOAD`, `DYLD_LIBRARY_PATH`,
  `DYLD_FALLBACK_LIBRARY_PATH`, `DYLD_INSERT_LIBRARIES`, `TMPDIR`,
  `TEST_TMPDIR`, `HOME` and `PWD`; setting one is refused at analysis.
  The variables are given to the test process only: the gate builds the
  test's environment itself and reads none of its own state from it, so a
  name such as `BIN`, `rc` or `MARKER` reaches the test and cannot change the
  verdict (the gate's unit tests, [`mojo_test.zig`](../run/mojo_test.zig)).
- **`args`** (`mojo_test` only) are the test's command-line arguments under
  `buck2 test`, in order. Configuration reaches a test as flags, so a test
  that needs a tool or file is given its path this way rather than through
  `env`. `$(location <target>)` is the path of the target's default output:
  use it for a file. `$(exe_target <target>)` is the target's run command
  (`RunInfo`), built for the test's platform: use it for a program. For a
  `mojo_binary` that is the binary inside its runnable directory, with lib/
  beside it; `$(location)` of a `mojo_binary` is the bare executable, which
  cannot load its runtime libraries. A run command of more than one word is
  not split: it reaches the test as one argument. (`$(exe <target>)` is the
  same command built for the execution platform; the two are the same
  binary only while the test's platform is its execution platform.) What a
  macro names becomes an input of the test, so it is present on the worker;
  because the test runs from `root/share`, every such path is absolute (the
  rule writes it under `@KOMIRA_ACTION_DIR@/` and the runner replaces that
  with the action's directory, so an argument may not hold that text
  literally). An argument is never exported, whatever its text.
  `buck2 run` and `[runnable]` do not pass `args`. A library's `test_srcs`
  take none: a gated test is a unit test of its package and gets everything
  it reads through `test_data`
  ([`mojo_test_testdata:mojo_test_args`](mojo_test_testdata/BUCK), run by
  `buck2 test` in the pull-request check).
- **Scratch.** `TEST_TMPDIR` (equal to `TMPDIR`) and `HOME` are two empty
  directories the runner makes for this run inside the action's working
  directory, so no two runs share them, and they are removed afterwards.
- **Finding data from the executable.**
  [`komira//src/runtime_paths:runtime_paths`](../../../src/runtime_paths/src/runtime_paths/__init__.mojo)
  (the old label `komira//tools/build/mojo/runtime_paths:runtime_paths` is an alias of it)
  gives `executable_path()`, `install_root()` (the parent of the binary's
  directory), `share_dir()`, `data_path(rel)`, `read_data(rel)` and
  `test_tmpdir()` (which raises rather than fall back to `/tmp`). A bundle
  has the same layout (`bin/<name>`, `share/`), so the same call finds a
  bundle's `data` and a test's declared data; nothing reads a runfiles tree
  or an environment variable.
- **Reading a resource.** Library code uses
  [`resources`](../../../src/resources/src/resources/resources.mojo):
  `read_resource(name)` and `resource_path(name)`, where `name` is the file's
  path under `share/` (its repository path, for a list entry). A test declares
  the file in `test_data` / `data`; a shipped program's `mojo_bundle` lists it
  in `data` as `share/<name>`, so both use the same name. An undeclared name
  raises an error naming the file and where to declare it.
  A program finds `share/` as `<exe>/../../share`, so a built program that is
  a test's data is staged the way a bundle lays it out: its `[runnable]`
  directory at `<tool>/bin` and its resources at `<tool>/share/<name>`.
  `mojo_bundle` ships `data` files mode 0644, so a shipped script is run
  through its interpreter (`bash <path>`), not executed directly.

### Unix sockets on a Mac: `access = ["loopback"]`

A macOS job of the farm has TCP and UDP on the Mac's loopback and no Unix
socket: its sandbox refuses `bind(2)` of a socket path with EPERM. A library
whose welded tests or README examples bind Unix sockets below their
directory says `access = ["loopback"]` (`//src/http_client:http_client`),
the wording of buildrules' `blackbox_test`. Built for macOS, every action of that library then runs on
the execution platform `komira//tools/build/platforms:darwin-arm64-loopback`:
the macOS workers' set with the pairs of `[komira_re]
darwin_arm64_loopback_properties` added, which ask the farm for Unix sockets
below the job's directory ([access.bzl](access.bzl), and
[the platforms README](../platforms/README.md#macos)). Built for Linux
nothing changes. An unknown name is refused when the BUCK file loads; with
remote execution and the key unset, the library fails analysis for macOS,
naming the key.

A library built with buildrules' `mojo_package` says it twice
(`src/http_server/BUCK`). `mojo_package(access = ["loopback"])` places the
package's macOS test runs and its gated `:lib` on buildrules' platform
`buildrules//platforms:macos_aarch64_loopback`, which
[with_buildrules.bzl](../platforms/with_buildrules.bzl) registers with the
executor of `darwin-arm64-loopback`; `.buckconfig` points buildrules' key
`[buildrules_re] macos_loopback_properties` at the same `[komira_re]` key.
`mojo_adopted_library(access = ["loopback"])` places the actions of the
adopted target, the README gate's among them, on `darwin-arm64-loopback`
([adopt.bzl](adopt.bzl)).

## Compile refusals: mojo_compile_refusals

```python
load("@komira//tools/build/mojo:compile_refusals.bzl", "mojo_compile_refusals")

mojo_compile_refusals(
    name = "probe",
    srcs = ["probe.mojo"],
    fixtures = {
        "fixtures/no_such_column.mojo": "constraint failed: komira_direct: the schema has no column of this name",
        "fixtures/sum_of_non_number.mojo": "constraint failed: komira_direct: sum_of needs a numeric column",
    },
)
```

A check made at compile time (a `comptime assert`, a parameter's type) is
tested by programs that must not compile. `fixtures` maps each such program,
a path in the package, to text the compiler's refusal must hold; `srcs` are
modules the fixtures import, staged beside them with the staged tree on `-I`;
`deps` are Mojo libraries the fixtures import, whose full closure is on `-I`
as on a `mojo_binary`'s compile, one directory per `.mojoc`.
Each fixture is one action: `mojo build --emit object` of it through the
compile wrapper (the hermetic environment and the [compile
watchdog](#the-compile-watchdog)), run by the Zig tool
[`tools/mojo_compile_refusals.zig`](tools/mojo_compile_refusals.zig). The
action passes only when the compile is refused and its output (stdout or
stderr) holds the fixture's text byte for byte. It fails, naming the target
and the fixture and printing the last 40 lines of each output stream, when:

| the compile | the line |
|---|---|
| exits 0 | `<fixture> compiled, but it must be refused with ...` |
| is refused without the text | `<fixture> is refused (exit N), but its output does not hold ...` |
| is stopped by the watchdog (exit 124) | `the compile watchdog stopped an idle compiler (exit 124), which is not a refusal` |
| is killed by a signal, exits 128 or more, or prints LLVM's `Stack dump:` | `the compiler crashed (...), which is not a refusal` |
| ends with an exit of the wrapper's own (2, 3, 4, 126, 127; see its header) | `the compile wrapper failed (exit N) before the compiler could refuse it` |

A fixture is a source the passing action reads, not a target that fails, so a
package of fixtures builds green in the pull request's check and a check that
stops refusing turns it red. When two checks apply to one program the compiler
reports the first it meets, so each fixture holds one fault. The target's
output is a directory per fixture holding `refused.txt`, the line naming the
fixture and its text. Analysis refuses a target with no fixture, a fixture
with an empty text (every refusal would hold it), a fixture that is not a
`.mojo` file, a fixture that is also in `srcs`, and a dep that is not a Mojo
library.

The first fixtures are the probe of
[komira_direct](../../../docs/design/komira_direct.md#2-what-the-compiler-checks)
([`compile_refusals_testdata`](compile_refusals_testdata/BUCK)): a toy typed
plan whose builders check their arguments with `reflect[S]` and `comptime
assert`, its fault-free program (`probe_main`, whose printed plan is its
`expected_stdout`), and that program with one line changed per fault. Its
`deps` target refuses a fixture with the `comptime assert` of a library it
imports through `deps`; `tests/app_entry` refuses programs that call
`app_entry` with no build setting. The
rule's negative cases, a fixture that compiles and a fixture refused with
another message, are
[`tests//negative/mojo_compile_refusals`](../tests/negative/mojo_compile_refusals/BUCK),
built by the scenario
[`red_builds_mojo_compile_refusals`](../selftest/red_builds_mojo_compile_refusals.zig).

## Protobuf: mojo_proto_library

```python
load("@komira//tools/build/mojo:proto.bzl", "mojo_proto_library")
```

`mojo_proto_library(name, srcs, deps, proto_deps, import_prefix, strip_import_prefix, bundle_proto_deps, module_names, messages_only, one_declaration_per_file, test_srcs)`
runs protoc with the `protoc-gen-mojo` plugin over `srcs` (`.proto` files)
and precompiles the generated directory, one `<stem>.mojo` per `.proto` plus
an `__init__.mojo`, into `<name>.mojoc`.

- **`srcs`**: `.proto` files, each a path in the package or a label of
  another package's file (an `export_file` named by the file's path there,
  `//protos:proto/agent/v1/host.proto`), so a directory of `.proto` files that
  another build also reads stays where it is.
- **`strip_import_prefix`** (default empty, named after Bazel's attribute): a
  leading directory removed from each source's path, its path in the package
  that holds it, before `import_prefix` is joined to it. With
  `strip_import_prefix = "proto"` the file above is imported as
  `agent/v1/host.proto`. A source that does not lie under the prefix is
  refused at analysis, naming the file and the prefix.
- **`one_declaration_per_file`**: each module is written as a facade and two
  files per declaration, so that changes of different declarations merge ("Generated
  files under 1000 lines" below). Only for a library with that need.
- **`module_names`** (import path -> module): the module a generated file is
  written as, in place of its basename's stem. The generated package is flat,
  so two files with one basename (`agent/v1/maintenance.proto` and
  `operator/v1/maintenance.proto`) need it. The check is the one
  `mojo_gcp_client` makes, in one function both rules call
  ([`proto.bzl`](proto.bzl), `check_module_names`): an entry for a file the
  target does not generate, a module that is not a Mojo module name (or is
  `__init__` or `_parts`), and a generated stem that is not a module name and
  is not renamed are refused at analysis.
- **`messages_only`** (default `False`): generate the messages and no service
  client. A `.proto` that declares a `service` otherwise gets its client too,
  which imports the transport (grpc, http_core, async_rt and what they reach);
  with `messages_only = True` the package needs only the message runtime,
  `proto_codec`, in `deps`.

**Generated sources are not committed.** A library of `mojo_proto_library`,
`mojo_db_proto_library`, `mojo_gcp_client` or `mojo_aws_client` is built from
what its generator writes in the build, the form this section describes. A
package that holds `generated/<name>/` fails at load. A `mojo_proto_library`
takes `dir_is_import_name = True`, which names `generated/<import_name>/` as the
directory that must not be committed: the `[targets] lib` of a mopm package must
be a directory named like the module Mojo imports, and the target cannot always
have that name.
The library of a mopm package that `built.bzl` lists is generator output too:
its `mopm.toml` has a `[generated.<id>]` table whose `out` is the library's
directory, nothing of it is committed, and `mojo_package(generated = ...)` hands
the output of its `<name>_gen` to buildrules' compile.
Reference: [`../gen/README.md`](../gen/README.md).

Other Mojo targets name a `mojo_proto_library` in `deps`
like a `mojo_library`. Its `deps` are the Mojo libraries the generated code
imports (its runtime). A `.proto` is imported by other `.proto` files at
`import_prefix` joined with its path (in its package, after
`strip_import_prefix` is removed); `proto_deps` names the
`mojo_proto_library` targets whose files these import. The generated package
is flat, and a reference to a message of another file is generated as a
module of the same package: with `bundle_proto_deps = True` the whole
`proto_deps` closure is generated into this package too, or, with
`bundle_only = [<import path>, ...]`, only those files of it (a closure often
holds files that only declare options, which need no Mojo). Sub-targets:
`[gen]` (the generated directory), `[<module>.mojo]`, `[proto]` (the staged
`.proto` files). With `test_srcs` (and optionally `test_data`, `test_env`),
the package is welded to its tests exactly like a `mojo_library`: the call
becomes `<name>_gen` (generation only; it carries the `.proto` files, so
another proto library that imports them names `:<name>_gen` in `proto_deps`)
and `<name>`, a `mojo_library` over the generated files whose `.mojoc` is not
produced until every test passes. The welded form generates only the target's
own `srcs` (`bundle_proto_deps` and `bundle_only` are refused with it). Without
`test_srcs` a generated package is gated only through the tests of the
libraries and binaries that depend on it. A library listed in
[`../gen/built.bzl`](../gen/built.bzl) is always the two targets, `<name>_gen`
and `<name>`, with or without `test_srcs`. Generation is deterministic, checked by
comparing two uncached builds
([test 23](../tests/README.md#23-protobuf)).

```python
load("@komira//tools/build/mojo:proto.bzl", "mojo_db_proto_library", "proto_srcs")
```

`mojo_db_proto_library(name, srcs, outs, deps, proto_deps, import_prefix)`
runs protoc with `protoc-gen-mojo-db` instead, and precompiles its output the
same way. It is two targets, as the welded form is: `<name>_gen`, the generation,
and `<name>`, a `mojo_library` over its files with no tests of its own. For each message of `srcs` annotated `(komira.db.table)` the plugin
writes a struct implementing `db.DbStorable` (column names and
logical types, `to_row`/`from_row`, `insert_sql`, CREATE TABLE statements)
into `<stem>_db.mojo`; a `.proto` with no table gets no file, so `outs` states
the files, and a stated file the plugin does not write fails the generation.
The options are defined in `proto-codegen/db/options.proto`, imported as
`komira/db/options.proto` through the `proto_srcs` target
`komira//tools/build/proto-codegen:db_options` in `proto_deps`. protoc hands
a plugin the descriptors of the whole import closure with their custom
options, which the plugin decodes from the raw request bytes; no
descriptor-set flag is passed. `deps` holds the `db` runtime the
generated code imports. `proto_srcs(name, srcs, import_prefix, proto_deps)`
names `.proto` files that others import but no Mojo is generated from. `mojo_routes_proto_library` (HTTP routes from `google.api.http`): [its README](../proto-codegen/routes/README.md).

The toolchain, `toolchains//:mojo_proto` (declared by
`komira_proto_toolchains()`, see [toolchains](../toolchains/README.md)), is protoc
29.1 (the sha256-pinned static release build, with its well-known-type
`.proto` files) and `komira//tools/build/proto-codegen:protoc-gen-mojo`,
`:protoc-gen-mojo-db` and `:protoc-gen-mojo-routes`, built from source with the [Rust rules](../rust/README.md) against the
crates in `third_party/rust`. The plugins and their shared crate, `komira_proto_codegen`, are
in [`../proto-codegen/`](../proto-codegen/);
[`tests//functional/proto`](../tests/functional/proto/BUCK) holds the example protos and tests.

### Wire fixtures: proto_fixture_check

```python
load("@komira//tools/build/mojo:proto_fixture.bzl", "proto_encode", "proto_fixture_check")
```

protoc, the reference implementation, reads committed wire fixtures in a build
action, so a producer and a reader under test are held to an implementation
that never saw their code, as far as the legs below reach. A fixture `<stem>`
is three files:

| file | holds |
|---|---|
| `<stem>.hex` | the bytes a producer under test wrote |
| `<stem>.txtpb` | the line `# proto-message: <root>`, then exactly what `protoc --decode=<root>` prints for those bytes |
| `<stem>.canonical.hex` | what `protoc --encode=<root>` writes for the `.txtpb`, the bytes for a reader under test |

The hex format: hex digits, either case, two per byte; spaces, tabs and line
breaks anywhere are ignored; any other character, an odd number of digits and
an empty file are refused. `proto_encode` writes lowercase, 64 digits a line.

`proto_fixture_check(name, fixtures, dir, files, hex, canonical_producer, srcs,
import_prefix, proto_deps)` checks each entry `<stem>: <root>` of `fixtures`
(the root a fully qualified message name, `package.Message`), reading
`<dir>/<stem>.hex`, `.txtpb` and `.canonical.hex` from the package, or from
the `staged_files` target `files` names (`<files>[<dir>/<stem>.hex]`) when
they are another package's. `hex = {<stem>: <label>}` replaces a `.hex` with a
build output. Legs 0 and 5 read the schema as protoc's own descriptor set
(`--descriptor_set_out`, decoded with protoc's `descriptor.proto`), never a
list; the check fails (`SCHEMA`) if that table does not hold one complete row
for every field it declares.

0. The bytes show a producer: the `.hex` is not byte for byte the
   `.canonical.hex` (then both ends of legs 1 and 3 are protoc, and no
   producer is checked), unless the stem is in `canonical_producer`, which
   declares a producer that writes protoc's bytes; and no singular field of
   `<root>` is written twice at the top level (protoc's decode shows only the
   last). This is a necessary condition, not provenance: bytes that differ
   from protoc's can still be hand-made.
1. `protoc --decode=<root>` of the `.hex` is the `.txtpb` after its first
   line, compared byte for byte.
2. That decode holds no field the schema does not declare, at any depth:
   protoc prints one as a bare number (`99: 1`, or `99 {` for a group or a
   length-delimited value that parses as a message) and does not fail, so leg
   1 alone passes it once the `.txtpb` holds the number too.
3. `protoc --encode=<root>` of the `.txtpb` is the bytes of the
   `.canonical.hex`.
4. The `.txtpb`'s first line is `# proto-message: <root>`, so a fixture of
   another message is refused even when both messages give the same bytes and
   text.
5. Every enum value in the decode has a name: protoc prints a value an open
   (proto3) enum does not declare as a number on the field (`kind: 99`),
   exits 0, and parses the number back, so legs 1 to 4 all pass it. The decode
   is walked from `<root>` with the schema table, which places each line in
   its message; a line it cannot place is a failure, not skipped.

Each leg reads protoc's output and the committed files itself, never another
leg's verdict: every leg runs whatever the others found, except that legs 2
and 5 need a decode (when protoc refuses the bytes, leg 1 says so), and a
`.hex` or `.canonical.hex` that is not hex, or a root the schema does not
declare, fails the fixture before any leg (`FIXTURE`). Each failure is
reported on its own line, `proto_fixture: <stem>: LEG <n>: ...`, naming the
file read (for a `hex` override, the build output). The output is a report
with one `PASS` line per fixture, written only when every leg of every fixture
passed: building the target is the check.

What the check cannot see. Under proto3's text format a scalar at its default
is absent from the decode whether or not the producer wrote it, so a producer
that drops a field and one that writes it as zero give the same `.txtpb`; a
singular field written twice inside a nested message decodes as the last
value (leg 0 counts top-level fields only); a forger who appends a repeated
field's tag passes leg 0. So the `.txtpb` says what the bytes mean to protoc,
not everything the producer wrote. Leg 5 proves an enum value has a name, not
that it is the right one. Leg 4 compares two strings an author wrote (the
`fixtures` root and the header line), nothing in the bytes.

The check is held to its own legs: `proto_fixture_case` targets
([`proto_fixture_testdata/BUCK`](proto_fixture_testdata/BUCK)) run it over a
control fixture it must accept and one planted defect per refusal (each leg,
leg 2 at the top level, nested and as a group, and an odd-length `.hex`), and
assert the refusal and its message. Every `proto_fixture_check` and
`proto_encode` action takes their verdicts as an input, so a check that stops
refusing a defect fails every build that checks a fixture, the pull-request
check's included. [Test 23](../tests/README.md#23-protobuf) builds the same
defects end to end as planted-defect twins; those run only in
`build_system_selftests.yml` (nightly and on demand), not in the pull-request
check.

`proto_encode(name, root, txtpb, srcs, import_prefix, proto_deps)` writes
`protoc --encode=<root>` of `txtpb` (which must begin with the same
`# proto-message: <root>` line) as `<name>.hex`, and refuses a text that
encodes to no bytes. It is how a `.canonical.hex` is made:
`./buck2 build <proto_encode target> --out <dir>/<stem>.canonical.hex`. It
runs as a build action, so on the remote executors when the build is
configured for remote execution (as this repository's farm configuration is),
and nobody hand-makes the bytes. Its output is protoc's, so as a `.hex` it
checks no producer (leg 0).

`srcs` are staged at `import_prefix` joined with their path in the package,
and the `proto_deps` closure (`mojo_proto_library`, its welded `<name>_gen`,
`proto_srcs`) and protoc's well-known types are on the proto path, as for
`mojo_proto_library`; protoc reads every `.proto` file of `srcs` and of that
closure. protoc comes from `toolchains//:mojo_proto`; the macros default
`exec_compatible_with` to linux x86_64, the one execution platform that
toolchain pins protoc for.

### Generated Google Cloud clients: mojo_gcp_client

```python
load("@komira//tools/build/cloud:gcp.bzl", "mojo_gcp_client")
```

`mojo_gcp_client(name, protos, deps, bundle_proto_deps, bundle_only, roots,
methods, messages_only, proto_deps, import_prefix, protocol, test_srcs,
**kwargs)`
(`kwargs`: `test_data`, `test_env`, passed to the
`mojo_library`) generates a Google Cloud client at build
time; nothing generated is committed. It is the generation half of the rules
above (`<name>_gen`: protoc-gen-mojo writes the package and its layout probe,
nothing is compiled) plus an ordinary `mojo_library` over the generated
files, so the client is welded like any library: the generated
`_layout_probe.mojo` (one `size_of` per emitted struct) is its first
`test_srcs` entry, followed by the caller's. Output is restricted to the
closure of `roots` (messages) and `methods` (`Service.Method`), at least one
of them required; `messages_only` emits no service. `protocol` is "rest"
(the default) or "grpc", and `messages_only` output is the same under both.
Either service client is `<Service>Client[C: Connector, T: GcpTokenSource]`:
the token source (gcp_core) supplies each request's bearer token. A
"grpc" client calls grpc's `GrpcClient` with classic gRPC, sets
`authorization: Bearer <token>` on each call's `CallOptions` (the token
hook), and raises a non-OK gRPC status through gcp_core's
`gcp_grpc_status_error`.
`protos` takes source paths of `.proto` files only, never a label. The
referenced googleapis files (monitored_resource, logging/type, rpc/status,
...) are generated as sibling modules through `bundle_only`, which
`bundle_proto_deps = True` requires. `deps` is required and non-empty:
nothing is added to the runtime the caller names, and they may be anything
`mojo_library.deps` takes. Every refusal is at analysis. `<name>[gen]` is
the generated directory, with `[gen][<file>]` one generated file and
`[gen][proto]` the staged `.proto` inputs and `[gen][_parts]` the directory
of the parts of a module the generator split (see below; `mojo_library`'s
optional `gen`
attribute re-exports a generating target whole, sub-targets included, as
that sub-target; nothing checks that `srcs` come from it). The module
docstring of
[`../cloud/gcp.bzl`](../cloud/gcp.bzl) has the details;
[`tests//functional/mojo_gcp_client`](../tests/functional/mojo_gcp_client/BUCK) and
[`tests//negative/mojo_gcp_client`](../tests/negative/mojo_gcp_client/BUCK) exercise it.

### Generated files under 1000 lines

A source file is held to fewer than 1000 lines (Mojo hangs on very large
files), and a generated one has no exemption (the hand-written files over
the limit are tracked separately). The generators therefore
split what they write: a module of 1000 lines or more is written as a
FACADE, the file it always had (`compute.mojo`, `<name>.mojo`), holding the
module's documentation and, imported from its parts, every name the module
declares, and its PARTS, `_parts/<stem>_p01.mojo`, `_p02`, ..., holding
the declarations in the order the emitter wrote them. A declaration is
never cut, a part carries the module's `# @generated` header and imports
what it uses (from the module's own imports, and from the parts that
declare it: Mojo modules may import one another in a cycle), and every file
is under the limit. `from <package>.<stem> import <name>` names what it
named before the split. Code that reads a generated module as text (a
scan, a count) reads the facade and then the parts.

The split is `split_file` of
[`proto-codegen/src/split.rs`](../proto-codegen/src/split.rs), applied to every
`.mojo` file of every plugin (`CodeGeneratorResponse::split_oversized`, from
`to_stdout_bytes`) and to `aws-client-gen`'s module. It depends on nothing
but the module's text, so the same input gives the same file set, byte for
byte. It refuses (naming why) a declaration that does not fit a file by
itself, a top-level statement that is neither an import nor a declaration,
a name declared twice, and a module whose facade would reach the limit (about
four thousand names).

**One file per declaration.** The split by size moves declarations between
files, and Mojo needs each generated file small. A library whose `.proto` files
several changes edit at once sets `one_declaration_per_file = True`
(`src/plan_proto`); nothing generated is committed, so changes of different
declarations meet only in the `.proto` files and in the lock's input and key lines. Every module of it, whatever its size, is then written by
`split_by_declaration`
([`proto-codegen/src/split/by_declaration.rs`](../proto-codegen/src/split/by_declaration.rs)):

| file | holds | changes when |
|---|---|---|
| `<stem>.mojo` | the documentation, and a star import of the first `_next` file | the first declaration, in the order of the `_decl` paths, does |
| `_parts/<stem>__<Name>_decl.mojo` | the declaration `<Name>` and the imports it uses | that declaration does |
| `_parts/<stem>__<Name>_next.mojo` | a re-export of `<Name>` and a star import of the next `_next` file | the declaration after it is added or removed |

The headers name the inputs without a digest. What conflicts is two changes of
one declaration in the `.proto`, and a declaration added directly before or
after one that the other change adds or edits.
`tests//functional/plan_proto_merge:merge` holds with git that changes of
different declarations merge in the `.proto` files alone. The rule refuses a declaration whose name starts with `_`,
which a star import leaves out, and two names that differ only in case, whose
files are one file where file names ignore case. Every import from `<stem>` names what it
named before.

`_parts/` is in every generated package, split or not, because the rules
name a library's sources before the generator has run: its `__init__.mojo`
is written by the generation action (`proto_gen`, `aws_act`), which also
refuses anything in it but non-empty `.mojo` files. A library lists it as
one more source (`<name>_gen[_parts]`).

### Generated AWS clients: mojo_aws_client

```python
load("@komira//third_party/botocore:models.bzl", "botocore_model")
load("@komira//tools/build/cloud:aws.bzl", "mojo_aws_client")
```

`mojo_aws_client(name, model, model_sha256, operations, deps, mode, service,
endpoint_rules, partitions, overrides, hand_srcs, test_srcs, **kwargs)` (`kwargs`: `test_data`,
`test_env`, passed to the `mojo_library`) generates an AWS client from one
botocore service model; nothing generated is committed.
`<name>_gen` runs `komira//tools/build/proto-codegen:aws-client-gen`, which
writes the package `<name>`: `__init__.mojo`, the module `<name>.mojo`
(imported as `<name>.<name>`), `_layout_probe.mojo` and the parts directory
`_parts/` (see "Generated files under 1000 lines" below); `<name>` is an
ordinary `mojo_library` over them, welded like mojo_gcp_client's: the probe is
its first `test_srcs` entry, then `_no_env_reads.mojo`, an environment scan
written for the client at analysis (every file of the package is its data;
it fails if any names one of the environment reads or FFI routes it lists,
or has an import statement, read at the start of a line, after a `;` or
after a `:`, outside comments and string literals, of a module outside an
allow-list of the runtime the generator imports and std.sys, and it refuses
a file with a t-string, whose braces it does not lex, or with an ASCII
control byte other than a tab or a line feed (Mojo reads a carriage return,
a vertical tab and a form feed as a line end); and it checks
that it read the whole generated module), then the caller's. `model` and
`model_sha256` are normally `botocore_model("<service>").model` and
`.sha256` from [`third_party/botocore`](../../../third_party/botocore/BUCK);
the service id is read from the model's botocore path unless `service`
names it. `operations` is required and non-empty: only the closure of the
operations named is emitted, and one the model lacks is refused by the
generator. `mode = "pure"` (the default) emits shapes and
`build_<op>_request` / `parse_<op>_response` with no transport; `"client"`
adds the signed-send surface. `endpoint_rules` and `partitions` (the
service's botocore endpoint ruleset and the partition table,
`botocore_model("<service>").endpoint_rules` and `.partitions`) are set
together or not at all; with them the module embeds both and resolves each
operation's endpoint through `aws_core.EndpointRuleSet`
(`<Prefix>EndpointConfig` and `resolve_<op>_endpoint`), and in client mode
each verb sends to the endpoint it resolves; without them the
module's header lists the endpoint bindings of the model it does not apply.
`overrides` (the
generator's hand-override manifest) and `hand_srcs` (the hand-written
modules owning the operations it names, copied into the package) each
require the other. `deps` is required and non-empty, and nothing is added
to it. Every refusal of the rule is at analysis; the scan's failure is in
the build, as a welded test's. The module docstring of
[`../cloud/aws.bzl`](../cloud/aws.bzl) has the details;
[`tests//functional/mojo_aws_client`](../tests/functional/mojo_aws_client/BUCK),
[`tests//functional/aws_client_mode`](../tests/functional/aws_client_mode/BUCK)
(client mode),
[`tests//negative/mojo_aws_client`](../tests/negative/mojo_aws_client/BUCK) and, for
endpoint rulesets,
[`../proto-codegen/aws_endpoint_rules`](../proto-codegen/aws_endpoint_rules/BUCK)
exercise it.

## C-ABI shared libraries

`mojo_shared_lib` builds `<out_name>.so` (`.dylib` on macOS) straight from a file of `@export ... abi("C")`
functions (`main`, or the one entry of `srcs`) over the closure of `deps`. It has no
generated entry file and no `komira_main`; that is `mojo_binary[shared]`.

- **`out_name`** is the file name without a forced `lib` prefix (`komira.so`); DT_SONAME is the same name.
- **`deps`** takes Mojo packages and C/C++ libraries, as everywhere. **`force_load`** names C/C++
  libraries linked whole (`--whole-archive`): every object of their archives is in the library, referenced or not.
- **The gate.** The library is built as `ungated/<out_name>.so`. The gate stages it as the one data
  file of each driver and runs them: a generated driver that `dlopen`s it (`RTLD_NOW`, so an unresolved
  symbol fails there) and fails unless every symbol in **`exports`** resolves, plus each **`gate_srcs`**
  Mojo main, which `dlopen`s `./<out_name>.so` and calls into it. The published `<name>/<out_name>.so`
  is a copy that takes every driver's PASS marker as an input, so it exists only if they all passed.
  `exports` may not be empty. `[ungated]` is files only, for diagnosis.
- **The exports check.** **`exports`** must be exactly the functions declared `@export` with
  `abi("C")` in the main source (`srcs`' one entry, or `main`), less **`unlisted_exports`**. The check
  (`tools/so_exports.zig`, an action of the gate, built for the execution platform of that action: macOS
  for a darwin-arm64 library) reads the file's declarations, not the compiled library,
  and fails the build naming every difference: a listed name with no such function, and an `@export`
  function the list omits. Comments and docstrings do not declare anything; an `@export` that takes
  arguments is refused. Only the main source is read: an `@export` in another file of `srcs` is not counted,
  so listing it in `exports` is reported as a name with no such function, and it needs no entry. **`c_exports`** lists symbols that C libraries of `deps` or `force_load` define: they
  are not in the source, the gate's `dlopen` check expects them, and `exports_exact` keeps them visible.
  **`unlisted_exports`** names `@export` functions that stay out of the ABI on purpose (they must exist in
  the source and not be in `exports`); with `exports_exact` they are local to the library, which is what
  the twin pairs below show. The cases are `tests//negative/shared_lib:exports_not_exported`,
  `exports_not_listed` and `unlisted_not_exported`.
- **`exports_exact`** (default off). Off, the dynamic symbol table also carries the symbols of static C
  dependencies (a C function a Mojo export calls is visible to every consumer). On, a version script makes
  `exports` and `c_exports` the whole table. A twin pair shows both: `examples/shared_lib:spike_exact` passes its driver and
  `tests//negative/shared_lib:leaks_by_default` goes red on the same driver.
- **Not self-contained.** The `.so` has `DT_NEEDED libKGENCompilerRTShared.so`, the Mojo runtime (async runtime,
  allocator, globals), which the compiler's link adds to every Mojo binary and shared library; it is not linked
  statically by this rule. The `.so` loads only where that library, and what it needs
  (`libMSupportGlobals.so`, `libAsyncRTRuntimeGlobals.so`, libstdc++, libgcc_s), resolves, from the run path
  below. A conda package of the library (`conda_package(shared_lib = ...)`, [`../package`](../package/README.md))
  does not ship them: they come from its `mojo-compiler` requirement, installed in the same `lib/`, and
  [`../package/install_check`](../package/install_check/README.md) loads it from an empty prefix holding them.
- **Never unmapped (Linux).** The `.so` is linked `-z nodelete` (`DF_1_NODELETE`): `dlclose` leaves it
  mapped. A stdlib `_Global` the library creates is registered with that shared Mojo runtime along with a
  destructor in the library's own code; a host that is a Mojo program keeps the runtime loaded after
  `dlclose` and destroys the globals when it exits, which would otherwise jump into unmapped code (a SIGSEGV
  after the host's last line). `//src/so:libkomira`'s `gate_new_free` closes the library after creating
  engines, which make such a global, and requires a clean exit.
- **macOS arm64.** The same rule builds `<out_name>.dylib`: install name `@rpath/<out_name>.dylib`, run path
  `@loader_path/lib`, linker-signed ad hoc by ld (nothing else signs it), runtime library
  `@rpath/libKGENCompilerRTShared.dylib`. `exports_exact` uses `-exported_symbols_list` (names with the C
  underscore) and `force_load` uses one `-force_load` per archive path of the C libraries' link line (a flag on that line, such as `-lc++`, passes through unchanged). A driver
  opens `./<out_name>.dylib` there: pick the name with `CompilationTarget.is_macos()`. The gate runs
  on the macOS worker with `DYLD_LIBRARY_PATH` set to the compiler's `lib/` (as for tests). The wrapper
  lets `--emit shared-lib` through only when the link names itself with `-install_name`; the
  bundle's `-soname` library stays refused (bundles are Linux only).
- **Run path.** `$ORIGIN/lib:$ORIGIN` on Linux (macOS: `@loader_path/lib`): the `lib/` the gate stages the runtime libraries and `native_owners` in, and the library's own directory, where an installed package has the runtime libraries beside it (`<prefix>/lib`). A run path with only `$ORIGIN/lib` finds nothing there (the install check of the libkomira package goes red on it). **`extra_runpath`** appends entries after those, in the platform's spelling: a CPU-level variant of libkomira installed at `variants/<level>/` of its native directory takes `$ORIGIN/../../lib` ([`../package/libkomira`](../package/libkomira/README.md)).
- **Compile threads.** Above -O0 the library is compiled with `--num-threads <n>`, where `n` is
  `ABI_LIB_COMPILE_THREADS` in [`compile.bzl`](compile.bzl), the one place it is set: 1 today. 0 would pass
  no flag, so the compiler would take its own default, every thread. The -O0 builds (coverage) always keep
  every thread. Built on several threads, Mojo 1.3.0 leaves calls in libkomira's object to functions it
  does not define (at -O3 today, the expression evaluators `batch_eval::eval_column::_eval_column_expr` and
  `batch_eval::eval_predicate::_eval_predicate`; which group it drops depends on what else the module holds),
  so the library links and then fails its gate's `RTLD_NOW` open. One thread costs that compile
  worker time: libkomira's `-O3` build on one thread took 1365 s of worker execute time, and the probe's
  compile of the same file to an object on every thread 384 s (each from its build's event log). `//src/so:libkomira_compile_threads_probe`
  (`mojo_compile_threads_probe`, [below](#the-compile-threads-probe)) holds the fault: it compiles libkomira's
  object on every thread and is green while the object references the two evaluators and defines neither.
  It goes red, saying what to change, when a Mojo release defines both: then the count goes to 0 and
  the probe's `expect` to `"defined"`, and the `RTLD_NOW` gates guard the new value.
- **`toolchain`** names the Mojo toolchain, `toolchains//:mojo` by default. The variant links of libkomira (`src/so/BUCK`) name a toolchain with another `target_cpu` (`toolchains//:mojo_linux_x86_64_x86_64_v2`): the library and its drivers are built for that CPU, and the `.mojoc` of `deps` are the default configuration's, since a `.mojoc` holds no machine code.
- **`[runnable]`** (Linux x86_64 and macOS arm64): the gated library with `lib/` beside it, holding the Mojo runtime libraries (the platform row's `runtime_libs`) and the closure of each `native_owners` library. It is the directory a host loads the library from with no library path set (a Node test hands it to `load()`, [`node`](../../../node/README.md); a Python test finds it through `DYLD_LIBRARY_PATH` on macOS); a copy, since the Linux loader expands `$ORIGIN` from the resolved path. On macOS arm64 it is the same directory as `[dist]`, because libc++ and libSystem are the system's. Like the public file it exists only if the gate passed.
- **`[dist]`** (Linux x86_64 and macOS arm64). On Linux: `[runnable]` without the C++ runtime (`libstdc++.so.6` and `libgcc_s.so.1`, `HOST_CXX_RUNTIME` in [shared_lib.bzl](shared_lib.bzl)): the library, its `native_owners` closure and the Mojo runtime libraries in `lib/`, taken from the toolchain's `mojo_runtime`, the pinned download that compiled the library. On macOS arm64 it is `libkomira.dylib` (install name `@rpath/libkomira.dylib`, run path `@loader_path/lib`) and, in `lib/`, the Mojo runtime libraries of the darwin row (`libAsyncRTRuntimeGlobals.dylib`, `libKGENCompilerRTShared.dylib`, `libMSupportGlobals.dylib`) and the closure of each `native_owners` library (`libkomira` has none: its C archives are linked in on both platforms), with no C++ runtime (libc++ and libSystem are the system's). It is the directory a language package carries as it is (the Python wheel copies it to `komira/_lib/`, on Linux and macOS arm64, [python/BUCK](../../../python/BUCK)); a host provides the C++ runtime, as it provides glibc. On Linux, `[runnable]` keeps the C++ runtime because a build worker has none. `komira//tools/build/package/libkomira:libkomira_dist_load` copies it elsewhere and loads it from a C caller with no library path.
- **`[mojo_host_dist]`** (Linux x86_64 and macOS arm64): `[dist]` without the Mojo runtime libraries. On Linux, the library and its `native_owners` closure in `lib/`; on macOS arm64, the same (none for `libkomira`, which is one file on both platforms). It is the directory a package for a Mojo program carries: the program has the runtime of the same pin loaded already, and the loader binds the library's runtime entries to the loaded images. `src/komira` runs its README examples against `//src/so:libkomira[mojo_host_dist]` (`lib_dirs`, below).
- **`native_owners`** names `native_shared_library` targets (a library's own shared library, [`../native`](../native/README.md)), linked ahead of the C archives of the closure: the `.so` is NEEDED on each owner's SONAME and the owner's names are bound there instead of to a static copy. The gate stages each owner and what it needs in `lib/` beside the library (the run path `$ORIGIN/lib` finds them). On macOS arm64 the link line is the same: ld64 records each owner by its install name (`@rpath/libkomira_<library>_native.1.dylib`) as an `LC_LOAD_DYLIB`, binds the owner's names to it through the two-level namespace, and the library's run path `@loader_path/lib` finds the staged copy; an owner that needs another finds it beside itself (`@loader_path`). No codesign step is needed: ld64 signs an arm64 output ad hoc (`linker-signed`) as it writes it, and nothing rewrites the file afterwards, so every copy keeps a valid signature. The archives stay on the link line, so a name the owner does not export is still embedded silently; [`examples/shared_lib_native`](../examples/shared_lib_native/README.md) measures it, its driver (`call_driver.mojo`) opens the owner's SONAME and checks that the library's own dynamic symbol table leaves the owner's names undefined (on macOS, that each is undefined and bound to the owner's install name, and that the library carries `LC_CODE_SIGNATURE`). `tests//negative/shared_lib:owner_embedded` is the same library without the attribute with a smaller driver (`owner_embedded_driver.mojo`) that only opens the owner's SONAME, so it is red on the missing NEEDED edge and does not read the symbol table; `tests//negative/shared_lib:owner_embedded_bound` runs `call_driver.mojo` itself against that library and is red on the symbol table.
- **Consuming one.** A test, or a library, opens the `.so` by its file name when it runs, from a directory named in `lib_dirs`
  (`lib_dirs = ["//src/so:libkomira[mojo_host_dist]"]`; [above](#libraries-built-with-buildrules) and `tests//functional/lib_dirs`).
- **Not yet:** consuming a `.so` from a `deps` edge at link time (a consumer linking it, or generating its `@extern` declarations).
  - 2026-12-31, Mojo 1.3.0: nor can a program link a package's code compiled once for Mojo calls. A second program that names a package function compiled into another object fails to link (`ld.lld: error: undefined symbol: sepkg::parts::sep_add(::SIMD[DType.int, 1],::SIMD[DType.int, 1])`). The LLVM IR, read by hand, shows why: a program compiles every package function it reaches into its own object, local to it (`define internal`), and a package module compiled alone is an empty module. Only a hand-written `@export(...) abi("Mojo")` and `@extern(...) abi("Mojo")` pair links, shown for a function of plain values. The compiler refuses it for a generic function (`error: @export can not be applied on parametric functions`) and for a method (`error: '@extern' cannot be applied to a method`), and for a `mut` struct argument the two sides disagree: the declaration passes the struct by value, the definition by pointer (read in the IR, not linked). [`tests//functional/separate_compile`](../tests/functional/separate_compile/BUCK) asserts the link results and the refusals, and gives the IR as sub-targets.

### The compile threads probe

`mojo_compile_threads_probe(srcs, main, deps, functions, expect, optimization_level)`
([`threads_probe.bzl`](threads_probe.bzl)) compiles `main` over the closure of `deps` as `mojo_shared_lib`
compiles its library (`--emit object` of the same file, at `optimization_level`, default `-O3`, with no
`-D` defines: a library with a `runs_on` setting has some) but with no `--num-threads`, so the compiler takes its
default, every thread. [`tools/threads_probe.zig`](tools/threads_probe.zig) then reads the object's symbol
table and gives each of `functions` (a Mojo symbol path such as `lowering::cut_walk::_walk`; a symbol of it
is that path alone or followed by its signature or parameters) one state: `defined`, `referenced` (an
undefined symbol only) or `absent`.

- **`expect = "dropped"`** is green while no function is defined and at least one is referenced: the
  object calls into the group and holds no body for it. It is red when every function is defined, with
  what to change (`ABI_LIB_COMPILE_THREADS` to 0, `expect` to `"defined"`), and red when only part of the
  group is defined.
- **`expect = "defined"`** is green when every function is defined.
- Either is red when no function is defined or referenced at all, so a renamed function cannot leave the
  probe green over nothing.

The default output is the report, one `<function>\t<state>` line per function; `[object]` is the object.
`//src/so:libkomira_compile_threads_probe` is libkomira's: `_c_abi.mojo` over `:so`, `expect = "dropped"`
for `batch_eval::eval_column::_eval_column_expr` and `batch_eval::eval_predicate::_eval_predicate`. It holds no compiler fix to come:
it says only whether this compiler, on every thread, drops the group from this object. It is a heavy check (`HEAVY` in [`../ci/rules.bzl`](../ci/rules.bzl)): the pull request check builds it only
for a change to the Mojo compiler's pin, the toolchains, the C-ABI compile rules, the probe or `src/so/BUCK`.
A change to libkomira's sources can move its answer too (whether the group is dropped depends on what
else the module holds), and such a change does not build it. The tool's cases
are `//tools/build/mojo:threads_probe_unit`.

### The ABI golden and the C header

`komira_abi_golden(name, src, golden, header_name)` ([`abi_golden.bzl`](abi_golden.bzl)) keeps the C ABI of a
`mojo_shared_lib` written down once. The golden is a tab-separated file: a first line
`version<TAB><major>.<minor>`, then one row per symbol, `symbol<TAB>return<TAB>arguments<TAB>since`. Arguments are
types joined by `,` (`-` for none); a function returning nothing returns `None`; `since` is the version that added the
row. Lines starting with `#` and blank lines are skipped after the first.

```
version	1.1
abi_add	Int32	Int32,Int32	1.0
abi_fill	None	Pointer[UInt8],Int,UInt8	1.0
abi_touch	Int32	OpaquePointer	1.1
```

- **The check.** [`abi_golden`](tools/abi_golden.zig) reads the `@export ... abi("C")` functions of `src` (a function
  that is `@export` alone is a Mojo-ABI export and not part of the C ABI) and fails, naming every finding, on a
  symbol the golden lists and the source lacks, a symbol the source has and the golden lacks, a changed return or
  argument type, a row whose `since` is above the golden version, a symbol listed twice, and a type outside the
  type map. A signature it cannot read (a generic function, a convention, a default value, `raises`) is a finding,
  never skipped.
- **Types** are compared as written, without blanks, with an origin dropped: `Pointer[UInt8, MutExternalOrigin]`
  is `Pointer[UInt8]`, and `OpaquePointer[...]` or `Pointer[NoneType, ...]` is `OpaquePointer`. `MutPointer`,
  `ImmPointer` and `UnsafePointer` (Mojo 1.1's other name for `Pointer`) read as `Pointer`, and `MutOpaquePointer`
  and `ImmOpaquePointer` as `OpaquePointer`, in the source and in the golden.
  The type map: `Int8` to `Int64` and `UInt8` to `UInt64` (`int8_t` to `uint64_t`), `Int` (`ptrdiff_t`), `UInt`
  (`size_t`), `Float32` (`float`), `Float64` (`double`), `OpaquePointer` (`void *`), `Handle` (`komira_handle`, an
  alias the source declares for the opaque handle; the tool trusts the name) and `Pointer[T]` of those
  (`T *`). `CStr` (`const char *`) and `ConstBytes` (`const uint8_t *`) are named types like `Handle`, with one
  difference: a source that uses one must declare it at the top level as `comptime CStr = Pointer[UInt8, ...]`,
  and a declaration of any other type is a finding, so the `const` cannot hide a pointer to something else.
  `ArrowStream` (`struct ArrowArrayStream *`) is a named type of the same kind: the source declares it as
  `comptime ArrowStream = Pointer[CArrowArrayStream, ...]`, the Mojo struct of the Arrow C stream's layout.
  Anything else, `Bool` and an alias such as `comptime Ptr = ...` included, is refused. Other pointers are emitted
  without `const`.
- **Constants.** A row `constant<TAB>NAME<TAB>VALUE<TAB>since` (NAME starts `KOMIRA_`, VALUE a decimal integer from
  -2^31 to 2^64-1) is a `#define` in the header; a value above `int` takes `ULL`. With `constants_src`, a Mojo file,
  the action reads its top-level `comptime KOMIRA_NAME: <integer type> = <product of integers>` lines (`64 * 1024 * 1024`
  is read, other expressions are a finding) and fails on a golden constant the file lacks, one whose value differs, one
  declared twice, and a `KOMIRA_` constant the golden does not list. Constants in a golden with no `constants_src` are a
  finding: nothing would hold them to a source.
- **The header** is the target's one output, `<header_name>` (default `<name>.h`): an include guard from the file
  name, `<stddef.h>` and `<stdint.h>`, `extern "C"` for C++, `KOMIRA_ABI_VERSION_MAJOR` and
  `KOMIRA_ABI_VERSION_MINOR`, one `#define` per constant (after one comment: a caller treats a negative status the
  header does not name as a failure), `typedef struct komira_handle_s *komira_handle;`, when a row uses `ArrowStream`
  the Arrow C Data and C Stream interfaces' `ArrowSchema`, `ArrowArray` and `ArrowArrayStream` as the specification
  gives them (inside its `ARROW_C_DATA_INTERFACE` and `ARROW_C_STREAM_INTERFACE` guards), and one
  prototype per row in the golden's order, each after a `since` comment. Parameters are unnamed: the golden holds types only.
  The header is made only when the check has no finding.
- **The example** ([`examples/abi_golden`](../examples/abi_golden/BUCK)) has the golden, a C driver that includes
  the generated header and defines each function it declares (so a prototype that is not C, or one that
  disagrees with its definition, fails the compile), and the `mojo_shared_lib` of the same source.
- **The C check.** `komira_c_abi_check(name, driver, lib, native_owners, data)` ([`c_abi_check.bzl`](c_abi_check.bzl)) runs a
  C program built against the generated header against the library: the program (a `cxx_binary` over the header)
  opens `./<library file>`, binds each function with `__typeof__` of the header's prototype and calls it. It is staged
  like a Mojo gate driver, with the library and the `native_owners` it needs beside it, each `data` entry
  (`{dest: file}`) at `share/<dest>` (its current directory) and `$TEST_TMPDIR` to write in, and its marker exists only if
  it exited 0, so a header that disagrees with the binary (version, a status code, an argument type that changes a
  call) is red there. The example is [`src/so`](../../../src/so/README.md#the-header-and-the-golden).
- **Not checked here:** that the golden version was raised when a row changed. That compares with the previous
  release, and one build holds only the current tree; a release check must supply the previous golden.

## C and C++

C and C++ code is built with the prelude's own `cxx_library` rule, using
`toolchains//:cxx` (declared by `komira_cxx_toolchains` in
[`../toolchains/defs.bzl`](../toolchains/defs.bzl)): zig's clang (from the
pinned zig) for `x86_64-linux-gnu.2.34`, `x86-64-v2` (the floor of the linux-x86_64 row's
`isa_variants`: every CPU-level variant of libkomira links the same C), every object
position-independent and compiled with `-g0`. Compiles and archives run on
the linux execution platform. The toolchain names no host tool: `zig_cc_launcher`
([`tools/zig_cc_launcher.zig`](tools/zig_cc_launcher.zig), built by a remote
action like `conda_unpack`) runs zig after expanding the nested argument files
the prelude writes, which zig itself refuses. The prelude's Python helper
tools, `nm`, `objcopy` and `strip` are not provided; the features using them
(dependency files, header maps, thin LTO, stripping) are off, and reaching one
fails with `cxx toolchain: <tool> is not provided`.
`toolchains//:python_bootstrap` exists only because configuring a
`cxx_library` names it; it has no interpreter.
`toolchains//:cxx_no_default_deps` is an alias of `:cxx`: the prelude's C/C++
rules take their toolchain from a select whose other branch names it, which no
configured build takes but an unconfigured query (`buck2 uquery deps(...)`)
follows; `:cxx` adds no default deps, so the variant without them is `:cxx`.
A repository with its own C/C++ toolchain keeps it, declares its own
`:cxx_no_default_deps`, and passes `omit = ["cxx"]` to `komira_toolchains`.

A Mojo target lists C/C++ libraries in `deps` next to Mojo packages. A dep
providing `MergedLinkInfo` (any `cxx_library`) is linked, statically, into
every executable with that target in its closure: a `mojo_library` passes its
C deps on to its consumers and to its own gated tests. A dep providing neither
`MojoInfo` nor `MergedLinkInfo` is refused. The link arguments go at the end of
the link line, after the compiler's own objects. Each C library is an archive, and the
linker pulls a member of one in only for a symbol still undefined, so a
second definition of a symbol is reported only if its object is pulled in
for some other symbol; otherwise the first definition wins silently, and two
libraries that no executable links together are never compared. The
one-definition gate,
[`komira//tools/build/one_definition:one_definition`](../one_definition/BUCK),
links every library under `src/` whole and fails on such a symbol. C++ code links zig's libc++
statically: its `cxx_library` lists
`komira//tools/build/toolchains:libcxx` in `exported_deps`.
A C or C++ source read from the project tree is an input of the remote
compile at its project path, which depends on where a repository mounts the
komira cell, and the compiler records that path in the object. komira's own
`cxx_library` targets therefore name their sources, and headers not produced
by an action, through `staged_files` ([`cxx.bzl`](cxx.bzl)), which copies
them into buck-out, so the C actions and the Mojo links using them keep one
digest in every consumer (test 7). A repository's own C code, mounted at one
place, does not need it.
[`../examples/cshim`](../examples/cshim) calls C from Mojo.

A library whose closure links C has a conda package only when, for each C
library a library of its closure lists in `deps`, a library of the closure
ships it ([`native_facts.bzl`](native_facts.bzl)): `native = ":<name>_native"`
names the library's own shared library ([`../native`](../native/README.md)),
which links exactly its C `deps`; `native_static = True` ships them as static
archives (per-library state only). Otherwise the package is refused for its
native code.

zig's libc++ and libc++abi are linked statically. The Mojo runtime itself
loads `libstdc++.so.6`, so a binary may hold both runtimes; it exports no
dynamic symbol, so neither can interpose on the other (test 20, on the snappy
example). Memory or exceptions must not cross between C++ code and the Mojo
runtime's C++ internals.

`archive_files` ([`archive.bzl`](archive.bzl)) takes named files out of a
pinned source archive (`.tar.gz`, `.tgz`, `.tar`, `.tar.zst`, `.zip`,
`.conda`, or a plain `.gz`, which is one gzip-compressed file extracting to
one file named as the archive without `.gz`: `files = ["x.duckdb_extension"]`
for `x.duckdb_extension.gz`), with CMake-style template substitution, for
third-party code built from source: see
[`third_party/snappy`](../../../third_party/snappy) (snappy 1.3.1, called from
Mojo in [`../examples/snappy`](../examples/snappy)). With `one_tree = True`
its output is one directory holding every file at its archive path, for code
that includes its own headers by relative path; `tree_dirs` names directories
of it for `-I$(location ...)`.

[`third_party/aws-lc`](../../../third_party/aws-lc) (libcrypto 1.39.0, not
FIPS, linux x86_64) and [`third_party/s2n-tls`](../../../third_party/s2n-tls)
(1.5.6, over that libcrypto) are built from their archives without their CMake
builds. Their source and header lists (`srcs.bzl`) are generated from the
archive's CMake lists by the Mojo tool
[`third_party_srcs`](../third_party_srcs/) (`//third_party/<lib>:srcs_gen`; the
test `:srcs_drift` fails when they differ); s2n-tls's
feature defines are `features.bzl`, the probes that pass. Test 26 holds
both to the archives and to a compile of every probe, and runs known-answer
tests ([`../examples/aws_lc`](../examples/aws_lc)) and a TLS 1.3 handshake
([`../examples/s2n_tls`](../examples/s2n_tls)) from Mojo. The aarch64
assembly lists are generated but not built yet.

aws-lc, s2n-tls and snappy are built with their global symbols renamed:
`komira_awslc_*`, `komira_s2n_*` and `komira_snappy_*` (snappy's C API), so
Mojo code calls `external_call["komira_awslc_SHA256", ...]`. The renaming is a
generated header each library force-includes, and a symbol check gates
every build that links the library; see [`../native`](../native/README.md).

### Native reach

A library's conda package requires the packages of its Mojo `deps` and
nothing else, so a library reaching another library's native code must have
that library in its Mojo deps closure. Each C archive has one owner, the
`mojo_library` that ships it: the library of its own package
(`//src/<name>:<name>`) for a `cxx_library` under `src/`, and the
`THIRD_PARTY_OWNERS` row of its package
([`one_definition/libraries.bzl`](../one_definition/libraries.bzl)) for a
vendored one, with the symbol prefix of its renamed build (`komira_awslc_`
for aws-lc, whose owner is `awslc`, the package that builds the archive that
crypto and uuid link). A package built with `mojo_package`
is named by its adopted label (`//src/<name>:<name>`, adopt.bzl), though the
file its dependents import is the package's `:lib`; the closure holds that
label. Every `mojo_library` outside
`src/tests/` carries two validations
([`native_reach.bzl`](native_reach.bzl)), which fail its build and the build
of every target holding it:

- `native_reach_archives`, decided at analysis: each archive its own C/C++
  `deps` link, with every archive those need, has its owner in the closure
  or is its own. A third_party archive with no owner row, or a row with no
  owner, is refused. So `http_core`, whose `//third_party/s2n-tls:s2n`
  needs aws-lc, depends on `crypto` (which depends on `awslc`), and a library calling
  `fs`'s shim depends on `fs`, never on `:komira_fs_posix`.
- `native_reach_calls`, a run of the Zig tool
  [`native_reach/`](native_reach/README.md): no string literal in its
  sources (not its tests) starts with the prefix of an owner outside the
  closure, as `external_call["komira_awslc_RAND_bytes", ...]` does in
  `uuid`. On a target platform other than linux-x86_64, it is not run.

`<library>[native_reach]` builds the two results without the library's
tests.

The check's cases are `native_reach_case` targets in
[`tests//negative/native_reach`](../tests/negative/native_reach/BUCK): each
runs the same check on a library's sources and deps with one planted defect
(an archive whose owner is missing, an archive a C dep needs, a third_party
archive with no owner row, named or reached through a C dep, or a row with no
owner, an archive in a dep that is not first, an archive linked as objects, a
prefixed `external_call` with no archive dep, the scanner's quoting)
and builds only while the check refuses it with the named error, or passes a
correct tree. Two cases sit outside `src/tests/`, in `tests//src/native_reach`
and `tests//src/tests_native_reach` (sharing the prefix without the slash), so
a wider exemption fails them. `tests//functional/native_reach:cases` builds
them all.

## Coverage builds

`-c komira.coverage=true` (default `false`) gives every `mojo_library` on
linux-x86_64 a coverage build: each test (its `test_srcs`, its README's
examples and the `mojo_test` targets it names in `coverage_tests`) built at
-O0 with line tables, or at the tests' own level for a library with
`coverage_at_test_level`, whose tests run a shared library of this build, and
run under kcov, its branch coverage, and the gate
that its conda package waits for; and every `mojo_shared_lib` its drivers'
runs and a reported (never enforced) gate. Every release action stays as it is. The
rules, sub-targets, scope and fixtures are in [coverage.md](coverage.md).

## Errors

| message | from | meaning |
|---|---|---|
| `GATED TEST FAILED: <label> (exit N)` | [`gate mojo`](../run/README.md) | a `test_srcs` test (or `buck2 test` of a `mojo_test`) failed |
| `COVERAGE GATE FAILED (<mode>): <package> (<label> [coverage gate]): covcheck gate exited 3` | [`cov_gate.zig`](../coverage/cov_gate.zig) | with coverage on, the library's coverage gate in enforce mode found something (its summary follows: below the target, not measured, a file no test compiled, branch not measured, ...), or in any mode the package is under the target on a metric it holds in its `coverage_held` (`Regression`, [The 99% threshold and holds](../coverage/README.md#the-99-threshold-and-holds)); the conda package (`<name>_conda`) is not produced, while the library and its dependents still build ([The build gate](../coverage/README.md#the-build-gate)) |
| `COVERAGE GATE ERROR: <package> (<label> [coverage gate]): covcheck exited N` | [`cov_gate.zig`](../coverage/cov_gate.zig) | covcheck refused the gate's inputs (an unmapped report path, a source it cannot read: exit 1) or its command line (exit 2), in any mode; its message is above |
| `COVERAGE RUN FAILED: <label> [coverage]` | [`cov_run`](../coverage/kcov/cov_run.zig) | a coverage run failed: the test failed under kcov (with its exit status, after its output), it left processes running or did not finish within the run's limit (450 s), kcov could not trace it or failed itself, the binary names the library's sources by another directory than the run stages, or its report was missing or refused by `cov_normalize` ([cov_run](../coverage/kcov/README.md#cov_run)) |
| `<name>_cov_gate: coverage_tests of <lib>: <test> does not name <lib> in its deps` (or `cannot run under kcov: ...`, `is not a mojo_test with a coverage build`) | [`coverage.bzl`](coverage.bzl) | with coverage on, a library's `coverage_tests` names a test that does not depend on it, has `args` or a generated main, or is not a `mojo_test` ([Coverage builds](#coverage-builds)) |
| `<target>: tests_known_failing was removed: every welded test must pass` | [`defs.bzl`](defs.bzl) | a `mojo_library` call names `tests_known_failing`; delete it and make the test pass |
| `<target>: test_data[<entry>]: not a test_srcs entry` | [`defs.bzl`](defs.bzl) | a `test_data` key names no test; fix the path or delete the key |
| `<target>: ... data destination <d> ...` | [`test_runtime.bzl`](test_runtime.bzl) | a data destination is absolute, has an empty, `.` or `..` segment, or is also the directory of another destination |
| `<target>: ... env sets <NAME>, which the test runner sets itself` | [`test_runtime.bzl`](test_runtime.bzl) | `test_env`/`env` names a variable the runner owns |
| `mojo-watchdog: killed deadlocked compiler after <n>s of zero process-tree CPU` (exit 124) | [`mojo_compile.zig`](tools/mojo_compile.zig) | the compile's process tree used no CPU for `watchdog_idle_secs`; retry the action |
| `mojo_compile: REFUSING: toolchain member '<m>' is missing or empty` (exit 2) | [`mojo_compile.zig`](tools/mojo_compile.zig) | the unpacked toolchain lacks a file its `CLOSURE_MANIFEST` lists; nothing falls back to the worker ([test 4](../tests/README.md#4-closure-refusal)) |
| `mojo_compile: <output> contains this action's working directory` (exit 4) | [`mojo_compile.zig`](tools/mojo_compile.zig) | a compile output embeds a machine-specific path: the directory itself or a path under it, never a longer name that starts with its bytes or the same name under another directory ([dir_match.zig](../dir_match/dir_match.zig)) |
| `mojo_compile: compiler exited 0 but <output> is missing or empty` (exit 3) | [`mojo_compile.zig`](tools/mojo_compile.zig) | the compiler reported success without writing its output |
| ``[komira] coverage = "<v>": it must be `true` or `false` (default false)`` | [`coverage.bzl`](coverage.bzl) | the coverage switch has another value; it fails at load rather than reading a typo as off |
| `cov_zig: ... has debug sections but holds the working directory (...) nowhere` | [`cov_zig.zig`](../coverage/kcov/cov_zig.zig) | a coverage link's debug info holds neither spelling of the working directory: zig's C runtime units (the only ones that record a directory) record one the relocation was not given, so the binary would differ by machine, or have no debug info |
| `cov_zig: a link with the optimization level <level> is refused` | [`cov_zig.zig`](../coverage/kcov/cov_zig.zig) | a coverage link at a release level, where lld would merge string tails the relocation cannot see |
| `cov_zig: debug_relocate refused <output>` | [`cov_zig.zig`](../coverage/kcov/cov_zig.zig) | the relocation refused a coverage link's output (a longer name starting with the directory, a compressed section); its own message follows |
| `run_check: stdout of <binary> differs from <expected>` | [`act.zig`](tools/act.zig) | `[run_check]` output did not match `expected_stdout` |
| ``sbom_check: <file>: the package `<name>` of the closure is not a component`` (or ``the component `<name>` is not a package of the closure``, ``is listed twice``) | [`sbom_check.zig`](tools/sbom_check.zig) | a program's `[sbom]` does not name its `deps` closure exactly: the document [`sbom.bzl`](sbom.bzl) wrote disagrees with the packages the compile reads |
| ``sbom_check: <file>: the library `<name>` is linked (<archive>) but is not a component`` (or ``the component `native:<name>` is not linked``, ``... is of third_party/<dir>, which no --vendor names``) | [`sbom_check.zig`](tools/sbom_check.zig) | a program's `[sbom]` does not name the vendored C libraries its link takes exactly, or the link takes an archive of a vendored library with no row in `THIRD_PARTY_PINS` |
| ``sbom_check: <file>: the component `<bom-ref>` has no version`` (or ``has no SHA-256 hash``, ``the component `toolchain:mojo-compiler` is missing``, ``component <i> has no bom-ref``, ``... has no name``, ``the bom-ref `<ref>` is no package:, native: or toolchain:mojo-compiler``, ``the bom-ref `<ref>` names `<a>`, its name is `<b>` ``) | [`sbom_check.zig`](tools/sbom_check.zig) | a component of a program's `[sbom]` lacks its pin, or the document lacks the toolchain or has a component of no known kind |
| ``<target>: test_assert_level `<v>` is not one of none, warn, safe, all`` (or `assert_level`) | [`defines.bzl`](defines.bzl) | an assert level Mojo's `debug_assert` does not read |
| ``<target>: test_defines sets ASSERT; set `test_assert_level` instead`` (or `defines`, `assert_level`) | [`defines.bzl`](defines.bzl) | the assert level is its own attribute |
| `<target>: defines entry "<e>" is not NAME or NAME=VALUE with NAME an identifier`, `... sets <NAME> twice` | [`defines.bzl`](defines.bzl) | a define the compiler would misread, or two values for one name |
| `<target>: test_memory_cap_mib is <n>; it must be a number of MiB, or 0 for no cap` | [`defines.bzl`](defines.bzl) | a negative cap |
| ``<target>: defines sets MOPM_RUNS_ON; set `runs_on` instead`` (or `MOPM_HOST`, `host`) | [`defines.bzl`](defines.bzl) | the build setting is its own pair of attributes |
| `<target>: runs_on = "<v>" is not a place mopm knows; ...`, `host is only for runs_on = "machine"; ...`, `runs_on = "machine" needs host = ...`, `-c mopm.runs_on=<v>: ...`, `-c mopm.host=<v>: ...` | [`runs_on.bzl`](runs_on.bzl) | the build setting is refused: the attributes, or the `-c` keys over them ([Where a program runs](#where-a-program-runs-runs_on-and-host)) |
| `<target>: <path>:<line>: a library reads MOPM_RUNS_ON; only an entry reads the build setting. ...` / `an entry library reads <D> outside a function body; ...` | [`setting_reads.bzl`](setting_reads.bzl) | a library source reads the setting; make the code generic over `[RT: Runtime]`, or set `entry = True` on an entry library and read it in a function body |
| `<target>: test_hang_limit_s = <n> must be a positive number of seconds` | [`test_limit.bzl`](test_limit.bzl) | a hang limit of 0 or less |
| `hang limit: <label> did not finish within <n> s and was stopped; a test never waits on time, so this means it hung (an event that never came)` | [`gate mojo --hang-limit-s`](../run/README.md) | a welded test (`test_srcs`, a README example, a shared library's gate driver) ran past its `test_hang_limit_s` (default 1800) and was stopped, exit 125 (after `GATED TEST FAILED: <label> (exit 137)`); see [Time limits](#time-limits) |
| `MEMORY CAP: killed <label> at <n> MiB resident, over its cap of <cap> MiB` | [`gate mojo --mem-cap-mib`](../run/README.md) | the test's resident memory passed its memory cap and it was killed (after `GATED TEST FAILED: <label> (exit 137)`) |
| `TEST TIME LIMIT: killed <label> after <n> s, under the test runner's timeout of <m> s (komira.test_timeout_s)` | [`gate mojo --deadline-s`](../run/README.md) | `buck2 test` of a `mojo_test` ran to 60 s short of the test runner's timeout and was killed (after `GATED TEST FAILED: <label> (exit 137)`); see [Time limits](#time-limits) |
| `[komira] test_timeout_s = <v> is not a whole number of seconds` / `must be over 60 s` | [`test_limit.bzl`](test_limit.bzl) | the root `.buckconfig` (or `-c`) states a test timeout a `mojo_test` cannot be limited under |
| `<target>: dep <dep> provides neither MojoInfo (a Mojo package) nor MergedLinkInfo (a C/C++ library)` | [`compile.bzl`](compile.bzl) | a `deps` entry is neither a `mojo_library` nor a C/C++ library |
| `cxx toolchain: <tool> is not provided` | [`cxx.bzl`](cxx.bzl) | a `cxx_library` reached a prelude feature that needs a host tool the toolchain does not provide |
| ``komira_abi_golden: <target>: missing symbol `<name>` `` / ``extra symbol `<name>` `` | [`abi_golden.bzl`](abi_golden.bzl) | the golden lists a symbol the source no longer exports, or the source exports one the golden does not list |
| ``komira_abi_golden: <target>: `<name>`: the return type changed`` / ``the argument types changed`` | [`abi_golden.bzl`](abi_golden.bzl) | a signature in the source differs from its golden row; if on purpose, change the row and the golden version |
| ``komira_abi_golden: <target>: ... is not in the type map`` / ``since <v> is above the golden version <w>`` | [`abi_golden.bzl`](abi_golden.bzl) | a type with no C spelling, or a row newer than the golden |
| `mojo_doc_json: <target>: the JSON differs from its golden <file>` | [`doc.bzl`](doc.bzl) | the library's `mojo doc` JSON changed; if on purpose, replace the golden with `[raw]` |
| ``mojo_doc_json: <target>: the JSON declares no `<path>` `` | [`doc.bzl`](doc.bzl) | a `symbols` entry names no declaration of the JSON (or a private one, which `mojo doc` leaves out) |
| ``mojo_compile_refusals: <target>: <fixture> compiled, but it must be refused with `<text>` `` | [`compile_refusals.bzl`](compile_refusals.bzl) | a fixture the compiler accepts: the check it tests no longer refuses it, or the fixture lost its fault |
| ``mojo_compile_refusals: <target>: <fixture> is refused (exit N), but its output does not hold `<text>` `` | [`compile_refusals.bzl`](compile_refusals.bzl) | the fixture fails to compile for another reason than its fault (a mistake in the fixture, a check that reports another message, or another check met first); the compiler's last lines follow |
| ``mojo_compile_refusals <target>: `fixtures` is empty ...`` / `fixture <f> has an empty message ...` / `fixture <f> is not a .mojo file` / `<f> is both a fixture and in` `` `srcs` `` | [`compile_refusals.bzl`](compile_refusals.bzl) | analysis refused the target: a target that would check nothing, a text every refusal holds, a fixture that is not a Mojo source, or a fixture also staged as a module |
| `mojo_compile_refusals: <target>: <fixture>: the compile watchdog stopped an idle compiler (exit 124)` / `the compiler crashed (...)` / `the compile wrapper failed (exit N)` | [`compile_refusals.bzl`](compile_refusals.bzl) | the compile ended without a verdict on the fixture; none of these is a refusal |
| `mopm_build: <target>: mopm build exited N in the package <dir>` | [`mopm_build_parity.bzl`](mopm_build_parity.bzl) | mopm refused the package (its message, and the compiler's when the compile failed, follow): a manifest mopm does not accept, or a program that does not compile with the setting mopm wrote |
| `mopm_build: <target>: mopm build exited 0 but wrote no program ...` / `mopm build wrote N files to its out dir ...` | [`mopm_build_parity.bzl`](mopm_build_parity.bzl) | the manifest's `[targets] bins` does not name exactly one program |
| `run_check: stdout of <program> differs from <file>` (from a `mopm_build_parity`) | [`mopm_build_parity.bzl`](mopm_build_parity.bzl) | the program mopm built printed other bytes than `binary` did: the two build paths gave it another setting (`--- expected` is the mojo_binary's stdout, `--- actual` mopm's program's) |
| `unable to locate module '<pkg>'` | the compiler | the importing target does not list that package in `deps` |

## Not yet supported

Test helper modules inside the package (each gated
test is built from its one file against the library and its `test_deps`); extra compile flags or include roots; defines and an
assert level on `mojo_shared_lib`, on a package's `mojo precompile` or on a README's examples; shared C libraries (C
deps link statically); choosing the package root (the shallowest `__init__.mojo`
in `srcs` is the root).
