# Hermetic Python: the pins

The interpreter and the wheels of the tests' hermetic Python
([tools/build/python](../../tools/build/python/README.md)), each pinned by
sha256 and size in [`pins.bzl`](pins.bzl) and fetched like every other
pinned download (`pinned_file`): on a remote-cache hit, nothing is fetched.
No source distribution is built and pip never runs.

The Python surface is the shared library's bindings and their tests
(`python_binding_test`, [tools/build/python](../../tools/build/python/README.md#binding-tests)),
and the Python package `python/` ([design](../../docs/design/python_package.md)).
The package that tested the pins (the pinned versions, the
licences, the protobuf gencode, the 3.14 interpreters) is already gone:
apart from the protobuf runtimes ([protobuf](#protobuf)), no test holds what
this page says about the pins.

| target | what |
|---|---|
| `:cpython` | CPython 3.13.16, python-build-standalone release 20261003, `x86_64-unknown-linux-gnu-install_only_stripped` |
| `:cpython_macos` | CPython 3.13.16, the same release, `aarch64-apple-darwin-install_only_stripped`, for a target configured for macOS ([macOS arm64](#macos-arm64)) |
| `:cpython311_macos`, `:cpython312_macos`, `:cpython314_macos` | CPython 3.11.17, 3.12.15 and 3.14.8 (with the GIL), the same release, `aarch64-apple-darwin-install_only_stripped`, on which the common-task examples run on the macOS arm64 wheel ([macOS arm64](#macos-arm64)) |
| `:native_libs` | `libgcc_s.so.1`, `libstdc++.so.6` (GCC 15.3) and `libz.so.1` (zlib 1.3.1), unpacked from the conda-forge packages the [platform table](../../tools/build/platforms/table.bzl) pins for the toolchains; `py_test` loads them before a script runs |
| `:<distribution>` | one wheel installed, e.g. `:pyarrow`; its `deps` are the distributions it requires on linux |
| `:cpython311`, `:cpython312` | CPython 3.11.17 and 3.12.15 from the same release (`install_only_stripped`), the Python package's oldest supported minors ([CPython 3.10, 3.11 and 3.12](#cpython-310-311-and-312)) |
| `:cpython310` | CPython 3.10.22 from the same release, the minor below the package's `Requires-Python`, for the one install test that must refuse it |
| `:cpython314`, `:cpython314t` | CPython 3.14.8 from the same release, with the GIL (`install_only_stripped`) and free-threaded (`freethreaded-install_only_stripped`, interpreter `bin/python3.14t`), for measurements of Python user-defined functions and, with the GIL, the Python package's tests ([CPython 3.14](#cpython-314)) |
| `:<distribution>-cp314`, `:<distribution>-cp314t` | one wheel of a 3.14 closure installed, e.g. `:numpy-cp314t` |

## The closure

| distribution | version | requires | for |
|---|---|---|---|
| pyarrow | 25.0.1 | | live oracle (Arrow IPC, Parquet), Arrow Flight interop |
| duckdb | 1.5.6 | | live oracle (SQL) |
| numpy | 2.5.3 | | pandas, and array oracles |
| pandas | 3.0.6 | numpy, python-dateutil | dataframe oracles |
| python-dateutil | 2.9.0.post0 | six | pandas |
| six | 1.17.0 | | python-dateutil |
| polars | 1.44.2 | polars-runtime-32 | dataframe oracles |
| polars-runtime-32 | 1.44.2 | | polars (its compiled engine) |
| protobuf | 7.36.2 | | protobuf interop |
| grpcio | 1.84.0 | typing-extensions | gRPC interop |
| typing-extensions | 4.16.0 | | grpcio |
| tzdata | 2026.5 | | the time-zone database of every `py_test` and `python_oracle` (IANA 2026e) |

polars is pinned at 1.44.2, the version komira's Python surface implements;
moving to polars 2 is a later change. pandas 3.0.6 is the version the
surface implements.

tzdata is in every `py_test`'s and `python_oracle`'s closure whether or not
its `deps` name it: its `tzdata/zoneinfo` directory is the action's `TZDIR`
and Python's only zone path ([tools/build/python](../../tools/build/python/README.md#time-zones)),
so a zone is never read from the worker.

## The documentation tool

Sphinx builds the API reference of the Python package from its docstrings
([python/docs/reference](../../python/docs/reference/BUCK)). Its closure is
pinned like the rest: CPython 3.13 wheels, every one but markupsafe
pure-Python, each installed by `python_wheel` as `:<distribution>`
(`:sphinx` is the root). Only the reference's packages use it. Sphinx imports
`requests` when it starts (its link-check builder), so the closure holds
requests and what it requires, though a build opens no connection.

| distribution | version | requires |
|---|---|---|
| alabaster | 1.0.0 | |
| babel | 2.19.0 | |
| certifi | 2026.11.20 | |
| charset-normalizer | 3.5.3 | |
| docutils | 0.23 | |
| idna | 3.20 | |
| imagesize | 2.0.1 | |
| jinja2 | 3.1.6 | markupsafe |
| markupsafe | 3.0.4 | |
| packaging | 26.4 | |
| pygments | 2.21.0 | |
| requests | 2.34.2 | certifi, charset-normalizer, idna, urllib3 |
| roman-numerals | 4.1.0 | |
| snowballstemmer | 3.1.1 | |
| sphinx | 9.2.0 | alabaster, babel, docutils, imagesize, jinja2, packaging, pygments, requests, roman-numerals, snowballstemmer, the sphinxcontrib packages below |
| sphinxcontrib-applehelp | 2.0.0 | |
| sphinxcontrib-devhelp | 2.0.0 | |
| sphinxcontrib-htmlhelp | 2.1.0 | |
| sphinxcontrib-jsmath | 2.0.0 | |
| sphinxcontrib-qthelp | 2.0.0 | |
| sphinxcontrib-serializinghtml | 2.0.0 | |
| urllib3 | 2.8.0 | |

Not in the closure yet, each for the change that brings its consumer: the
Google Cloud Storage testbench, kafka-python and opensearch-py (service
drivers), and anything they require.

## macOS arm64

`PYTHON_MACOS` pins the macOS arm64 build of the same CPython, and
`MACOS_WHEELS` the macOS file of every distribution of the closure that has a
binary build: the same versions as the linux wheels, tagged
`macosx_<floor>_arm64` (`universal2` for grpcio and protobuf, which publish no
arm64-only wheel), floor 12.0 at most, so every wheel loads on the toolchain's
macOS floor or the one above it that the tag names. The pure-Python wheels
(polars, python-dateutil, six, typing-extensions, tzdata) are the same files.
`:<distribution>` is the one target for both platforms: configured for macOS it
installs the macOS file with `:cpython_macos`, otherwise the linux file with
`:cpython`, so a `py_test`'s `deps` do not change. The macOS interpreter loads
only the operating system's libraries, so there is no `native_libs` for it.
Only the 3.13 closure has a macOS build: the 3.14 closures, and the other
interpreters (3.10, 3.11, 3.12, 3.14 and free-threaded 3.14), are linux-only, and
the `py_test`s, wheels and tests that name one are configured for linux x86_64
only (limit `python-linux-interpreters`), so a macOS build skips them. The
protobuf edges for 3.13 have a macOS file too (`PROTOBUF_EDGES_MACOS`, see
[protobuf](#protobuf)).

`PYTHONS_MACOS_OTHER` pins the macOS arm64 builds of CPython 3.11.17, 3.12.15
and 3.14.8 (with the GIL), `:cpython311_macos`, `:cpython312_macos` and
`:cpython314_macos`, with no closure: the one wheel installed with them is
pyarrow 25.0.1 (`PYARROW_MACOS_OTHER`, downloaded by python/tests/BUCK), and
the one test that runs on them is the common-task examples' run on the macOS
arm64 wheel, one per minor (python/docs/tasks/BUCK, `:examples_py311_macos_arm64`
and so on), which installs the wheel
and its two requirements and nothing else.

The macOS harness is built by the release workflow
([tools/build/python](../../tools/build/python/README.md#macos-arm64)); of it,
a pull request builds the macOS twins (on `:cpython_macos`) of the common-task
examples it reaches ([docs/ci.md](../../docs/ci.md#the-macos-part-of-the-check)),
never the runs on the other macOS interpreters, which release-macos.yml builds.

## protobuf

The repository's protoc (29.1) writes Python gencode 5.29.1, and the gencode
checks the runtime when it is imported: protobuf 5.29.1 and later load it
(7.36.2's check refuses only gencode newer than the runtime, or of another
domain, not an older major), and an older runtime refuses it with
`VersionError: Detected incompatible Protobuf Gencode/Runtime versions`. The
Python package declares the range its plan modules load under,
`protobuf>=5.29.1,<8` ([python/dependencies.bzl](../../python/dependencies.bzl)),
and [python/tests](../../python/tests/BUCK) loads them under each edge:

| version | in `pins.bzl` | target | for |
|---|---|---|---|
| 7.36.2 | `WHEELS` | `:protobuf` (this package) | the range's upper edge, the newest release of major 7 |
| 5.29.1 | `PROTOBUF_EDGES` | `komira//python/tests:protobuf-5.29.1` | the range's lower edge |
| 5.28.3 | `PROTOBUF_EDGES` | `komira//python/tests:protobuf-5.28.3` | the release below the range, which must refuse the gencode |

`PROTOBUF_EDGES` holds the binary wheels (`cp38-abi3`, manylinux x86_64) of
the two older releases, BSD-3-Clause like 7.36.2, and `PROTOBUF_EDGES_MACOS`
their `universal2` wheels (`cp38-abi3`) for CPython 3.13 on macOS: the 3.13
targets `protobuf-5.29.1` and `protobuf-5.28.3` install the macOS file with
`:cpython_macos` for a macOS target platform, the linux one otherwise, as
`:protobuf` does. python/tests/BUCK declares
their downloads and installed targets, so that they are inside the Python
surface, and only its tests depend on them. It also installs all three for
each other minor the package supports (3.11, 3.12 and 3.14), as
`protobuf-<version>_py311` and so on: each wheel is `abi3`, one file for every
minor.

## CPython 3.10, 3.11 and 3.12

`PYTHON_311` and `PYTHON_312` in [`pins.bzl`](pins.bzl) pin CPython 3.11.17
and 3.12.15, with the GIL, from the same python-build-standalone release as
the others, so that the Python package's tests and its wheel's install and
upgrade tests run on every minor it supports
([python/pythons.bzl](../../python/pythons.bzl)). `PYTHON_310` pins CPython
3.10.22, the minor below the package's `Requires-Python`, which one install
test runs to show that the wheel is refused there. None has a closure here:
the package's tests install what they need (protobuf, above), and every
`py_test` takes the pure-Python `:tzdata` of the 3.13 closure.

## CPython 3.14

`PYTHON_314` and `PYTHON_314T` in [`pins.bzl`](pins.bzl) pin CPython 3.14.8
with the GIL and free-threaded, beside the 3.13 interpreter, which stays the
interpreter of every other test. Each has its own closure, `WHEELS_314`:
binary wheels tagged `cp314-cp314` or `cp314-cp314t` (manylinux x86_64) and
pure-Python wheels, which are downloaded once and installed for each
interpreter. A `py_test` takes one with `python =
"//third_party/python:cpython314t"` and `deps` from the same closure.

| distribution | version | requires | for |
|---|---|---|---|
| numpy | 2.5.3 | | user-defined function bodies |
| pandas | 3.0.6 | numpy, python-dateutil | user-defined function bodies |
| pyarrow | 25.0.1 | | the Arrow C Data Interface on the Python side |
| scikit-learn | 1.9.1 | joblib, narwhals, numpy, scipy, threadpoolctl | user-defined function bodies (models) |
| scipy | 1.18.1 | numpy | scikit-learn |
| cloudpickle | 3.1.2 | | shipping a closure by value |
| joblib | 1.6.0 | cloudpickle | scikit-learn |
| narwhals | 2.26.0 | | scikit-learn |
| threadpoolctl | 3.7.0 | | scikit-learn |
| python-dateutil, six, tzdata | as above | | pandas; every `py_test` |

Every distribution here has a `cp314t` wheel on PyPI; none is built from
source.

## Licences

| component | licence (SPDX) | bundled |
|---|---|---|
| CPython (python-build-standalone) | PSF-2.0 | the libraries python-build-standalone links in (OpenSSL, libffi, SQLite and others), under the licences its documentation lists; it builds with libedit instead of GNU readline and without the `_gdbm` module so that no GPL library is linked. The archive carries CPython's `LICENSE.txt` only |
| pyarrow | Apache-2.0 | Arrow C++ and its dependencies, under the licences its `LICENSE.txt` lists (Apache-2.0, MIT, BSD-2-Clause, BSD-3-Clause, BSL-1.0, Zlib, public domain) and a `NOTICE.txt` |
| duckdb | MIT | `duckdb/experimental/spark` carries the Apache-2.0 text; the wheel's licence file lists nothing else |
| numpy | BSD-3-Clause AND 0BSD AND MIT AND Zlib AND CC0-1.0 | OpenBLAS (BSD-3-Clause), and two GCC runtime libraries: libgfortran (GPL-3.0-or-later WITH GCC-exception-3.1) and libquadmath (LGPL-2.1-or-later) |
| pandas | BSD-3-Clause | its licence file adds those of the code it carries (MIT, BSD, Apache-2.0, and the PSF licence) |
| python-dateutil | Apache-2.0 AND BSD-3-Clause | |
| six | MIT | |
| polars, polars-runtime-32 | MIT | |
| protobuf | BSD-3-Clause | |
| grpcio | Apache-2.0 | its licence file adds BSD-3-Clause (build files) and MPL-2.0 (`etc/roots.pem`, the root certificates) |
| typing-extensions | PSF-2.0 | |
| tzdata | Apache-2.0 | the IANA time-zone database, which is in the public domain |
| alabaster, babel, idna, jinja2, markupsafe, snowballstemmer | BSD-3-Clause | |
| certifi | MPL-2.0 | the Mozilla root certificates (`cacert.pem`), file-level copyleft; they are read only by a connection, which the reference build never opens |
| charset-normalizer, imagesize, urllib3 | MIT | |
| docutils | CC0-1.0 AND BSD-2-Clause AND 0BSD AND Python-2.0 | its licence file lists public-domain parts (recorded as CC0-1.0), BSD-2-Clause, 0BSD and the Python licence, and a GPL-3.0 text for `tools/editors/emacs/rst.el`, which no wheel carries |
| packaging | Apache-2.0 OR BSD-2-Clause | |
| pygments, sphinx, the sphinxcontrib packages | BSD-2-Clause | |
| requests | Apache-2.0 | |
| roman-numerals | 0BSD OR CC0-1.0 | |
| scipy (3.14 closures) | BSD-3-Clause | OpenBLAS (BSD-3-Clause) and two GCC runtime libraries, libgfortran (GPL-3.0-or-later WITH GCC-exception-3.1) and libquadmath (LGPL-2.1-or-later), each in two builds, and the licences its `LICENSE.txt` lists |
| scikit-learn (3.14 closures) | BSD-3-Clause | libgomp (GPL-3.0-or-later WITH GCC-exception-3.1), whose exception text its `COPYING` carries |
| cloudpickle, joblib, threadpoolctl (3.14 closures) | BSD-3-Clause | |
| narwhals (3.14 closures) | MIT | |
| libgcc_s, libstdc++ | GPL-3.0-or-later WITH GCC-exception-3.1 | |
| zlib | Zlib | |

None is the AGPL. The GNU-licensed code is GCC's runtime libraries.
libgcc_s, libstdc++ and numpy's libgfortran are GPL-3.0-or-later WITH
GCC-exception-3.1, the GCC Runtime Library Exception, which komira's own
toolchains already use for libgcc_s and libstdc++
([toolchains](../../tools/build/toolchains/README.md)). numpy's libquadmath is
LGPL-2.1-or-later with no exception. scipy's libgfortran and libquadmath
and scikit-learn's libgomp are under the same licences. libgfortran,
libquadmath and libgomp ship only inside the numpy, scipy and scikit-learn
wheels, which are test-only: its visibility (`_TEST_ONLY` in
[`BUCK`](BUCK)) keeps it out of every shipped package
([Never shipped](#never-shipped)).

No test holds this table to the wheels' licence files: a new wheel, or a
new version, is reviewed by hand.

## Never shipped

The hermetic Python is for tests. What keeps it out of every published
package:

- **Visibility.** `:cpython`, `:cpython310`, `:cpython311`, `:cpython312`,
  `:cpython314`, `:cpython314t`, `:native_libs`
  and every wheel are visible only to the
  packages `_TEST_ONLY` in [`BUCK`](BUCK) lists, all test-only: packages under
  `src/tests` (`//:src_layout` holds that directory to test-only packages),
  `release/ci/tests`, which holds only the `py_test` of the CI scripts,
  `tools/build/examples/python_binding` and `python/tests`, which hold only
  tests and, in `python/tests`, the protobuf wheels only they use. A
  `mojo_bundle`, `conda_package` or any other target elsewhere that names one
  fails analysis with a visibility error.
- **What a test hands on.** A `py_test`'s only output is its pass marker:
  it provides no wheel, interpreter or library to a target depending on it.
- **What a package holds.** A `conda_package` holds only a `.mojoc` and a
  README (`komira_pack conda-check`,
  [package/README.md](../../tools/build/package/README.md)), which no Python
  file can become.

The repository does write a wheel of its own: `wheel_file`
([package/README.md](../../tools/build/package/README.md#the-python-wheel))
packs the files its target names, and its writer is a Zig tool that uses
nothing here. The pinned wheels and interpreters above are still never in it,
or in any other published package: `_TEST_ONLY` keeps them out of every
target that is not a test.
