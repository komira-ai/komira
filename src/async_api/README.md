# async_api

Cancellation token, detached-drop spawn, the dispatcher / worker-pool / fork-join / scale-signal trait contracts, and the pool-depth counter.

The package root re-exports nothing; import each name from its module:

- `async_api.token`: `CancellationToken` (a tree of cancellation
  flags: cancelling a token cancels its descendants, never its ancestors) and
  the `Cancellable` trait.
- `async_api.spawn_drop`: `spawn_drop(value)` destroys a value on a
  detached background thread (inline if the thread cannot be created).
- `async_api.parallel_dispatch`: the `ParallelDispatch` trait a
  dispatcher implements, and `NoDispatch`, a conformer that owns no workers.
- `async_api.worker_pool_traits`: `KeepAlive` and `Segment`, the
  state and per-worker task contracts of `run_with_state`.
- `async_api.shared_chunk_work` and
  `async_api.fork_join_shared`: the `SharedChunkWork` trait and
  `fork_join_shared`, which runs a chunked job whose chunks write disjoint
  slots of one shared payload, across a dispatcher's workers or inline.
- `async_api.scale_signal`: the `ScaleSignal` trait.
- The pool-depth counter is a C counter of dispatches in flight;
  `fork_join_pool_depth()` reads it, and a fork-join wave that finds it above
  zero runs its chunks inline.

## Examples

Cancellation flows down a token tree, never up. The first reason given wins,
and the never-cancelled token ignores `cancel`:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from async_api.token import CancellationToken


def main() raises:
    var root = CancellationToken.new()
    var child = root.child()
    var shared = root.clone()  # the same token, a second owner

    var leaf = child.child()
    leaf.cancel("leaf done")
    assert_true(leaf.is_cancelled())
    assert_false(child.is_cancelled())  # not upward

    root.cancel("deadline")
    root.cancel("ignored")  # idempotent: the first reason stays
    assert_true(shared.is_cancelled())
    assert_true(child.is_cancelled())  # downward
    assert_equal(child.reason(), "deadline")
    assert_equal(leaf.reason(), "deadline")  # the outermost reason wins

    var never = CancellationToken.never()
    never.cancel("no effect")
    assert_false(never.is_cancelled())
```

A shared-payload fork-join: each chunk squares its own slice of the input into
the same output list. `has_pool=False` with `NoDispatch` runs the chunks
inline on the calling thread; a pooled dispatcher (one implementing
`ParallelDispatch`) runs the same work across its workers. Outside any
dispatch the pool depth is zero:

```mojo module
from std.testing import assert_equal
from async_api.fork_join_shared import fork_join_pool_depth, fork_join_shared
from async_api.parallel_dispatch import NoDispatch
from async_api.shared_chunk_work import SharedChunkWork
from async_api.token import CancellationToken


@fieldwise_init
struct SquareChunk(SharedChunkWork):
    var chunk_len: Int

    def process[In: Deinitable, P: Movable & Deinitable](
        self, chunk_id: Int, n_chunks: Int, ref input: In, mut payload: P
    ) raises:
        # squares() below binds both In and P to List[Int].
        ref src = rebind[List[Int]](input)
        ref dst = rebind[List[Int]](payload)
        for i in range(chunk_id * self.chunk_len, (chunk_id + 1) * self.chunk_len):
            dst[i] = src[i] * src[i]


def squares(imm values: List[Int], chunk_len: Int) raises -> List[Int]:
    var serial = NoDispatch()
    return fork_join_shared[
        SquareChunk, List[Int], List[Int], origin_of(values), NoDispatch,
        has_pool=False, disp_o=origin_of(serial),
    ](
        SquareChunk(chunk_len),
        values,
        List[Int](length=len(values), fill=0),
        len(values) // chunk_len,  # chunks
        2,  # fewest chunks worth dispatching
        0,  # worker cap: 0 means the dispatcher's own count
        None,  # no dispatcher
        CancellationToken.never(),
        UInt32(0),  # sched-trace site id
    )


def main() raises:
    assert_equal(squares([1, 2, 3, 4, 5, 6], 2), [1, 4, 9, 16, 25, 36])
    assert_equal(fork_join_pool_depth(), Int64(0))
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `async_api`, version 0.1.0
(`mopm.toml`). The library is `src/async_api/` (the modules above), its tests are `tests/`. It depends on one
package, `atomic_alias`, a sibling directory (`[dependencies]` of `mopm.toml`: `{ path = "../atomic_alias",
version = "0.1" }`), so the `.conda` of this package records `mojo-komira-ai.atomic_alias >=0.1,<0.2` as a dependency and
holds none of that package's files. The pool-depth counter is a native library of the package,
`[native.komira_concurrency_pool_depth]` in `mopm.toml`: `mojo_package` compiles `native/komira_concurrency_pool_depth.c`
into `libkomira_concurrency_pool_depth.a`, links it into the tests of this package and of every package that depends on
it, and packs it into the package under `lib/`. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependency, the native library, where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependency, as `mopm lock` writes them (no registry is reached: the only dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the workspace of the sibling; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test,
the C file, a manifest of this package or of the sibling, run `buildrules mojo sync` with both packages staged, commit
what it writes, and build `komira//src/async_api:lib` on the farm.

`:conda` is the `.conda` of the mopm package (`mojo-komira-ai.async_api-0.1.0-mojo1.1.0_0.conda`): the `.mojoc` and
`lib/libkomira_concurrency_pool_depth.a`. `:async_api` is `:lib` as komira's Mojo rules take it
(`mojo_adopted_library`): a package that lists it in `deps` links the same archive. It also compiles and runs the README's
examples above (`[tests][readme]`) against `:lib`. The shared library `libkomira_async_api_native.so.1`
(`:komira_async_api_native`) is the release set's packaging of the same C file.
