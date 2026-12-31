# Static Mojo programs

A program that must start on a host before anything is installed, in a root that has only musl, or
as the first process of a container, must be one file: an executable with no program interpreter
and no shared library. Today `mojo_binary` cannot make that file. It links Modular's runtime
library `libKGENCompilerRTShared.so` and glibc, and its runnable directory carries the runtime
libraries in `lib/` (tools/build/mojo/README.md, "Outputs and the runnable directory").

This page designs a static link mode for `mojo_binary`. Steps 1 and 2 of section 9 are built: the
static runtime (`third_party/mojo_compiler_rt`), `rt_entries`, `static_elf`, `mojo_binary(static =
True)` on linux-x86_64, the fixtures of `tools/build/examples/static`, and the C libraries of a
static program's closure built for musl (the `static_zig_triple` column, section 4.1). The rest is
design. Every package, target, tool and attribute it names that did not exist when it
was written is marked (new) where it first appears.
The page first gives the end state, then the measurements it rests on, then how each part works,
then the order of work. Each step is one pull request, and each step writes its tests first.

Tags: **MEASURED** = read from files that a farm build made, or that a probe build ran on the farm;
**STATED** = read in a file of this repository or of a published source, at the path given;
**INFERRED** = deduced, not run.

## 1. The end state

### What a BUCK file writes

```python
mojo_binary(
    name = "hk",
    srcs = ["hk.mojo"],
    deps = ["//src/json:json", "//src/http_client:http_client"],
    static = True,
)
```

(`http_client` reaches `async_rt`, and through it `compression` and `zlib`, whose codec libraries
are linked into every build, so the closure declares no `dlopen`: section 4.3.)

`static` (new) is a boolean attribute of `mojo_binary`. Its default is `False`, so every existing
target keeps its commands and its action keys.

### What the build makes

- `hk`: one ELF executable for the target platform's CPU. It has no `PT_INTERP` header, no
  `PT_DYNAMIC` header and so no `DT_NEEDED` entry. It holds the program's code, the C libraries of
  its closure, musl's C library, and komira's static Mojo runtime (section 3).
- `hk[runnable]`: a directory that holds `hk` and nothing else. There is no `lib/`.
- A validation, `static_elf` (new), that reads the file and refuses an interpreter, a dynamic section,
  or a program header the kernel does not load (section 5).

### What runs where

| where | runs | how it is tested |
|---|---|---|
| any Linux x86_64 host, glibc or musl or neither | yes | step 3: a farm action, and a farm job in an image that holds only the program |
| any Linux arm64 host | yes, built by cross-compiling on x86_64 workers | step 5: the files are checked on every build; the run waits for arm64 workers |
| a container, as PID 1 | yes: it reaps its children and stops on SIGTERM | step 3 |
| macOS | no: `static = True` with a macOS target is refused at analysis | step 1 |

### What is refused, and by whom

| case | refused at | the message names |
|---|---|---|
| a closure that declares `dlopen` (`mojo_library(dlopen = ...)`) | analysis | the library and the soname: a static program cannot load a shared library (section 4.3) |
| a program that imports a Mojo runtime entry point the static runtime does not define | the link action | the entry point and the published source file that defines it (section 3.3) |
| `static = True` for a macOS target | analysis | the target and the platform |
| `static` given by a `select` | analysis | the target: `mojo_binary` configures the closure for musl at load, where a `select` is not known (section 4.1) |
| `[shared]` of a static program | not made: a static program has no `[shared]` sub-target | |

## 2. What a Mojo program imports today

### How it was measured

Three programs were compiled to objects on the farm with the pinned compiler (1.1.0,
tools/build/platforms/table.bzl, `mojo_compiler`) at `-O3`, `--target-cpu x86-64-v3`, through the
same `build_executable(..., emit_object = True)` call the README examples use
(tools/build/mojo/compile.bzl):

| program | what it is | undefined symbols (`nm -u`) |
|---|---|---|
| empty | `def main(): pass` | 7 |
| hello | `//tools/build/examples:hello.mojo` | 14 |
| service | `//src/job_supervisor:job_supervisor_main`: a container entrypoint that spawns and reaps a job, forwards SIGTERM, speaks HTTP and TLS to an object store and writes JSON; its closure has `async_rt`, `json`, `http_client`, `http_core`, `crypto`, `objectstore`, `supervisor` and `libc`, and through them `compression` and `zlib` (section 4.3) | 112 |

Build: `Commands: 4748 (cached: 4744, remote: 4, local: 0)`. The same programs were also built as
ordinary `mojo_binary` targets, and each symbol was matched against the dynamic symbols that the
files of the runnable directory's `lib/` define (`nm -D --defined-only`).

komira has no package named `io`. File and socket input and output are in `fs`, `libc`, `net` and
`async_rt`, which the service's closure holds (STATED: `ls src`, `src/job_supervisor/BUCK`).

### The result (MEASURED)

The service's 112 undefined symbols, by where they resolve today:

| kind | count | resolves to |
|---|---|---|
| Mojo runtime entry points `KGEN_CompilerRT_*` | 12 | `libKGENCompilerRTShared.so` |
| C library functions | 42 | glibc (`libc.so.6`) |
| komira's own C (`komira_proc_*`, `komira_log_*`, `komira_fsync`, ...) | 21 | the C archives of the closure, linked statically |
| aws-lc (`komira_awslc_*`) | 10 | same |
| s2n-tls (`komira_s2n_*`) | 27 | same |

No symbol resolves to `libAsyncRTRuntimeGlobals.so` or to `libMSupportGlobals.so`. The ordinary
`job_supervisor_main` file needs `libKGENCompilerRTShared.so`, `libpthread.so.0`, `libc.so.6` and
`ld-linux-x86-64.so.2` (`readelf -d`).

The 12 entry points. The empty program imports the 7 marked "start", which the standard library's
program start calls for every program (`Mojo/stdlib/std/builtin/_startup.mojo` at `mojo/v1.1.0`,
`__wrap_and_execute_main`). hello adds `AlignedFree`. The service adds the other 4.

| entry point | used by | defined at (`mojo/v1.1.0` and `mojo/v1.2.0`) | what its definition needs |
|---|---|---|---|
| `KGEN_CompilerRT_AlignedAlloc` | service | `Mojo/lib/CompilerRT/Memory.cpp:37` | tcmalloc, through `AsyncRT::TCMallocGlobals::tc_new` in `libAsyncRTRuntimeGlobals` (`Memory.cpp:23-25`) |
| `KGEN_CompilerRT_AlignedFree` | hello, service | `Memory.cpp:49` | tcmalloc, `tc_delete` |
| `KGEN_CompilerRT_AsyncRT_GetCurrentCPUDevice` | start | `Mojo/lib/CompilerRT/AsyncRT.cpp:156` | the async runtime: `AsyncRT/lib/Runtime/CPUDevice.cpp` |
| `KGEN_CompilerRT_AsyncRT_GetOrCreateCPUDevice` | start | `AsyncRT.cpp:162` | the async runtime: `HostSystem.cpp`, `CPUDevice.cpp`, `ThreadPoolWorkQueue.cpp`, its allocator (tcmalloc by default, `CPUDevice.cpp:157-167`), LLVM Support (`report_fatal_error`, `llvm::thread`), `Support/Configuration` |
| `KGEN_CompilerRT_AsyncRT_ReleaseCPUDevice` | start | `AsyncRT.cpp:148` | the async runtime's device reference count |
| `KGEN_CompilerRT_DestroyGlobals` | start | `Mojo/lib/CompilerRT/Globals.cpp:107` | `Support/lib/ADT/GlobalTable.cpp`: LLVM ADT (`MapVector`, `DenseMap`) and out-of-line LLVM Support functions (`llvm::hash_value(StringRef)`, the buffer allocation and error handling of `ErrorHandling.h`) |
| `KGEN_CompilerRT_GetOrCreateGlobal` | start | `Globals.cpp:28` | same |
| `KGEN_CompilerRT_PrintStackTraceOnFault` | start | `Mojo/lib/CompilerRT/System.cpp:121` | LLVM Support's signal handlers (`llvm::sys::PrintStackTraceOnErrorSignal`) and `Support/Configuration` (`M::Config::open`, which reads `modular.cfg` and `MODULAR_*` variables) |
| `KGEN_CompilerRT_SetArgV` | start | `System.cpp:98` | the C++ library (`std::vector`, `std::string`) and `llvm::StringRef` (a header) |
| `KGEN_CompilerRT_GetArgV` | service | `System.cpp:93` | same |
| `KGEN_CompilerRT_GetStackTrace` | service | `System.cpp:132` | `Support/Configuration` and LLVM Support (`llvm::sys::PrintStackTrace`) |
| `KGEN_CompilerRT_fprintf` | service | `System.cpp:53` | `vfprintf` only |

Line numbers are those of `mojo/v1.2.0`. The five files that define the 12 (`Memory.cpp`,
`AsyncRT.cpp`, `Globals.cpp`, `System.cpp`, and `Support/lib/ADT/GlobalTable.cpp`, which `Globals.cpp` uses) are
byte-identical at `mojo/v1.1.0` and `mojo/v1.2.0` (`cmp`). So is `Support/lib/AlignedAlloc.cpp`,
which section 3 uses. Each file opens with Modular's copyright line and "Licensed under the Apache
License v2.0 with LLVM Exceptions" (line 4 of each).

The standard library at `mojo/v1.1.0` names 29 `KGEN_CompilerRT_*` entry points in
`external_call`s (`git grep` of `Mojo/stdlib/std`), and the compiler adds `AlignedAlloc` and
`AlignedFree` by name (`Mojo/lib/KGENToLLVM/LowerPOPToLLVM.cpp`, STATED in
[mojo_runtime_from_source.md](mojo_runtime_from_source.md)). The other 19 belong to features the
three programs do not use: the standard library's tasks and parallel loops
(`KGEN_CompilerRT_AsyncRT_Execute`, `_Wait`, `_AndThen`, ...), core counts, Python paths, the
address sanitizer and the other calls of the global table (`InsertGlobal`, `GetGlobalOrNull`,
`GetOrCreateGlobalIndexed`).

The arm64 object of hello, cross-compiled on an x86_64 worker (section 7), imports the same 14
symbols (MEASURED).

### What this means for vendoring Modular's files

The plan this page started from: build the entry points a program links from Modular's published
files, and vendor only the files that define them. The measurement shows that this holds for the entry points
but not for whole files:

- Each of the five files includes LLVM headers. Five of the twelve entry points
  (`AsyncRT_GetOrCreateCPUDevice`, `PrintStackTraceOnFault`, `GetStackTrace`, and through the
  default allocator `AlignedAlloc` and `AlignedFree`) need the async runtime, tcmalloc or
  out-of-line LLVM Support code. The global table needs LLVM ADT and a part of LLVM Support.
- Every program needs one of them: the empty program calls
  `AsyncRT_GetOrCreateCPUDevice`, which creates Modular's thread pool when the program starts.

So the files cannot be vendored as they are without most of the closure that
[mojo_runtime_from_source.md](mojo_runtime_from_source.md) (option (b)) sizes at six to ten
weeks. The smallest next step is the one section 3 designs: one C file of komira's that defines
the 12 entry points, with Modular's code copied where its closure is the C library only, and a
smaller definition, with the same contract for the measured callers, where it is not. Section 3.2
lists each smaller definition and what it does not do. A probe of that file links and runs on the
farm (section 4.4).

## 3. The static runtime

### 3.1 The package

`//third_party/mojo_compiler_rt` (new) holds:

- `static_rt.c`: the 12 entry points, in C. It is built by `mojo_static_runtime`
  (tools/build/mojo/static.bzl): the pinned zig compiles it for the musl triple of the platform
  (section 4.1) and archives it. Not the prelude's `cxx_library`: when step 1 was built,
  `toolchains//:cxx` compiled for the glibc triple only, and the archive is a dependency of every
  `mojo_binary`, ordinary ones included, which are not configured for musl. It needs no C++
  library.
- `BUCK`: the archive `:mojo_compiler_rt`, the entry-point list `entries.tsv` (section 3.3) and
  its golden, `:entries_golden`.
- `README.md`: the table of section 3.2, the pinned tag the copied code comes from, and how to
  re-check it at a pin bump.
- `LICENSE.modular`: the Apache-2.0 text with the LLVM exceptions, as Modular's repository root
  `LICENSE` gives it at the pinned tag (section 8).

Why C and not the C++ files: the copied code is three short functions and the allocator. The C++
files need LLVM headers for `StringRef` alone. An `llvm::StringRef` passed by value is two machine
words (a pointer and a length), which the C ABI of x86_64 and arm64 passes the same way as a C
struct of a pointer and a `size_t` (INFERRED from the two ABIs; the behaviour test of
`GetOrCreateGlobal` in step 1 holds it).

### 3.2 Each entry point

| entry point | in `static_rt.c` | what is different from Modular's library |
|---|---|---|
| `AlignedAlloc`, `AlignedFree` | `Memory.cpp` as it is when `KGEN_CompilerRT_SetAsanAllocators` has run: `M::alignedAlloc` (`Support/lib/AlignedAlloc.cpp`, `malloc` up to 8 bytes of alignment, else `aligned_alloc` of the size rounded up) and `free`. Default alignment 64 on x86_64 and 16 on arm64 (`kPreferredMemoryAlignment`, `Support/include/Support/AlignedAlloc.h:30-36`) | musl's allocator, not tcmalloc |
| `AsyncRT_GetOrCreateCPUDevice` | returns the address of one static byte: a device handle that never runs work | no thread pool is started. Modular's library starts one when the program starts: a thread pool is the default work queue (`AsyncRT/include/AsyncRT/Runtime/CPUDevice.h:143`) |
| `AsyncRT_GetCurrentCPUDevice` | returns null: no thread of this program belongs to a device | none for these callers: Modular's returns null too on a thread the pool did not start (`AsyncRT.cpp:151-153`) |
| `AsyncRT_ReleaseCPUDevice` | does nothing with the static handle | |
| `GetOrCreateGlobal`, `DestroyGlobals` | a table of at most 4096 names under one recursive mutex (a 4097th name stops the program with a message): a name is looked up by its bytes; `init` runs once per name, under the lock, and when it creates the same name in turn, the value made first is kept and the other passed to `destroy`; a null `init` returns null; a null result of `init` is not stored; `DestroyGlobals` calls each `destroy` in the reverse order of creation, as `GlobalTable` does (`GlobalTable.cpp`, "LIFO destruction order") | Modular's table is lock-free for its first 4096 names. komira's takes a lock on each call. INFERRED: the standard library calls it when a global is first used, not per operation |
| `SetArgV`, `GetArgV` | `System.cpp:65-105` with `std::vector` and `std::string` replaced by one allocation of `{pointer, length}` pairs over the `argv` the C start code passes, which lives as long as the process | the strings are not copied |
| `GetStackTrace` | returns 0: no trace | none by default: Modular's returns 0 too unless the configuration key `max-debug.stack-trace-on-error` is set, through `MODULAR_DEBUG` or `modular.cfg` (`System.cpp:132-151`, `Support/lib/Configuration.cpp:353-365`). A static program reads neither: its configuration is flags (rule S2) |
| `PrintStackTraceOnFault` | does nothing | a fault ends the program by the signal's default action, with no stack trace printed. Modular's installs LLVM's handler, which prints one |
| `fprintf` | `System.cpp:53-60`, as it is | none |

The C file holds no `Pointer`; the Mojo safety rules (M1 to M10) apply to Mojo code and do not
reach it. It carries one `FFI-BOUNDARY` comment at its top, as rule M9 asks of FFI, because
compiled Mojo calls it by C name:

- who calls: the compiler and the standard library, never komira's Mojo code by name. A
  `komira//tools/build/lint` rule, `runtime_entry` of `//:pointer_lint`, refuses an
  `external_call["KGEN_CompilerRT_` in `src/`;
- memory from `AlignedAlloc` is freed by `AlignedFree`, by the same program;
- a global's value is owned by the table from `init` until `DestroyGlobals`, which calls its
  `destroy`;
- the `argv` array is the C start code's and is never freed;
- the device handle is static and is never freed.

### 3.3 The entry-point check, and a pin bump

Every static link runs a check before the link: `rt_entries`, a Zig tool
(`komira//tools/build/mojo:rt_entries`, new, rule B7), reads the program's object file and the static
runtime's archive. It is red when the object imports a name that one of the pinned runtime
libraries of the toolchain defines (`komira//tools/build/toolchains:mojo_runtime`, read with the
ELF symbol reader of `tools/build/native/native_elf.zig`) and the archive does not define. The message
names the program, the entry point, and, from the table `entries.tsv`, the source file of the
pinned tag that defines it:

```
static: //tools/build/examples/static:tasks imports KGEN_CompilerRT_AsyncRT_Execute from the Mojo
runtime; the static runtime (third_party/mojo_compiler_rt) does not define it
(Mojo/lib/CompilerRT/AsyncRT.cpp at mojo/v1.1.0)
```

So the check is the same at a pin bump: a new compiler that emits an entry point the static runtime
lacks turns every static program that imports it red, by name, before the linker runs. It does not
depend on which programs exist: the reference list is read from the pinned runtime libraries, not
from a list kept by hand.

The pin bump also moves one golden: `entries.tsv` lists every entry point the pinned runtime
libraries define, with its source file and line at the pinned tag, and marks the ones `static_rt.c`
defines. `:entries_golden` compares the marked rows with the fixture objects of step 1 (the union
of the runtime names they import) and with the archive's defined names, and the whole list with
the names the runtime libraries define, and fails on any difference in either direction (rule
T19). A pin bump that changes a copied function's source
changes the golden's line, and the reviewer reads the change.

## 4. The link

### 4.1 How `static = True` links

1. Compile: `mojo build --emit object` of the program, with the flags an ordinary `mojo_binary`
   compile has (optimization level, `--target-cpu`, assert level, defines, `runs_on`). The rules
   do this already for README examples (`emit_object`, tools/build/mojo/compile.bzl).
2. Check: `rt_entries` (section 3.3).
3. Link, with the pinned zig, no shell, through `zig_launch` (tools/build/mojo/tools/zig_launch.zig):

   ```
   zig cc -target x86_64-linux-musl -static -Wl,--strip-debug -Wl,-z,stack-size=8388608
       -o <out> <program>.o <C archives of the closure, built for x86_64-linux-musl>
       <third_party/mojo_compiler_rt archive> [-lc++ when a closure library is C++]
   ```

   No run path and no `-rpath`: there is no library to find.
4. Validate: `static_elf` (section 5).

The musl triple is a column of each row of tools/build/platforms/table.bzl, `static_zig_triple`:
`x86_64-linux-musl` and `aarch64-linux-musl`, and `none(...)` on darwin-arm64. The table refuses a
Linux value that is not the musl triple of the row's CPU. musl is the copy zig ships, the one the
build's tools already link (`unpack_triple`, `x86_64-linux-musl`). No new download is pinned.

The C libraries of the closure are compiled a second time for the musl triple. A static program
cannot use the archives built for `x86_64-linux-gnu.2.34`. How (step 2, tools/build/mojo/static.bzl):
`mojo_binary` gives a target with `static = True` a second copy of its `deps`, `_static_deps`,
behind a configuration transition that adds the prelude's `abi` constraint at `musl`
(`STATIC_ABI` of the table). The C/C++ toolchain selects on that configuration
(`toolchains:is_linux_x86_64_static`: linux, x86_64 and musl together) and compiles and links for
the row's `static_zig_triple` at the same CPU floor. Every `cxx_library` of the closure, and the
archives of libraries built with buildrules (their `cxx_library` is configured the same way), is
built in that configuration; the static link reads only the C link (`MojoInfo.c_link`, or a C
library's `MergedLinkInfo`) from the copy. The program's Mojo packages are the `.mojoc` files of
the ordinary `deps`, so a static program recompiles no Mojo package. `static` must be written
`True`: a `select` is not known when `mojo_binary` sets `_static_deps`, and is refused at analysis
for a program with `deps`.

Why the glibc archives cannot be reused: MEASURED, the service's object and its glibc archives,
linked with `-static` against musl, fail on 6 names, all from the glibc build of aws-lc and
s2n-tls:

| name | from | why |
|---|---|---|
| `__fprintf_chk`, `__printf_chk`, `__vsnprintf_chk` | s2n-tls (`s2n_errno.c`, `s2n_fork_detection.c`, `s2n_stuffer_text.c`) | glibc's checked functions; musl has none |
| `backtrace`, `backtrace_symbols` | s2n-tls (`s2n_errno.c`, its stack trace feature) | glibc's `execinfo.h`; musl has none |
| `fopen64` | aws-lc (`file.c`) | a glibc name for large files; musl links `fopen` |

The other glibc names in those archives (`__isoc99_sscanf`, `__ctype_tolower_loc`, `getauxval`)
and the Mojo object's own `__xstat` and `__lxstat` resolved in musl (MEASURED: no error for them;
musl defines `__xstat` for this reason, STATED in `lib/libc/musl/src/stat/__xstat.c` of zig 0.12.0).
s2n-tls takes its features from probes (`third_party/s2n-tls/features.bzl`). Its musl build has a
list of its own, `features_musl.bzl`, and the probes run for musl (MEASURED, step 2): every probe
of the Linux list compiles except `S2N_EXECINFO_AVAILABLE` (musl has no `<execinfo.h>`), so s2n-tls
is built without its stack traces for musl. `tests//functional/s2n_probes:musl` builds the probes
of that list in the static configuration, and the selftest `red_builds_s2n_probes_musl` requires
each other probe to fail there. `-D_FORTIFY_SOURCE=2` stays on the s2n-tls compile: musl's headers
have no checked functions, so it names none (MEASURED: the static link of the handshake program,
which takes `s2n_errno.c`, resolves every name).

Two differences of musl in the service's own C, which step 2 does not link (section 4.3) and the
step that links the service must answer (STATED, read in the sources, not run):
`src/supervisor/_proc_shim.c` asks `posix_spawn_file_actions_addchdir_np` only when `__GLIBC__` is
2.29 or later, so a child spawned with a working directory fails with `ENOSYS` under musl, which
has the function; and `src/async_rt/reactor/_posix_shim.c` makes its CAS gate's rwlock prefer
writers only where `PTHREAD_RWLOCK_PREFER_WRITER_NONRECURSIVE_NP` is defined, which musl does not
define, so under musl the gate keeps musl's default policy.

### 4.2 Thread-local storage and the stack

- **Thread-local storage.** The Mojo objects of the three programs have no TLS relocation
  (MEASURED, `readelf -r`: only `R_X86_64_PC32`, `PLT32`, `REX_GOTPCRELX` and `64`). The C archive
  of `async_rt` uses `__tls_get_addr`, the general-dynamic model of position-independent code. In
  a static executable the linker rewrites it to the local-exec model, and musl's start code sets up
  the one TLS block from `PT_TLS` (INFERRED from how lld and musl work). MEASURED: the musl link of the service reported no TLS name among
  its errors; and step 2 runs a program whose C uses thread-local storage built for musl,
  position-independent: s2n-tls's `s2n_errno` is a `__thread` variable, and
  `//tools/build/examples/s2n_tls:test_s2n_handshake_static` completes a TLS 1.3 handshake.
- **The main thread's stack** is the kernel's, sized by `RLIMIT_STACK`, as for a dynamic program.
- **Other threads.** musl gives a thread 128 KiB unless told more (`DEFAULT_STACK_SIZE`,
  `src/internal/pthread_impl.h:197` of the musl zig 0.12.0 ships). It takes the `p_memsz` of
  `PT_GNU_STACK` as the default when larger, up to 8 MiB (`src/env/__init_tls.c:98-102`,
  `DEFAULT_STACK_MAX`). glibc gives `RLIMIT_STACK`, usually 8 MiB. The link therefore states
  `-z stack-size=8388608`: every thread started without a size gets 8 MiB, as on glibc. MEASURED: the
  probe link, which did not state it, has a `PT_GNU_STACK` of 16 MiB, zig's default; stating it
  keeps the value from changing with a zig pin. komira's own threads that need a size set it
  (`komira_pthread_create_sized`, `src/async_rt/reactor/_posix_shim.c`).
- **No hidden threads.** The static runtime starts no thread pool (section 3.2), so a static
  program has only the threads its code starts. A dynamic program has Modular's pool as well.

### 4.3 `dlopen`

musl's `dlopen` in a static program returns null with "Dynamic loading not supported"
(`src/ldso/dlopen.c`, STATED). A program that needs a library at run time therefore cannot be
static. The closure's declarations say which libraries open one: `mojo_library(dlopen = [...])`
(tools/build/mojo/dlopen.bzl), and the packer holds the sources to them. `static = True` reads
`dlopen_closure` of the program's closure at analysis and refuses a closure that declares any,
naming each library and soname. No library of komira declares one; the refusal is held by the
negative fixture `tests//negative/static:dlopen`.

**The codecs are linked into every build (decided).** `zlib` and `compression` used to open
`libz`, `libbz2` and `liblzma` from the host, which kept every closure holding them from being
static. Now `zlib` links zlib 1.3.1 (`//third_party/zlib:zlib`), and `compression` links bzip2
1.0.8 (`//third_party/bzip2:bzip2`) and the liblzma of xz 5.8.5 (`//third_party/xz:lzma`), as it
already linked zstd and snappy and as `lz4` links lz4. Each is built from its pinned tarball by
komira's C rules, with every global renamed `komira_<library>_`, and it is linked the same way in
every build, shared or static. The other choice was to link a codec only into a static closure and
keep opening the host's library elsewhere. It was not taken, for these reasons:

- It is two ways to reach one library. Each codec call would have two call sites, a handle call
  and a direct call, and each would need its own tests.
- The host's library is not pinned, so a codec's answers followed the host's version. A truncated
  .xz stream came back as a short destination with a liblzma older than 5.8.4, and as a data error
  from 5.8.4 on. Linked, every build answers as the pinned version does.
- The prefix keeps the linked copy apart from any other copy in the process. Mojo's runtime loads
  libLLVMSupport, which exports its own zlib, which is why `zlib` opened libz with `RTLD_DEEPBIND`.
  A process that embeds libkomira may also load the system's libz, libbz2 or liblzma.
- The wheel and the conda packages need no codec library from the host, and libkomira no longer
  probes for one.

The cost is that the codec code is in every program and library that holds `compression` or
`zlib`, whether or not it uses that codec.

The service of section 2 reaches `compression` through `async_rt` and `arrow`, and `zlib` through
`compression` and through `objectstore_s3` (STATED: the BUCK files, as
`buck2 uquery "somepath(//src/job_supervisor:job_supervisor_main, //src/compression:compression)"`,
the same from `//src/compression:compression` to `//src/zlib:zlib`, and the same from the service
to `//src/zlib:zlib`, whose path runs through `objectstore_s3`). With the codecs linked, `job_supervisor_main_static` links
static and is the test of that change (section 5).

Name lookup: musl's `getaddrinfo` reads `/etc/hosts` and `/etc/resolv.conf` and has no NSS
modules (INFERRED from musl's design; nothing here ran it). A static program in a root with no
`/etc` resolves only numeric addresses.

### 4.4 The probe

A probe of sections 3 and 4 ran on the farm (MEASURED): the empty and the hello objects of section
2, linked by `zig cc -target x86_64-linux-musl -static` with a C file defining the 12 entry points
as section 3.2 does, give two files that `file` reports as "statically linked" with no
dynamic section (`readelf -d`), 223,408 and 254,888 bytes. A farm action ran both. The empty
program exited 0; hello printed `hello from mojo` and exited 0. The arm64 hello linked the same
way (section 7). Build of the probe: `Commands: 4 (cached: 0, remote: 4, local: 0)`. The probe is
not part of this pull request; step 1 builds the real thing with its tests.

## 5. The tests that prove it

Every test runs as a build action on the farm, or as a named integration target (rule T12: no test
touches the host's real files). Every target and fixture this table names is new, and so is
`tools/build/examples/static` (new), which holds the fixtures.

| test | what it proves | step |
|---|---|---|
| `static_elf` validation of every static program | the file is an ELF executable for the platform's CPU with no `PT_INTERP`, no `PT_DYNAMIC` and so no `DT_NEEDED`; a Zig tool (new) that adds a program-header reader to `tools/build/native/native_elf.zig`, which reads symbols and `DT_NEEDED` today; not `file` or `readelf` (rule B4). Its negative fixture: the ordinary `hello`, refused for its interpreter and its 3 `NEEDED` entries (MEASURED: `libKGENCompilerRTShared.so`, `libpthread.so.0`, `libc.so.6`) | 1 |
| `[run_check]` of `//tools/build/examples/static:hello` and the fixtures `globals`, `argv`, `alloc`, `raises` | the program runs from its runnable directory, which has no `lib/`; each fixture asserts one row of section 3.2 by its output: two lookups of one global give one pointer and `destroy` runs in reverse order at exit; `argv` round-trips; `alloc` of alignment 0, 8, 64 and 4096 gives aligned addresses | 1 |
| `maps` fixture | the running program reads `/proc/self/maps` and prints each file-backed mapping; its expected output is its own path only: no shared object is mapped, on a host that has `ld.so` and `libc.so.6` | 1 |
| `rt_entries` negative fixtures | a program that uses the standard library's tasks is refused naming `KGEN_CompilerRT_AsyncRT_Execute` and its file (rule T15); a closure that declares `dlopen` is refused at analysis naming the soname | 1 |
| `:entries_golden` | the defined names equal the fixtures' imports and the golden (section 3.3) | 1 |
| `cadd` and `snappy` of `tools/build/examples/static`, with `[run_check]` | a C library reached through a Mojo package's `c_link` (compiled at the C floor, which `add.c` asserts), and a C++ library with `-lc++` (zig's libc++ for musl), link static, pass `static_elf` and run; `snappy_roundtrip.c` compiles only against musl's headers | 2 |
| `//tools/build/examples/aws_lc:test_aws_lc_static` and `//tools/build/examples/s2n_tls:test_s2n_handshake_static` | aws-lc's self tests and known-answer vectors, and an s2n-tls TLS 1.3 handshake, pass in their musl build, linked static | 2 |
| `tests//functional/s2n_probes:musl` and `red_builds_s2n_probes_musl` | each probe of `features_musl.bzl` compiles for musl, and each other probe fails there | 2 |
| `static_select` of `tests//negative/static` | `static` given by a `select` that chooses True is refused at analysis, naming the target | 2 |
| `zlib` and `codecs` of `tools/build/examples/static`, with `[run_check]` | a static program inflates the pinned zlib tarball to its trailer's length and extracts `zlib.h` equal to the archive's own; another round trips one input through zstd, the LZ4 frame, gzip, snappy, bzip2 and xz; both pass `static_elf` | the change that links the codecs (section 4.3) |
| `//src/job_supervisor:job_supervisor_main_static` | the service of section 2 links static with its C libraries built for musl, and `static_elf` passes | the change that links the codecs (section 4.3) |
| `static_pid1` | a Zig runner starts the program as PID 1 of a new PID namespace; the program starts a child that starts a grandchild and exits; the runner sends SIGTERM; the program reaps the orphan (no zombie is left in the namespace, read from `/proc`), forwards SIGTERM to its job and exits with its stated code | 3 |
| `static_root_integration` | a farm job in an image that holds only the program (no `ld.so`, no `libc.so`, no shell) runs it, as PID 1 of the container, and the job's result is the program's output and exit status | 3 |
| static `mojo_bundle`, `bundle_tarball`, `oci_image` of hello | the formats hold a static program with no `lib/`; the image runs it | 4 |
| arm64 `static_elf` and `[run_check]` | the arm64 file is checked on every build; its run is a target compatible with linux-arm64 only, which runs when arm64 workers exist | 5 |

What the farm allows, for `static_pid1` (MEASURED by a probe action on a linux-x86_64 worker):

- An action runs as an unprivileged user with no capabilities and a seccomp filter, in a container
  whose PID 1 is the farm's own init.
- `unshare(CLONE_NEWPID)` alone is refused.
- `unshare(CLONE_NEWUSER | CLONE_NEWNS | CLONE_NEWPID)` is allowed, and the first child forked
  after it is PID 1 of the new namespace. So `static_pid1` needs no change to the farm.
- `chroot` inside that namespace is refused (`EPERM`). An action therefore cannot make a root with
  no shared library itself. The `maps` fixture proves the program maps none, and
  `static_root_integration` proves it runs where none exists.

`static_root_integration` needs the farm to run a job in an image the build makes. How the farm
takes such an image without an upload is not settled here (section 10).

The failure and boundary cases above are complete for this design because each refusal of section
1 has a fixture, each row of section 3.2 that differs from Modular's library has a run, and each
property of the end state (no interpreter, no library mapped, PID 1, a root with no libraries, the
second CPU) has one test.

## 6. What changes for existing targets

Nothing, until a target sets `static = True`. The attribute defaults to `False`; ordinary
programs keep Modular's runtime libraries, the runnable directory's `lib/`, and the loader
checks of section 8 of tools/build/tests/README.md. The C libraries are compiled for musl only when a static
program's closure holds them, so their glibc actions keep their keys: an ordinary program's
`_static_deps` is empty, so its graph has no musl configuration, and the glibc arms of the
toolchain and of s2n-tls's feature `select` are as they were.

## 7. linux-arm64

The platform table has a `linux-arm64` row with its compiler pin, `target_cpu` `generic` and
`zig_triple` `aarch64-linux-gnu.2.34` (STATED, tools/build/platforms/table.bzl). The farm has no
arm64 workers today.

MEASURED: on an x86_64 worker, the pinned x86_64 compiler with `--target-triple
aarch64-unknown-linux-gnu` made an AArch64 object of hello that imports the same 14 symbols as the
x86_64 one; `zig cc -target aarch64-linux-musl -static` linked it with the probe runtime into a
statically linked AArch64 executable (1,170,824 bytes, no dynamic section). It was not run: there
is no arm64 worker.

What a static arm64 program needs:

1. A cross toolchain: for a `linux-arm64` target, the Mojo toolchain's compiler is the x86_64 one,
   with `--target-triple aarch64-unknown-linux-gnu` and the row's `target_cpu`. A static program
   needs no runtime libraries, so nothing of the arm64 compiler package is used. The ordinary
   (dynamic) arm64 program is not part of this page.
2. The row's `static_zig_triple`, `aarch64-linux-musl`, and the C libraries built for it. aws-lc's
   aarch64 assembly lists are generated but not built yet (tools/build/mojo/README.md, "C and
   C++"); its C fallback is the first choice, and the assembly a later change.
3. The run tests: the same fixtures, with `target_compatible_with` linux-arm64, a
   `komira-limit:static-arm64-run` marker and its row in tools/build/platforms/limits.tsv (rule
   B3). The row is deleted when arm64 workers run them.

The x86_64 cross-compile of a Mojo object is MEASURED for hello only. The closure of a service
compiles the same way (INFERRED); step 5 builds the service for arm64 as its test.

## 8. Licences

| code in a static program | licence | what the program's distribution must carry |
|---|---|---|
| the copied functions of `static_rt.c` (`fprintf`, `GetArgV`, `SetArgV`, the allocator of `AlignedAlloc.cpp`) | Apache-2.0 with LLVM exceptions, Modular's files at the pinned tag | the LLVM exception lets object code be redistributed without sections 4(a), 4(b) and 4(d); komira records it regardless, as `NOTICE` does for libc++. The source file keeps Modular's copyright line and licence header, and says which parts were changed (section 4(b) of the licence, for the source) |
| the rest of `static_rt.c` | komira's, Apache-2.0 | (LICENSE) |
| musl, from zig | MIT | the copyright notice and permission notice, in `NOTICE` |
| zig's compiler runtime, linked into every zig link | MIT | same |
| LLVM libc++ and libc++abi, when a closure library is C++ | Apache-2.0 with LLVM exceptions | already in `NOTICE`, item 3 |
| the C libraries of the closure (aws-lc, s2n-tls, ...) | theirs | already in `NOTICE`, in its numbered list |

Nothing of Modular's binary package is in a static program: no file under the Modular Community
License Terms. The repository's `LICENSE` at `mojo/v1.1.0` and `mojo/v1.2.0` states that the
repository is licensed under Apache-2.0 with LLVM exceptions, and Modular's repository has no
`NOTICE` file at either tag (MEASURED, `git ls-tree`).

Step 1 updates `NOTICE` (a section "Static programs") and
[wheel_licence_audit.md](wheel_licence_audit.md) (a section on static programs: they are not in
the wheel, and the table above is what they carry) in the same pull request as the code.

## 9. The order of work

Each step is one pull request. Each writes its tests first; they fail before the code exists.
Step K60 of komira-ai/hostkeeper's `docs/design/mojo-hostkeeper.md` (a static link mode, which
that page asks komira to design) builds against step 1: its fixture program uses `static = True`.

| step | what | where | tests (first) | what it proves |
|---|---|---|---|---|
| 1 | `static_rt.c`, `entries.tsv`, `rt_entries`, `static_elf`; `mojo_binary(static = ...)` on linux-x86_64 for closures with no C library (a closure with one is refused at analysis by name until step 2), the `dlopen` and macOS refusals; `NOTICE` and the audit | `third_party/mojo_compiler_rt`, `tools/build/mojo`, `tools/build/native`, `tools/build/examples/static` | the rows of section 5 marked 1 | a Mojo program is one static file that runs with no library mapped, and a pin bump that adds an entry point fails by name |
| 2 | The `static_zig_triple` column; the C libraries of a static closure built for musl, with s2n-tls's probes run for musl; the C refusal of step 1 removed | `tools/build/platforms`, `tools/build/toolchains`, `tools/build/mojo`, `third_party/s2n-tls` | the rows of section 5 marked 2: the s2n-tls and aws-lc known-answer and handshake examples pass in their musl build; C and C++ fixtures link and run | a program with C and C++ libraries, TLS among them, is static. The service's own test waits for the codecs (section 4.3) |
| 3 | `static_pid1` and its Zig runner; `static_root_integration` | `tools/build/mojo/static`, `src/job_supervisor` | the two rows of section 5 | the program is a container's init and runs in a root with nothing else |
| 4 | Static program bundles: `mojo_bundle`, `bundle_tarball` and `oci_image` accept a static binary and carry no `lib/` | `tools/build/package` | the package formats test (section 16 of tools/build/tests/README.md) for a static hello | a static program ships with the existing formats |
| 5 | linux-arm64: the cross toolchain, the arm64 C libraries, the arm64 fixtures under `komira-limit:static-arm64-run` | `tools/build/toolchains`, `tools/build/platforms` | arm64 `static_elf` of every fixture and of the service | the arm64 file is right; its run waits for workers |

Steps 2 and 3 can run at the same time once step 1 has merged.

## 10. What this page does not settle

1. **The farm image for `static_root_integration`.** The test needs a farm job in an image that
   holds only the program. The farm selects an image by a property of the execution platform, but
   an image that a build makes must reach the farm, and this page uploads nothing. The farm's
   owners decide how a job takes a built image; until then step 3 lands `static_pid1` and the
   integration target stays a held step.
2. **The pin.** `mojo/v1.2.0` is the newest published tag; the toolchain pins 1.1.0 (tools/build/platforms/
   table.bzl). Every file this page copies from is byte-identical at the two tags (section 2), so
   the choice does not change the design; `entries.tsv` names the tag of the pin it is built at.
3. **A stack trace on a fault.** The static runtime prints none (section 3.2). If an operator
   needs one, a later change can install komira's own handler; this page does not design it.
4. **Programs that need the standard library's tasks.** They are refused (section 3.3). Serving
   them needs Modular's async runtime, which is option (b) of
   [mojo_runtime_from_source.md](mojo_runtime_from_source.md). komira's programs use komira's own
   `async_rt` instead (the service imports no task entry point, section 2).
