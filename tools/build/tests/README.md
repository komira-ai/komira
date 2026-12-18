# Tests

[`run_tests.sh`](run_tests.sh) runs the end-to-end tests of the Mojo rules,
the toolchain and the platforms. Every test can fail, and several exist to
prove that something is refused. Run it from the repository root:

```sh
tools/build/tests/run_tests.sh                 # all tests
tools/build/tests/run_tests.sh --no-umbrella   # skip test 7 (four scratch checkouts)
tools/build/tests/run_tests.sh --no-run        # skip test 9 (a scratch clone)
tools/build/tests/run_tests.sh --no-uncached   # skip the uncached half of test 15
tools/build/tests/run_tests.sh --require-install   # 33a/33b install cases FAIL, not SKIP, without pixi or network
```

It prints one `PASS`, `FAIL` or `SKIP` line per test, then the directory
holding every log, and exits 1 if any test failed. `BUCK2=...`, `TMPDIR` and
`KEEP_SCRATCH=1` are described in
[DEVELOPMENT.md](../../../DEVELOPMENT.md#3-run-the-tests).

## Layout

Each test has a number, its name in every document, and one section below.
What a test builds or runs lives in one of two directories, by what it must
do:

- [`functional/`](functional/): behaviour that must work. Its targets
  build, and its scripts pass on a correct tree.
- [`negative/`](negative/): planted defects that must go red. Every target
  there fails to analyse, to compile or to pass its gate, and
  `run_tests.sh` requires the failure it names (the message, not only the
  exit status); [`lint_weld.sh`](negative/lint_weld.sh) plants its defects
  in a snapshot of the tree. A fixture that fails to analyse, to compile
  or to pass its gate is fine as an ordinary package: the CI's
  reverse-dependency query (`tools/build/ci/affected.bxl`, over
  `tests//functional/...`) configures every target but analyses none. Only a
  configuration failure breaks it: a target with an unknown or invisible
  dependency makes the query fail for every change, and any failure of
  that query fails the selector (with buck2's error, which names the target)
  and fails the check, never a widening. Such a fixture must not
  be loadable: it is a `<case>.BUCK` file that the driver copies to
  `<case>/BUCK` for its one build and deletes, its directory gitignored, as
  [`surface_capability_matrix/dangling.BUCK`](negative/surface_capability_matrix/dangling.BUCK) is.
  A check that writes its refusal as a validation result can instead be
  tested in the graph: [`negative/native_reach`](negative/native_reach/BUCK)
  holds such cases, each green only while refused with its named error, and
  `tests//functional/native_reach:cases` builds them in the pull request check.
  It also holds fixtures that are configured and never built:
  [`negative/python_platform`](negative/python_platform/BUCK) is the python
  macros' platform default, whose targets `tools/build/ci/cases.bxl`
  configures for darwin-arm64 and linux-x86_64 and compares with the answer
  each must give.

A test with both halves keeps one package name in each, for example
`tests//functional/test_data` (the test runtime contract that works) and
`tests//negative/test_data` (the declarations and env that must go red).
`functional/` and `negative/` are not packages themselves: their
scripts belong to the root package of the cell, and are linted by `tests//:shell_lint`, which the root `//:tests_lints`
names. At the top of this directory are the driver,
[`tool_lib.sh`](tool_lib.sh), and the sections the driver sources
([`cxx_tests.sh`](cxx_tests.sh), [`rust_tests.sh`](rust_tests.sh),
[`proto_tests.sh`](proto_tests.sh), [`c_libs_tests.sh`](c_libs_tests.sh),
[`coverage_tests.sh`](coverage_tests.sh), [`coverage_run_tests.sh`](coverage_run_tests.sh), [`assert_level_tests.sh`](assert_level_tests.sh)).

The tests run where the checkout builds, read from the execution platforms
buck2 registers, and the first line of output names it:

- `MODE  remote`: `.buckconfig.local`, or a machine-wide buckconfig as on the
  CI runner, names a remote-execution service
  ([DEVELOPMENT.md](../../../DEVELOPMENT.md#advanced-remote-execution)).
  Every action runs there, and every test runs. CI runs this way.
- `MODE  local`: no service is configured; every action runs on this
  machine. These need a service and print `SKIP ... needs a remote-execution
  service` instead: 7 (remote cache hits across checkouts), 9 (what a remote
  build downloads), 12 (per-action worker property sets) and 24 (macOS
  workers). Test 3 prints `SKIP ...
  needs remote input isolation`: its red relies on the executor staging only
  declared inputs, and an unsandboxed local action may find the undeclared
  package in the checkout. Tests 1, 22 and 23 require every action to have
  run locally instead of remotely. **The local branch of this script has not
  yet run end to end** (it would compile Mojo locally); until it has, a
  local-mode PASS line is unmeasured.

A mix of local and remote platforms is refused before any test runs, and so
is a client other than Linux x86_64 (test 33).

This directory is the `tests` cell. Its fixtures, several of which must fail
to build, are outside `//...`; they use the rules through their own cell
rather than reusing the [examples](../examples/) (see
[tools/build/README.md](../README.md)). The numbers below are the ones
`run_tests.sh` uses.

## 1. Examples

The [examples](../examples/BUCK) build in the pull-request check, and so do
their run checks (stdout compared byte for byte): a run check of a binary
with `expected_stdout` is a validation of the binary
([`run_check.bzl`](../mojo/run_check.bzl)), so building the binary runs it.
What stays here: every action that test 5's build of the examples executed
ran remotely or was a remote cache hit -- or, in a local-only run, ran
locally (read from `buck2 log what-ran`; an invocation that executed nothing
says so instead of passing).

```sh
buck2 build //tools/build/examples:hello //tools/build/examples:hello_pkg_user   # each runs its run check
```

## 2. Gate

[`libgate_bad`](negative/libgate_bad/BUCK) has a test that fails on purpose. The library
fails with `GATED TEST FAILED` while its `[ungated]` package builds, so the red
comes from the test and not the compile. A binary depending on it fails the
same way. A binary naming its `[ungated]` sub-target in `deps` is refused at
analysis, so the gate cannot be bypassed: the scenario
[`analysis_refusals_mojo`](../selftest/analysis_refusals_mojo.zig).

```sh
buck2 build tests//negative/libgate_bad:libgate_bad            # must fail: GATED TEST FAILED
buck2 build 'tests//negative/libgate_bad:libgate_bad[ungated]' # must build
buck2 build tests//negative/libgate_bad:gated_consumer         # must fail: GATED TEST FAILED
```

## 3. Missing dependency

Packages reach the compiler only through `deps`: [`missing_dep`](negative/missing_dep/BUCK)
imports `hellopkg` without depending on it and must fail with
`unable to locate module 'hellopkg'`.

```sh
buck2 build tests//negative/missing_dep:missing_dep
```

## 4. Closure refusal

The toolchain refuses an incomplete closure (exit 2, `REFUSING: toolchain
member`) instead of falling back to anything on the worker:
[`closure_refusal`](negative/closure_refusal/BUCK) builds with a toolchain missing a
member.

```sh
buck2 build tests//negative/closure_refusal:hello_incomplete_toolchain
```

## 5. Host paths

No action's argv or environment names an absolute host path, read from `buck2 aquery` over the examples and their run checks, the Rust example,
the protobuf tests (rustc, protoc, the plugin, the generated packages) and the aws-lc and s2n-tls tests. It first builds every scanned target in the same daemon (keeping going past one that fails):
aquery cannot run a README's generate step (a local-only dynamic action) that the daemon has not built, so the check does not depend on an earlier test.
The scan first proves it detects a planted absolute path.

## 6. Outputs

Built outputs are path-free: the linked binary's only run path is DT_RUNPATH
`$ORIGIN/lib`, and no string in it names a `buck-out` directory. (Inside every
compile action the wrapper also refuses an output containing that action's
working directory, exit 4.) Needs `readelf` on the client.

```sh
buck2 build //tools/build/examples:hello --materializations all --show-full-simple-output
```

## 7. Umbrella cache

A repository using komira as its `komira` cell -- mounted as a git submodule
at `./komira` or `./third_party/komira`, or fetched as a git external cell --
gets remote cache hits with the same action digests as a standalone checkout.
[`umbrella_cache.sh`](functional/umbrella_cache.sh) snapshots the working tree, builds
the examples in a fresh standalone clone, then in three scratch repositories
configured from [`consumer.buckconfig`](../consumer.buckconfig) (the external
one from a `file://` bare clone pinned to the snapshot's commit), each with a
fresh daemon; it fails unless every consumer command is a cache hit
(`Commands: N (cached: N, remote: 0, local: 0)`, N > 0), buck2 fetched the
external cell at that commit, and the digests are identical. Skipped with
`--no-umbrella`.

It also holds the consumer's `toolchains` cell to its contract. The consumer
at `./third_party/komira` builds with
[`umbrella/toolchains.BUCK.frozen`](functional/umbrella/toolchains.BUCK.frozen), the
copy a consumer made when komira was first published, not a fresh one, so a
change that needs every consumer to edit its copy fails. Every checkout's
`buck2 targets toolchains//:` must equal
[`umbrella/toolchains_targets.txt`](functional/umbrella/toolchains_targets.txt). And
before building, the `./komira` submodule consumer and the external consumer
each plant `komira_toolchains(mojo = {"target_cpu": "x86-64-v2"})`: `buck2
aquery` of the hello example's `mojo_build` must show `--target-cpu
x86-64-v2` there and `x86-64-v3` standalone. Digest equality alone passes
whichever `toolchains` cell the rules read; this fails if a rule default
stops naming the consumer's cell, e.g. a `komira//` toolchain label, which
would silently ignore every consumer override. The examples include C and C++ (`cshim:cadd_user`,
`snappy:test_snappy`): a C source read from the project tree is an action
input at a path that depends on the mount point, so komira's `cxx_library`
targets take their sources through `staged_files` (the first run of this check
with C targets had 8 of 28 actions re-run in a submodule). They also include
Rust (`rust:prost_roundtrip` and the protobuf plugin,
`proto-codegen:protoc-gen-mojo`), whose compiles copy their sources into
buck-out for the same reason (without it, 3 of 55 actions re-ran).

It also builds, in the `./komira` submodule consumer and in the external-cell
consumer, a package of the consumer's own cell that depends on
`komira//tools/build/examples:hellopkg`, its gated test, and a binary on it
whose run check compares stdout; the binary's compile must put both packages on -I.
buck2 loads the rules once per cell of the BUCK file that loads them, and a
transitive set of one load refuses children of the other, so before
`mojo_pkg_children` this failed in analysis.

A fifth consumer, fetched as a git external cell, has no `.buckconfig.local`:
the remote-execution settings are appended to its root `.buckconfig`, and it
runs with no user or system buckconfig and `HOME` in the scratch directory.
Its `app//platforms:default` must register only remote platforms, including
`linux-x86_64`; hello, hellopkg, test_hellopkg, `toolchains//:mojo` and the
zig and conda_unpack targets must resolve to it, with the configuration hash
test 18 pins; and with `-c komira.execution=remote`, clearing `[komira_re]
linux_x86_64_properties` must refuse, naming the key. Analysis only.
See
[Using komira from another repository](../README.md#using-komira-from-another-repository).

```sh
tools/build/tests/functional/umbrella_cache.sh
```

## 8. Host floor and runtime libraries

During a real compile, and a run of the binary it built, the loader maps
`libstdc++.so.6` and `libgcc_s.so.1` from the toolchain, and nothing from the
worker except glibc's own objects ([`runtime_libs`](functional/runtime_libs/BUCK),
read from `LD_DEBUG`). The toolchain libraries the run loaded are exactly the
ones a runnable directory carries in `lib/` (`komira//tools/build/toolchains:mojo_runtime`), no
more, no fewer, and every run path those libraries carry is
`$ORIGIN`-relative. See the
[host floor](../toolchains/README.md#host-floor).

```sh
buck2 build tests//functional/runtime_libs:loader_trace --show-full-simple-output   # prints the report's path
buck2 build '//tools/build/examples:hello[runnable]' --show-full-simple-output
```

## 9. buck2 run

`buck2 run //tools/build/examples:hello` prints the greeting on this machine
from a fresh clone, downloads only the binary and its runtime libraries (under
a byte limit, and never the compiler), and the runnable directory still starts
after it is moved. [`buck2_run.sh`](functional/buck2_run.sh); skipped with `--no-run`.

```sh
tools/build/tests/functional/buck2_run.sh
```

## 10. Execution platforms

A self-test scenario, [`exec_platforms`](../selftest/exec_platforms.zig)
([`selftest/README.md`](../selftest/README.md)). See
[platforms/README.md](../platforms/README.md).

```sh
./buck2 test //tools/build/selftest:exec_platforms
```

## 11. (Retired)

Retired 2026-09-30 with the multi-NUMA rule and its NUMA guard. The number
is not reused.

## 12. Action platforms

Every action runs with the one linux property set, read per action: an
uncached build of `//tools/build/examples:hello` and
`//tools/build/third_party_srcs:aws_lc_mini_gen` (its own daemon under a fixed
`--isolation-dir`, `--no-remote-cache`, so every action really executes) must
record a remote execution carrying `[komira_re] linux_x86_64_properties` for every
action it ran, and must have run `zig_unpack`, `zig_build_exe`,
`conda_unpack`, `mojo_runtime`, `fixture_archive`, `third_party_srcs` and
`mojo_build` (`buck2 log what-ran`; a cache hit records no properties, so a
warm build cannot answer this). Costs about 3 minutes of remote execution;
the isolated daemon's `buck-out/komira_tests_uncached` (~50 MB) is reused per
run.

## 13. Bundle parity

In the pull-request check, not `run_tests.sh`:
`tests//functional/bundle_parity:parity`, a remote action whose build is the
check. A program built as a bundle behaves as its executable: stdout, stderr
and exit status agree byte for byte across argv, environment, `exit()`, an
unhandled error, buffered output, a data file found through
`/proc/self/exe`, `abort()` and `SIGSEGV` (status and stdout exact, the stack
dump's first line), and a symlink invocation with another `argv[0]`.

## 14. Launcher CPU levels

The launcher's CPU level function gives glibc's level for the made-up CPUs of
[`cpu_models.h`](../package/launcher/cpu_models.h): the hand-written ones, and
one per feature glibc requires, a CPU of that level or above with just that
bit cleared (`//tools/build/package:level_test`, a remote action). On an x86-64
glibc host, its level for this host's CPU agrees with this host's glibc loader
([`glibc_level.sh`](functional/glibc_level.sh)).

## 15. Bundle

The bundle of `//tools/build/examples:hello` ([`bundle.sh`](functional/bundle.sh)):
layout, run paths and `SHA256SUMS` against [`bundle_expected`](functional/bundle_expected/);
it runs from a relocated copy and through a symlink on `PATH`; a CPU below
x86-64-v3 gets the one-line refusal (test launcher); two uncached builds give
byte-identical bundles, tarballs and docker archives and the same image digest
(skipped with `--no-uncached`; about 3 minutes of remote execution).

## 16. Package formats

The package formats of `//tools/build/examples:hello` ([`formats.sh`](functional/formats.sh)):
the tarball and the OCI image follow the determinism rules and hold the
bundle; the image's blobs, config (entrypoint, linux/amd64) and pinned base
layers are checked; the base is fetched only by pinned downloads; `docker run`
of the loaded image prints the greeting (SKIP without docker). See
[packaging](../package/README.md).

## 17. Doc links

Markdown links are a validation of the build.
[`markdown_docs`](../lint/defs.bzl) builds nothing; its validation stages the
files it names and requires every relative link and `#fragment` in every
Markdown file among them to resolve to a staged file, directory or heading,
without leaving the staged tree (the Markdown reader of
[`//tools/build/inspect`](../inspect/inspect.mojo)). `//:docs` in the root
[`BUCK`](../../../BUCK) stages the whole repository and so checks every
Markdown file in it: `./buck2 build //...` fails on a dead link, naming it.
No BUCK file lists its files for it: the rules a package's BUCK file calls
declare that package's `doc_tree`, which names the package's own files (a
glob stops at a subpackage) and collects the `doc_tree` of each subpackage
Buck2 finds ([`doc_tree.bzl`](../lint/doc_tree.bzl)); `//:docs` takes the
root package's, and this cell's through `tests//:doc_tree`. The toolchains
cell is not read: it is one BUCK file, the template a consuming repository
copies, whose targets test 7 pins equal to a consumer's.
`//:docs` and
[`functional/doc_links`](functional/doc_links/BUCK) (a directory, headings and
a file of `tree`, which must resolve) build in the pull-request check. The
test requires
[`negative/doc_links`](negative/doc_links/BUCK) to fail naming each of its
planted links: a missing file, a bad anchor and a link leaving the tree, and
nothing else. It also requires every package of the komira and tests cells
to be in `//:docs`, the toolchains cell to hold no Markdown, no BUCK file
to declare a `doc_tree` or call `package_docs()` itself, and neither cell to set
`[project] package_boundary_exceptions`: an exception is a path prefix, so
one that covers the root package covers every package, and any target could
then name a file of another package.

```sh
./buck2 build //:docs
```

## 18. Configuration hashes

The configuration hash of `komira//tools/build/platforms:linux-x86_64` (the
target platform, and the configuration of the linux execution platform), read
with `buck2 cquery 'deps(komira//tools/build/examples:hello)'`, equals the pin
in `run_tests.sh`, and it is the only configuration in that closure. A configuration's hash is keyed by its
platform's label and constraints and appears in the output paths, and so in
the digest, of every configured action, product code included. The default target platform (`platforms:host`) is an alias of this one
on a Linux x86_64 client, so it has the same hash. Moving the
`platforms` package, renaming a platform or changing a constraint therefore
invalidates every cached action here and in every repository using
komira; the pins make that a deliberate edit. Upgrading buck2 may change the
hashes too.

## 19. Exported cells

Every label outside a comment in the BUCK and `.bzl` files a repository
using komira loads or copies -- those under `tools/build/{mojo,rust,proto-codegen,toolchains,platforms,package,examples,cells}`
and `third_party` -- names the `komira`, `prelude` or `toolchains` cell, the only cells such a
repository has. A label naming `checks`, which exists only in a standalone
checkout, would load here and fail to load there (as `visibility =
["tests//functional/formats:"]` on `examples:hello` once did). The test fails if a
searched directory is missing, or if it finds fewer than 20 labels, so a scan
that reads nothing cannot pass.

## 20. C and C++ dependencies

[`cxx_tests.sh`](cxx_tests.sh), sourced by `run_tests.sh`. A Mojo binary
calling a C function links and prints the C result when the `cxx_library` is
in `deps` (`tests//functional/c_deps:c_linked`, in the pull-request check, its
run check a validation), and its link fails on the undefined
symbol when it is not (`c_missing`). The two cshim tests, a gated library
test and a `mojo_test`, use `assert_equal` on `Int32` and index a `List`,
which record the test file's source location in the binary; they build (in
the pull-request check) only because the wrapper strips the staging
directory from it (`-strip-file-prefix`), and fail with exit 4 on the
worker's absolute path without it. The
snappy test binary, which links C++ with zig's static libc++, carries
libc++abi and exports no dynamic symbol, so its C++ runtime cannot interpose
on the `libstdc++.so.6` the Mojo runtime loads. Scenarios: `deps` refusing a
target that is neither a Mojo package nor a C/C++ library (`bad_dep`) is
[`analysis_refusals_mojo`](../selftest/analysis_refusals_mojo.zig); where C
targets execute is [`exec_platforms`](../selftest/exec_platforms.zig); an
unconfigured query reaching `toolchains//:cxx_no_default_deps` (the prelude's
C/C++ toolchain select names it on a branch no configured build takes) is
[`uquery_select_branches`](../selftest/uquery_select_branches.zig).

## 21. Location path

In the pull-request check, not `run_tests.sh`:
`tests//functional/location_path:main`, a `mojo_binary` whose main file
indexes a `List`, so the binary records the main file's source location. It
builds only because the wrapper strips the staging directory from recorded
paths, and its run check, a validation of the binary, compares stdout
exactly. `tests//functional/mojoc_path:same_bytes` precompiles one package
twice, sources and `-I` staged at different paths, and fails unless the two
`.mojoc` are identical ([why](../mojo/README.md#outputs-and-the-runnable-directory)).

## 22. Rust rules

[`rust_tests.sh`](rust_tests.sh), sourced by `run_tests.sh`. The example
binary `//tools/build/examples/rust:prost_roundtrip` uses prost's derive
macro, so it compiles registry crates, a proc-macro and the zig link; its run
check, a validation of the binary, compares stdout exactly (in the
pull-request check). A binary using
prost without depending on it fails to compile
(`tests//negative/rust_missing_dep:main`): crates reach rustc only through `deps`.
The host floor of rustc: every `NEEDED` entry of the sysroot's `bin/rustc`
and of its shared libraries (read with the host's `readelf`) is glibc's or a
file in a directory named by that object's own `$ORIGIN`-relative run path,
and no run path is absolute.

## 23. Protobuf

[`proto_tests.sh`](proto_tests.sh), sourced by `run_tests.sh`, over
[`functional/proto`](functional/proto/BUCK) (its failures in
[`negative/proto`](negative/proto/BUCK)). Generated packages pass tests that encode and decode
through a minimal runtime (the bytes prost produces), and must have run
remotely. The generated struct follows a field rename in the `.proto`, and
the test written for the old name fails to compile
(`tests//negative/proto:test_person_renamed`). A `.proto` using an imported file's
message compiles only with that file bundled
(`tests//negative/proto:team_unbundled_proto` must fail). `bundle_only` generates part
of the bundled closure: `tests//functional/proto:roster_proto` holds exactly
`roster.mojo` and `person.mojo`, while bundling all of it also generates the
options file its runtime cannot compile (`roster_full_bundle` must fail). A
selection outside the closure is refused (`roster_bad_selection`, the
scenario [`analysis_refusals_proto`](../selftest/analysis_refusals_proto.zig)).
`mojo_db_proto_library`: the DbStorable code generated for the table of
`db/tasks.proto` passes `tests//functional/proto:test_tasks_db` against a minimal
`db`, and a declared `outs` file the plugin does not write (a `.proto`
without a table) fails the generation (`tasks_db_wrong_outs`).

What a repository using komira needs of `mojo_proto_library` is in subpackages
of `functional/proto`, each library welded to its test and each `gen_check`
reading what was generated, all built by the pull request check:
[`module_names`](functional/proto/module_names/BUCK) (two `maintenance.proto`
files in two directories, one package, a module each),
[`messages_only`](functional/proto/messages_only/BUCK) (a file with a
`service`, its messages and no client, on the message runtime alone) and
[`cross_package`](functional/proto/cross_package/BUCK) (`srcs` of
[`vendored`](functional/proto/vendored/BUCK) under `strip_import_prefix`, one
of them imported by its stripped path). The `module_names` and
`strip_import_prefix` refusals
([`negative/proto/module_names`](negative/proto/module_names/BUCK),
[`negative/proto/strip_import_prefix`](negative/proto/strip_import_prefix/BUCK))
are rows of [`analysis_refusals_proto`](../selftest/analysis_refusals_proto.zig),
a self-test scenario in the same check. The same service file without
`messages_only` ([`negative/proto/messages_only`](negative/proto/messages_only/BUCK))
generates the client and imports `grpc`, which the check holds
(`svc_full_proto_client` in the `messages_only` package); that it then fails
to compile on `grpc` is [`red_builds_proto`](../selftest/red_builds_proto.zig),
which compiles and so, like every red-build scenario, is not in the check. A
consumer whose `toolchains//:rust` is its own, beside `komira_toolchains()`,
analysing `toolchains//:mojo_proto`, protoc-gen-mojo and a
`mojo_proto_library`, is [`consumer_cell`](../selftest/consumer_cell.zig).

[`proto_fixture_check`](../mojo/README.md#wire-fixtures-proto_fixture_check):
building [`functional/proto_fixture`](functional/proto_fixture/BUCK) is its
self-test, so the pull-request check runs it, and with it the check's welded
`proto_fixture_case` targets
([`mojo/proto_fixture_testdata`](../mojo/proto_fixture_testdata/BUCK)), which
every `proto_fixture_check` action takes as an input. `selftest` passes two
fixtures, one of them a producer's bytes that are not protoc's serialization
(the fields in reverse order, a packed field unpacked; a `bytes` value holding
0x00 and 0xff); `selftest_encoded` reads `proto_encode`'s output back as the
`.hex` (declared in `canonical_producer`, since it checks no producer).
Each planted defect is one of those welded cases, `refuses_<defect>`, a
fixture one change away from the self-test's that must be refused naming its
leg: `leg0_identical` (the `.hex` is protoc's own bytes), `leg0_duplicate`
(`id` written twice, which the decode shows once), `leg0_duplicate_message`
(the string `name` written twice, so the walk must step over a
length-delimited value), `leg1_value` (the `.txtpb` says `id: 151` where the
bytes hold 150), `leg2_unknown`, `leg2_nested` and `leg2_group` (field 99 at
the top level, field 9 inside `inner`, and an empty group 99),
`leg3_noncanonical` (the `.canonical.hex` is a second non-protoc form of the
message), `leg4_root` (a `Meters` fixture checked as a `Feet`), `leg5_enum`
(`kind: 99`, a value `Kind` does not declare) and `hex_odd` (a `.hex` with
three digits). A case whose check stops refusing its defect fails every build
that checks a fixture.

```sh
./buck2 build tests//functional/proto_fixture:
```

Generation is deterministic: two uncached builds (an isolated daemon,
`komira_tests_det`, its buck-out cleaned, `--no-remote-cache`) of both
plugins, the generated sources of three packages (one of them
`mojo_db_proto_library`) and two compiled packages give the same bytes. Each
build must have run both plugins' rustc and every generation (remotely, or
locally in a local-only run), or the comparison proves nothing. About 16 minutes;
skipped with `--no-uncached`.

## 25. Local default

[`local_default.sh`](functional/local_default.sh): a fresh clone with no
`.buckconfig.local` builds on this machine. It snapshots the working tree
into a scratch clone (`.buckconfig.local` is gitignored, so it is never
copied) and runs buck2 there with its own daemon, no user or system
buckconfig and `HOME` in the scratch directory. On Linux x86_64, every
platform `[build] execution_platforms` registers is local-only (exactly
`linux-x86_64`); Mojo targets and the toolchain targets resolve to it with
the configuration hash test 18 pins, so a local and a remote build configure
every target identically; `-c komira.execution=remote` refuses, naming `[komira_re]`; a
`[buck2_re_client]` `address`, `engine_address`, `cas_address` or
`action_cache_address` with no `[komira_re]`
refuses instead of building locally (a missing or misspelled `[komira_re]`
fails closed), as does a retired `[komira_re]` key such as
`mojo_compile_properties` (naming `linux_x86_64_properties`) and the two
keys that named a platform by its OS alone, `linux_properties` and
`darwin_properties` (naming `linux_x86_64_properties` and
`darwin_arm64_properties`), while
`-c komira.execution=local` still registers the local platform;
`[komira] execution = remote` in a user `~/.buckconfig.local` refuses; and an
unknown mode refuses. On a macOS arm64 host the clone registers the one
local `darwin-arm64` platform; on any other host it must refuse local
execution, naming the host and `.buckconfig.local`. Last, on Linux x86_64,
it builds `komira//tools/build/toolchains:conda_unpack` and `:zig_cc_launcher`
locally, from a daemon started with an empty environment and `PATH`: zig is
unpacked, then the two zig programs are built at once, and every action must
have run locally. Local actions share the checkout root as their working
directory, so this is what fails if two of them share scratch space.
Then, with an empty `.buckconfig.local`, it builds and runs
`komira//tools/build/examples:hello` the same way (the newcomer's first
command), every action local, lint validations included. It downloads about
45 MB plus the Mojo toolchain, and runs in both modes.

```sh
tools/build/tests/functional/local_default.sh
```

## 26. aws-lc and s2n-tls

[`c_libs_tests.sh`](c_libs_tests.sh), sourced by `run_tests.sh`.
In the pull-request check, not here: `//third_party/<lib>:srcs_drift`, the
test that holds `third_party/<lib>/srcs.bzl` to what the Mojo tool
[`third_party_srcs`](../third_party_srcs/) reads out of the pinned archive's
CMake lists; aws-lc's own self tests and SHA-256, AES-128 and ChaCha20
known-answer vectors, and an s2n-tls TLS 1.3 handshake with certificate
verification, each a run check that is a validation of its binary; and
every probe named in `third_party/s2n-tls/features.bzl` compiling
(`tests//functional/s2n_probes`; a named feature with no probe is refused at
load by `third_party/s2n-tls/BUCK`). Here: every other probe fails to
compile (`tests//negative/s2n_probes`), so a feature define cannot be
dropped without its probe agreeing, and neither test binary exports a
dynamic symbol.

## 28. Compile watchdog

In the pull-request check, not `run_tests.sh`:
[`watchdog/cases.zig`](functional/watchdog/cases.zig), a remote action
(`tests//functional/watchdog:cases`) that refuses its own report when it holds
fewer ok cases than its floor (a case dropped), runs the compile wrapper
(`komira//tools/build/mojo:mojo_compile`, [`mojo_compile.zig`](../mojo/tools/mojo_compile.zig))
on a stand-in toolchain ([`standin.zig`](functional/watchdog/standin.zig)) whose `mojo` sleeps, spins, or spawns children. A
tree using no CPU is killed with exit 124 and the message, and so are its
child and an orphaned grandchild (a child left in any state but zombie fails
the case); a tree spinning itself or through a child (which the stand-in
waits for as `wait(2)` does, for every child it has), a short idle and a
disabled watchdog run to completion; a compiler error keeps its status;
malformed knobs exit 2. Every case runs under a 60 s deadline of its own, so a watchdog
that never fires is a failed case, not a hung action. Four more signal the
wrapper while its compiler and the compiler's child hang: after TERM, HUP or
INT the wrapper must exit 143, 129 or 130 with both gone and its scratch
directory removed, and after KILL, which it cannot catch,
both must be gone within 5 s (the tether in the compiler's session, a read
of a pipe only the wrapper holds open, returns when the wrapper dies and
kills the session). The rest pin what the compiler is given: exactly the
environment the wrapper's header lists (a variable of the action does not
reach it), the link line zig receives from the `cc` shim for every row of
its rewrite table, stdin `/dev/null`, SIGINT and SIGQUIT ignored and its pid
the session id with the watchdog on (and the wrapper's own stdin and
dispositions with it off); and the output checks and refusals: an empty
output 3, one holding the working directory 4, no `-o` 2, a manifest member
missing 2, no compiler 127. After every case but KILL the scratch directory
is gone. The macOS wrapper has the same watchdog, sampling
`ps` rather than `/proc`; test 24 ([`darwin/check.sh`](functional/darwin/check.sh)) runs it on this client
against a stand-in compiler: a hang is killed (124), a spin is not, a killed
wrapper takes its compiler with it, a malformed knob is refused.

## 29. Test data, environment and scratch

[`functional/test_data`](functional/test_data/BUCK): `declared` builds, its test opening a
declared fixture by its repository path from the staged `share/`, and two
further tests each finding `TEST_TMPDIR` set, not under `/tmp`, empty at the
start, equal to `TMPDIR`, and the library's `test_env` value present;
in [`negative/test_data`](negative/test_data/BUCK), `undeclared` must fail
with `GATED TEST FAILED` and the test's
`No such file or directory` for a fixture that exists in the repository but
was not declared. In the pull-request check, which runs `buck2 test` over the
komira cell: `komira//tools/build/mojo/mojo_test_testdata:mojo_test_data`, a
`mojo_test` with dict `data` and `env`, and
`komira//tools/build/mojo/mojo_test_testdata:mojo_test_args`, a `mojo_test` whose
`args` hold a `$(location)` of a build output, one of a source and one
argument with both, each of which it must open as an absolute path from its
`share/`, an `$(exe_target)` of a `mojo_binary` that must arrive as an
absolute path with the runnable directory's `lib/` beside it, plus plain
arguments that arrive verbatim, in order, and unexported (dropping `args`
from the test command, their absolute prefix, or the inputs behind the
`$(location)` paths turns it red). `mojo_test_args_action` runs that same
`buck2 test` command as a build action. `buck2 test
tests//negative/test_data:skip_77` must fail with `GATED TEST FAILED:
<label> (exit 77)` and count as `Fail 1`: exit 77, "skipped" to automake
and some harnesses, is a failure. On a pull request that rule is checked
by the runner's own unit tests (below); mapping the runner's status to a
verdict is Buck2's. The `bad_*` targets and the `test_deps` refusals at
analysis are the scenario
[`analysis_refusals_mojo`](../selftest/analysis_refusals_mojo.zig). The gate test
of `komira//src/runtime_paths:runtime_paths` (built with
the examples) covers the executable-relative helpers.
The runner's unit tests ([`tools/build/run/mojo_test.zig`](../run/mojo_test.zig),
welded to the runner, so a pull request that builds any test runs them) run
it on a test that kills itself: with SIGKILL it must exit 137 and with SIGABRT
134, each with no marker; one that exits 77 must exit 77 with no marker;
`--arg` values must reach the test in order, unexported, with every
`@KOMIRA_ACTION_DIR@` replaced by the action's directory; and an `--env`
after an `--arg` is refused (exit 2). The darwin-arm64 build of the runner
(`run:gate_darwin`) is published behind the same unit tests run on the macOS
workers (`mojo_test_darwin`, `supervise_test_darwin`).

## 30. Optimization levels

Each `mojo_opt_level_check` target (the rule in
[`mojo/opt_level.bzl`](../mojo/opt_level.bzl)) reads, at analysis, the level
each named target's compiles put on the `mojo build` command line
(`MojoOptLevelInfo`), and fails analysis unless every row holds.
`komira//tools/build/examples:opt_levels`: `-O1` for `mojo_test`
(`test_hellopkg`) and for a library's gated tests (`libgate_ok`); `-O3` for
`mojo_binary` (`hello`, `hello_pkg_user`) and for `hello`'s shared library,
the one `hello_bundle` ships. `:opt_levels` in `examples/aws_lc` and
`examples/s2n_tls`: their test programs override the binary default to `-O1`.
[`tests//functional/opt_level:levels`](functional/opt_level/BUCK): each
override in that package (a test and a library's gated test at `-O3`, a
binary and its shared library at `-O1`). All four are in the pull-request
check's universe, which builds them. `tests//negative/opt_level:bad_level`
must fail analysis (`fast` is not a level):
`//tools/build/selftest:analysis_refusals_mojo`.

```sh
./buck2 build //tools/build/examples:opt_levels tests//functional/opt_level:levels
```

## 31. Lint weld

The lints are validations ([`lint/defs.bzl`](../lint/defs.bzl)), so they are
checked by `buck2 build //...`: the komira cell's directly, and this cell's
shell lints through `//:tests_lints` in the root [`BUCK`](../../../BUCK),
because `//...` does not reach into another cell.
[`lint_weld.sh`](negative/lint_weld.sh) requires the `_script_lint` lists of the Mojo
and Rust toolchains ([`mojo/toolchain.bzl`](../mojo/toolchain.bzl),
[`rust/defs.bzl`](../rust/defs.bzl); the Rust rules run no script, so that list is
empty) to equal the lists it pins, so a lint
dropped from a toolchain fails it; for each lint target on them it plants
an unused variable (SC2034) in one of that target's scripts, alone, in a
snapshot of the tree, and requires the build of
`//tools/build/examples:hello` (for the Mojo list) and of
`//tools/build/examples/rust:prost_roundtrip` (for the Rust list) to fail
naming that validation: each lint reaches every Mojo or Rust target through
its toolchain, not only the lint target itself.

```sh
tools/build/tests/negative/lint_weld.sh
```

## 32. The ./buck2 bootstrap

[`bootstrap.sh`](functional/bootstrap.sh) runs [`./buck2`](../../../buck2) against a
made-up release (a small script, zstd-compressed, served from a `file://`
URL, with a pin file in the layout of `tools/buck2`): a matching pin installs,
runs with the caller's arguments and is cached under
`komira/buck2/<sha256>/`; a pin with a wrong sha256, or a wrong size, is
refused and leaves the cache empty; and the real `tools/buck2` has a size,
sha256 and `.zst` URL for both platforms. No network.

```sh
tools/build/tests/functional/bootstrap.sh "$(mktemp -d)/bootstrap"
```

## 33a. Conda packages

The conda package of `//src/encoding:encoding_conda` and of the
fixture libraries of [`negative/conda`](negative/conda/BUCK) ([`conda.sh`](functional/conda.sh)):
a package is a directory (the `.conda`, `manifest.json`, `metadata.json`), read
back with `unzip`, `zstd`, `tar` and `jq`, not the tool that wrote it (three
stored members, valid zstd, owner-0 tars, sorted compact JSON, the library's
`.mojoc` byte for byte); `manifest.json` is exactly the artifact
manifest, `metadata` naming the `metadata.json` next to it; the compiler pin equals the pinned compiler's version; no BUCK file
declares a package, and a NEW fixture library gets `<name>_conda` from the
`mojo_library` macro with no declaration anywhere and builds; `conda = False`
gets no target; `conda_name` publishes under another name and a dependent
requires that name; a dependency is rendered at its own version; a library that
cannot be packaged (no tests, native code, a run-time `dlopen` its declaration
omits, a `dlopen` system_libs.bzl does not name, a name that is not a conda
name, a dependency with no package) keeps a target that builds as a
`REFUSED` directory holding the reason, its `[release]` fails naming it, and
the library still builds; `komira_pack conda-check` refuses a different
payload, name, subdir or dependency list, a corrupt zip, a manifest that is not
the contract and a metadata file that disagrees; the version comes from the
configuration and an unstamped build, a stamp without its source commit and a
non-positive commit time are refused by the release check, `[release]` exists
only for a stamped one, and a new stamp re-runs no compile; `release_version.sh`
counts to the last non-documentation commit in a scratch repository and prints
that commit; two uncached builds in fresh daemons give the same sha256 in one
isolation directory (skipped with `--no-uncached`); and a `pixi` project whose
channel is the built file served from `file://` installs it, with the compiler
from Modular's `max` channel, and `mojo run` of a program importing it prints
the right bytes, while the same project without it cannot (skipped with
`--no-install`, without `pixi`, or without network; with `--require-install`,
the scheduled workflow's flag, a missing `pixi` or network is a FAIL line). The
switch is [`install_gate.sh`](functional/install_gate/install_gate.sh), and
`tests//functional/install_gate:cases` (in the pull-request check) holds it, on PATHs it makes: no `pixi`
gives `SKIP  conda install (no pixi)`, and with the flag
`FAIL  conda install: --require-install, but it cannot run (no pixi)`. Each
script calls the gate before any build, so the target also runs conda.sh and
conda_set.sh themselves with no `pixi` and no `curl` on PATH: with the flag each
prints its own FAIL line and exits 1, without it its first line is its SKIP
line. See [packaging/conda](../../../packaging/conda/README.md).

## 33b. Conda package set and metapackage

What a release tool does with the packages the build makes, on the packages the
repository really builds ([`conda_set.sh`](functional/conda_set.sh)):
`tools/build/package/list_conda_targets.sh` prints a package target for every
library of `//src`, all of them build (a refusal is a value), and every
requirement of a package is another package of the set; a stamped build gives a
`[release]` directory for each package that can be made and none for a refused
library; `komira_pack conda-meta` over the members' manifests gives a package
with no file that requires exactly the guard and every member at its version,
the same bytes twice, accepted by `conda-check` (as a release too); `conda-meta` refuses
version skew, a member twice, a member whose file is not its manifest's sha256,
a refused package, a name that is a member, a name that is not a conda name, a
metapackage as a member and no members; `conda-check` refuses a metapackage
against a shorter or longer member list, the wrong kind, an extra manifest key
and an unstamped release; two uncached builds in fresh daemons give the same
sha256 for every file of every package and of the metapackage made from each
run (`--no-uncached` skips); and `pixi` installs ONLY the metapackage from a
`file://` channel of the set, the solver brings every library and the compiler,
and a program importing two libraries prints the right bytes (`--no-install`, no
`pixi` or no network skips; a FAIL with `--require-install`, as in 33a). See
[packaging/conda](../../../packaging/conda/README.md).

## 33. Client

`run_tests.sh` runs binaries the farm built for Linux x86_64 (the inspect
tool, the examples, their bundles) and `readelf`/`objdump` on the client, so
it needs a Linux x86_64 client and refuses any other before it builds
anything (exit 2); `./buck2 build //...` and `./buck2 test //...` work from
any client `tools/buck2` supports. The test runs `run_tests.sh
--host-check-only` with a `uname` reporting macOS arm64, which must refuse,
and with one reporting this machine, which must pass.

```sh
tools/build/tests/run_tests.sh --host-check-only
```

## 34. AWS client generator

[`functional/aws_codegen`](functional/aws_codegen/BUCK) runs
`komira//tools/build/proto-codegen:aws-client-gen` over a copy of the
CloudWatch Logs model as check actions ([`defs.bzl`](functional/aws_codegen/defs.bzl)).
The GetLogEvents module, pure and client, a restJson1 client of a tiny model,
a restXml module of a tiny S3-shaped model (pure, with the `s3`
customization), an awsQuery module of a tiny model (pure and client), an
ec2Query module of a tiny model (pure), and the layout probe of each, must
equal their goldens under `golden/` byte for byte. The generator must refuse, naming the reason and
writing no file: an empty or missing `--operations`, an operation the model
lacks, a protocol it does not implement (smithy-rpc-v2-cbor), a restXml
model that reaches a union, an XML attribute or a map in the body (each by
its refusal name), the `s3` customization unless the model's serviceId is
`S3` and its protocol restXml, the `route53` customization unless it is
`Route 53` and restXml, an unknown customization, a
missing `--model-sha256`, one that is not 64 lowercase hex digits (upper case,
or one digit short), one that is not the model's, a zero-byte model, and
`--probe-import` without `--probe-out`.

Each client module (`logs_client`, `tiny_rest_json_client`, `query_client`)
must also contain each `must_contain` string, matched as whole lines against
the GENERATED module with leading spaces dropped, so a string may span lines:
the constructor's `http_config: HttpClientConfig,` (no default), its
`self._http_config = http_config.copy()`, and the send call passing that field.
This holds even if someone re-copies the golden over a regression. An empty
`must_contain` string is refused at analysis.

The tiny awsQuery and ec2Query modules are also built in the komira cell
([`proto-codegen/aws_query`](../proto-codegen/aws_query/BUCK)), against the
real runtime: a `gen_check` holds each to exactly its generated files and the
lines that name its protocol and mode, and a `tests_check` to exactly its two
welded tests (the layout probe and its caller test), for the pure awsQuery
module (`tiny_query_pure_scoped`, `tiny_query_pure_tests`), the client-mode
one (`tiny_query_client_scoped`, `tiny_query_client_tests`) and the pure
ec2Query one (`tiny_ec2_pure_scoped`, `tiny_ec2_pure_tests`), as for the
restJson1 and restXml modules.

Four negatives in [`negative/aws_codegen`](negative/aws_codegen/BUCK) must fail
their builds: a golden that differs from the generated module (`golden_differs`),
a refusal check given inputs the generator accepts (`accepted`), a
`must_contain` whose lines the module holds in order but not adjacently
(`missing_contains`), and one the module holds only as the tail of a longer
line (`prefixed_contains`). The last two generate modules equal to their
goldens, so `must_contain` is their only red.

```sh
buck2 build tests//functional/aws_codegen:
buck2 build tests//negative/aws_codegen:golden_differs   # must fail: differs from the golden
buck2 build tests//negative/aws_codegen:accepted         # must fail: expected a refusal
buck2 build tests//negative/aws_codegen:missing_contains # must fail: does not contain
buck2 build tests//negative/aws_codegen:prefixed_contains # must fail: does not contain
```

To update a golden after a deliberate change to the emitter, build the
golden's `[gen]` sub-target and copy its output over the golden (and
likewise for `logs_pure`):

```sh
out=$(buck2 build 'tests//functional/aws_codegen:logs_client[gen]' --show-full-simple-output)
cp "$out/aws_logs.mojo" tools/build/tests/functional/aws_codegen/golden/logs_client.mojo
cp "$out/_layout_probe.mojo" tools/build/tests/functional/aws_codegen/golden/logs_client_probe.mojo
```

A module the generator splits (1000 lines or more, which no generated file may
reach) is a facade, whose golden is the module's, and parts, `_parts/<module>_pNN.mojo`,
whose goldens are the `golden_parts` of the case, one file each under its own
name (`golden/query_client_parts/`): copy `$out/_parts/*.mojo` there. The check
refuses a split module with no `golden_parts`, `golden_parts` for a module that
was not split, a part that differs, and any generated file of 1000 lines or more.
`must_contain` reads the facade and the parts together. The proto goldens do the
same: a part's golden is a `<name>.mojo.golden` in a directory named `_parts`.

## 35. Rust tests are part of the build

`rust_test` ([`../rust/README.md`](../rust/README.md#tests-are-part-of-the-build))
compiles a crate with `rustc --test` and runs it as a build action, and
`tests = [...]` on `rust_library` and `rust_binary` makes the published
artifact wait on every test's `.passed` marker.
`//tools/build/proto-codegen:komira_proto_codegen_unit` (the inline tests of
`komira_proto_codegen`, which gate the library and so every generator binary)
must build, and its marker must record a non-zero passed count.

In [`negative/rust_test`](negative/rust_test/BUCK), `red` holds one passing
and one failing test. It must fail with `GATED TEST FAILED` and the harness's
`1 passed; 1 failed` (the panic unwound through the zig-linked harness, so
the run continued), while `red[bin]`, the test executable, builds: the red is
the run, not the compile. `bin` (welded to `red`) and `lib_consumer` (linking
`red_lib`, which is welded to `red`) must fail the same way. Each of these
must fail, naming its cause: no tests
(`empty`, `EMPTY GATE`), an `#[ignore]`d test (`ignored`), and a test that
hangs (`hang`, NO VERDICT at its 3 s `test_timeout_s`, exit 142).
`ext_red` and `ext_red_consumer` fail naming `tests/ext_fail.rs` with `1 passed; 1 failed` ([`rust_tests.sh`](rust_tests.sh)).
The `test_srcs` refusals at analysis (`ext_no_crate`, `ext_outside`,
`ext_bad_name`, `ext_not_rs`) are the scenario
[`analysis_refusals_rust`](../selftest/analysis_refusals_rust.zig).
`buck2 test tests//negative/rust_test:bin` must fail with `GATED TEST FAILED`.

In the pull-request check, not here: the greens.
[`functional/rust_test`](functional/rust_test/BUCK): `bin_green`, welded to
`env_scrubbed`, builds and runs (its run check is a validation), and
`env_scrubbed`'s test asserts the harness's environment is exactly `HOME`,
`PATH` and `TMPDIR`. [`examples/rust/ext`](../examples/rust/ext/BUCK): `ext`
and `ext_consumer` build (the external `test_srcs` test passes), `both`
builds with its unit and external tests, and a `rust_weld_check` holds each
library to its markers (a weld that dropped its external tests would still
build green). `buck2 test //tools/build/proto-codegen:komira_proto_codegen`
runs the `rust_test` its `tests` names.

```sh
buck2 build //tools/build/proto-codegen:komira_proto_codegen_unit
buck2 build tests//functional/rust_test: //tools/build/examples/rust/ext:
buck2 build tests//negative/rust_test:bin       # must fail: GATED TEST FAILED
```

## 35b. Rust attributes Cargo needs

`env`, `renamed_deps`, `native_deps`, `patch` and `proc_macro_extern` of the
Rust rules ([`../rust/README.md`](../rust/README.md#cargo-crates)). The greens are
[`functional/rust_cargo`](functional/rust_cargo/BUCK), each a binary whose run
check compares its stdout (or a test): `env_pkg` reads `env!("CARGO_PKG_*")`,
`renamed` links two crates both named `shared` (one under an alias), `native`
and `native_test` call a C archive, `out_dir_main` links a crate whose
`include!(concat!(env!("OUT_DIR"), ..))` is rewritten and whose file is added
by `patch`, `pm_main` uses a proc-macro that names `proc_macro` without
`extern crate`. In [`negative/rust_cargo`](negative/rust_cargo/BUCK) each green
is repeated over the same source with its attribute removed or broken, and must
fail naming its cause ([`rust_tests.sh`](rust_tests.sh)): `env` missing
(`not defined at compile time`) or wrong (the run check differs), the alias
missing (`undeclared crate or module`), no `native_deps` (`undefined symbol`, for
a binary and a test), no patch (`OUT_DIR` not defined), a rewritten include with
no file added, a substitution whose `count` is wrong (`matched 1 times, expected
2`), and no `proc_macro_extern` (`proc_macro` undeclared). The refusals at
analysis (a reserved or malformed `env`, an unknown `patch` key, a malformed
`sub`, `proc_macro_extern` on a library that is no proc-macro) are rows of
[`analysis_refusals_rust`](../selftest/analysis_refusals_rust.zig). `patch` is
run by [`crate_patch`](../rust/crate_patch.zig), whose unit tests gate it.

```sh
buck2 build tests//functional/rust_cargo:
buck2 build tests//negative/rust_cargo:env_missing   # must fail
```

## 37. Platform table

[`functional/platform_table`](functional/platform_table/BUCK): the platform
table ([`table.bzl`](../platforms/table.bzl), one row per (os, cpu)) and the
default target platform. Loading the package runs the load-time cases of
[`cases.bzl`](functional/platform_table/cases.bzl): the committed table is
complete, and a copy with one defect (a pin missing from a registered, a
macOS, linux arm64 or a reserved row, a pending pin in a registered row, a sha256 that
is not 64 lowercase hex digits, a url that is not https, `none` for a pin that
must be real, a missing or unknown field, a cache line or page that is not a
power of two, an undefined or unsorted feature, a golden hash that is not 16
hex digits or is recorded for a row with no platform, a pool that is not
`pool=<name>`, two rows sharing a key, a host or a pool) is refused with a
sentence naming the row and the field; each `host_info()` selects its row, or
is refused with a reason (a macOS x86_64 host: no row). The
scenario
[`analysis_refusals_platform_table`](../selftest/analysis_refusals_platform_table.zig)
loads the package, holds `komira//tools/build/platforms:` to `darwin-arm64`,
`linux-arm64`, `linux-x86_64` and `host`, and `host` to this client's own
platform;
[`exec_platforms`](../selftest/exec_platforms.zig) checks that the host
platform's own `[komira_re]` key decides remote execution, that
`linux_arm64_properties` registers the arm64 execution platform, and that it is
refused when it names the linux x86_64 workers.
[`check.sh`](functional/platform_table/check.sh) checks, on the client:

- the limits ([`limits.tsv`](../platforms/limits.tsv)): no row's retiring
  PR has merged, by `limits_check merged`
  ([`limits.zig`](../platforms/limits/src/limits.zig)) over the commit
  subjects of main. The tree checks are the validation `//:limits`, and every
  case of both (each malformed row, a limit with no marker, a marker with no
  row, a row with no marker, a merged PR, `44` and `4b` not being `4`) is a
  unit test of the tool, one target per scenario;
- each registered row's `golden_config_hash` is the hash buck2 gives its
  platform, and the macOS applets are those of `busybox.sh`;
- on a Linux x86_64 client, the golden
  ([`golden/golden.sh`](golden/golden.sh)): the configuration and the action
  hashes of eight sample targets equal `linux-x86_64.golden`, and a copy with
  one hex digit of one hash changed is refused naming the sample.

Analysis only.

## 38. README examples

A library's `README.md` examples are a welded test, `[tests][readme]` ([README examples](../mojo/README.md#readme-examples)), and a BUCK file of several libraries names the one its README is about: [these checks](readme_examples.md). Case 38 of [`run_tests.sh`](run_tests.sh) still asserts the outputs from before each example became its own program, so it is stale until the komira-ai/komira#1281 self-test slice replaces it.

## 39. Test welding

`test_weld`: every test file is welded, and every package with code welds a test. The test is in
[the repository lint tests](lint_tests.md#39-test-welding).

## 40. README API coverage

`readme_api_coverage`: the census of the public API each README example uses. The test is in
[the repository lint tests](lint_tests.md#40-readme-api-coverage).

## 41. Coverage builds
[Coverage builds](../mojo/README.md#coverage-builds) (`-c komira.coverage=true`) add an -O0 binary per test and move no release action of a library, only its conda package's joins; [`coverage_tests.sh`](coverage_tests.sh) runs [these checks](coverage_runs.md#test-41-coverage-builds).

## 42. Pointer lint

[`pointer_lint`](../lint/defs.bzl) is a validation over every `.mojo` file of
a tree that enforces the pointer rules of
[`docs/design/mojo_safety_and_idioms.md`](../../../docs/design/mojo_safety_and_idioms.md):
no wildcard origin outside an FFI module, no `unsafe_from_address=`, no
partial move through a pointer, no `parallelize[`, no second declaration of
libc `read` or `open`, and no public function of a library file taking or
returning a pointer. Its action is the Zig tool
[`pointer_lint.zig`](../lint/pointer_lint.zig), which reads Mojo through
[`mojo_tokens.zig`](../lint/mojo_tokens.zig) and holds
the sites against two ledgers: the FFI modules
([`tests/pointer_lint_ffi.tsv`](../../../tests/pointer_lint_ffi.tsv) for
`//:pointer_lint`) and the holds, per rule and file at an exact count
([`tests/pointer_lint_holds.tsv`](../../../tests/pointer_lint_holds.tsv)),
which only shrink. [`functional/pointer_lint:ok`](functional/pointer_lint/BUCK)
builds a planted tree ([`fixture.bzl`](functional/pointer_lint/fixture.bzl))
whose `held.mojo` holds every rule's sites in each form a statement takes
(one line, several lines, type parameters, the two-statement partial move, a
dunder, a trait method, a return type), held at their exact counts, so a
site the reader missed would fail the build; and whose `near.mojo` names
every banned spelling where it is not a site (docstrings, comments, strings,
longer identifiers, private and nested functions, whole-value moves, a
rebound name); a test file is not a site, in a package's own `tests/` and in
a test-only package's under `src/tests/<kind>/`. Each target of
[`negative/pointer_lint`](negative/pointer_lint/BUCK)
plants one site of a rule in the same tree (a library file of a test-only
package included), or one defect in a ledger (a
malformed, repeated, unknown-rule, zero-count or reasonless row, a row for
no file, a count above the sites, a row for an FFI module's origins, an FFI
row with no `# FFI-BOUNDARY:` comment line or no wildcard origin), or empties
the tree, and must fail naming it. The tool itself is built behind its
unit tests, `zig test` run as build actions:
[`pointer_lint_test.zig`](../lint/pointer_lint_test.zig) (one test per
scenario: each rule's forms, the near misses, the library-file decision, each
ledger defect and the result's text) and the lexer's own tests in
`mojo_tokens.zig`; a failing one fails every build of `//:pointer_lint`.

```sh
./buck2 build //tools/build/lint:pointer_lint_test //tools/build/lint:mojo_tokens_test
./buck2 build //:pointer_lint tests//functional/pointer_lint:ok
./buck2 build tests//negative/pointer_lint:partial_move_two   # must fail: plant.mojo:4: partial_move
```

## 43. Coverage runs
Each test's coverage binary also runs under kcov ([cov_run](../coverage/kcov/README.md#cov_run)), giving its report `[coverage][tests][<test>]`; [`coverage_run_tests.sh`](coverage_run_tests.sh) runs [these checks](coverage_runs.md#test-43-coverage-runs).

## 44. Public boundary

[`public_boundary`](../lint/defs.bzl) is a validation over every file of the
repository (`//:public_boundary`: the cell's files, the dotfiles a glob skips,
and this cell's files) for what a public repository may not hold: a date
before the public history (2026-09-01; the window read starts with 2025,
because earlier dates in this tree are data), a home directory naming a
person, a private, shared or link-local address or any address written with
a port, a URL host that is neither a reserved example name nor under a domain
of [`tests/public_boundary_hosts.tsv`](../../../tests/public_boundary_hosts.tsv),
an email address outside the reserved example domains (the user of a URL
right after `://` is none when its host is under a domain of the hosts ledger,
such as `abfss://<container>@<account>.dfs.core.windows.net`; before any other
host it is read), and a commit id in prose, in a file's contents or (dates,
home directories, deny-list words) its path. Binary data is not read, but its
path is; nothing committed is upstream bytes, so `third_party/` is read whole.
The Python package under `python/` is read like any package: its `.py` and
`.pyi` files (docstrings are prose), `pyproject.toml`, and a wheel's or
sdist's `METADATA` and `PKG-INFO` (every line is prose); a built `.whl`,
`.egg`, `.pyc` or `.pyd` is binary data. A dotfile there (a glob skips it, as
in any package) is read only when the root package's `srcs` lists it.
It is checked by a Zig tool,
[`lint/public_boundary`](../lint/public_boundary/BUCK), run with no shell:
[`check.zig`](../lint/public_boundary/src/check.zig) says what is read and the
ledger formats, and [`rules.zig`](../lint/public_boundary/src/rules.zig) what
each rule matches and what it cannot see (vocabulary is no shape). The
findings a file must keep are held per rule and file at an exact count in
[`tests/public_boundary_holds.tsv`](../../../tests/public_boundary_holds.tsv),
which only shrinks, and every row of the hosts list must be used. A
repository that keeps words of its own out of this one passes them as a list
kept outside it (`-c komira_lint.public_boundary_deny=<target or path>`,
`.public_boundary_deny` being gitignored for it): a finding no row can hold.

The tool is built only behind its two `zig test` targets, so the
pull-request check (which builds `//:public_boundary`) runs them:
[`rules_test.zig`](../lint/public_boundary/src/rules_test.zig) has one row per
spelling of each rule (a date in each of its forms, the three home directory
forms, each private range and each way of writing an address, hosts and
email addresses of each kind, commit ids in each kind of prose) and one per
near miss (dates outside the window, placeholders, loopback and
documentation addresses, reserved hosts, templates, digests, UUIDs, hex in
code, a `//` in a C string), and
[`check_test.zig`](../lint/public_boundary/src/check_test.zig) runs the lint
over a planted tree that must pass and one case per defect, each of which
must be reported by its line: a finding of each rule with its file and line,
a date in a `third_party/` BUCK file and C header, a date, home directory or
deny-list word in a path, the path of binary data, one finding over a hold, a
deny-list word, a file larger than the lint reads, each ledger defect
(malformed, repeated, unknown-rule, zero-count or reasonless rows, a row for
a missing file or for binary data, a count above the findings, a row for no finding, a
row holding a deny-list word, a hosts row that is reserved or unused), a
window with month 13 or not ending on the first day of a month, and a tree
with nothing to read. A file that cannot be read is no finding: two cases
hold that the check then returns the read's error naming the file, and no
report, alone and among readable files with findings.

[`functional/public_boundary:ok`](functional/public_boundary/BUCK) runs the
rule end to end on a planted tree
([`fixture.bzl`](functional/public_boundary/fixture.bzl)) whose `held.mojo`
and `shim.c` hold every rule in each spelling, held at exact counts, so a
spelling the tool missed would fail the build; whose near misses must find
nothing; whose binary file holds findings that must not be read; and whose
file given through `paths` holds a held date, so its row names no file
unless the rule stages it. The planted tree's window is 2030 up to
2031-09-01, so none of its files holds a date the root target refuses. The
root BUCK pins its own window (2025 up to 2026-09-01) at load, so narrowing it
fails every build. [`negative/public_boundary`](negative/public_boundary/BUCK)
holds the rule's two analysis refusals (no tree, or both a tree and files).

```sh
./buck2 build //:public_boundary tests//functional/public_boundary:ok
```

## 45. The layout of src/

`src_layout`: `src/` holds what komira ships; test-only packages are under `src/tests/<kind>/`; the module map in `docs/architecture.md` has one row per package and none for a directory that is not one. The test is in [the repository lint tests](lint_tests.md#45-the-layout-of-src).

## 46. Coverage gate
With coverage, a library's conda package (what ships), not the library, waits for its runs and [its gate](../coverage/README.md#the-build-gate); [`coverage_gate_tests.sh`](coverage_gate_tests.sh) runs [these checks](coverage_runs.md#test-46-the-coverage-gate). The coverage fixtures that must build (41, 43, 46, 47) build in the pull-request check: `tests//functional/coverage:greens` names the sub-targets of tests//functional, and `//:tests_greens` the greens of [`negative/coverage`](negative/coverage/BUCK) and [`src/tests/coverage`](src/tests/coverage/BUCK).
## 47. Branch coverage runs
[`coverage_branch_tests.sh`](coverage_branch_tests.sh) runs [these checks](coverage_runs.md#test-47-branch-coverage-runs).
## 51. [Python oracles](../python/README.md#test-51-python-oracles)
## 52. [API JSON: mojo_doc_json](../mojo/doc.md)
## 53. [Surface capability matrix](lint_tests.md#53-the-surface-capability-matrix)
## 54. [Hermetic Node.js: planted defects](../node/README.md#planted-defects) (self-test scenarios)
## 55. [The ABI golden and the C header](../mojo/README.md#the-abi-golden-and-the-c-header): (self-test scenario [`planted_red_builds_abi_golden`](../selftest/planted_red_builds_abi_golden.zig))
## 56. [Where a program runs: runs_on and host](../mojo/README.md#where-a-program-runs-runs_on-and-host): [`functional/runs_on`](functional/runs_on/BUCK) builds in the pull request check (the table, the defines, the programs that print their setting, and the cases of [`negative/runs_on`](negative/runs_on/BUCK)); the refusals are self-test scenarios ([`analysis_refusals_mojo`](../selftest/analysis_refusals_mojo.zig), [`config_refusals`](../selftest/config_refusals.zig))

## 49. Assert level, defines and memory cap

[The assert level, defines and memory cap](../mojo/README.md#assert-level-defines-and-memory-cap) of a test or program: [`assert_level_tests.sh`](assert_level_tests.sh) runs [these checks](assert_level.md).

## Diagnostics

[`re_probe`](re_probe/BUCK) is not a check: `buck2 build tests//re_probe:probe`
records what a remote worker provides, the evidence behind the
[host floor](../toolchains/README.md#host-floor).
