# anomaly

Regression detection over an abstract series of ordered numbers, with no
dependencies. A `Series` is a string key and points of `(Int64 ordinal,
Float64 value)`; `validate` refuses non-finite values, ordinals that are not
strictly increasing, and an empty key. `SeriesDetector` is a per-series state
machine (ACCUMULATING, NORMAL, ANOMALY, UNCALIBRATED) whose primary arm is an
E-divisive change-point fit with a seeded permutation test, so a verdict is a
pure function of the data and the key; an ANOMALY latches until it is
acknowledged or dismissed. A tabular CUSUM chart on a median/MAD scale reports
slow drift and is advisory by default. `AnomalyMonitor` is the post-a-point
form: `observe(key, ordinal, value)` returns a verdict from O(1) running bounds
plus the same state machine, with the change-point arm run on a stated cadence.
`SeriesSource` and `MeasurementStore` are the traits a producer implements;
`evaluate_source` sweeps every series a source holds, and `InMemoryPointStore`
is the reference in-memory conformer.

## Examples

A series is checked before anything computes on it:

<!-- include examples/validate_series.mojo -->

A 25% step after twelve stable points is found at the ordinal where it starts,
and the ANOMALY stays latched on the next evaluation:

<!-- include examples/step_change.mojo -->

Post points one at a time; the running bounds judge each new point against the
points before it:

<!-- include examples/online_monitor.mojo -->

A store is a series source, so what was written sweeps through the detector:

<!-- include examples/store_sweep.mojo -->

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `anomaly`, version 0.1.0
(`mopm.toml`). The library is `src/anomaly/`, its tests are `tests/`. The package has no native archive and
calls no foreign function: it is Mojo over `Int64`, `Float64`, `List`, `Dict` and `String`. The files that are not
sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, where the library and its tests are |
| `mopm.lock` | what `mopm lock` writes (with no registry reachable); the package has no dependencies, so it pins the toolchain only |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure (the branches are the compiler's IR decisions of the library's sources, `:coverage[branches]`); `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source,
a test, `mopm.toml`, `mopm.lock` or `mopm-toolchain.toml`, run `buildrules mojo sync`, commit what it
writes, and build `komira//src/anomaly:lib` on the farm. (The sync writes the toolchain pins,
`mojo_pins.bzl` and `mopm_pins.bzl`, to the directory the `[cells] toolchains` line of `.buckconfig` names:
`tools/build/cells/toolchains/` here.) A test file that `buildrules mojo sync` has not listed is not
run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package
(`mojo-komira-ai.anomaly-0.1.0-mojo1.1.0_0.conda`), which therefore exists only once the tests have passed.
Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:anomaly` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). It also compiles and runs the
README's examples above (`[tests][readme]`) against `:lib`, which `:lib` does not do; the tests are not run again.
