# Packaging

Rules that turn a `mojo_binary` into something you can ship: a relocatable
bundle, a reproducible tarball of it, and an OCI image.

`load("@komira//tools/build/package:defs.bzl", "mojo_bundle")`

```python
mojo_bundle(
    name = "hello_bundle",
    binary = ":hello",              # a mojo_binary
    version = "0.1.0",
    data = {"share/greeting.txt": "greeting.txt"},
)
```

A bundle is a directory holding a program and everything it needs besides
glibc (2.34 or later) and the kernel. Package formats are built from it.

```
bin/hello                                 launcher
bin/<helper>                              the binary's `helpers`, if any
lib/glibc-hwcaps/x86-64-v3/libhello.so    the program
lib/                                      Mojo runtime, C++ runtime
share/                                    data
VERSION                                   name, version, platform, CPU level
SHA256SUMS                                every other file
```

`bin/hello` is a small C launcher built for the baseline x86-64 ISA, so it
starts on any x86-64 CPU. It reads the CPU's x86-64 level the way glibc's
loader does (cpuid, and whether the OS saves the AVX and AVX-512 registers).
Below the level the program was compiled for (the toolchain's `target_cpu`)
it prints one line and exits 126 (not 1, so a supervisor can tell a wrong
CPU from a failing program), before loading anything:

```
hello requires an x86-64-v3 CPU (Haswell or newer)
```

Otherwise it loads `libhello.so` by name. The loader looks in the launcher's
run path, `$ORIGIN/../lib`, and in the `glibc-hwcaps/x86-64-v<N>/`
directories under it that the CPU supports, so builds for other levels can
sit next to this one. If the library cannot be loaded the launcher prints
the loader's error and exits 127; when the file is in the bundle but the
loader did not search its `glibc-hwcaps/x86-64-v<N>/` directory (glibc older
than 2.33, or hwcaps masked with `GLIBC_TUNABLES` or `--glibc-hwcaps-mask`),
it says so. The run paths are `DT_RUNPATH`, so `LD_LIBRARY_PATH`, which the
loader searches first, can put a different `libhello.so` or runtime library
in place of the bundle's; that is accepted and checked ([bundle.sh](../tests/functional/bundle.sh)
`loader`). The launcher then calls the program's C entry point
`komira_main`, which runs `main` through the same standard-library function a
Mojo executable uses: arguments, environment, output and exit status are
those of the executable (tests//functional/bundle_parity compares the two).
`lib<name>.so` has run path `$ORIGIN/../..`, the bundle's `lib/`. Every run
path is relative to its file, so the bundle runs from wherever it is copied
and through a symlink. A program finds its data through `/proc/self/exe`:
`<its directory>/../share`, and a helper program (a `mojo_binary`'s
`helpers`, [helpers.bzl](../mojo/helpers.bzl)) in `<its directory>`, as it
does in the binary's runnable directory. The runtime libraries in `lib/` are the vendor's
files, unchanged, and keep the vendor's run paths; [bundle_expected](../tests/functional/bundle_expected)
lists every run path in the bundle.

The bundle is built by copying files with fixed modes (0755 for `bin/`,
0644 otherwise); `VERSION` holds no time or revision, so the same sources
give the same bytes (checked across two uncached builds).

`[test_launcher]` is the launcher built with a test hook: it judges the
made-up CPU named by `$KOMIRA_TEST_CPU` (see [`cpu_models.h`](launcher/cpu_models.h))
instead of the real one. It exists for checks and is never part of a
bundle; the shipped launcher has no override.

A program built as `[shared]` is compiled from a generated file next to its
main module, which imports `main` from it; the main module's file name must
therefore be a Mojo identifier. Only linux x86_64 bundles are built today: `mojo_bundle`,
`bundle_tarball`, `oci_tree`, `oci_image` and `oci_image_check` are compatible with linux
x86_64 only (limit `image-linux-x86-64-only`), so a darwin-arm64 build skips them.

## Package formats

Each format is a rule over a bundle that produces files; nothing is pushed
or published by the build.

```python
load("@komira//tools/build/package:defs.bzl", "bundle_tarball", "oci_image")

bundle_tarball(name = "hello_tarball", bundle = ":hello_bundle")
oci_image(name = "hello_image", bundle = ":hello_bundle", repository = "komira/hello")
```

- `bundle_tarball` writes `hello-0.1.0-linux-x86_64.tar.gz`, the bundle under
  `hello-0.1.0/`.
- `oci_image` writes an OCI image layout directory (`hello_image.oci/`): the
  layers of a base image, then one layer holding the bundle at `/opt/hello/`,
  with entrypoint `/opt/hello/bin/hello` and platform linux/amd64.
  `[docker_archive]` is the same image as one tar for `docker load`, and
  `[digest]` a file holding the image manifest digest. The image is named
  `<repository>:<bundle version>`, so

  ```sh
  docker load < "$(buck2 build '//tools/build/examples:hello_image[docker_archive]' --show-full-simple-output)"
  docker run --rm komira/hello:0.1.0
  ```

  `[release]` is the image as a release set holds it: a directory with the
  layout (`hello_image.oci/`) and the artifact manifest, `manifest.json`
  (type `OCI`, `file` the layout directory, `sha256` the hex of `[digest]`,
  and as the name the bundle's program for an image of a bundle, or the last
  segment of `repository` for an image of a tree: one tree can make several
  images). A BUILD step copies it into the release directory
  (`--out <release_dir>/<name>`). The
  name must be an artifact name (`[a-z][a-z0-9_]*`): it is never rewritten,
  so a repository such as `komira/oci-check` (a hyphen) makes a valid image
  whose `[release]` fails to build, naming the image and its repository.

`[layers]` is the digest of each layer of the image manifest, one per line,
in order: the base's layers, then the one the build adds. It is read from the
manifest by [`oci layers`](oci/README.md), which also refuses an
image whose Entrypoint is not a regular file with mode 0755 in the added
layer; it is part of every image's default output.

An image can instead add a tree laid at `/`, made by `oci_tree` from
bundles and files at paths, with an explicit entrypoint (a bundle's program
can be given another name in it with `mojo_bundle`'s `program`):

```python
load("@komira//tools/build/package:defs.bzl", "mojo_bundle", "oci_image", "oci_tree")
load("@komira//tools/build/package:oci_check.bzl", "oci_image_check")

mojo_bundle(name = "tool_bundle", binary = ":tool", program = "tool", version = "0.1.0")
oci_tree(
    name = "tree",
    bundles = {"app/": ":tool_bundle"},          # /app/bin/tool, /app/lib/...
    files = {"bin/sh": "//tools/build/toolchains:busybox"},
    version = "0.1.0",
)
oci_image(name = "image_unchecked", tree = ":tree", entrypoint = "/app/bin/tool", repository = "example/tool")
oci_image_check(
    name = "image",
    image = ":image_unchecked",
    entrypoint = "/app/bin/tool",
    executables = ["bin/sh"],
    files = ["etc/ssl/certs/ca-certificates.crt"],
)
```

No path of an `oci_tree` may be inside another (a file at `app/bin/tool`
would replace the bundle's program), and modes are 0755 for directories and
files with an exec bit, else 0644; the kcov guard reads the whole tree before
it is packed. The tree is laid out by the Zig tool
[`oci tree`](oci/README.md), which refuses the paths (naming each
reason) and so fails the build; its unit tests, welded to it, hold the
refusals to known paths. The image of a tree is written by `oci
image`. `oci_image_check`
([`oci_check.bzl`](oci_check.bzl), running
[`oci check`](oci/README.md)) reads the
built image back in a build action and is that image with the check's output
added to its default output, each sub-target and each sub-target of those
(`[release][manifest]`), so the image cannot be built
through it unless: the config's Entrypoint is exactly the one named; it and
each of `executables` is a regular file with mode 0755 in the image's
filesystem (layers applied in order; a whiteout removes its path and
everything under it, an opaque whiteout every child of its directory from the
layers below; symbolic links followed);
each of `files` is a non-empty regular file there; `[layers]` is the
manifest's layers in order; and the added layer changes the type of no base
entry (a directory over a base symlink such as `bin -> usr/bin` would hide
what the link reaches). With `expect_red = "<text>"` an `oci_image_check` is
a negative case of the check, which builds only while the check is red naming
`<text>` (the cases in [`oci/BUCK`](oci/BUCK)). The
komira base image is built this way:
[`packaging/images/base`](../../../packaging/images/base/README.md).

The base image is `komira//tools/build/toolchains:distroless_base` (distroless base-debian12,
which has glibc, CA certificates and no shell), declared with `oci_base`: the
digest of its linux/amd64 manifest, that manifest's bytes checked in, and one
pinned download per blob. A base is pinned by digest only: `oci_base` fails
unless the manifest, the config and each layer is a `sha256:<64 hex>` digest,
so a tag is refused (`oci_base_refusals`, the same check as a function a
load-time case can call). The packing action does not use the network: it
takes no URLs, reads only those files and refuses unless the manifest hashes to its
digest and names exactly the downloaded blobs.

Both formats of a bundle are written by `komira_pack` ([`komira_pack.zig`](pack/komira_pack.zig)), a
static executable built by the pinned zig and run with no shell. It holds
its output in memory until it exits, up to about three times the bundle's
size at peak, which sets the size of bundle a worker can pack. The
bytes
depend only on the bundle and the base: tar entries are sorted, with
directories listed, mtime and uid/gid 0 and modes 0755/0644; gzip headers
carry no time; JSON keys are sorted and every timestamp is
1970-01-01T00:00:00Z. Two uncached builds give the same tarball and the same
image digest ([bundle.sh](../tests/functional/bundle.sh)), and `docker run` of the loaded image prints
the greeting ([formats.sh](../tests/functional/formats.sh)).

## kcov is never packed

kcov ([`toolchains/kcov`](../toolchains/kcov/README.md)) is GPL-2.0 and a
build-only tool (the licence decision is recorded in [kcov's
README](../toolchains/kcov/README.md#licences)), so no published artifact may
hold it. Every package format runs `pkg_act kcov-guard`
([`act/kcov_guard.zig`](act/kcov_guard.zig)) over what it packs, as a build action whose output its published files depend on
([`kcov_guard.bzl`](kcov_guard.bzl)). The guard refuses a file whose sha256 is
`KCOV_BIN_SHA256` or whose bytes contain `KCOV_USAGE_LINE`, `Usage: kcov
[OPTIONS] out-dir in-file [args...]`, the two constants of
[`toolchains/kcov/identity.bzl`](../toolchains/kcov/identity.bzl). The
message names the target and each refused file by its path in the package.
kcov carries no `kcov v42` to search for (it prints `kcov %s` with the string
`v42`), and the usage line is one string literal of its source, contiguous in
every build of it.

The guard depends on no kcov target: a package build never builds kcov,
never compiles its source, and is not blocked by a kcov that fails to build or
a kcov pin that breaks. What holds the constants to the real binary is on the
kcov side: `//tools/build/toolchains/kcov:kcov_identity`, which gates `:kcov`,
fails when the built `bin/kcov` has another sha256 or lacks the line, naming
the constant to update. Between such a change and the update, the guard
refuses kcov by its usage line alone.

| format | what the guard reads | what waits for it |
|---|---|---|
| `mojo_bundle` | every file of the bundle | the bundle target (`[kcov_guard]` is built with it) |
| `bundle_tarball`, `oci_image` | the bundle, through the bundle's guard; a tree (`oci_tree`), through the tree's guard | the `komira_pack tar`, `komira_pack oci` and `oci image` actions |
| `conda_package` | every file `komira_pack conda` copies in: the `.mojoc`, the README, the licence files | the copies behind `[default]` and `[release]` (`[kcov_guard]` is the marker) |

The image's base layers (the pinned distroless blobs) and the files the
packers generate (`VERSION`, `SHA256SUMS`, the conda JSON) are not read: they
hold no file a build put there. `komira_pack conda-check` refuses any member
of a package's pkg tar other than the `.mojoc` and the README, so the guard's
list is the package's content. The metapackage (`release_set.bzl`) carries
only komira's `LICENSE` and is not guarded.

The guard reads whole files, following symlinks. It does not open an archive
or a compressed stream inside the package (a `.tar.gz`, `.zip` or `.xz` in a
bundle's `data` that holds kcov is accepted), and it does not know the files
kcov writes when it runs: its preload library (`libkcov_sowrapper.so`, which
`bin/kcov` carries inside it and which holds no usage line) and its report
directories. Keeping those out is review's job.

The sha256 is that of the one kcov komira builds (its pin, for
linux-x86_64); a kcov built otherwise (another version or CPU, patched or
stripped) is refused by the usage line alone.

`:kcov_guard` (`pkg_act`) is gated by the validation `:kcov_guard_cases`, so
any build that packs anything also runs the guard on known inputs (15 cases),
and fails if one gets the wrong answer. The cases need no kcov: a fixture
file stands for `bin/kcov`, and its sha256, written into the tool, is the
one they pass. Refused: a sha256 one digit short or in upper case, and an
empty line, before any file is read; the fixture renamed (by its sha256, as a
directory's file, as a file and under a destination path; the fixture holds
no usage line, so only the sha256 can refuse it); a file holding the usage
line after the fixture's bytes, and the line between NUL bytes (by the
line); two offenders named together; a symlink to the fixture and one to a
directory holding it (under the link's name). Accepted: near misses of the
line, the line split by a NUL or a newline, and the fixture with one byte
more. Three of the cases run the guard through its command line in its own
process, as the package rules do (the fixture's copy refused by the sha256,
the embedded line refused by the line, the near misses accepted, `<out>`
written only then), so a sha256 or line read from the wrong argument is red.
Planted, red: the sha256 comparison broken (`copy_in_dir: guard exited
0, want 1`), `KCOV_USAGE_LINE` shortened to `Usage: kcov` (`near_misses:
guard exited 1`) or emptied (`the fixture holds the usage line`); the
`guard` mode reading its line with a character added (`cli_line: guard
exited 0, want 1`) or a sha256 other than its argument (`cli_sha: guard
exited 0, want 1`). On the
examples: `hello_bundle` given
`data = {"share/kcov": "//tools/build/toolchains/kcov:kcov[bin]"}` (the only
state in which a package build depends on kcov) fails `share/kcov is kcov's
bin/kcov (sha256 57243a23...)`, and neither the tarball nor the image is
packed; a data file holding the usage line fails `share/marker.txt holds
kcov's usage line`, while one holding only near misses of it builds; a conda
package given `bin/kcov` as a licence file and a README holding the line
fails naming `info/licenses/KCOV` and `share/doc/encoding/README.md`.

## Conda packages

`conda_package` ([`conda.bzl`](conda.bzl)) packages a Mojo library as a `.conda`
for linux-64: one file, `lib/mojo/<name>.mojoc`, where the compiler already
looks. The `mojo_library` macro declares it (`<name>_conda`) for every library,
so nobody writes one and no list of names lives in the build.
`komira_pack conda` writes the zip, the two tars and the JSON into a directory
(the `.conda`, `manifest.json` in the artifact-manifest format, whose
`metadata` names the `metadata.json` next to it),
`komira_pack conda-meta` writes the metapackage from the members' manifests, and
`komira_pack conda-check` reads either back and refuses what is wrong; nothing is
uploaded, and an uploader reads only the `[release]` sub-target, which exists only
after the release check (stamped, with its source commit) passed. The name, the run
requirements, the subdir and the version are derived, a library that cannot be
packaged keeps a target that builds as a refusal, and the bytes are reproducible.

`komira_pack program-conda` and `komira_pack program-archive` ([`pack/program.zig`](pack/program.zig))
package a program the same way: `bin/<program>`, its runtime libraries in
`lib/<program>/` and its documents in `share/doc/`, as a conda package
(requiring the platform guard and `__glibc`, no compiler) and as a `.tar.gz`
under the top directory `<program>/` with its manifest and metadata.
They refuse an executable whose `DT_RUNPATH` lacks `$ORIGIN/../lib/<program>`,
a `DT_NEEDED` that is neither packed nor one of the C library's, and a glibc
symbol version above the floor. `komira_pack archive-install --dir D --prefix P`
unpacks a program archive no further than the size its metadata's `files` rows
add up to (a row without a `size`, from an archive written before rows carried
one, counts as the largest file the packer reads), holds it to those rows
(sha256, and size when given), and writes it into
`P.partial`, renamed to `P` once complete: `P` must be absent or empty, and a
refused install leaves neither.

[`system_libs.bzl`](system_libs.bzl) maps each system library a package may open
at run time (by soname) to the conda-forge requirement of the package that ships
it. A
library declares the sonames it opens (`mojo_library(dlopen = [...])`), and its
package requires each one's row, byte for byte
([packaging/conda/README.md](../../../packaging/conda/README.md#a-library-that-opens-a-shared-library-at-run-time)).

With coverage on (`-c komira.coverage=true`), both copies of a conda package
(its default output and `[release]`) also wait for the library's coverage runs
and its coverage gate, which the library hands over in its
`MojoCoverageGateInfo` ([The build gate](../coverage/README.md#the-build-gate)):
what ships is the one target a library's coverage blocks, a refused package
included, and the library and its dependents build whatever their coverage. That
wiring is checked without the switch: a conda package returns `CondaJoinInfo`,
the command lines of its two copies, and
`tests//functional/coverage:conda_gate` (and `:conda_gate_ledger`, for a package
given a `coverage_gate`) fail at analysis unless both wait for every coverage
marker of a fixture library whose coverage is on whatever the switch says. A
bundle, a tarball and an OCI image do not wait for the coverage of the
libraries their program is built from.

`conda_release_set_check` ([`release_set.bzl`](release_set.bzl); the target
`:release_set_check` in [`BUCK`](BUCK)) builds the stamped release path without a
release's `-c komira.package_*`, in any build that includes it (`buck2 build //...`
and the per-change check's unit that holds it). It packages each library of the
release set ([`release_set.txt`](release_set.txt)) with the fixed test stamp of
`conda_package_test_stamped` in [`conda.bzl`](conda.bzl): build number 999999999,
a made-up source commit whose first 8 hex are `7e57c0de` (no 8-hex slice of it
repeats another or is `00000000`), commit time 86400000 ms. No release carries
it. A library whose `mojo_library` declares `native` is given that same target
in the check's `native` dict (library label to `native` target), as the macro
gives it to `<lib>_conda`; the package rule refuses a native library missing
from the dict, and the macro refuses a key not in `libs`. The target builds
each package's `[release]` (so its `[release_check]` runs) and runs `komira_pack conda-meta --name komira_all` over those manifests. It
fails the build in these cases:

- a member or the metapackage does not carry build string `h7e57c0de_999999999`
  (written out, not derived from the commit) in its file name and manifest, or
  the stamp at the top level of its metadata.json; the message names the package;
- the metapackage does not require a member at its version and build string; the
  message names the member;
- a member's metadata.json requires, at the set's version and build string, a
  member listed after it; the message names both. The `release_order_*`
  targets in [`BUCK`](BUCK) run this check over the fixtures in
  `release_order/` and must pass first;
- a member packages no README, or its README holds no example (a ```` ```mojo ````
  or ```` ```mojo module ```` fence, as the README examples tool's `generate --links refuse`
  reads it; the check is that tool's `release-check`). The `release_readme_*` targets in [`BUCK`](BUCK) run this
  check over the fixtures in `release_readme/` and must pass first;
- `komira_pack conda-check --kind metapackage --require-stamped true` refuses the
  metapackage;
- its `libs`, its metapackage name, or the `--license`, `--summary` and `--home`
  it gives conda-meta differ from [`release_set.txt`](release_set.txt).

`release_set.txt` copies the metapackage of `release/artifacts.textproto` (its name, members, license, summary and
home); the stamp check holds `release_set_check` to the file. Not covered: the macro's
reading of `-c komira.package_*` (these packages are given the test stamp), that
a member's requirement on another member is at the set's version and build
string (the packer writes it so; the order check reads only requirements that
are), and agreement across members beyond the stamp.
[`list_conda_targets.sh`](list_conda_targets.sh) prints the package targets. The layout,
the version scheme and the metapackage: [packaging/conda](../../../packaging/conda/README.md). The version
a release carries comes from [`release_version.sh`](release_version.sh).

## The Python wheel

`wheel_file` ([`wheel.bzl`](wheel.bzl)) writes a Python wheel of the files it is
given, with METADATA made from its attributes, and refuses to write one that
would be wrong for the platform it is tagged for. `komira_wheel`
([`wheel/main.zig`](wheel/main.zig)) is the writer and its read-back check, a
static executable run as build actions: no shell, no Python, nothing from
`third_party/python`. It is generic: the package's own wheel target is declared
with the package, not here; the targets here are fixtures.

| attribute | METADATA, or what it does |
|---|---|
| `distribution` | `Name` (normalised: lowercase letters, digits, single `-`), and the file name `<dist>-<version>-<tag>.whl` |
| `summary`, `readme` | `Summary`, and the body (the README, Markdown: `Description-Content-Type: text/markdown`) |
| `requires_python`, `requires_dist`, `classifiers`, `project_urls` | `Requires-Python`, `Requires-Dist` (in order), `Classifier`, `Project-URL` |
| `license_expression`, `license_files` | `License-Expression` and a `License-File` per file, the files at `.dist-info/licenses/<name>` (PEP 639); default the root's `LICENSE` and `NOTICE`. A `License ::` classifier beside the expression is refused (PEP 639 forbids the pair) |
| `files`, `executable` | `{path in the wheel: file or directory}` (a directory adds every file under it), written 0644, or 0755 for the paths `executable` names (shared libraries) |
| `platform` | the row of [tools/build/platforms/table.bzl](../platforms/table.bzl) the wheel is for (default `linux-x86_64`); the tag is `wheel_tag` of it |
| `os_floor` | the floor the tag promises, when it is above the platform row's `os_floor`: a wheel carrying a vendor's library that needs a newer glibc names it (`glibc-2.35`); unset, the row's |
| `max_glibcxx`, `max_cxxabi`, `external_needed` | the bounds and the outside libraries of the library checks below |

What the rule fixes, so no BUCK file states it:

- **The tag** comes from the platform row: `py3-none-manylinux_<glibc floor>_<arch>`
  for a Linux row (`x86_64`, or `aarch64` for `arm64`) and
  `py3-none-macosx_<major>_<minor>_arm64` for macOS, with the row's `os_floor`,
  or the wheel's own `os_floor` when it raises the floor. linux-x86_64 gives
  `py3-none-manylinux_2_34_x86_64`; komira's wheel sets `glibc-2.35` and is
  `py3-none-manylinux_2_35_x86_64`. The package loads its
  library with ctypes, so it is `py3-none`. A wheel with a native library is
  never `any`. Root-Is-Purelib is false, Wheel-Version 1.0, Metadata-Version 2.4.
- **The version** is the stamp's, the one the release set uses:
  `-c komira.package_stamp=<N> -c komira.package_commit=<sha> -c komira.package_timestamp_ms=<ms>`
  gives `0.1.<N>`, a PEP 440 final release. N is the first-parent commit count
  (`release_version.sh`): the same on every runner for one commit, and a
  documentation-only commit does not raise it. With none of the three, the wheel
  is `0.0.0`, an unstamped development wheel. Any other mix fails the build,
  naming what is missing. This is not the `<compiler version>.post<N>` of
  [packaging/conda/README.md](../../../packaging/conda/README.md), which would
  call komira 1.0 and tie its version to the Mojo compiler's: the wheel is
  komira's own release, and it carries the Mojo runtime it was built with
  instead of requiring one (its one `Requires-Dist` is pyarrow).
- **Reproducible bytes**: members sorted bytewise, then the dist-info's METADATA,
  WHEEL, licences and RECORD (sha256 in urlsafe base64 without padding, RECORD
  last); every member dated with the commit time (1980-01-01 unstamped); modes
  0644 and 0755 only; no extra fields; each member deflated by the packer's
  `deflate.zig` when that is smaller. A second action writes the wheel again
  from the same inputs staged at another path (`[twin]`), and the check refuses
  the wheel unless the two are the same bytes.

The library checks ([`native_policy/policy.zig`](native_policy/policy.zig)) read every ELF
member ([`native_policy/elf.zig`](native_policy/elf.zig), through its program headers, so a
stripped library reads the same). A refusal names its check:

- `glibc`: the highest `GLIBC_` version it needs is at most the tag's glibc
  (`GLIBC_PRIVATE` is refused);
- `glibcxx`, `cxxabi`: the highest `GLIBCXX_` and `CXXABI_` versions are at most
  `max_glibcxx` and `max_cxxabi`, and with one unset, none may be needed. The
  package's own target sets them from the measured needs of libkomira;
- `runpath`: every `DT_RUNPATH` and `DT_RPATH` entry is `$ORIGIN` or under it;
- `needed`: every `DT_NEEDED` is a member of the wheel (by file name), a system
  library of the manylinux list (libc, libm, libdl, libpthread, librt, libstdc++,
  libgcc_s, the dynamic loader), or in `external_needed`;
- `external`: no member is a library of `external_needed`, the sonames another
  package provides. komira's wheel names none: it carries the Mojo runtime
  (libMSupportGlobals, libAsyncRTRuntimeGlobals, libKGENCompilerRTShared,
  libLLVMSupport);
- `platform`: an ELF member only in a manylinux wheel;
- `size`: no member over 90 MB (90,000,000 bytes; PyPI takes 100 MB a file).

The same checks read every Mach-O member of a macosx wheel
([`native_policy/macho.zig`](native_policy/macho.zig), through its load commands; thin arm64
files only, a universal file is refused), with the manylinux ones above left
out. For a macOS wheel `max_glibcxx` and `max_cxxabi` have nothing to bound and
`os_floor` is the macOS the tag promises:

- `platform`: a Mach-O member only in a macosx wheel (an ELF member in one is
  refused as above);
- `arch`: the CPU type is arm64;
- `minos`: the member states a minimum macOS (`LC_BUILD_VERSION` for macOS, or
  `LC_VERSION_MIN_MACOSX`), and it is at most the tag's macOS (`macosx_11_0`
  promises 11.0);
- `installname`: an `LC_ID_DYLIB` is `@rpath/<file name>`, with no directory;
- `runpath`: every `LC_RPATH` entry is `@loader_path` or under it, the Mach-O
  counterpart of `$ORIGIN`;
- `needed`: every library a load command names is `@rpath/<file>` or
  `@loader_path/<path>` of a member of the wheel (by file name), an
  `@rpath/<file>` in `external_needed`, or an operating system library, an
  absolute path under `/usr/lib/` or `/System/Library/`. Any other absolute
  path, `@executable_path` and an `@rpath` name nobody provides are refused;
- `signature`: the member has a code signature (`LC_CODE_SIGNATURE`) that
  matches it, as `codesign --verify` checks one ([`native_policy/codesign.zig`](native_policy/codesign.zig)):
  every CodeDirectory covers the file up to the signature, its hash type is
  SHA-1, SHA-256 or SHA-384, every page hashes to its slot, every special slot
  naming a blob of the signature (requirements, entitlements) holds that blob's
  hash and every other one is zero. macOS on arm64 maps no unsigned code, and a
  file changed after it was signed (an install name rewritten, a strip) no
  longer matches. A CMS blob (a Developer ID signature) is not verified; ad hoc
  signing, which the linker does, is enough.

`size` and `external` apply to a Mach-O member as to any other.

`wheel_libs_check` (also [`wheel.bzl`](wheel.bzl)) is a second reader of a
finished wheel: `komira_wheel libs` ([`wheel/libs.zig`](wheel/libs.zig)) reads
the wheel's bytes, a few names (the entry library, the `opened` libraries the
package opens itself beside it, the Mojo runtime's file names, its licence
files and the distributions that carry it) and the
toolchain's copies of the runtime libraries, and nothing else the rule that
wrote the wheel was given. It reads the zip as `zip.zig` reads it, so the wheel
is one this writer wrote: the build's, or the same bytes as an index serves them
after an upload. Where `needed` above asks only that a name be a member somewhere, this
check walks the libraries as the loader would load them from an install: from
the entry library, and from each `opened` library on its own, each DT_NEEDED is a manylinux system library, a library
already loaded, or the member at one of the needing library's own run path
entries with `$ORIGIN` its directory. For a Mach-O entry (a macOS wheel) the
walk is dyld's: each load command names an operating system library (under
`/usr/lib/` or `/System/Library/`), a library already loaded, an
`@rpath/<file>` that one of the loading library's own `LC_RPATH` entries
reaches with `@loader_path` its directory, or an `@loader_path/<path>` member;
anything else (another absolute path such as Homebrew's or conda's, a home
directory, `@executable_path`, a bare name) is refused. The runtime's copies
come from the toolchain (a check without `runtime` is linux x86_64 only, and a
darwin-arm64 build skips it), or from a `mojo_runtime` directory named by
`runtime` (the darwin toolchain executes on macOS, and the check on Linux). A refusal
names its check:

- `path`: every member is a relative path of plain components (no `/` first,
  no `\`, no empty, `.` or `..` part);
- `layout`: every member is under the import package (the entry's top
  directory) or the one `.dist-info`, so no `modular/` beside it;
- `entry`: the entry is a member and an ELF or a Mach-O file, and so is each
  `opened` library (a library the package opens itself beside the entry, such
  as komira's UDF runtime): a member under the same package, of the entry's
  format, named once;
- `runtime`: each Mojo runtime library is in the wheel exactly once, with the
  bytes of the toolchain's runtime: a second copy, one of another build, or none
  is refused;
- `runpath`: every run path entry of a loaded library is `$ORIGIN`-relative
  (`@loader_path`-relative for Mach-O) and stays inside the import package;
- `needed`: every DT_NEEDED of a loaded library resolves as above (a name
  holding `/`, which the loader opens as a path, is refused), and a refusal
  says where in the wheel the library is when the run path misses it;
- `stray`: every ELF and Mach-O member is one the entry or an `opened`
  library loads, each walked on its own as the entry is;
- `licence`: each runtime licence file is a non-empty `.dist-info/licenses/`
  member and a `License-File` of METADATA;
- `requires`: no Requires-Dist names a distribution that carries the runtime.

The output lists the loaded libraries in load order, the entry's first; with `expect_refusal` the
target builds only while the wheel is refused with exactly that line.
python/BUCK runs it on komira's wheel (`:wheel_libs`), on the macOS wheel
(`:wheel_libs_macos_arm64`), and on three wheels it refuses: a second
libKGENCompilerRTShared.so beside libkomira, a runtime library missing, and
libkomira missing.

`wheel_same_check` ([`wheel.bzl`](wheel.bzl)) reads two finished wheels of one
package for two platforms with `komira_wheel same`
([`wheel/compare.zig`](wheel/compare.zig)): one `.dist-info` of the same name in
both, every member but RECORD and WHEEL in both with the same bytes and mode,
apart from the members named as each wheel's own, each in its wheel alone and
each a native library (Mach-O or ELF), and WHEEL the same but for the platform
part of its Tag. python/BUCK holds the macOS wheel to the Linux wheel of the
same stamp with it (`:wheel_same_macos_arm64`).

Sub-targets: `[default]` is the wheel, copied only after `[check]` passed;
`[check]` reads it back ([`wheel/check.zig`](wheel/check.zig)). That covers the
name, every member's date, the members exactly (bytes and modes), RECORD's hashes
and sizes, WHEEL's tag, METADATA and its Requires-Dist, the licences, the library
checks again, and the twin. `[release]` is the wheel copied only after
`[release_check]` passed: the same check, refusing an unstamped wheel. A
publisher reads `[release]` and nothing else. `wheel_file_test_stamped` gives
conda.bzl's test stamp (and its default output waits for `[release]` too). 
`wheel_file_at_stamp(stamp = "<N>")` is the same with the build
number `<N>` (version `0.1.<N>`) and the same test commit and commit time, for a
build that needs wheels of two versions of one package, such as an upgrade test.

The tests: the Zig scenarios `:wheel_zip_unit`, `:wheel_build_unit`,
`:wheel_check_unit`, `:wheel_cli_unit`, `:wheel_libs_unit` and
`:wheel_compare_unit` in [`BUCK`](BUCK), on synthetic files
([`wheel/testing.zig`](wheel/testing.zig)), and those of the native policy
module `:native_policy` the tool imports (the library checks and the ELF,
Mach-O and code signature readers, in
[`native_policy/`](native_policy/native_policy.zig)): `:native_elf_unit`,
`:native_macho_unit`, `:native_codesign_unit` and `:native_policy_unit`, on
synthetic ELF and Mach-O libraries
([`native_policy/testing.zig`](native_policy/testing.zig)). The rule on fixtures: `:wheel_fixture`
(a linux-x86_64 wheel holding the example Mojo shared library `plain`, with the
Mojo runtime as `external_needed`; a darwin-arm64 build skips it and
`:wheel_file_name_cases`), `:wheel_fixture_aarch64_tag` and
`:wheel_fixture_macosx_tag` (the linux-arm64 and darwin-arm64 rows' tags; built on
linux like every target). `:wheel_tag_cases` holds each release row's tag
and the refusal of a member path holding a brace.

## The npm packages

`npm_tarball` ([`npm.bzl`](npm.bzl)) writes the tarball `npm pack` would write
of the files it is given and the package's manifest, and refuses to write one
that would be wrong for the platform it is for. `komira_npm`
([`npm/main.zig`](npm/main.zig)) is the writer and its read-back check, a
static executable run as build actions: no shell, no Python, no npm. It is
generic: the packages' own targets are declared with the package
([node/BUCK](../../../node/BUCK): `//node:package`,
`//node:package_with_macos_arm64`, `//node:package_linux_x64` and
`//node:package_macos_arm64`); the target here is a fixture.

| attribute | what it does |
|---|---|
| `package` | the npm name; the manifest's `name` must be it, and the file name is npm pack's, `<name without @, / as ->-<version>.tgz` |
| `manifest` | the source package.json checked in with the package: `"version": "0.0.0"`, `"private": true`, and every optional dependency at `0.0.0` |
| `license` | the manifest's `license` must be it |
| `files` | `{path in the package: file or directory}` (a directory adds every file under it); a native library (ELF or Mach-O) is written 0755, every other file 0644 |
| `platform` | the row of [tools/build/platforms/table.bzl](../platforms/table.bzl) the package is for; unset, the package holds no native library |
| `os_floor`, `max_glibcxx`, `max_cxxabi` | the bounds of the native policy, as the wheel's |
| `optional_dependencies` | the manifest's optional dependencies the package names (default none): each must be one the manifest lists, and the others are dropped (the key too, when none is named); the provider `NpmTarballInfo` carries them for the npm release set |

- **The manifest is stamped, not written.** The tarball's package.json is the
  source manifest with the stamp's version on the package and on every
  optional dependency, and, when stamped, without `private`; of its optional
  dependencies it keeps exactly those `optional_dependencies` names, in the
  manifest's order (so `node/package.json` lists every platform package, and
  a main package names only those released with it); every other key
  keeps its value and place, written as `JSON.stringify(v, null, 2)` writes
  it. So the manifest the package's tests read is the one npm reads, and they
  cannot disagree. Unstamped, the package is `0.0.0` and keeps
  `"private": true`, which npm refuses to publish.
- **The version** is the wheel's stamp (`0.1.<N>`, [wheel/stamp.zig](wheel/stamp.zig),
  the module `:package_stamp`), with the same refusal of a half stamp.
- **Reproducible bytes**: a gzip stream (no name, no time, OS 255; the packer's
  `deflate.zig`) over a ustar archive of `package/package.json` and every file at
  `package/<path>`, sorted bytewise; regular files only, owner and group 0
  with no names, one mtime (499162500 seconds after the epoch, the time
  `npm pack` writes), modes 0644 and 0755, two zero blocks at the end. A second action
  writes the tarball again from the same inputs staged at another path
  (`[twin]`), and the check refuses it unless the two are the same bytes.

Before anything is written, and again on the tarball read back
([`npm/npm.zig`](npm/npm.zig), [`npm/manifest.zig`](npm/manifest.zig)), a
refusal names its check:

- `manifest`: the manifest's `name` and `license` are the rule's, the source
  is the development manifest above, and it is a JSON object of integer
  numbers;
- `repository`: `repository.url` is `https://github.com/komira-ai/komira`,
  which npm's trusted publishing requires;
- `platform`: `os`, `cpu` and `libc` are exactly the platform's as npm spells
  them (linux-x86_64: `linux`, `x64`, `glibc`), and absent for a package with
  no platform, which holds no native library;
- `files`: every member is one npm packs for the manifest's `files` list
  (paths, directories and globs with `*` and `**`) or one it always packs
  (package.json, a README or licence file at the top), so a stray file the
  manifest leaves out is refused rather than shipped;
- `optional`: `optional_dependencies` names no package twice and none the
  source manifest does not list; read back, the package.json names exactly
  those;
- `scripts`: no `preinstall`, `install` or `postinstall` script;
- `path`: relative, printable ASCII, no empty, `.` or `..` part, given once;
  package.json is the rule's own;
- `size`: no member over 90 MB;
- for a platform package, the library checks of
  [`native_policy/policy.zig`](native_policy/policy.zig), as for a wheel:
  `glibc`, `glibcxx`, `cxxabi`, `runpath`, `needed` (so a native directory
  missing one of the Mojo runtime libraries its libraries need is refused,
  naming it), `external`, `arch`, and on macOS `minos`, `installname` and
  `signature`. The refusals say "package" where a wheel's say "wheel".

Sub-targets: `[default]` is the tarball, copied only after `[check]` passed;
`[check]` reads it back ([`npm/check.zig`](npm/check.zig)): the gzip and tar
exactly as this writer writes them, the members exactly (names, order, bytes
and modes), the package.json read back held to the rule again, every member
packed by its `files`, the library checks again, and the twin. `[release]` is
the tarball copied only after `[release_check]` passed: the same check,
refusing an unstamped package. A publisher reads `[release]` and nothing else.
`npm_tarball_test_stamped` gives conda.bzl's test stamp (and its default output
waits for `[release]` too).
