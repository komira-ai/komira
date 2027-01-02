# Platforms: what a target is built for, and where its actions run

Three separate questions decide how Buck2 builds a target. Keep them apart
and the rest of this page follows.

| question | answered by | in komira |
|---|---|---|
| What is this target **built for**? | the **target platform** | the client's own platform (`host`, below), or any registered row with `--target-platforms` |
| **Which tools** build it? | the **toolchain**, chosen by the target platform | `toolchains//:mojo` picks the linux or the macOS Mojo toolchain from the target platform's OS; a package's own static C builds for darwin-arm64 through buildrules; vendored third_party C/C++ is not yet supported in `mojo_package`, and the old rules' C/C++, Rust and protobuf toolchains remain linux x86_64 |
| **Where do its actions run?** | the **execution platform**, chosen by what the toolchain says it runs on | one per (os, cpu): `linux-x86_64`, `linux-arm64` when Linux arm64 workers are configured, and `darwin-arm64` when macOS workers are configured |

## The platform table

A platform is an (os, cpu) pair, and [`table.bzl`](table.bzl) has one row for
each. Everything else is derived from the row: the `platform()` targets in
[`BUCK`](BUCK), the execution platforms and the `[komira_re]` key of each
([`defs.bzl`](defs.bzl)), the toolchains' constraints, zig triple, CPU floor
and runtime library list, the pinned downloads of every toolchain, and the
default platform below. Adding a platform is one row plus its pins.

A row states, all required:

| field | what it is |
|---|---|
| `os`, `cpu`, `constraints` | the constraint values that name the platform; also the `exec_compatible_with` of the tools that run on it |
| `host` | what `host_info()` reports on a machine of this platform; it only SELECTS the row |
| `re_key`, `pool` | the `[komira_re]` key of this platform's worker property set (the value is the client's, never committed), and the pool a client sets it to (`pool=mojo-sized`); every key and every pool is unique to its row |
| `zig_triple`, `unpack_triple` | the zig target of its links (`<arch>-<os>-<abi>.<os floor>`) and of the static tools that unpack archives |
| `static_zig_triple` | the zig target of a static program's link and of the C libraries of its closure (`mojo_binary(static = True)`, [../mojo/static.bzl](../mojo/static.bzl)): on Linux the musl triple of the row's CPU (`x86_64-linux-musl`), with no floor; `none(reason)` on macOS. The C/C++ toolchain compiles for it in the configuration `STATIC_ABI` (the prelude's `abi` at `musl`) adds, which `is_<row>_static` of [../toolchains/BUCK](../toolchains/BUCK) selects on |
| `target_cpu`, `target_features` | the CPU every Mojo compile targets, whatever worker runs it |
| `isa_variants` | the CPU levels libkomira ships at, lowest first: each `isa_variant(name, target_cpu, requires, target_features = [])` with the `/proc/cpuinfo` flags a CPU needs to run it ([`isa_variants.bzl`](isa_variants.bzl)). The first is the floor, the CPU every C object of the row is compiled for; one of them is the row's own `target_cpu` |
| `cache_line_bytes`, `page_bytes`, `features`, `applets` | the cache line and page size of the platform, what it has that tests select on (`epoll`, `erms`, `futex`, `kqueue`, `neon`, `thp`, `ulock`, `x86_simd`), and the utilities a wrapper script may call (a list, or `none(reason)` where a pinned busybox carries them) |
| `golden_config_hash`, `zig_exe_sha256` | the configuration hash of the row's platform (what every output path and action key carries; `pending` for a row with no platform), and the sha256 of the `zig` executable inside the zig archive, which the bootstrap checks after unpacking |
| `object_format`, `runtime_libs`, `os_floor` | `elf` or `macho`; what a built binary loads from the toolchain's `lib/`; the oldest OS it runs on |
| `assets` | every pinned download, by role (`zig`, `zig_next` (0.15.2, the release the build tools are moving to; its archive unpacks into `zig-<arch>-<os>-0.15.2`, the arch first), `mojo_compiler`, `pixi`, `rustc`, `rust_std`, `protoc`, `shellcheck`, `actionlint`, `busybox`, the conda runtime libraries `libgcc`, `libstdcxx`, `libzlib`, the run-time-opened `liblz4` (darwin-arm64 only: macOS ships none), and kcov's source and static libraries `kcov_src`, `kcov_elfutils`, `kcov_zlib`, `kcov_bzip2`, `kcov_lzma`, `kcov_zstd`, [linux-x86_64 only](../toolchains/kcov/README.md), and branch coverage's LLVM 23 packages `llvm_branch_tools`, `llvm_branch_libllvm`, `llvm_branch_libxml2`, `llvm_branch_libiconv`, `llvm_branch_zstd`, `llvm_branch_rt`, [linux-x86_64 only](../toolchains/llvm_branch/README.md)): the name of its `pinned_file`, URL, sha256 and size in bytes, or `none(reason)` where a platform needs nothing |
| `oci_base`, `bundles` | the container base (its manifest, and its blobs' digests and sizes), and whether bundles, OCI images and the launcher are products of this platform (Linux server artifacts) |
| `registered` | `True`: a build key. `False`: reserved |

**The table checks itself when it loads**: a row missing a field or a pin, a
pin that is not an https URL with a 64-digit lowercase sha256 and a positive
`size`, a `pending` pin
in a registered row, two rows sharing a key or a host, an executable pin (`busybox`, `pixi`)
not pinned `executable = True`, `pixi` pinned at two releases across rows, or an `isa_variants` list
that is empty or holds an entry that is not an `isa_variant(...)`, names a variant twice or with a
name that is not a plain path segment, has an empty `target_cpu`, `target_features` that are not
strings, a `requires` that is not sorted, holds a word twice or a word that is not a `/proc/cpuinfo`
flag, has a variant that does not require every feature of the one below and more, has no variant or
more than one variant that is the row's own build, or has a variant other than the row's own build
that sets `target_features` (no variant toolchain passes them yet), fail every package that
reads the table, naming the row and the pin. [`tests//functional/platform_table`](../tests/functional/platform_table/BUCK)
holds the cases, each a table with one defect (the self-test scenario
[`analysis_refusals_platform_table`](../selftest/analysis_refusals_platform_table.zig)
loads them), and
[`check.sh`](../tests/functional/platform_table/check.sh) is test 37 of
`run_tests.sh`. It also checks that each registered row's `golden_config_hash`
is the hash buck2 gives the platform, and that the macOS row's `applets` are
those of [`busybox.sh`](../mojo/darwin/busybox.sh).

Not in the table yet, each with the PR that adds it: the compression-library
source pins (PR 7), the `buck2` binary pin and the unpack-tier `-target` (PR 2),
and `link_driver` (PR 3).

### Limits, and the golden

Every place the build says it builds for one platform only is a **limit**:
a `target_compatible_with` or a refusal. Each is declared at its site by a
`komira-limit:<id>` marker and listed in [`limits.tsv`](limits.tsv) with the
PR that deletes it. The validation `//:limits` (the Zig tool
[`limits_check`](limits/src/limits.zig), so `./buck2 build //...` and the
pull request's check run it) refuses a malformed row, a
`target_compatible_with` with no marker, a marker with no row, and a row with
no marker. The platform table's check (test 37) runs the same tool over the
commit subjects of main and refuses a row whose retiring PR has merged (a
subject contains `native-pr:<n>`), which no build action can read. A PR that
deletes a limit deletes its marker and its row; `never` is only for product
statements (images are a Linux product), including a test whose subject is
one OS's features (the farm capability probe tests the Linux kernel features
the Linux server products' end-to-end tests need).

The **golden** ([`tools/build/tests/golden`](../tests/golden/golden.sh)) is the
zero-execution check for `linux-x86_64`: its configuration, and a hash of the
`buck2 aquery` (command, category, identifier, kind of every action) of eight
targets the build system owns. A PR that must not change what linux-x86_64
runs shows an empty diff of `linux-x86_64.golden`; one that does says so and
regenerates it with `golden.sh gen`.

Rows today:

| row | state | CPU floor | notes |
|---|---|---|---|
| `linux-x86_64` | registered | `x86-64-v3` | the pinned configuration every cached action is keyed by; served by `pool=mojo-sized` |
| `darwin-arm64` | registered | `apple-m1` | served by `pool=darwin-sized`; links through the host's `cc` for now (see the toolchain README); its zig, rustc, protoc and linter pins are recorded for the unpack tier |
| `linux-arm64` | registered | `generic` ARMv8-A with outline atomics | Ampere Altra servers (Neoverse N1) are the main build machines and a Raspberry Pi must run what they build, so the floor is generic ARMv8-A, chosen at run time (outline atomics and dispatch) for anything wider. A tuned `neoverse-n1` build is a later, opt-in variant, not this row. A build key: it has a `platform()` target, and an execution platform when `[komira_re] linux_arm64_properties` names workers (served by `pool=linux-arm64-sized`). No toolchain states it as a target or an execution platform yet, so a target built for it is incompatible: the Mojo, C/C++, Rust and protobuf toolchains, and a carrier of the applets (no upstream static aarch64 busybox exists), come with the toolchain PRs that follow |

## Target platforms

[`BUCK`](BUCK) declares one `platform()` per registered row, each an OS and a
CPU and nothing else, and `host`:

| platform | constraints | used |
|---|---|---|
| `host` | an alias of the row `host_info()` selects | the default target platform of every target (`[parser]` in `.buckconfig`): the client's own |
| `linux-x86_64` | `prelude//os/constraints:linux`, `prelude//cpu/constraints:x86_64` | on a Linux x86_64 client, by default; anywhere with `--target-platforms komira//tools/build/platforms:linux-x86_64` |
| `linux-arm64` | `prelude//os/constraints:linux`, `prelude//cpu/constraints:arm64` | on a Linux arm64 client, by default; anywhere with `--target-platforms komira//tools/build/platforms:linux-arm64` |
| `darwin-arm64` | `prelude//os/constraints:macos`, `prelude//cpu/constraints:arm64` | on a macOS arm64 client, by default; anywhere with `--target-platforms komira//tools/build/platforms:darwin-arm64` |

`host` is an alias, so the label, configuration and output paths of a Linux
x86_64 client's build are `linux-x86_64`'s own, unchanged. It supplies no tool,
path or flag: a machine is only ever used to pick a row. On a machine no
registered row matches (a macOS x86_64 machine, for example), analysing `host`
fails naming why, and stating `--target-platforms` still works from it.
Building for another OS or CPU stays explicit.

A target that only makes sense on one OS says so with
`target_compatible_with`; a wildcard build for the other platform skips it
rather than failing.

## Toolchains

A rule takes its tools from a toolchain target (`toolchains//:mojo`,
`toolchains//:cxx`, ...; see [the toolchain README](../toolchains/README.md)).
Each toolchain is hermetic: every tool it runs is a pinned download, never
something found on the machine running the action. `toolchains//:mojo` is a
`select` on the target platform's OS, so a linux target gets the linux
compiler closure and a darwin target the macOS one.

A toolchain also states, in `exec_compatible_with`, the OS and CPU of the
machine its actions need: the linux toolchains state
`LINUX_X86_64`, the macOS Mojo toolchain `DARWIN_ARM64` (both in
[`defs.bzl`](defs.bzl)). That statement binds every target using the
toolchain, and it is the only thing any rule says about where an action
runs. Targets that only unpack or copy files, including the macOS
toolchain's files, and the build tools (zig, the launchers, the lints), state
`TOOL_EXEC` themselves: the platform the build tools run on. It is
`LINUX_X86_64`, except for a build that runs every action on a Mac
(`[komira] execution = local` on a macOS arm64 client, whose only execution
platform is `darwin-arm64`), where it is `DARWIN_ARM64`: `:busybox` is then
[`busybox.sh`](../mojo/darwin/busybox.sh), `:zig`, `:zig_next` and the linters
are the darwin-arm64 row's pins, and `zig_exe`, `zig_test` and
`zig_bootstrap_exe` default their `target` to that row's `unpack_triple`.
With remote execution (whatever the client's own platform) `TOOL_EXEC` is
`LINUX_X86_64`, so no action key changes. Linux-only products (kcov, the LLVM
branch-coverage tools, the Linux Mojo compiler) state `LINUX_X86_64`.

## Execution platforms

An execution platform is a place actions can run: a configuration plus an
executor (this machine, or a remote-execution service with a property set).
komira registers **one per (os, cpu)**, under the label and with the configuration
of the target platform of the same name. A tool built to run inside an
action is therefore configured exactly like a target built for that platform.

For each target, Buck2 takes the first registered execution platform that
satisfies the target's `exec_compatible_with` (its own and its toolchains').
In practice: everything linux runs on `linux-x86_64`; the compiles, gated
tests and run checks of a darwin target run on `darwin-arm64`.

The build rules say nothing about worker pools, worker sizes or NUMA
placement. Which machine of a remote service runs an action is the
service's decision, made from the one property set of the platform (a
service that learns each action's memory size, for example, places it by
that). Multi-NUMA and performance runs are not part of the build graph;
they run on reserved hardware outside it.

To see what a target got, and why the others were skipped:

```sh
buck2 audit execution-platform-resolution //tools/build/examples:hello
```

[Test 10](../tests/README.md#10-execution-platforms) pins the resolution of
the examples and the toolchain targets, and
[test 12](../tests/README.md#12-action-platforms) that every action really
ran with the linux property set.

## Local or remote

[`default/BUCK`](default/BUCK) calls `komira_default_execution_platforms`
([`defs.bzl`](defs.bzl)), which registers one of two sets:

- **Local (the default).** When `[komira_re]` names no property set,
  `komira_local_execution_platforms` registers the row that matches this
  host (`linux-x86_64` on a Linux x86_64 machine) with a local executor only:
  every action runs on this machine, with no remote cache. A host no
  registered row matches is refused, naming why. On a Mac it registers
  `darwin-arm64`, but every toolchain action that unpacks is still a Linux
  x86_64 binary, so a darwin target does not build there until the unpack
  tier has a darwin row of its own.
- **Remote.** When `[komira_re]` names the property set of this client's own
  platform, it registers exactly what `komira_execution_platforms` registers
  from it (below): that platform's pool, and every other platform that names
  one.

**Where actions run is decided by the platform a build defaults to, which is
the client's own.** With `execution = auto` (the default):

| `[komira_re]` names | a build with no `--target-platforms` runs |
|---|---|
| nothing | on this machine, for this machine's platform |
| this machine's platform's key (`linux_x86_64_properties` on Linux x86_64, `linux_arm64_properties` on Linux arm64, `darwin_arm64_properties` on a Mac) | on that platform's remote pool |
| only ANOTHER platform's key | on this machine; the other key is read only by a build that states that platform with `--target-platforms`. It never sends host-platform work to the wrong pool, and never fails |

So a Mac with the Mac pool configured builds on the Mac farm, a Linux x86_64
machine with the Linux pool builds on the Linux farm, and a contributor with
no configuration builds on their own machine. A machine no registered row
matches cannot run locally, so any property set there selects remote.

`[komira] execution = local | remote` (or `-c komira.execution=...` on one
command) overrides the choice, and `remote` requires this client's own
platform's key. `auto` also refuses a checkout whose `[buck2_re_client]` names
a service but whose `[komira_re]` names no property set at all.

Both sets register the same labels and
configurations, so a target's output paths and commands are the same either
way: a remote action's digest does not depend on whether local execution
exists. What a local action does and does not guarantee is in
[DEVELOPMENT.md](../../../DEVELOPMENT.md#what-a-local-build-guarantees).

## Remote workers

`komira_execution_platforms(name, linux = None, darwin = None)`
([`defs.bzl`](defs.bzl)) registers one remote execution platform per (os, cpu),
given the exact REAPI platform property dict every action of that OS
carries. Every platform it registers runs remotely only (local execution
disabled), reads the remote cache, and uploads no results of its own.

A standalone checkout reads those sets from `[komira_re]` in
`.buckconfig.local` ([`.buckconfig.local.example`](../../../.buckconfig.local.example)):

| `[komira_re]` key | execution platform | required |
|---|---|---|
| `linux_x86_64_properties` | `linux-x86_64` | one of the two, for remote execution |
| `darwin_arm64_properties` | `darwin-arm64` | one of the two; needs `darwin_macos_hosts` as well |
| `linux_arm64_properties` | `linux-arm64` | optional: the workers of Linux arm64 actions; must differ from the linux x86_64 set |
| `darwin_macos_hosts` | (the macOS hosts a compile may run on) | with `darwin_arm64_properties` |
| `macos_library_dirs` | (not komira's: buildrules' macOS test runs) | optional, only with `darwin_arm64_properties`: absolute directories, separated by `:` or spaces, a macOS test run searches for a library it opens by its bare name |

Each property value is comma-separated `key=value` pairs matching what the
service routes on, e.g. `pool=mojo-sized`. The macOS set must differ from the
linux one, so a macOS action can never match a linux worker. A platform with
no set is not registered, so its actions cannot run remotely. Keys of the
earlier layouts (`linux_properties` and `darwin_properties`, which named a
platform by its OS alone, and the per-class `light_properties`, `mojo_compile_properties`,
`mojo_compile_multi_numa_properties`, `darwin_mojo_compile_properties`) are
refused at load, naming their replacement. A repository using komira calls
the same macro with its own sets, written inline or read the same way
([tools/build/README.md](../README.md#using-komira-from-another-repository)).

Two details keep action digests portable:

- **Registration order.** A target that states no execution constraint gets
  the first platform, so `linux-x86_64` comes first, then `linux-arm64`,
  and `darwin-arm64` last: a platform added later must never become the
  first match of an action that states no OS or CPU.
- **Platform names.** Each registered platform is named after the target
  platform whose configuration it uses (`komira//tools/build/platforms:linux-x86_64`),
  not after the target that registers it. The name keys the configuration of
  every exec dep, and so appears in their output paths; naming it this way
  keeps the digests of a mounting repository equal to a standalone checkout's.

## macOS

`darwin_arm64_properties` registers the `darwin-arm64` execution platform; it
needs `darwin_macos_hosts` too, since a macOS host's SDK and tools are not
inputs of the action. Setting up the workers is in
[the toolchain README](../toolchains/README.md), "macOS".

`darwin_arm64_loopback_properties` (optional) is the pairs a macOS job adds
to that set to bind and connect Unix sockets below its own directory, which
the farm's macOS sandbox otherwise refuses. With it, a second macOS execution
platform, `darwin-arm64-loopback` (the `darwin-arm64` configuration with the
`mac_loopback` constraint), is registered after the first, with the merged
set. A pair may only add a key: one the workers' set already names is
refused. Only a Mojo library that says `access = ["loopback"]`
(../mojo/access.bzl) runs there. A local build on a Mac registers the same
platform locally. buildrules' twin of it, `buildrules//platforms:macos_aarch64_loopback`,
where a `mojo_package(access = ["loopback"])` places its macOS test runs and its
gated library, is registered with it and gets its executor
([`with_buildrules.bzl`](with_buildrules.bzl), `extra_darwin_loopback`).

buildrules reads every `[buildrules_re]` key from the root cell's configuration (komira's own `.buckconfig` when
komira is built standalone), and besides `macos_aarch64_properties` its Mojo rules read more keys; the committed
`.buckconfig` points each at `[komira_re]` (`$(config ...)`, no value committed): `darwin_macos_hosts` (the hosts
a macOS Mojo compile may run on; a macOS Mojo target fails analysis without it), `macos_library_dirs` (the
directories a macOS test run searches, before `/usr/local/lib:/usr/lib`, for a library it opens by its bare name,
such as `liblz4`; empty leaves dyld's defaults) and `macos_loopback_properties` (the pairs of
`darwin_arm64_loopback_properties`: a `mojo_package(access = ["loopback"])` built for macOS fails analysis naming it
when it is unset beside the macOS workers). In a repository that mounts komira as a cell, the root cell's
`.buckconfig` names them: `$(config ...)` is read in the cell that holds the line.

### A build that runs every action on a Mac

`[komira] execution = local` on a macOS arm64 client registers `darwin-arm64` as the only execution platform, and
buildrules' rules need their own platform beside it: `execution_platforms_plus` ([`with_buildrules.bzl`](with_buildrules.bzl))
adds `buildrules//platforms:macos_aarch64`, which runs on this machine, and does not add
`buildrules//platforms:linux_x86_64`, whose actions would otherwise run on the Mac under a linux label. With komira's
linux platform first, buildrules' linux platform is added as before (and buildrules' macOS platform too when macOS workers
are configured). `extra_platform_kinds` decides this from the registered labels; the load-time cases of
`tests//functional/darwin` check it.

buildrules has to be told as well, in `.buckconfig.local`:

```ini
[komira]
  execution = local
[buildrules_re]
  mode = local
```

`mode` is not passed through from `[komira]`: komira's `auto` is no buildrules mode, so the line is written out. Leave
`[komira_re] darwin_macos_hosts` empty: komira passes it through to buildrules, and with no host named a local macOS
compile names the host `local`, which skips the host-identity comparison (the compile runs on the machine that runs
Buck2). Naming hosts with `mode = local` is the farm's behaviour. `[buildrules_re] local_host` (analysis of another
machine's placement, never for building) is not passed through.

Unproven: komira has never been built on a Mac. What is checked is the Linux side: Linux action keys, and, with the host
faked as macOS arm64 and `komira.execution=local`, that configuration (cquery and analysis, no action) picks
`darwin-arm64` and `macos_aarch64` and no linux node. Nothing here shows that a Mac compiles or tests a komira package;
the first build on a Mac will meet whatever the machine's /bin, /usr/bin, C driver and SDK do differently.
