# node_tools

The program the `node_modules` rules ([`tools/build/node/modules.bzl`](../node/modules.bzl)) run. A Zig tool, as every
build tool under [`tools/build`](../README.md) is, built behind its unit tests; the rules run it directly, with no shell.

```
node_tools assemble <spec.json> <out>   node_modules from a package-lock.json and the pinned tarballs
node_tools run <spec.json> <out>        a program of node_modules run by the pinned node over a copy of a source tree
```

The spec is written by the rule (paths relative to the action's working directory). The contract and the planted
defects are in [the node README](../node/README.md#node_modules-from-a-package-lockjson).

| file | what it holds | its tests |
|---|---|---|
| [`main.zig`](main.zig) | arguments and spec parsing | the farm targets of `komira_test_npm_modules` |
| [`layout.zig`](layout.zig) | the lockfile walk: tarball, integrity, package.json, platform, bundled packages, `.bin`, the report | [`layout_test.zig`](layout_test.zig): nested, aliased, scoped, bundled, platform-specific, install-script and bin cases; every refusal with its message |
| [`unpack.zig`](unpack.zig) | npm's unpacking: first component dropped, links not extracted, modes, no escape | [`unpack_test.zig`](unpack_test.zig) |
| [`sri.zig`](sri.zig) | `sha512-<base64>` | [`sri_test.zig`](sri_test.zig): the empty-file vector |
| [`platform.zig`](platform.zig) | npm's os/cpu/libc test | [`platform_test.zig`](platform_test.zig) |
| [`runner.zig`](runner.zig) | the copy, the link, the environment, the child process | [`runner_test.zig`](runner_test.zig): the environment, the scratch directory, the copy's modes; node itself is run by the targets of `komira_test_npm_modules` |

Test support: [`tartest.zig`](tartest.zig) builds tar and gzip archives in memory.

## node_act

`node_act` is the second program of this directory: the actions of the `node_dist`, `npm_package`, `node_test`, `node_binding_test`, `npm_install_test` and `esbuild_bundle` rules
([`tools/build/node/defs.bzl`](../node/defs.bzl)), which but `npm_install_test`'s were busybox scripts. A Zig tool, built behind its unit tests; no shell.
`:node_act_darwin` is the same sources built for macOS arm64 by the same zig on the linux execution
platform; the macOS Node.js dists and the npm packages' macOS install test (their `act`) run it on a macOS
worker, since they run the macOS `node`.

```
node_act dist --archive <tgz> --out <dir> --top <dir> --version <v> --libs <dir>
node_act dist --archive <tgz> --out <dir> --top <dir> --version <v> --foreign macho-arm64
node_act npm-package --tarball <tgz> --out <dir> --name <n> --version <v> --integrity <sha512-b64> --exe <path|-> --node <dir> --libs <dir> --js <program>
node_act node-test --node <dir> --libs <dir> --out <file> --dir <dir> --script <path> --expect <pass|fail> --error <text> -- <args>...
node_act binding-test --node <dir> --libs <dir> --out <file> --dir <dir> [--cover <path>]... -- <test file>...
node_act install-test --node <dir> --libs <dir> --npm <dir> --out <file> --dir <dir> --install <tgz> [--tarball <tgz>]... -- <test file>...
node_act registry-install --node <dir> --libs <dir> --npm <dir> --tsc <dir> --out <file> --tree <dir> --display <name> --package <name> --tarball <tgz>... [--absent <name>]... [--expect-failure <line>]
node_act run-task-example --node <dir> --libs <dir> --npm <dir> --tsc <dir> [--out <file>] --tree <dir> --display <name> --install <tgz> [--tarball <tgz>]... (--task <rank>-<slug> | --probe <rank>-<slug>/<name>) [--expect-failure <line>]
node_act esbuild-bundle --esbuild <exe> --dir <dir> --entry <path> --out <file> --format <cjs|esm>
```

`dist --foreign macho-arm64` is for an archive built for macOS arm64, which this platform cannot run: it takes no
`--libs` and does not run `bin/node`. It refuses an archive whose `bin/node` does not start with the Mach-O 64-bit
arm64 header (an ELF file, another cputype, a shorter file are named) or whose `include/node/node_version.h` does not
state `<v>` (`NODE_MAJOR_VERSION`, `NODE_MINOR_VERSION` and `NODE_PATCH_VERSION`, each defined as a number).

| file | what it holds | its tests |
|---|---|---|
| [`node_act.zig`](node_act.zig) | the subcommands, their messages and exit statuses (those of the scripts), the environments node is run in, the install step of a test project | [`node_act_test.zig`](node_act_test.zig) and `tests//functional/node_act:driver` (a stand-in for node, for an npm package's executable and for esbuild) |
| [`npm_registry.zig`](npm_registry.zig) | the loopback npm registry of `registry-install`: each tarball's package read from its top `package.json`, its package document (`dist-tags.latest`, the version with `_id` and `dist`: the tarball's URL, sha512 `integrity` and sha1 `shasum`), the tarball, a name of `--absent` answered 404, and every other request answered 404 and remembered | [`registry_install_test.zig`](registry_install_test.zig): the digests, the package read from a tarball and each refusal of one, the routes, the document's exact text, and the server over 127.0.0.1 with port 0 (what it serves, what it answers 404 and what it remembers) |
| [`registry_install.zig`](registry_install.zig) | `registry-install`: the install by name from that registry, each verdict line of the install, and the run of every task example | [`registry_install_test.zig`](registry_install_test.zig): npm's arguments, every install verdict with its exact text, the task folders, the pass text; npm and node run in `//node/docs/tasks:install_from_registry` and its `refuses_registry_*` targets |
| [`task_example.zig`](task_example.zig) | `run-task-example`: the type check, the run, and each verdict line | [`task_example_test.zig`](task_example_test.zig): every verdict with its exact text, the stack frame of a throw, the arguments of tsc and node; the usage refusals are in the driver; npm and node run in the targets of `//node/docs/tasks` and `//node/docs:sql_tasks` |
| [`act_util/extract.zig`](../act_util/extract.zig) | `tar -xzf` of the entries below one top directory, kept by a predicate: the archive's modes (executable or 0644), links kept (shared with the python rule) | [`extract_test.zig`](../act_util/extract_test.zig): another top, `..`, links, modes |

`binding-test` with `--cover` (`node_binding_test`'s `covered_srcs`) also has node write an lcov
report of exactly those files, and fails, printing each file's lines and branches hit of found, unless
every one has a record (`<path> is to be covered, and no test loaded it`) and their lines and their
branches together are each at least 99% covered (`the line coverage of the covered sources is <p>% (<h>
of <f> lines), under 99%`, and the same for branches).

`install-test` reads each tarball's package name from its top `package.json` (any top directory, as npm
drops it), writes the project's `package.json` (the `--install` package a `file:` dependency, every other
an override), runs npm, refuses a package its `package-lock.json` marks `hasInstallScript` (`install_test:
npm reports an install script in <path>, and npm install is the only step: a package runs nothing at
install`), and then runs the tests as `binding-test` does, from the project. Its unit tests hold each of
those parts; npm itself runs in `//node:install_test` and the `install_*` cases of `tests//negative/node`.

`run-task-example` runs one task example of the TypeScript tree (`node/docs/tasks`, [the design](../../../docs/design/task_examples_languages.md#4-what-runs-each-example)), or one probe, as a user gets the package. It does the install step of `install-test`
(`installProject`, one function for both: the project, the tarballs, `npm install --offline --ignore-scripts --engine-strict`, and the same
install-script refusal), copies `example.ts` (or `probe_<name>.ts`) into the project, type-checks it with the `tsc` of `--tsc` (strict,
against the installed package), and runs it with the pinned node from a new empty folder through a small ES module that imports the file
inside a `try` and writes what it threw to a JSON file. The environment is the one of `install-test`: nothing is inherited. The verdict is
one line, the last line of stderr (tsc's output, the run's stderr and both texts of a differing output come before it), or none; `D` is
`<--display>/<task>`:

| refusal | line |
|---|---|
| type error | `D/<file>:<line>:<col>: <tsc message>` |
| the example threw | `D/example.ts:<line>: threw <name>: <message>` (the line of the first stack frame in the file; `D/example.ts: threw ...` when none is) |
| non-zero exit, or no result | `D/<file>: exited <code>` |
| output differs | `D/expected_output.txt:<n>: expected "<want>", printed "<got>"` (`missing` for a line past the end), by the compare of [`readme_examples/output.zig`](../readme_examples/output.zig) |
| probe ran to the end | `D/probe_<name>.ts: ran to the end, but probe_<name>.error.txt says it fails with "<want>": if komira does this now, update the page, its catalogue status and the probe` |
| probe threw another error | `D/probe_<name>.error.txt:1: expected "<want>", threw "<got>"` (`<name>: <message>` of the error) |
| probe threw a `SyntaxError` or `ERR_MODULE_NOT_FOUND` | `D/probe_<name>.ts: threw <name>: <message>, and a probe fails for what komira cannot do yet, never for a SyntaxError or a module that cannot be found` (before the compare with the error file) |
| the install failed | `install: <reason>` (npm's exit status, an install script, a tarball that is no npm tarball) |

A message of more than one line is written on one, its line feeds as `\n`. Without `--expect-failure` the run exits 0 and writes `PASS` when there
is no refusal, and exits 1 otherwise. With `--expect-failure <line>` it exits 0 and writes `PASS (failed as expected: <line>)` only when the
refusal is exactly that line, and otherwise exits 1 saying that it was expected to fail with that line and passed, or failed with another.
The `refuses_*` targets of `node/task_examples.bzl` use it.

`registry-install` installs the package as anyone does and runs every task example of the TypeScript tree against it. It reads each
`--tarball` (its package's name and version, from its top `package.json`; two of one name or one file name are refused) and serves them
from a registry of its own on 127.0.0.1, an unused port, on a thread: `GET /<name>` (`@scope%2fname`, as npm escapes it) the package
document, `GET /-/tarballs/<file>` the tarball. In a new empty folder the pinned npm runs `npm install <--package>
--registry=<that registry>/ --no-audit --no-fund --no-update-notifier`, the command a user types plus the registry, with its cache and both
config files (written empty) in the scratch directory: no `--offline`, no `--ignore-scripts`, no `package.json` written first, no
override. Then `npm pkg set type=module`, the second command a user types: the install writes a `package.json` with no `type`, under which
tsc reads `example.ts` as CommonJS and refuses its `import`s, and the examples are ES modules with top-level `await`. A name of `--absent` is answered 404, as the public registry answers a package it does not hold (on macOS, the linux-x64
platform package, which the main package names and npm skips as another platform's). Every other request is answered 404 and
remembered, and fails the run even when npm went on without it. Then each folder of `--tree` holding an `example.ts`, in name order, is
run as `run-task-example` runs one: copied to `<folder>/<task>/example.ts`, type-checked there, run from a new empty folder, its output held
to `expected_output.txt`. The refusals of the install come first, in this order:

| refusal | line |
|---|---|
| a request outside the set | `install: the registry was asked for what the set does not hold: <METHOD target>, ...` (each once, in the order first asked: npm asks again as its retries allow) |
| npm failed | `install: npm install <package> exited <code>` |
| the second command failed | `install: npm pkg set type=module exited <code>` (after the other install refusals) |
| an install script | `install: npm reports an install script in <paths>, and npm install is the only step: a package runs nothing at install` |
| another version | `install: npm installed <package> <version>, and the registry serves <version>` (`npm installed no <package>` when node_modules holds none) |
| no example | `<--display>: no task folder holds example.ts` |

and then each example's line, as in the table above. Every failing example's detail and line are printed; the verdict, the last line, is the
first's. `--expect-failure` and the exit statuses are those of `run-task-example`; a pass writes `PASS: npm install <package> installed
<version>, and each example printed its expected output:` and the tasks, one per line.

`run-task-example` with `--sql <run_sql.ts> --sql-display <name>` (and no `--task` or `--probe`) runs the SQL tree
(`python/docs/sql_tasks`, read through the filegroup of its `.sql` and `.txt` files). It installs once (the project's `package.json` is
an ES module, which the top-level `await` of `run_sql.ts` needs), copies `run_sql.ts` into the project and type-checks it, a type error
being named `<name>/run_sql.ts:<line>:<col>: <message>`. Then, for each task folder in name order, it runs its `example.sql` and then each
`probe_<name>.sql` in name order, every case from its own new empty folder that holds the case's file copied as `example.sql`, through the
same wrapper, which imports the project's `run_sql.ts` there. An error whose name is one of the package's error classes (the list in
`task_example.zig`, from `node/src/errors.ts`) is the engine's refusal and is written by its message; any other error is written
`<name>: <message>`. With `D` = `<--display>/<folder>`:

| refusal | line |
|---|---|
| output differs | `D/expected_output.txt:<n>: expected "<want>", printed "<got>"` |
| the example failed | `D/example.sql: failed: <message>` |
| non-zero exit, or no result | `D/example.sql: exited <code>` (`D/probe_<name>.sql: exited <code>` for a probe) |
| probe ran to the end | `D/probe_<name>.sql: ran to the end, but probe_<name>.error.txt says it fails with "<want>": if komira does this now, update the page, its catalogue status and the probe` |
| probe failed with another error | `D/probe_<name>.error.txt:1: expected "<want>", failed with "<got>"` |
| no task folder | `<--display>: no task directory` |

Every case runs; the first refusal is the verdict, and each other is written as `also failed: <line>` in the detail before it. A
probe's `.error.txt` holds the message alone, with no type name.

The `c_shared_lib` rule needs no tool of its own: it runs the pinned zig through `zig_launch`.
