# The static Mojo runtime

A Mojo program calls a few C functions of Modular's runtime library
`libKGENCompilerRTShared` by name: the standard library's program start, its
allocator, its global table and its error path. An ordinary `mojo_binary` loads
that shared library. A static one (`mojo_binary(static = True)`,
[tools/build/mojo/static.bzl](../../tools/build/mojo/static.bzl)) links
`static_rt.c` instead, so the program is one ELF file with no program
interpreter and no shared library. The design is
[docs/design/static_mojo_programs.md](../../docs/design/static_mojo_programs.md).

| file | what it is |
|---|---|
| `static_rt.c` | the entry points, in C |
| `entries.tsv` | every Mojo runtime entry point: the file and line of Modular's source that defines it at the pinned tag, and whether `static_rt.c` defines it |
| `LICENSE.modular` | the licence of Modular's source (Apache-2.0 with LLVM exceptions), its repository's `LICENSE` at the pinned tag |
| `BUCK` | `:mojo_compiler_rt` (the archive), `:entries.tsv` and `:entries_golden` |

`:mojo_compiler_rt` is `libmojo_compiler_rt.a`: `static_rt.c` compiled by the
pinned zig for `x86_64-linux-musl` and archived. It needs only the C library.

## Each entry point

The pinned tag is `mojo/v1.3.0`, the one `entries.tsv` is read at. The functions
marked "copied" follow Modular's code of `System.cpp`, `Memory.cpp` and
`Support/lib/AlignedAlloc.cpp` at `mojo/v1.1.0`, which the file header of
`static_rt.c` names with Modular's notice and what was changed; the code of those
functions is the same at `mojo/v1.3.0`, where `System.cpp` differs only in
`KGEN_CompilerRT_PrintStackTraceOnFault`, which `static_rt.c` does not copy.

| entry point | in `static_rt.c` | what differs from Modular's library |
|---|---|---|
| `AlignedAlloc`, `AlignedFree` | copied: `malloc` up to 8 bytes of alignment, else `aligned_alloc` of the size rounded up; an alignment of 0 or less is the preferred one, 64 bytes on x86_64 and 16 on arm64; `free` | the C library's allocator, not tcmalloc; a size whose rounding up overflows gives null |
| `AsyncRT_GetOrCreateCPUDevice` | the address of one static byte: a device that never runs work | no thread pool is started |
| `AsyncRT_GetCurrentCPUDevice` | null: no thread of the program belongs to a device | none for the standard library's program start |
| `AsyncRT_ReleaseCPUDevice` | nothing to release | |
| `GetOrCreateGlobal`, `DestroyGlobals` | a table of at most 4096 names under one recursive mutex: a name is found by its bytes; `init` runs at most once per name, under the lock; a null `init` gives null; a null result of `init` is not stored; `DestroyGlobals` passes each value to its `destroy`, the last made first, and empties the table | Modular's table is lock-free for its first 4096 names; komira's takes the lock on every call. A 4097th name stops the program with a message |
| `SetArgV`, `GetArgV` | copied: the list of arguments, with one empty argument before `SetArgV` runs | the strings are the C start code's, not copies |
| `GetStackTrace` | 0: no trace | none by default: Modular's returns 0 too unless its configuration (`MODULAR_DEBUG`, `modular.cfg`) asks for traces, which a static program does not read |
| `PrintStackTraceOnFault` | nothing | a fault ends the program by the signal's default action, with no stack trace printed |
| `fprintf` | copied: `vfprintf` | none |

A program that imports any other entry point (the standard library's tasks
and parallel loops, core counts, Python paths, tracing) is refused before it
links: `rt_entries check`
([tools/build/mojo/tools/rt_entries.zig](../../tools/build/mojo/tools/rt_entries.zig))
reads the program's object, and names each such entry point with the file of
Modular's source that defines it, from `entries.tsv`.

## How it is tested

- The programs of [tools/build/examples/static](../../tools/build/examples/static)
  each hold one row of the table above by their output (`[run_check]`), and
  `static_elf` checks every one of them is one static ELF file.
- `:entries_golden` holds `entries.tsv` to what it describes: its static rows
  are exactly the names the archive defines and exactly the union of the names
  those programs import; its runtime rows are exactly the entry points the
  pinned runtime libraries define.
- `tests//negative/static` and
  [`analysis_refusals_static`](../../tools/build/selftest/analysis_refusals_static.zig)
  hold what a static program refuses.

## A pin bump

A new compiler pin can add, remove or change entry points. Three checks say so,
by name:

1. `:entries_golden` fails on every entry point the new runtime libraries
   define that `entries.tsv` has no row for, and on every row they no longer
   define.
2. `rt_entries check` fails every static program that imports an entry point
   `static_rt.c` does not define, before the link.
3. `:entries_golden` fails when the fixtures import a name that is no static
   row, or stop importing one.

Then read each copied function at the new tag (`git diff` of
`Mojo/lib/CompilerRT/System.cpp`, `Memory.cpp`, `Globals.cpp`, `AsyncRT.cpp`
and `Support/lib/AlignedAlloc.cpp` between the two tags), update `static_rt.c`
where its contract changed, and move the tag line and the `file:line` of each
row of `entries.tsv` to the new tag.
