# Hermetic Python

The package `komira//tools/build/python` holds the rules that give tests a
hermetic Python ([`defs.bzl`](defs.bzl)) and the two scripts their actions
run: [`pyrun.py`](pyrun.py), the runner of every `py_test`, and
[`wheel_install.py`](wheel_install.py), the installer of every
`python_wheel`, and [`oracle_run.py`](oracle_run.py), the runner of every
`python_oracle`. The interpreter and the wheels are pinned in
[`third_party/python`](../../../third_party/python/README.md).

The Python surface is the shared library's bindings and their tests, and
the Python package [`python/`](../../../python/BUCK) and its tests
([design](../../../docs/design/python_package.md))
(`PYTHON_SURFACE` in [`tests/python_closure_allowlist.bzl`](../../../tests/python_closure_allowlist.bzl)).
The package that tested the rules other than `python_binding_test` (the runner's verdicts, isolation, time zones, oracles
built twice, the pins and licences) is already gone: apart from the
analysis refusals of [Test 51](#test-51-python-oracles) and
[Test 51a](#test-51a-python-proto-refusals), no test holds what
this page says the rules do, and no target outside
[`tools/build/tests/negative/python_oracle`](../tests/negative/python_oracle/BUCK)
uses `python_oracle`. `python_proto` generates the Python package's plan
modules, which [`python/tests`](../../../python/tests/BUCK) loads under each
edge of the protobuf range the package declares.

Python here is test-only: live oracles (pyarrow and DuckDB computing the
answer a Mojo test compares against) and drivers of komira's Python-facing
surfaces, the Python package's tests among them. Nothing built with these
rules is shipped
([third_party/python](../../../third_party/python/README.md#never-shipped)):
the modules `python_proto` generates are the Python package's source, and
nothing packages them yet.

The repository's own wheel is not built here: `wheel_file`
([package/README.md](../package/README.md#the-python-wheel)) writes it with
the Zig tool `komira_wheel`, as `//python:komira_wheel`. A `py_test` imports
staged directories, never a wheel installed the way pip installs one;
`//python:wheel_install_test` ([python/install_test.bzl](../../../python/install_test.bzl))
installs that wheel, with `wheel_install.py`, into an empty virtual
environment of the interpreter and runs a test there with no library path. Its rule and writer sit outside this package, and
no rule kind of it names Python, so `//:python_closure` and the pull request's
Python guard see no Python in it. What is fixed for it, and not reopened per
wheel:

- one rule, `wheel_file` (tools/build/package/wheel.bzl), and a Zig writer run as
  a build action, with no shell, no Python and nothing from `third_party/python`;
- METADATA from the rule's attributes (name, summary, a Markdown README,
  Requires-Python, Requires-Dist, classifiers, project URLs, and a PEP 639
  licence expression with its licence files), and the files it names, a shared
  library marked executable;
- the tag from a platform row: `py3-none-manylinux_2_34_x86_64` for
  linux-x86_64 (the row's glibc floor), `aarch64` and `macosx_<floor>_arm64` the
  same way. Never `py3-none-any`, never a local version;
- the version `0.1.<N>` from the release set's stamp (all three `-c
  komira.package_*` values or the build fails), `0.0.0` unstamped, and an
  unstamped wheel is never a release;
- reproducible bytes, and a wheel the rule refuses to write when a library in
  it needs a newer glibc, GLIBCXX or CXXABI than allowed, has a run path that is
  not `$ORIGIN`-relative, needs a library nobody provides, bundles the Mojo
  runtime, or is over 90 MB.

## Rules

| rule | what it builds |
|---|---|
| `python_dist(name, archive, version, freethreaded, native_libs, preload, act)` | a CPython `install_only` archive (python-build-standalone) unpacked into one directory by `python_act dist` (no shell), with the packages of its `site-packages` (pip) removed. Fails unless `bin/python<major>.<minor>` (`bin/python<major>.<minor>t` with `freethreaded = True`) runs and prints `version`, followed by `t` exactly when the interpreter is a free-threaded build (`Py_GIL_DISABLED`) (`python_dist: the interpreter in <archive> is <got>, the pin says <version>[t]`): a free-threaded archive pinned without `freethreaded`, or the reverse, fails. `native_libs` is a directory of shared libraries, `preload` the paths in it a `py_test` loads before its script, `act` the build of `python_act` that unpacks and checks it (the linux build by default). |
| `python_wheel(name, distribution, version, wheel, python, deps)` | one wheel installed into a directory of its own by `wheel_install.py`, run with `python`: every member at its path, a `<name>-<version>.data/` directory's `purelib/` and `platlib/` merged in, its `scripts/`, `headers/` and `data/` left out. Fails unless the wheel holds exactly one `.dist-info` and that directory's name and its METADATA `Name` and `Version` are `distribution` and `version`. `deps` are the wheels it imports; a closure holding one distribution at two versions fails analysis. |
| `python_source_package(name, srcs)` | the files `srcs` of an import package of this repository (`python/komira`), staged at their paths from the package in one directory. A `py_test` or `python_binding_test` that lists it in `deps` gets that directory as a `--site`, as it does a wheel's, and imports the package by its name. Its distribution name is the target's name and its version `source`, so a wheel of the same distribution in one closure fails analysis. |
| `py_test(name, src, srcs, deps, args, expect_error, python, tzdata)` | runs `src` with the interpreter as a build action; its output (`<name>.pass`) exists only if the script passed, so building the target is running the test. `srcs` are staged next to `src` and importable from it, `deps` are `python_wheel` or `python_source_package` targets (each with its deps), `args` the script's arguments (`$(location ...)` expands). With `expect_error`, the script passes only if it raises an exception whose last traceback line (`Type: message`) is exactly that string. `python` defaults to `komira//third_party/python:cpython` (`:cpython_macos` for a macOS target); `tzdata` (default `komira//third_party/python:tzdata`) is the wheel whose `tzdata/zoneinfo` directory is the action's time-zone database ([Time zones](#time-zones)), and is in the closure whether or not `deps` names it. |
| `python_binding_test(name, src, srcs, libs, data, deps, args, expect_error, python, tzdata, runtime)` | a `py_test` that also loads shared libraries ([Binding tests](#binding-tests)). `libs` are `mojo_shared_lib` targets and `data` is `{dest: source}` staged beside them; the script gets `--lib-dir <dir> --runtime-dir <dir>` as its first four arguments. |
| `python_oracle(name, src, srcs, data, deps, args, outs, python, tzdata)` | runs `src` twice ([Oracles](#oracles)) and outputs the directory the first run wrote (`<name>/`), only if both runs wrote the same tree. Other targets take it as test data: the directory as `:<name>`, each `outs` path as the sub-target `:<name>[<path>]` (a Mojo library's `test_data`, a `py_test`'s `args` through `$(location ...)`). `data` is `{dest: source}` (or sources, each staged at its path from the cell root), staged in the data directory; `srcs` are staged next to `src`; `deps` are `python_wheel` targets; `args` are plain strings. Analysis fails if `src`, a `srcs` entry, a `data` source, a wheel of `deps` or the `python` dist was built by a target not under `third_party/`. `tzdata` is as in `py_test` (in the closure, so its wheel is checked too). |
| `python_proto(name, srcs, import_prefix)` | the modules that the pinned protoc (`komira//tools/build/toolchains/proto:protoc`, 29.1) generates for `srcs`, a set of `.proto` files each staged at `<import_prefix>/<name>.proto`, so an `import "<import_prefix>/<other>.proto"` between them resolves (a file importing one outside `srcs` fails): one `<import_prefix>/<stem>_pb2.py` per file, the sub-target `[<stem>_pb2]`, for a `py_test`'s `srcs` (staged at that path next to its script, so `import <import_prefix as a package>.<stem>_pb2`; the generated modules import each other the same way). Two `srcs` with one file name, a file not named `.proto`, an empty `srcs` and an `import_prefix` with an empty, `.` or `..` segment fail analysis ([Test 51a](#test-51a-python-proto-refusals)). protoc 29.1 writes Python gencode 5.29.1, which a protobuf runtime of 5.29.1 or later loads and an older one refuses. |

The macros set `exec_compatible_with` to the linux x86_64 execution
platform, or to the darwin arm64 one for a target configured for macOS
([macOS arm64](#macos-arm64)); an action runs the interpreter of its platform.

## Binding tests

`python_binding_test` runs a script of a language binding with the hermetic
interpreter and the shared libraries it binds, as a build action: the target
exists only if the script passed.

- Each `libs` target (a `mojo_shared_lib`, so already gated by its exports
  check and drivers) is copied by file name into one directory of the
  action. The script is run with `--lib-dir <that directory>` and
  `--runtime-dir <the mojo_runtime directory>` before its own `args` (flags,
  not environment variables) and loads a library by
  path: `ctypes.CDLL(os.path.join(libdir, "<out_name>.so"))`. Two libs with
  one file name fail analysis.
- `data` (`{dest: source}`, a build output allowed) is staged in the same
  directory at `dest`: a library's runnable directory
  (`"libkomira": "komira//src/so:libkomira[runnable]"`, the library with its
  `lib/` beside it) or a stand-in library under a directory of its own
  (`"fake_v2/libkomira.so": ":fake_v2"`). A `dest` whose first part is the
  name of a lib fails analysis, as two libs of one name do.
- `LD_LIBRARY_PATH` and `DYLD_LIBRARY_PATH` are that directory, then the toolchain's `mojo_runtime`
  directory (`libKGENCompilerRTShared.so` and the other libraries a Mojo
  library is linked against), and nothing else. The C++ runtime and zlib
  are already loaded by path (`--preload`) before the script runs. The
  worker supplies none of these.
- `deps` are `python_wheel` or `python_source_package` targets, as for
  `py_test`; `komira//third_party/python:pyarrow` is the Arrow binding's.
- `expect_error` is as for `py_test`: the script passes only if it raises
  that exact last traceback line.

The tests of the Python package ([`python/tests`](../../../python/README.md#working-on-the-package))
take `libkomira[runnable]` and C stand-ins of it as `data`, and the package
itself as a `python_source_package` in `deps`.

[`examples/python_binding`](../examples/python_binding/BUCK) is the hello test:
`hello` imports pyarrow, builds a table, and loads `examples/shared_lib:plain`
with ctypes and calls it. Its twins pass `expect_error` and must fail
the way they name: `refuses_missing_lib` (no library staged),
`refuses_wrong_add` and `refuses_wrong_sum` (a wrong expectation of the
library's answer). Without `runtime` on the library path, `hello` fails with
`OSError: libKGENCompilerRTShared.so: cannot open shared object file`.

## macOS arm64

The same rules run on macOS arm64, in the release workflow only
(`.github/workflows/release-macos.yml`; the pull-request check's macOS part
builds the libraries of the macOS set, and of these harness targets only the
common-task examples' macOS runs, `DARWIN_PYTHON_EXAMPLES` of
release/darwin_libs.bzl). The macros choose the execution platform from the target
platform's operating system, so a target built `--target-platforms
komira//tools/build/platforms:darwin-arm64` runs its actions on a macOS
worker, and a build for linux runs on linux as before:

- `exec_compatible_with` is the linux x86_64 platform, or the darwin arm64 one
  for a macOS target, and `python` defaults to `:cpython` or `:cpython_macos`
  ([third_party/python](../../../third_party/python/README.md#macos-arm64)).
  `python_binding_test`'s `runtime` defaults to the darwin toolchain's Mojo
  runtime. `python_oracle` and `python_proto` stay linux-only: an oracle's answer
  does not depend on the platform of the target.
- `python_dist` takes `act`, the build of `python_act` that unpacks the archive
  and runs its interpreter. `:cpython_macos` names `python_act_darwin`, the same
  sources cross-built by the linux zig, so that a macOS worker runs it and the
  version check runs the macOS interpreter.
- A `python_binding_test` sets `DYLD_LIBRARY_PATH` as well as
  `LD_LIBRARY_PATH`, both to the library directory and the Mojo runtime
  directory; macOS finds a library of the Mojo runtime through the first. A
  library file is `<out_name>.dylib` there, so a script picks the extension by
  `sys.platform` (`examples/python_binding/hello_test.py`).
- A `python_binding_test`'s `data` destination named `*.so` is staged as `*.dylib`
  for a macOS target, so a BUCK file names a stand-in library `libkomira.so`
  and a macOS process finds `libkomira.dylib`, the name `komira._native` opens
  there. A stand-in is a `c_shared_lib` with `target_os = True`, a Mach-O
  library on macOS ([node](../node/README.md)).
- A `python_wheel`, `py_test` or `python_binding_test` whose `python` is a plain
  label names one pinned interpreter, and every one but `:cpython_macos` is a
  linux x86_64 build (`:cpython310` to `:cpython314t`, and `:cpython`, the
  Linux 3.13; any other plain label too): the macro configures
  the target for linux x86_64 only (limit `python-linux-interpreters`), so a
  macOS build skips it as incompatible. A `select` or no `python` is not
  marked. The farm's macOS tests of these rules run CPython 3.13 alone; the
  other macOS interpreters (`:cpython311_macos`, `:cpython312_macos`,
  `:cpython314_macos`) are run only by the common-task examples'
  `wheel_install_test`s (python/docs/tasks/BUCK), which name their platform
  themselves.
- The macOS CPython loads only the operating system's libraries, so
  `:cpython_macos` has no `native_libs` and nothing to `preload`.

The release workflow builds `hello` and its three twins of
[`examples/python_binding`](../examples/python_binding/BUCK) for macOS on the
farm's macOS workers: the interpreter unpacks and reports its pinned version,
pyarrow installs from its macOS wheel, and a Mojo shared library is loaded with
ctypes and called. That is the install test of this harness.

## What an action runs

```
<dist>/bin/python3.13 -I -S pyrun.py --out <name>.pass --tmpdir <name>.tmp \
    --preload <native_libs>/lib/libgcc_s.so.1 --preload ... \
    --site <wheel dir> ... [--expect-error <line>] -- <script> <args>
```

- `-I` (isolated mode): no `PYTHON*` environment variable, no user site
  directory, and the runner's own directory is not put on `sys.path`. `-S`:
  the `site` module is not imported, so no `site-packages` directory and no
  `.pth` file is read. A wheel that needs its `.pth` processed does not work
  here.
- `pyrun.py` loads each `--preload` library by path (`RTLD_GLOBAL`), in
  order. The loader resolves a library an extension module needs to the
  object already loaded under that soname, so `libstdc++.so.6`,
  `libgcc_s.so.1` and `libz.so.1` come from the pinned conda-forge packages,
  not from the worker.
- `sys.path` is the script's directory, then the archive's standard
  library, then each `--site` directory. `tempfile` writes under `--tmpdir`,
  which is emptied when the script passes.
- The environment is `LC_ALL=C`, so the interpreter does not coerce the C
  locale to C.UTF-8 (PEP 538), which would map the worker's locale files; in
  the C locale the interpreter runs in UTF-8 mode (PEP 540). `TZ=UTC0` (a
  `python_wheel` action has it too) is a POSIX rule: local time is UTC, and
  the C library reads no zone file for it, where an unset `TZ` would read the
  worker's `/etc/localtime`. `TZDIR` is the tzdata wheel's `zoneinfo`
  directory ([Time zones](#time-zones)).
- The verdict: exit 0 (or a `SystemExit` of 0 or `None`) passes; any other
  exit or exception fails, printing the traceback and
  `pyrun: <script> failed: <last line>`. With `--expect-error`, the script
  must raise and the last line must be equal; otherwise
  `pyrun: <script> was expected to fail with '<want>', it failed with '<got>'`
  or `... and it passed`.

## Oracles

A `python_oracle` computes, on the farm, an answer a komira test compares
against: DuckDB or pyarrow reading test data and writing files. Its action
runs

```
<dist>/bin/python3.13 -I -S oracle_run.py --out <name> --tmpdir <name>.tmp \
    --data <name>.data --preload ... --site <wheel dir> ... [--outs <path>]... \
    -- <script> <args>
```

- **The script's contract.** `sys.argv` is `[<script>, <output directory>,
  <data directory>, <args>...]`. The script writes files (and directories)
  under the output directory and reads its inputs from the data directory;
  its current directory and `tempfile`'s directory are a scratch directory
  of its own. `sys.path` is the script's directory, the standard library and
  the wheels' directories, as in a `py_test`.
- **Two runs.** `oracle_run.py` runs the script in two child interpreters,
  one after the other, the first writing into the output, the second into a
  directory under `<name>.tmp`. Each child is `python3.13 -s -S -P` with the
  environment `LC_ALL=C PYTHONHASHSEED=0 TZ=UTC0 TZDIR=<absolute>` and
  nothing else (`-I` would ignore `PYTHONHASHSEED`; the child refuses to run
  with a random hash seed), so the iteration order of a set of strings is the
  same in every run. Time zones come from the tzdata wheel as in a `py_test`
  ([Time zones](#time-zones)). The oracle
  passes only if the two trees hold the same paths, each a directory or a
  regular file, with the same bytes and executable bit; a symlink is
  refused. A clock, a random number, a process id or the output path
  written into a file makes the runs differ:
  `python_oracle: two runs of <script> differ at <path>: the bytes`. Two
  runs on one worker cannot see what is fixed on that worker: a listing in
  directory order (both runs list the same filesystem), the CPU count, the
  host name, a clock read at a coarse grain. Sort a listing before writing
  it.
- **outs.** With `outs`, the files written must be exactly those paths
  (`python_oracle: <script> wrote <path>, which outs does not declare`,
  `... did not write <path>`); without it, at least one file must be written
  (`... wrote nothing`). A failing script is `python_oracle: <script> failed:
  <last traceback line>`, also when it calls `sys.exit` with a status other
  than 0 or `None` (`SystemExit: 3`).
- **Inputs, and independence from komira.** An oracle reads only what it
  declares: `src`, `srcs`, `data`, the wheels of `deps` and the `python`
  dist (with its `native_libs`) are the action's inputs, and `args` are
  strings, so no `$(location ...)` adds one. Each of `src`, `srcs`, `data`,
  the wheels and the dist's directory, if an action built it (not a
  checked-in file), must be the output of a target under `third_party/` (a
  pinned download, a wheel, the interpreter); anything else fails analysis:
  `<oracle>: the oracle's data "<dest>" is built by <target>, which is not under third_party/; an oracle reads checked-in files and third_party/ outputs only, so that its answer cannot come from komira (tools/build/python/README.md, Oracles)`
  (likewise `srcs entry`, `src`, `wheel <name>` and `python`). Checked-in files are
  allowed anywhere, so a package's test data under `src/` is an input; a
  komira library, binary or generated file is not. Only direct inputs are
  checked: a `third_party/` target is trusted not to be built from komira,
  and the dist's `native_libs` come with the dist, so they are not checked
  apart from it.
  The interpreter can still open any absolute path on the worker; nothing
  stops a script that does.

### Test 51: Python oracles

The self-test scenario
[`analysis_refusals_python_oracle`](../selftest/analysis_refusals_python_oracle.zig)
checks the independence rule above: each target of
[`negative/python_oracle`](../tests/negative/python_oracle/BUCK) is refused at
analysis naming the input: a komira library's gated package as `data`, a
komira binary in `srcs` or as `src`, a wheel installed by a target outside
`third_party/` (as a dep or as the `tzdata` wheel) and an interpreter
unpacked outside it. No test builds an oracle that works.

```sh
./buck2 test //tools/build/selftest:analysis_refusals_python_oracle
```

### Test 51a: Python proto refusals

The self-test scenario
[`analysis_refusals_python_proto`](../selftest/analysis_refusals_python_proto.zig)
checks that each target of
[`negative/python_proto`](../tests/negative/python_proto/BUCK) is refused at
analysis with its message: an empty `srcs`, a file not named `.proto`, two
files with one name, and an `import_prefix` holding a `..` or an empty segment.

```sh
./buck2 test //tools/build/selftest:analysis_refusals_python_proto
```

## Host floor

What a Python action takes from the worker is the floor of every action
([toolchains/README.md](../toolchains/README.md#host-floor)): a Linux x86_64
kernel, an `x86-64-v3` CPU, and glibc (the interpreter needs 2.17, the
wheels at most 2.28). The time-zone database is not part of the floor
([Time zones](#time-zones)).

## Time zones

A `py_test` and each run of a `python_oracle` read every time zone from the
pinned tzdata wheel
([third_party/python](../../../third_party/python/README.md#the-closure)).
For a `py_test`:

- the rule sets `TZDIR` to the wheel's `tzdata/zoneinfo` directory, and
  `pyrun.py` makes it absolute in the environment, so the C library and ORC
  (pyarrow's ORC writer and reader take their writer's zone, `GMT`, from
  `TZDIR`) read it and no fixed path;
- `pyrun.py` makes that directory `zoneinfo`'s only search path
  (`zoneinfo.reset_tzpath`), replacing the interpreter's built-in one, which
  names `/usr/share/zoneinfo` and three other host directories. Python's
  `zoneinfo`, and so a zoned pyarrow array's `to_pylist()`, reads zones there.
  Run without `TZDIR`, `pyrun.py` sets the path empty, so `zoneinfo` reads
  only an importable `tzdata` package;
- `TZ=UTC0`: local time is UTC from a rule, not a file.

A `python_oracle` sets the same `TZDIR` and `TZ`; `oracle_run.py` passes them
to each child run (`TZDIR` made absolute, since the child changes directory)
and the child makes `TZDIR` `zoneinfo`'s only search path, or, without
`TZDIR`, an empty one.

One reader is outside this: Arrow C++'s
compute kernels that take a zone by name (`pyarrow.compute.assume_timezone`,
a cast of a zoned timestamp to a string, the field extractions of a zoned
timestamp) find the database through a path compiled into the pyarrow wheel
(`/usr/share/zoneinfo`) and read no variable. On a worker without that
directory they fail with
`ArrowInvalid: Cannot locate or parse timezone '<zone>': discover_tz_dir failed to find zoneinfo`;
on one with it they would read the worker's files. No test uses them; a
test that needs one converts in Python (`to_pylist()` and `zoneinfo`) or
with UTC offsets instead.

## Adding a wheel or a consumer

1. Pin the wheel in [`pins.bzl`](../../../third_party/python/pins.bzl): its
   name, version, URL, sha256 and size from PyPI's JSON API
   (`https://pypi.org/pypi/<name>/<version>/json`, the `urls` entry of the
   `cp313-cp313-manylinux_*_x86_64` or `py3-none-any` wheel), its SPDX
   licence, and its linux requirements as `deps`. A wheel of the CPython
   3.14 closures goes in `WHEELS_314`, once per ABI (`cp314-cp314` and
   `cp314-cp314t`) instead.
2. Review its licence files by hand: no test checks them.
3. A package that uses the hermetic Python is one line of `_TEST_ONLY` in
   [`third_party/python/BUCK`](../../../third_party/python/BUCK).
