# Licence audit of the files the Python wheel carries

The wheel carries `libkomira`, which links the native owners' C archives in
(one file; the owner rows below are the code inside it), the three Mojo runtime libraries it needs, the Python
package, `py.typed` and six licence files (`LICENSE`, `NOTICE`,
`AWS_LC_LICENSE`, `S2N_TLS_LICENSE`, `MODULAR_LICENSE`,
`MODULAR_THIRD_PARTY_NOTICES`). This page lists every native file and each owner's archive, the third-party code
inside each, its licence, and where `NOTICE` reproduces the notice that
licence requires. The file list is the measured table in
[src/so/README.md](../../src/so/README.md) ("What the library links and
weighs"), made by `//tools/build/package/libkomira:libkomira_elf_report` from
the built files; this page adds what each file contains.

## The native files

| file | third-party code inside | licence | required notice | `NOTICE` section |
|---|---|---|---|---|
| `libkomira.so` | lz4 1.10.0, the library (static, names prefixed `komira_lz4_`); SQLite 3.53.4, the amalgamation (static, names prefixed `komira_sqlite3_`); otherwise komira's own Mojo, compiled by Modular's compiler | BSD-2-Clause (lz4); public domain (SQLite); Apache-2.0 | lz4: copyright notice, conditions and disclaimer reproduced for binary redistribution; SQLite: none required | "Third-party code inside the native files" 7 and 8; (LICENSE) |
| `libkomira_async_rt_native.so.1` | none: komira's C | Apache-2.0 | none | (LICENSE) |
| `libkomira_async_api_native.so.1` | none: komira's C | Apache-2.0 | none | (LICENSE) |
| `libkomira_fs_native.so.1` | none: komira's C | Apache-2.0 | none | (LICENSE) |
| `libkomira_libc_native.so.1` | none: komira's C | Apache-2.0 | none | (LICENSE) |
| `libkomira_metrics_native.so.1` | none: komira's C | Apache-2.0 | none | (LICENSE) |
| `libkomira_objectstore_native.so.1` | none: komira's C | Apache-2.0 | none | (LICENSE) |
| `libkomira_scan_source_native.so.1` | none: komira's C | Apache-2.0 | none | (LICENSE) |
| `libkomira_compression_native.so.1` | snappy 1.3.1 (static); zstd 1.5.7 (static, names prefixed `komira_zstd_`); LLVM libc++ and libc++abi from the Zig toolchain (static, symbols local) | BSD-3-Clause (snappy); BSD-3-Clause, the option komira takes of zstd's BSD-3-Clause or GPL-2.0; Apache-2.0 with LLVM exceptions | snappy and zstd: copyright notice, conditions and disclaimer reproduced for binary redistribution; libc++: none for object code (LLVM exception), recorded anyway | "Third-party code inside the native files" 1, 3 and 6 |
| `libkomira_parquet_codec_native.so.1` | Brotli decoder 1.1.0 (static, names prefixed `komira_brotli_`) | MIT | copyright notice and permission notice reproduced | same section, 2 |
| `libkomira_crypto_native.so.1` | aws-lc 1.39.0 libcrypto (static, names prefixed `komira_awslc_`), with komira's SHA-256 C; libsodium 1.0.20's Argon2 and its BLAKE2b, utils and codecs (static, names prefixed `komira_sodium_`), with komira's Argon2id entry | Apache-2.0 OR ISC (AWS-LC's files); OpenSSL License and original SSLeay License, ISC, MIT, BSD-3-Clause (inherited parts, as its LICENSE states); ISC (libsodium), CC0 1.0 (its Argon2 and BLAKE2b files) | aws-lc: its NOTICE reproduced in `NOTICE`; its LICENSE (every notice, condition and disclaimer of those licences) carried unmodified as `.dist-info/licenses/AWS_LC_LICENSE`; libsodium: copyright notice and permission notice reproduced | same section, 4 and 8 |
| `libkomira_http_core_native.so.1` | s2n-tls 1.5.6 (static, names prefixed `komira_s2n_`); `DT_NEEDED` on the crypto owner above | Apache-2.0 | its NOTICE reproduced in `NOTICE`; its LICENSE carried unmodified as `.dist-info/licenses/S2N_TLS_LICENSE` | same section, 5 |
| `libKGENCompilerRTShared.so` | Modular's Mojo runtime: binary, unmodified from the pinned `mojo-compiler` conda package | Modular Community License Terms (`LicenseRef-Modular-Proprietary`) | the licence text displayed with the copies, which the wheel carries as `.dist-info/licenses/MODULAR_LICENSE`, and the package's `Third-Party-Notices` (`.dist-info/licenses/MODULAR_THIRD_PARTY_NOTICES`) | "The Mojo runtime: Modular's libraries, carried in the wheel" |
| `libAsyncRTRuntimeGlobals.so` | same | same | same | same |
| `libMSupportGlobals.so` | same | same | same | same |

Sources and pins: snappy `//third_party/snappy` (version and archive sha256
there), Brotli `//third_party/brotli`, aws-lc `//third_party/aws-lc`, s2n-tls
`//third_party/s2n-tls`, zstd `//third_party/zstd`, lz4 `//third_party/lz4`
(same), libsodium `//src/crypto:sodium_native` (its archive's `LICENSE` is
staged unmodified by `:sodium_native_upstream`). The archive's `COPYING`, `LICENSE` and (lz4) `lib/LICENSE` are
extracted unmodified as that target's files.

## What the wheel does not carry

- **The C++ runtime** the Mojo runtime libraries need (`libstdc++.so.6`,
  `libgcc_s.so.1`): not in the wheel, taken from the host. `NOTICE` says so.
  The wheel is tagged `manylinux_2_35` and the library checks bound the
  `GLIBCXX_` and `CXXABI_` versions the carried files need (3.4.30 and
  1.3.13).
- **System libraries** the loader takes from the host: `libc.so.6`,
  `libpthread.so.0`, `ld-linux-x86-64.so.2` (glibc; the wheel tag
  `manylinux_2_35` is its floor: `libAsyncRTRuntimeGlobals.so` needs
  `GLIBC_2.35`, one above the floor of komira's own files).
- **Codec libraries opened at run time**: `libz`, `libbz2`, `liblzma` are
  opened with `dlopen` by soname on first use of their codec
  (`src/compression/src/compression/codec_libraries.mojo` and the zlib
  package). zstd and lz4 are not among them: they are linked in (above). They are not `DT_NEEDED`, not carried, and are
  the host's own files under their own licences; komira neither copies nor
  links them, so no notice of theirs is owed by the wheel.
  If one is absent, the first call of that codec aborts with
  `compression: cannot load <soname>`; other codecs and Parquet files that do
  not use it are unaffected.
  Each must be a library the hosts of the wheel's platform provide:
  `komira//tools/build/package/libkomira:dist_opens` refuses, in the pull
  request's check, a closure that opens one a platform's row of `HOST_LIBS`
  (`tools/build/package/system_libs.bzl`) lacks. macOS provides libz, libbz2
  and liblzma, and no libzstd or liblz4.
- **The AWS, Google and Azure clients**: compiled into libkomira, as Mojo,
  for the object stores a bound table reads. The Mojo closure of the `so`
  package (read from the `deps` of each `BUCK` file from `so` down) is
  `sdk_exec`'s, which holds `http_client`, `http_core`, `host_resolve`, `ip_addr`, `objectstore`,
  `iceberg_catalog` and `crypto`, and the object stores of `so.store_fs`:
  `objectstore_s3` (with `aws_core` and `aws_s3`), `azure_blob` (with
  `azure_core`) and `objectstore_gcs` (with `gcp_core`, `gcp_storage` and
  `grpc`). None of them owns a native library, so the native files of the
  wheel are the same. aws-lc and s2n-tls are carried, in the crypto and
  http_core owner archives above (libkomira.so and libkomira.dylib link the
  same archives statically, under the same notices). A
  change that adds a third-party library to the closure changes the table of
  `libkomira_elf_report` and must update this page and `NOTICE` in the same
  pull request.
- **Generated clients** (`NOTICE`, "Generated clients"): libkomira compiles
  in the generated S3 client (`aws_s3`, from botocore's service model) and
  Cloud Storage client (`gcp_storage`, from googleapis's `storage.proto`), so
  text derived from botocore and googleapis is in the wheel in binary form,
  under the Apache-2.0 attribution `NOTICE` gives it.

## Telemetry and network

Verified by reading, not by running anything on a developer machine:

- `libkomira`'s dynamic symbol table is exactly the `komira_*` exports of its golden
  (`exports_exact` gate in `src/so/tests/gate/`). None takes a URL, host or
  socket: they take a local file path, a worker count and memory budget, the bytes of a plan, SQL text, or a
  credential's kind, name and field values, a run handle, the bytes of a bound source, or an Arrow C stream the caller
  produced, and return bytes,
  text, an id, a run handle, two counts, an Arrow C stream or a status.
- The closure holds network code: `async_rt`'s reactor and socket primitives,
  `host_resolve`, `ip_addr`, `http_core` (HTTP and TLS) and `http_client`, which the engine uses
  to read object stores and to call an Iceberg REST catalog. These exports
  reach it, and only for a table the caller bound to an object store:
  `komira_bind_source` and `komira_add_sql_binding` (one call under two names), given an
  `s3://`, `az://` or `gs://` location,
  reads the objects' footers from that store (and lists it for a glob; a
  `gs://` store over gRPC on TLS), with the endpoint the caller passed and a
  credential the caller sealed; and `komira_sql_stream`, `komira_sql_stream_run`,
  `komira_plan_stream` and `komira_plan_stream_run` read such a table's objects through the same
  store (`so.store_fs`), the plan through a scan that names the table's bound source
  (`WireParquetSource.bound_source`). A table bound to a local path, and every other export,
  opens no connection: `komira_ctx_new` and `komira_ctx_new_with_options`
  start the engine's worker threads and open nothing, and `komira_register_parquet` lists and reads local files
  only (`parquet_footers` reads through `LocalFs`), as do `komira_register_csv` and
  `komira_register_json`, which infer a local file's schema; the `COPY ... TO` of
  `komira_sql_stream` refuses a URL
  (`check_copy_target`); the run-handle calls (`komira_run_new`, `_free`, `_cancel`,
  `_progress`) touch only a cancel flag and two counters in memory; `komira_udf_runtime_set`
  opens the local library path it is given (`dlopen`) and the runtime starts its worker processes on
  the machine (the user's own code runs in them; the export itself opens no connection); `komira_plan_stream` runs
  `sdk_exec.run_plan_with` over the stores the session bound and no other, and the plan decoder
  refuses a scan of a remote file system that names no bound source
  (`PLAN_WIRE_UNSUPPORTED_REMOTE_FS`);
  an envelope with a write target is written to a local file
  (`sdk_exec.run_plan_write`, which refuses a URL with `check_copy_target`); `komira_register_arrow_stream` reads only the memory of the stream it is given,
  through that stream's own callbacks; the other exports read a local file or
  the bytes given.
- Nothing is sent anywhere. `docs/design/logging_and_telemetry.md` records
  that spans and metrics go to in-process rings and that "nothing exports".
  The closure reads the environment through one primitive
  (`src/libc/src/libc/posix.mojo`), whose header limits it to platform
  handshake and test-runner values and states that configuration is never read
  from the environment.
- The only file the library opens that the caller did not name are the shared
  libraries above, by soname, through the system loader.

Offline behaviour follows: installing needs the network once, for `pip` to fetch
the komira wheel (it depends on no other distribution); running needs none.

## Static programs are not in the wheel

A program built with `mojo_binary(static = True)`
([static_mojo_programs.md](static_mojo_programs.md)) is one file that links
musl, zig's compiler runtime and the static Mojo runtime
(`third_party/mojo_compiler_rt`) in, and none of Modular's three runtime
libraries. No wheel, npm package or conda package carries one, so no row of
the table above is one. What such a program carries, and the notices it
carries them under, is the section "Static programs" of `NOTICE`:

| code in a static program | licence |
|---|---|
| `third_party/mojo_compiler_rt/static_rt.c`: the functions derived from Modular's source at `mojo/v1.1.0` | Apache-2.0 with LLVM exceptions (`third_party/mojo_compiler_rt/LICENSE.modular`) |
| the rest of `static_rt.c` | komira's, Apache-2.0 |
| musl, from the pinned zig | MIT |
| zig's compiler runtime | MIT |

A static program whose closure holds C libraries carries those of them it
links, compiled for musl: the libraries of `NOTICE`'s numbered list its closure
links (aws-lc and s2n-tls for TLS, snappy, ...), under the notices that list
gives them, and LLVM libc++ and libc++abi when one is C++. The last paragraph
of `NOTICE`'s "Static programs" says so.

## Keeping this page true

The table follows the file list of `libkomira_elf_report`. Any change to
the owner archives `libkomira` links, to the `archives` of a `native_shared_library`
of an owner, or to `cxx_runtime`, changes a row here and a section of `NOTICE`
in the same pull request.
