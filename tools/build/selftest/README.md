# Build self-test scenarios

The checks of the build system that must drive buck2 from outside: where
targets execute, analysis-time and load-time refusals, builds that must go
red, unconfigured queries.
Each scenario is one `buck2 test` target, a Zig program built with the helper
library [`lib/`](lib/lib.zig). The design, and the inventory of the checks of
`tools/build/tests/run_tests.sh` these replace, is
[docs/design/build_selftests.md](../../../docs/design/build_selftests.md).

```sh
./buck2 test //tools/build/selftest:analysis_refusals_mojo   # one scenario
./buck2 test //tools/build/selftest/...                      # all of them
./buck2 bxl //tools/build/selftest/graph/checks.bxl:check -- --check //tools/build/selftest/graph:selftest_closure
```

## How a scenario runs

`selftest_scenario` ([defs.bzl](defs.bzl)) runs the scenario's binary on the
client, from the project root, given the pinned buck2 release
(`:buck2`, the `tools/buck2` asset unpacked by [`unzst.zig`](unzst.zig)).
Every inner command runs under `--isolation-dir selftest_<scenario>` (a
daemon of its own, stopped when the scenario ends) or in a scratch tree, and
with `-c komira_selftest.inner=true`. Before anything else the guard
([lib/guard.zig](lib/guard.zig)) refuses `--nested`, a client that is not
Linux x86_64, a buck2 that is not the release `tools/buck2` pins, and an
inner daemon with an execution platform that is not remote: every inner
build runs on the farm. A scenario passes only when it asserted something and
nothing failed. Its logs, one file per inner command, and its scratch trees
are under `buck-out/selftest_tmp/<scenario>`.

The pull request check builds every scenario, as a root of the aggregate
`//ci:pr`. It runs only the scenarios declared with `in_check = True`, whose
rule kind (`_scenario_test`) holds `test`, so the aggregate files their roots
under `ci/test_roots/` (`is_test` in
[tools/build/ci/ci_graph.bzl](../ci/ci_graph.bzl)).

The recursion guard: under `-c komira_selftest.inner=true` every scenario is
incompatible (`:inner` selects `:never` into its `target_compatible_with`),
so an inner `//...` skips the scenarios; and a scenario that lost that is
given `--nested`, which the guard refuses.

## Time limits

A scenario's time limit is its budget, counted in its own time: the time its
inner commands wait in the farm's queue is not counted
([lib/budget.zig](lib/budget.zig)). The budget is `[komira] test_timeout_s` of
the root `.buckconfig` less the 60 s a `mojo_test` keeps under it
(`TEST_LIMIT_MARGIN_S`, [test_limit.bzl](../mojo/test_limit.bzl)), given to
the binary as `--budget-s`.

The runner ([lib/runner.zig](lib/runner.zig)) gives each inner `build`,
`test` and `bxl` an event log of its own (`--event-log`, the command's log
file with `.events.json-lines` in place of `.log`) and reads it while the
command runs, once a second and when it ends. From the spans of the
command's actions and tests' runs and their farm stages it counts:

- an action's or a test's own time: from its start to its end, less the
  time it was in one of buck2's queue stages (`Queue`, `QueueOverQuota`, ...);
- a command's own time: from its start to its end, less the time in which
  actions or tests were in flight and every one of them was queued. A
  command that sends nothing to the farm (`audit`, `log`, ...) has no event
  log, and all of its time is its own;
- the scenario's own time: the sum of its commands'.

When an action or a test's run goes past the budget, or the scenario does,
the runner stops the command and the scenario fails on a line that starts
`over its budget: command <n>` and gives the command's words and log file,
the action or test that ran past the budget, or else the one in flight the
command was waiting for (or that none was). A scenario whose builds wait in a full farm's queue for an
hour and then run in a minute passes.

buck2's test runner gives every test of a command one timeout, its
`--timeout` (600 s unless the command line sets another), counted in wall
time, and a test target cannot set its own. So the pull request check runs
the scenarios in a `buck2 test` of their own: every scenario carries the test
label `selftest_scenario`, the check's `test` step passes `--exclude
selftest_scenario`, and the step after it passes `--include
selftest_scenario -- --timeout 5700`, over the step's 90 minutes, so the
runner's timeout never stops a scenario whose builds are still queued. Run by
hand with the default timeout, a scenario still stops itself 60 s before it
when the farm is idle; on a busy farm pass `-- --timeout <s>` too.

## Scenarios

| scenario | what it checks | a planted defect it catches |
|---|---|---|
| [`exec_platforms`](exec_platforms.zig) | Mojo, toolchain, third_party_srcs and C/C++ targets resolve to `linux-x86_64`; the host platform's own `[komira_re]` key decides remote execution; under the inner key `hello` keeps the pinned configuration hash; under a darwin-arm64 target platform third_party_srcs' `:gen` is configured for `linux-x86_64` | a second platform registered first; any key selecting remote; the generator taken as a plain dependency |
| [`uquery_select_branches`](uquery_select_branches.zig) | `uquery deps(cshim:cadd_user)` reaches `toolchains//:cxx_no_default_deps` | the alias deleted |
| [`analysis_refusals_platform_table`](analysis_refusals_platform_table.zig) | the table's load-time cases hold; the platforms declared; `host`; the reserved row's key refused | a pending pin accepted in a registered row |
| [`analysis_refusals_mojo`](analysis_refusals_mojo.zig) | the gate bypass, empty `exports`, test_data, env, test_deps, assert level, defines and memory cap refusals, a dep of the wrong kind, an optimization level `mojo build` does not accept, a package named in `closure_excludes` reached through `deps` (the four the host profile refuses, and the three more `lowering` refuses); the build setting's refused inputs (`runs_on`, `host` and the `-c` values they stand beside, `tests//negative/runs_on`) on a binary, a test and a shared library | each `fail()` deleted, `[ungated]` returning MojoInfo, `closure_excludes` compared by prefix, a `-c` value not checked when it replaces an attribute |
| [`analysis_refusals_aws_client`](analysis_refusals_aws_client.zig) | mojo_aws_client's 11 analysis refusals | the duplicate-operation check deleted |
| [`analysis_refusals_gcp_client`](analysis_refusals_gcp_client.zig) | mojo_gcp_client's 10 analysis refusals | the roots-or-methods check deleted |
| [`analysis_refusals_proto`](analysis_refusals_proto.zig) | mojo_proto_library's refusals: a `bundle_only` entry outside the closure; two files of one basename without `module_names`; a `module_names` entry for a file not generated, a module with a `.`, and the module `_parts`, in mojo_gcp_client's wording; a source outside `strip_import_prefix`, and one under a directory whose name only starts with it (`tests//negative/proto/module_names`, `tests//negative/proto/strip_import_prefix`). In the pull request check | the membership check deleted; the shared module-name check not called, or its wording changed; the prefix compared as a string |
| [`red_builds_proto`](red_builds_proto.zig) | a `.proto` with a service, generated without `messages_only` and with only the message runtime in `deps`, fails to compile on `grpc` (`tests//negative/proto/messages_only`), the control of `tests//functional/proto/messages_only` | the option not reaching the plugin; the control building for another reason |
| [`red_builds_s2n_probes_musl`](red_builds_s2n_probes_musl.zig) | each s2n-tls feature probe that third_party/s2n-tls/features_musl.bzl leaves out (`S2N_EXECINFO_AVAILABLE`, `S2N_MINHERIT_SUPPORTED`) fails to compile for a static program's closure (`tests//negative/s2n_probes:musl_<name>`), in an action on the farm | the static configuration not reaching the C toolchain (the execinfo probe then compiles against glibc's headers) |
| [`analysis_refusals_readme`](analysis_refusals_readme.zig) | no `[readme]` on a base library; the `readme` keyword's load refusals | the bool check removed |
| [`analysis_refusals_lint`](analysis_refusals_lint.zig) | the five files-xor refusals of the lints; a retired_names `unchecked` entry naming no file; in a scratch tree, a matrix row naming a missing target or an incompatible test | one xor `fail()` deleted; the `unchecked` membership `fail()` deleted; the matrix's deps made soft |
| [`analysis_refusals_python_oracle`](analysis_refusals_python_oracle.zig) | inputs built outside third_party/ | the owner check dropped |
| [`analysis_refusals_python_proto`](analysis_refusals_python_proto.zig) | python_proto's empty `srcs`, a file not named `.proto`, two files with one name, a bad `import_prefix` | each check dropped |
| [`analysis_refusals_mopm_artifacts`](analysis_refusals_mopm_artifacts.zig) | `//release:mopm_artifacts`'s `natives` held to each package's `[native.<id>]`: an id the manifest does not declare, and a declared native with no entry | either direction of the check deleted |
| [`analysis_refusals_adopt_deps`](analysis_refusals_adopt_deps.zig) | `mojo_adopted_library`'s `deps` held to the closure of its `lib`: a dependency of the manifest the BUCK file lacks, and one the BUCK file adds that the manifest does not reach; the right list analyses; an adopted library with `c_deps` and no `native_static` leaves a dependent's closure linking C that no library ships (refused), and with `native_static = True` the closure ships it (analyses) | either direction of the check deleted; `native_static` not reaching the closure facts |
| [`planted_red_builds_adopt_system_libs`](planted_red_builds_adopt_system_libs.zig) | the negatives of the pinned system libraries of an adopted package (`tests//negative/adopt_system_libs`): an old-rule dependent of a `:lib` that forgot its pins fails its welded test and its `mojo_test` with the loader's refusal, a library that names the adopted label in `test_deps` only builds, and its dependent (with the plain codec) then fails its own welded test (the `test_deps` directories do not leak) (the pinned twins, its kcov and branch runs and a shared library's driver are ordinary targets of that package) | `--lib-dir` not given to a run, or not put on the library path; the label not handing the directories on |
| [`analysis_refusals_node`](analysis_refusals_node.zig) | the Node.js rules' 8 analysis refusals | the staged-twice check deleted |
| [`planted_red_builds_node`](planted_red_builds_node.zig) | the Node.js rules' 36 planted defects that fail in an action: node_test's verdict, esbuild, npm_package's and node_dist's pins, c_shared_lib's `-Werror` | expect_error matched case-insensitively; `-Werror` dropped |
| [`planted_red_builds_npm_modules`](planted_red_builds_npm_modules.zig) | the node_modules rules' 14 planted defects: a lockfile package not pinned, a pinned lock or tarball that disagrees with the integrity, a changed package.json, a missing program, a command not given, a failing cdk synth, a type error, a failing and an empty jest run | the tarball sha512 check dropped; `--ci` and the no-test failure dropped |
| [`analysis_refusals_zig_rules`](analysis_refusals_zig_rules.zig) | the Zig rules' module-closure name clash, unknown `optimize` and bad `target`, and zig_test's bad or runner-owned `exec_tools` names and file-and-directory `data`, each with its message | the name-clash `fail()` deleted |
| [`planted_red_builds_zig_rules`](planted_red_builds_zig_rules.zig) | a module importing a module it does not declare, an importer reaching a dep's dep, and the red twins of `optimize`, `strip` and `target` | the root module given the whole closure; `optimize` or `strip` ignored |
| [`planted_red_builds_mojo_hang`](planted_red_builds_mojo_hang.zig) | a welded test that blocks forever, on a target with `test_hang_limit_s = 5`, fails in its action with the banner and the `hang limit:` line (`tests//negative/mojo_hang`); the gated test command carries `--hang-limit-s 1800` by default and `5` where set, and both twins build (`tests//functional/mojo_hang`) | the limit not handed to the gate; the default changed; the override ignored; the verdict not saying the test hung |
| [`planted_red_builds_abi_golden`](planted_red_builds_abi_golden.zig) | the six planted defects of `komira_abi_golden` (a changed return type, a changed argument type, a removed and an added symbol, a type outside the map, a `since` above the version), each failing with its finding (`tests//negative/abi_golden`); the example header, its C driver, its shared library and `tests//functional/abi_golden:ok` build | a finding dropped or reworded; the argument-type comparison dropped; a header whose types differ from the driver's definitions |
| [`red_builds_mojo_compile_refusals`](red_builds_mojo_compile_refusals.zig) | `mojo_compile_refusals` fails a fixture that compiles, and a fixture refused with another message than its own, each in its action with the tool's line naming the target and the fixture (`tests//negative/mojo_compile_refusals`); its analysis refusals: no fixture, an empty message, a fixture that is not `.mojo`, a fixture also in `srcs` | a fixture the compiler accepts passed; a refusal judged by its exit status alone; an analysis `fail()` deleted |
| [`red_builds_separate_compile`](red_builds_separate_compile.zig) | `separate_compile_probe` fails a program in `links` that does not link, and a program in `link_refusals` that links, each in its action (`tests//negative/separate_compile`); its analysis refusals: a dep that is not a Mojo library, an empty message | a probe that never links its second programs; a link the pinned Mojo accepts passed as refused; an analysis `fail()` deleted |
| [`red_builds_mopm_build_parity`](red_builds_mopm_build_parity.zig) | `mopm_build_parity` fails a program mopm builds for another place than its mojo_binary, in the run check, with both outputs; and a package with no `[build]`, whose compile the program's `comptime assert` refuses, with the tool's line naming the target and mopm's status (`tests//negative/mopm_build_parity`) | the program mopm built not compared with the mojo_binary's output; the setting put on the compile by another way than mopm; a failed mopm build passed |
| [`red_builds_password_iterations`](red_builds_password_iterations.zig) | the iteration count `PasswordHash.create` and `dummy` write is held at compile time to the stored range: a program asking for one count below `MIN_STORED_ITERATIONS` and one asking for one above `MAX_STORED_ITERATIONS` (`tests//negative/password_iterations`) each fail to compile with the assertion's message; both ends of the range build (src/password's welded test) | either assertion dropped or turned around |
| [`analysis_refusals_rust`](analysis_refusals_rust.zig) | rust_library's test_srcs refusals; the refusals of the Cargo attributes (`env`, `patch`, `proc_macro_extern`) | the `.rs` check deleted; the reserved-name check deleted |
| [`analysis_refusals_static`](analysis_refusals_static.zig) | `mojo_binary(static = True)` (tools/build/mojo/static.bzl, `tests//negative/static`): a closure that declares `dlopen`, a macOS target and `static` given by a `select`, each refused at analysis with its message; a program that uses the standard library's tasks fails at the entry-point check before the link, naming `KGEN_CompilerRT_AsyncRT_Execute` and the file of Modular's source that defines it | the closure's `opens` not read; a closure not configured for musl when `static` comes from a `select`, so its C archives built for glibc are linked into a musl program; the entry-point check passing an import the static runtime lacks, or the link not waiting for it |
| [`analysis_refusals_coverage`](analysis_refusals_coverage.zig) | the coverage rules' analysis refusals | the import-name, no-args and LLVM_PROFILE_FILE checks deleted |
| [`config_refusals`](config_refusals.zig) | `komira.coverage`, `komira.mutation`, `komira.test_timeout_s` values refused at load; `mopm.runs_on` and `mopm.host` values refused at analysis, and under `-c mopm.runs_on=machine -c mopm.host=owned` the commands of a program, a test and a shared library carry both defines while no command of a library (its precompile, its welded test) names either | any value but true read as false; the margin's `<=` made `<`; the macros not reading the `mopm` keys; the setting reaching a library's precompile or welded test |
| [`consumer_cell`](consumer_cell.zig) | a repository that fetches komira as a git external cell (tools/build/consumer.buckconfig, from a committed snapshot of the checkout) has no tests cell, and `komira//src/json:json`, a library with a README, loads there with the README examples tool in its closure and analyses; the same consumer refuses a snapshot whose README tool package names a tests-cell target, with `unknown cell alias`; with a `toolchains//:rust` of its own (another rule, another provider) beside `komira_toolchains()`, that name stays its own, `toolchains//:komira_rust` is komira's, and `toolchains//:mojo_proto`, protoc-gen-mojo and a mojo_proto_library with its `_gen` analyse | a target a library build reaches taking data from the tests cell (the README tool's welded unit test); a visibility list of a package that build loads naming the tests cell; komira's Rust rules or `komira_toolchains()` naming `toolchains//:rust` |
| [`rerun`](rerun.zig) | `-c komira.rerun` naming one target re-runs only its test actions, on the farm; naming one target of each of the 21 rules that run tests re-runs an action of each; the `buck2 test` commands of a mojo_test and a rust_test carry it; its value and label refusals | `rerun_env` ignoring the label (every target salted); a rule not calling it |
| [`bench_salt`](bench_salt.zig) | `-c komira.bench_salt` empty or unset leaves every action digest as it is; a value gives every action of one target of each rule family (mojo_library, mojo_binary, mojo_shared_lib, rust_library, rust_binary, native_shared_library, komira_pack_tar, a conda package) a new digest, executed on the farm, while the Zig and toolchain tool actions keep theirs; the same value again is all cache hits; the environment `salted` gives (`tests//functional/bench_salt:env`) is the one given for an unset, empty or blank value and has `KOMIRA_BENCH_SALT` for a value; a value with a space or a slash is refused | a rule not passing its env through `salted`; the variable set for an empty value (the fixture's dump sees it, and the digests of unset and empty would agree); the salt reaching a tool action |
| [`graph_check_refusals`](graph_check_refusals.zig) | python_closure over planted graphs (`tests//negative/python_closure`): a Python rule reached only through an exec dependency, and a stale ceiling entry, refused; the same graph with its findings in the ceiling passes | the closure narrowed to target dependencies; the ceiling read as a cap |
| [`graph_check_refusals_libkomira`](graph_check_refusals_libkomira.zig) | libkomira_engine_free, libkomira_no_cycle and libkomira_forbidden_dep over a fixture graph (`tests//negative/libkomira_loads`): a loader that links the engine is refused by target, test and path, whether the directory reaches it through its own `lib_dirs`, `deps` or `test_deps` and the engine through `deps`, `test_deps` or a test's data; an allowlist row takes its finding, and one with no finding is refused; a check with no loader is refused; a library the stand-in is built from that loads it in the macOS branch of a `select` is refused; a library whose `deps`, or those of a package below it, hold the forbidden package is refused with the way to it, one whose only way is a `test_deps` edge passes, and a check that forbids nothing is refused. In the pull request check | the directories of `test_deps` not read; the walk entering the library, or a dependency's tests; the cycle read in one configuration; the closure walk following `test_deps`, or stopping at the first level |
| [`lib_dirs_runs`](lib_dirs_runs.zig) | a welded test that loads a shared library through `lib_dirs` (`tests//functional/lib_dirs`): a library with other bytes gives its run a new key (listed in the build's event log, executed or from the farm's cache), with no compile, and fails it on the value; a library whose gate fails, or that does not compile, fails the build and the test does not run. In the pull request check | the directory not an input of the run; the ungated library handed to the run; the library an input of a compile |
| [`libkomira_release_tests`](libkomira_release_tests.zig) | the two commands a release of libkomira runs over the tests that load it, over a stand-in library (`tests//negative/libkomira_tests`): the list is exactly the targets given the library's directory; a failing welded test, a failing mojo_test and a failing test of a newly added package each fail the release's commands while the library itself builds; a scope with no such target is refused. In the pull request check | the list written by hand; `test` replaced by `build` |
| [`sql_oracle`](sql_oracle.zig) | `tests//functional/sql_oracle:check` builds; `buck2 aquery` of `write` shows the fixed invocation in order (`SET threads = 1; SET TimeZone = 'UTC'`, the version and environment checks from SELECT to END, the version exactly as `buck2 uquery` reads it (digits and dots), the lib path exactly the output of `komira//third_party/duckdb:native_libs`, `.safe_mode` before the first src); each of sql_oracle's and duckdb_dist's analysis refusals with its message, bad list entries past the first (both input path loops); the planted defects of `tests//negative/sql_oracle` each fail in their `sql_oracle` action with DuckDB's or the rule's message (undeclared output, a missing first, middle or last output, SQL error, a file outside `inputs`, an absolute path, a glob pattern, a changed setting, each refused dot command), 2 planted cases of komira_test_oracle's oracle discipline, and 2 of komira_sql_conformance's case runner (a wrong committed answer, no row order line), each failing with its message, each a fresh farm execution | `.safe_mode` dropped; the output existence check dropped or narrowed to the first or last output; `SET TimeZone` dropped; the version or environment check unable to fire (a condition added in the text between pinned pieces included, or in the dist's `version` attribute); duckdb_dist's version pattern admitting a quote, `v` or `V` (widened to `a-z` or `A-Z`, or any range holding `v` or `V`; a letter range without them, such as `a-f`, admits no quote and is not pinned), a space, a semicolon, `/` or `:`, a newline (the `(?m)` flag), or empty, or narrowed to refuse 0 or 9 (`dist_version_digit_bounds` must build); the lib path wired to another directory; `TZ`, `LC_ALL` or `LD_LIBRARY_PATH` dropped from the environment; any analysis `fail()` of the rule deleted, or an arm of its condition no other arm covers; the oracle case runner no longer calling the discipline; the corpus case runner no longer comparing its answer with the committed one, or running a case that names no row order |

A refusal row passes only when `buck2 audit providers <target>` (analysis,
nothing built) fails and its output holds the row's message exactly, as the
rule's `fail()` writes it; a message buck2 interrupts with a configuration
hash is given as its pieces, each required. A planted-red row
([lib/reds.zig](lib/reds.zig)) passes only when `buck2 build <target>` fails,
its output holds the row's text, and `buck2 log what-ran` lists the actions
the build ran, all on the farm: a red that comes from analysis, not from an
action, belongs in a refusal table.

## Graph checks

[`graph/`](graph/BUCK): each `graph_check` names a check and the targets it
queries, as strings. [`graph/checks.bxl`](graph/checks.bxl) collects the
check's facts and runs its checker, [`graph/graph_checks.zig`](graph/graph_checks.zig),
over them as a build action; `.github/workflows/pr.yml` runs it for every
graph_check. `selftest_closure` fails when the closure of this
package holds a library under `src/` (a scenario names what it builds as a
string), so a change to a library does not reach `build_selftests`.
`python_closure` (declared in the root package, `//:python_closure`) fails on
Python outside the Python surface: a target whose closure, every kind of
dependency, holds a Python rule, a target under `third_party/python/` or
`tools/build/python/` or a `.py` source; a `.py` file; a release textproto or a
workflow that runs Python. Its allowlist, `tests/python_closure_allowlist.bzl`,
only shrinks ([`graph/python_closure.zig`](graph/python_closure.zig)).
`readme_coverage` (declared in the release package, `//release:readme_coverage`)
fails when `release/README_COVERAGE.md` is not the text the build graph and the
READMEs make: every `src/<name>/README.md`, whether its package has a
`mopm.toml` and a README e2e target, which README gate runs its examples and
whether it holds one ([`graph/readme_coverage.zig`](graph/readme_coverage.zig)).
`libkomira_engine_free` fails when a target of `//src/...` whose runs are given
a directory of libkomira links the engine, unless
[`graph/libkomira_engine_allowed.tsv`](graph/libkomira_engine_allowed.tsv) names
the test; `libkomira_no_cycle` fails when a target libkomira is built from
depends on it, in any branch of a `select`;
`libkomira_forbidden_dep` (declared as `libkomira_no_sql`) fails when the build
closure of libkomira, `//src/so:so` or `//src/sdk_exec:sdk_exec` (`deps` and
inputs, never `test_deps`) holds `//src/sql` or `//src/sql_parquet_catalog`,
and prints the way to it
([`graph/libkomira_loads.zig`](graph/libkomira_loads.zig)).

## In the pull-request check

The package is the declared check `build_selftests`
(`release/artifacts.textproto`): a change to `tools/build/**` widens the check
to every unit, this one included, but for its Markdown and the data lists of
`MAPPED` in `tools/build/ci/rules.bzl`, which the selector maps through the
graph. On a 28-core client the 14 scenarios of that
measurement ran in 3.5 s of wall time, all 14 at once, each with its own inner daemon (3.0 GiB
of resident memory together at the peak). How many run at once on a runner is
its local test concurrency. `planted_red_builds_node` took
2 min 53 s on its first run and 1 min 46 s on a later one: a failed action is
never cached, so every run executes each row's failing action on the farm
again.

Those 14 query the graph; `rerun`, added since, builds: 21 targets three
times, re-running 24 test actions on the farm. Its inner daemon's own
`--isolation-dir` changes the output paths in every command line, so its
first run after a change to those targets' closure executes their actions
anew; a run with nothing changed is cache hits and the 26 test actions
(5 min 36 s in the run that added the tests cell's case rules).
