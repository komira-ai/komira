# Mojo safety and idioms: pointers, origins and the 1.0 spellings

## What is it for, and what is out of scope?

This doc explains how Mojo code in this repository keeps memory safe, and which spellings the pinned compiler requires. It is for anyone writing or reviewing a `.mojo` file here. It says what each rule protects, how the code follows it, and what holds it today.

The design rests on one idea: the compiler can only keep a value alive while it can see who borrows it. A Mojo reference carries an **origin**, the value it borrows from, and the compiler destroys a value right after its last use. A raw pointer with a concrete origin stays visible to that analysis; a pointer with a wildcard origin, or one made from an integer, does not. So raw pointers stay inside the module that owns the memory, and the public API speaks in values, references and views.

Out of scope:

- The build rules, the compiler pin and packaging: see [the Mojo rules](../../tools/build/mojo/README.md) and [the toolchains](../../tools/build/toolchains/README.md).
- The buffer, view and slab types themselves: see [columnar memory](columnar_memory_and_arrow.md#what-do-the-collections-and-simd-kernels-provide).
- The worker pool that runs parallel work, which belongs to the async runtime.

## How does it work?

A Mojo package here exposes safe types and keeps its unsafe code private:

```
caller module                      owning module (e.g. containers)
  value / ref [origin] T   ───►      struct with private raw storage
  ByteView[origin]         ◄───        Pointer with a concrete origin
  OwnedPointer[T]                       + a `# SAFETY:` comment
```

### Which pointer type should I use?

Take the first of these that works:

1. **No pointer.** Pass a value, or `ref [origin] T` for a large one.
2. **`OwnedPointer[T]`**, one owner and a stable heap address, like Rust's `Box<T>`.
3. **`ArcPointer[T]`**, shared ownership through an atomic count, like Rust's `Arc<T>`, for a value that two scopes own with no common owner.
4. **`Pointer[T]` with a concrete origin**, inside a struct or module only, with a `# SAFETY:` comment that says why the access is sound.

`Pointer` is Mojo's one raw pointer type; `MutPointer`, `ImmPointer` and `OpaquePointer` (with `MutOpaquePointer` and `ImmOpaquePointer`) are names for it, and the rules for it apply to each. The pinned compiler still accepts `UnsafePointer` as a deprecated name of `Pointer`; Mojo 1.3 removes that name, and the tree does not write it.

### Which pointer spellings does the code use?

The ones Mojo 1.3 keeps. Every operation that the compiler cannot check is a method or function whose name starts with `unsafe_`, so a reader finds each one by that prefix. The pinned compiler accepts both columns and warns on the left one; Mojo 1.3 removes the left column.

| Not written | Written |
|---|---|
| `UnsafePointer[T, origin]`, `UnsafePointer(to=x)` | `Pointer[T, origin]`, `Pointer(to=x)` |
| `p.load(...)`, `p.store(...)`, `p.strided_load(...)`, `p.strided_store(...)`, `p.gather(...)`, `p.scatter(...)` | `p.unsafe_load(...)`, `p.unsafe_store(...)`, `p.unsafe_strided_load(...)`, `p.unsafe_strided_store(...)`, `p.unsafe_gather(...)`, `p.unsafe_scatter(...)` |
| `p.bitcast[U]()`, `p.address_space_cast[...]()`, `p.mut_cast[...]()` | `p.unsafe_bitcast[U]()`, `p.unsafe_address_space_cast[...]()`, `p.unsafe_mut_cast[...]()` |
| `p.take_pointee()`, `p.free()` | `p.unsafe_take_pointee()`, `p.unsafe_free()` |
| `p - n`, `p += n`, `p -= n` | `p.unsafe_offset(-n)`, `p = p.unsafe_offset(n)`, `p = p.unsafe_offset(-n)` |
| `memmove(...)` | `unsafe_memmove(...)` |
| `alloc[T](n)` | `unsafe_alloc[T](n)`, imported from `std.memory.alloc`, released with `unsafe_free()` |

Two spellings stay as they are on the pinned compiler: `p + n` and `p[i]` are deprecated in favour of `p.unsafe_offset(n)` and `p[unsafe_offset=i]` but Mojo 1.3 keeps them, and an owned allocation, `alloc(Layout[T](length=n))`, waits for the 1.3 pin because the pinned compiler's `Layout` takes `count=` and 1.3's takes `length=`.

### How do the collection types keep pointers private?

They lend views and references whose origin is the collection. `ByteView[origin]` in `src/byte_buffer/src/byte_buffer/byte_view.mojo` is parameterised on the origin of the bytes it views, so a view cannot outlive its source. `Slab[T]` in `src/containers/src/containers/slab.mojo` stores its elements in a `List[UInt8]` field, `_bytes`, and returns elements by reference or by move (`take_slot_unchecked`, `swap_remove`).

### How do I move a field out of a struct?

Use a primitive that ends the source's ownership on the record: `Optional.take()`, `OwnedPointer.into_inner()`, the standard library's `swap(field, default)`, `List.pop()`, or `Slab.take_slot_*`. Taking a field's address and calling `unsafe_take_pointee()` on it is a **partial move via a pointer**: the compiler still believes the field is live and destroys it again when the struct dies.

### How is work run in parallel?

Through a fork-join dispatcher, never through the standard library's `parallelize[`. `async_api` defines the contract in `src/async_api/`: the `ParallelDispatch` trait, whose one method `run_with_state[State, T]` runs a closure over a shared state on the dispatcher's workers, and `fork_join_shared` (`fork_join_shared.mojo`), which splits work into chunks and runs them on a `ParallelDispatch` or inline. The async runtime supplies the real dispatcher. `NoDispatch` is a zero-sized serial stand-in: a caller with no dispatcher names it, and the branch that would call it is removed at compile time.

### How do I call a C function?

With `external_call`, from the module that owns the foreign resource, behind a safe function. The convention is a `# FFI-BOUNDARY:` comment that names the library and who owns and frees each pointer; 21 of the 46 non-test files under `src/` that call `external_call` carry one. Do not declare libc's `read` or `open` again: the Mojo standard library already binds both, and a second declaration with a different signature fails to lower on Linux only. When a call depends on platform constants, put it in a C shim instead: `MmapRegion.open_readonly` in `src/byte_buffer/src/byte_buffer/mmap_region.mojo` calls the C shim `komira_open_ro` (`src/libc/native/komira_libc_posix.c`), which calls `openat` with the platform's own `AT_FDCWD` (-2 on macOS, -100 on Linux).

### Which Mojo 1.0 spellings does the compiler require?

The toolchain pins Mojo `1.3.0` (the `mojo-compiler` packages in `tools/build/cells/toolchains/mojo_pins.bzl`). Each of these became a compile error in Mojo 1.0.0 and neither the 1.1.0 nor the 1.3.0 release restores any of them, so the compiler enforces the rule; the right-hand column says how to choose among the fixes.

| You write | 1.0.0 wants | Choosing |
|---|---|---|
| `len(s)` on a `String` or `StringSlice` | `s.byte_length()`, `len(s.codepoints())` or `len(s.graphemes())` | Bytes for buffers and offsets, code points or graphemes for text shown to people. |
| an implicit copy of an `Array[T, N]` | `x^` or `x.copy()` | `^` when the value is dead afterwards (a `return` or a hand-off); `.copy()` when it is read later, with a comment naming that read. |
| an implicit `Int` to `UInt8` (or other sized integer) conversion at a call | an explicit `UInt8(x)`, `Int(x)` | The conversion is removed in both directions. |
| `x = String(x[byte=0:n])`, a value rebound to a slice of itself | an owned temporary: `var t = String(x[byte=0:n])`, then `x = t^` | The compiler refuses to borrow a value and construct into it in one call; the temporary adds no allocation. |
| `mut self: Slab[_T]` to refine a method's receiver | `where conforms_to(Self.T, Movable)` after the signature | The diagnostic names a `where` clause but not this spelling. |
| `ref [self._rows]` on a method that returns `self._rows[i]` | `ref [origin_of(self._rows[i])]` | The origin of an element differs from the origin of its container field; the diagnostic prints a notation that is not accepted as input. |
| `sys.env_get_string` | a per-site decision | It is deleted. It read a compile-time `-D` define, so `os.getenv`, a run-time read, is a different program. |

## Why is it built this way?

### Why must a raw pointer stay inside one module?

**Decision.** A public function takes and returns no pointer type; raw pointer arithmetic lives in one struct or module behind `get`, `set` and index operations.

**Because.** A pointer in a signature moves the arithmetic to every caller, so the same offset logic is written, and can be wrong, in N places instead of one. A typed view or reference carries its origin, so the compiler keeps the source alive for as long as the caller holds it.

**Alternatives weighed.**

- A pointer in the signature with a concrete origin: the origin keeps the memory alive, but every caller still repeats the arithmetic and its bounds checks.

**Revisit if.** Mojo gains a checked slice or span type that covers these uses with no copy; the rule would then collapse to "use it".

### Why are wildcard origins banned?

**Decision.** A pointer is not given the origins `MutAnyOrigin`, `ImmutAnyOrigin` or `MutExternalOrigin` (or its Mojo 1.1 name `MutUntrackedOrigin`, which the pinned compiler also accepts), and it is not made from an integer with `unsafe_from_address=`.

**Because.** A wildcard origin tells the compiler nothing about which value the memory belongs to, so the compiler may destroy that value before the last read through the pointer. The typical failure: a struct with a heap-owning field (a `List`, a `String`) stored in a byte-backed slab through a wildcard pointer. The compiler frees the inner buffer while the struct is still in use, and the next read returns freed allocator bytes and crashes. A struct field of wildcard type is worse on destroy-and-recreate cycles, because the allocator hands the old bytes to the next object.

**Alternatives weighed.**

- Treat it as a compiler bug: the crash follows from the cast, and it reproduces on the pinned compiler.
- Keep the value alive with `_ = value`: the compiler may still move the destruction, so it is not a guarantee.

**Revisit if.** Mojo can express the origin of bytes inside a `List[UInt8]` at a typed API, which would remove the need for the cast in byte-backed containers.

### Why is the standard library's parallelize banned?

**Decision.** Parallel work runs on a `ParallelDispatch`, never on `parallelize[`.

**Because.** `parallelize` fans out onto the standard library's own thread pool, a second pool of workers that the runtime's topology-aware scheduler cannot see, pin or limit. Its `@parameter` closures also capture their environment through wildcard origins, the class of bug the previous section describes.

**Alternatives weighed.**

- Allow `parallelize` with per-site review: each use still adds the second pool, which the runtime's scheduler cannot see.

**Revisit if.** The standard library lets a caller supply the worker pool.

## What must always hold?

The build checks every rule of the list but the last: `//:pointer_lint` (the `pointer_lint` lint, `tools/build/lint/defs.bzl`; its action, the Zig tool `tools/build/lint/pointer_lint.zig`, says what each rule matches) reads every `.mojo` file of the repository and fails `./buck2 build //...` on a site no ledger holds. The last is held by review.

- **No `unsafe_from_address=`** (rule `from_address`).
- **No partial move via a pointer** (rule `partial_move`): `Pointer(to=<expr>.<field>).unsafe_take_pointee()`, or a name bound to a field's address and taken later in the same function. `MutPointer`, `ImmPointer`, the 1.1 name `UnsafePointer` and the 1.1 method `take_pointee` count the same.
- **No new declaration of the reserved libc `read` or `open`** (rule `libc_redeclare`): `external_call["read", ...]` or `external_call["open", ...]`.
- **No `parallelize[`** (rule `parallelize`). Today the spelling appears in `src/` only in comments.
- **No call of a Mojo runtime entry point by its C name under `src/`** (rule `runtime_entry`): `external_call["KGEN_CompilerRT_...", ...]`. The compiler and the standard library call them; the names are Modular's internals, and the static runtime of a static program (`third_party/mojo_compiler_rt`) defines only some of them.
- **No public function takes or returns a pointer** (rule `public_pointer`): a signature naming a pointer type (`Pointer`, `MutPointer`, `ImmPointer`, `OpaquePointer`, `MutOpaquePointer`, `ImmOpaquePointer`, or the 1.1 name `UnsafePointer`), of a module-level function or a method of a public struct or trait, in a library file (under `src/`, not in `tests/`, no path segment starting with `_` but `__init__.mojo`).
- **No wildcard origin outside a module's FFI internals** (rule `wildcard_origin`: `MutAnyOrigin`, `ImmutAnyOrigin`, `MutExternalOrigin`, `MutUntrackedOrigin`). The FFI modules are the rows of `tests/pointer_lint_ffi.tsv`; each must hold a comment line starting `# FFI-BOUNDARY:` and name a wildcard origin.
- **Every `Pointer` carries a `# SAFETY:` comment** that gives a soundness argument and names a concrete origin.

The sites that were in the tree when the lint landed are the rows of `tests/pointer_lint_holds.tsv`, one per rule and file with an exact count and a reason. One more site than a row holds fails the build naming it; one fewer fails too, asking for the row to be lowered or deleted, so the ledger only shrinks. Comments, docstrings and string literals are not read, and a statement over several lines is read as one.

The spelling rules of the 1.0 table are different: the compiler refuses the old spelling, so every build checks them. The pointer spellings are not checked yet: the pinned compiler only warns on the old ones, and the move to Mojo 1.3 makes each of them a compile error.

## Where is the code?

| File | Holds | Key types and functions |
|---|---|---|
| `src/byte_buffer/src/byte_buffer/byte_view.mojo`, `slab.mojo` | the view and slab types that keep pointers private | `ByteView`, `Slab` |
| `src/async_api/src/async_api/parallel_dispatch.mojo`, `fork_join_shared.mojo` | the parallel dispatch contract | `ParallelDispatch`, `NoDispatch`, `fork_join_shared` |
| `src/byte_buffer/src/byte_buffer/mmap_region.mojo`, `src/libc/native/komira_libc_posix.c` | an FFI boundary through a C shim that resolves platform constants in C | `open_readonly`, `komira_open_ro` |
| `tools/build/cells/toolchains/mojo_pins.bzl` | the compiler pin | the `mojo-compiler` 1.3.0 packages |
| `tools/build/lint/pointer_lint.zig`, `mojo_tokens.zig`, `pointer_lint_test.zig`, `defs.bzl`; `tests/pointer_lint_ffi.tsv`, `tests/pointer_lint_holds.tsv` | the pointer lint, and its two ledgers | `pointer_lint`, `//:pointer_lint` |

Entry points:

- **Public API:** none; the rules apply to every Mojo file.
- **Execution starts at:** the compiler enforces the spellings at every build, and `//:pointer_lint` checks the pointer rules in every `./buck2 build //...`.

## How is it tested?

The spelling rules are tested by compiling the tree: `./buck2 build //...` fails on an old spelling. The pointer lint is test 42 of `tools/build/tests` (`tests//functional/pointer_lint:ok` builds a planted tree holding every rule's sites at their exact counts beside near misses; each target of `tests//negative/pointer_lint` fails naming one planted site or ledger defect).

## What are its limits and open questions?

- **Limit: the pointer lint reads text.** A wildcard origin or a pointer type reached through an alias or a type parameter is not seen, nor a field's address bound in one function and taken in another or through a second name, nor a move through a subscript (`to=x[i]`), nor a public struct's field typed with a pointer.
- **Limit: wildcard origins are common.** When the lint landed, its holds counted 1,232 wildcard origins in 170 files and the 13 FFI modules named the rest, 105 public signatures with a pointer in 33 files, 43 `unsafe_from_address=` in 23 files and 3 partial moves in one; `Slab.get_mut_interior` returns `ref [MutUntrackedOrigin] Self.T`. The ban describes new code; the holds describe the tree.
- **Limit: two Mojo 1.1 miscompiles have no check.** On Mojo 1.1 a program crashes when a `ref name = ...` alias is read inside a nested `@parameter` closure (the closure reads a dead slot), and copies zeros when `unsafe_memcpy`'s `src=` is a pointer to a local cast to an untracked origin. Pass the referent as a closure argument, and write the bytes explicitly.
- **Open question: should a pointer rule be a type check?** The pointer lint matches source text, so it misses a pointer type reached through an alias or a type parameter; a checker with type information would not. What would decide it is whether Mojo exposes such a checker.
