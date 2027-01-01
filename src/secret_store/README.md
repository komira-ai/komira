# secret_store

The seam between code that uses a secret and code that knows where a secret
lives. `SecretStore` is a one-method trait: `resolve[RT](secret_ref, reactor)`
takes an opaque handle and the reactor of the caller's runtime `RT`, and
returns a `SecretValue`; it raises when the handle is unknown or the store
cannot answer. A store that sends a request sends it on that reactor and
starts no runtime of its own, so it can be called from a task on any runtime.
A synchronous program passes the reactor of the `BlockingRuntime` it built. `StaticSecretStore` is an in-memory conformer for
tests: you script `handle -> value` pairs with `put`, it counts every
`resolve` call, and an unscripted handle raises; it sends nothing, so it
leaves the reactor untouched.

`SecretValue` holds the plaintext in a fixed inline buffer of
`MAX_SECRET_LEN` (4096) bytes. It is move-only, its `Display` prints only the
length (`SecretValue(<redacted:NB>)`), the bytes are read through the scoped
`revealed_bytes()` span, and its destructor wipes the whole buffer through
`crypto`'s `zeroize_inline_array`. A value longer than
`MAX_SECRET_LEN` raises rather than being truncated. `SecretMeta` is the
names-only record a catalog holds (a handle plus two provider ordinals); it has
no path to a value.

The package ships no real store: a client for a secret service, a keychain
reader or a cache is written elsewhere and conforms to `SecretStore`.
`gcp_secret_store`, `secrets_azure` and `secrets_conjur` send on the reactor
they are given; `komira_secret_store_conformance` resolves with each of them
through the trait.

## Examples

Resolve a scripted handle, rotate it, and see an unknown handle refused:

```mojo module
from std.testing import assert_equal, assert_raises
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from secret_store import SecretStore, StaticSecretStore

comptime Blocking = BlockingRuntime[NoopSink]


def main() raises:
    var rt = Blocking.new(NoopSink(_placeholder=UInt8(0)))

    var store = StaticSecretStore()
    store.put("db/password", "hunter2")

    var v = store.resolve[Blocking]("db/password", rt.reactor())
    assert_equal(v.len(), 7)
    assert_equal(String(v), "SecretValue(<redacted:7B>)")  # printing never leaks
    var got = v.revealed_bytes()  # a view tied to `v`; it cannot outlive it
    var want = "hunter2".as_bytes()
    for i in range(len(want)):
        assert_equal(got[i], want[i])

    store.put("db/password", "rotated!")  # same handle, new value
    assert_equal(store.resolve[Blocking]("db/password", rt.reactor()).len(), 8)

    with assert_raises(contains="no secret for secret_ref"):
        _ = store.resolve[Blocking]("db/missing", rt.reactor())
    assert_equal(store.resolve_count(), 3)  # the failed call is counted too
```

A consumer binds its own store by conforming to the trait, and code generic
over `[S: SecretStore]` accepts it and passes on its caller's reactor:

```mojo module
from std.testing import assert_equal, assert_raises
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from secret_store import MAX_SECRET_LEN, SecretMeta, SecretStore, SecretValue


struct OneSecret(SecretStore, Movable):
    var name: String
    var value: String

    def __init__(out self, name: String, value: String):
        self.name = name
        self.value = value

    def resolve[
        RT: Runtime
    ](
        mut self, secret_ref: String, mut reactor: Reactor[RT.Sink]
    ) raises -> SecretValue:
        if secret_ref != self.name:
            raise Error("unknown ref " + secret_ref)
        return SecretValue.from_string(self.value)


def secret_length[
    S: SecretStore, RT: Runtime
](mut store: S, name: String, mut reactor: Reactor[RT.Sink]) raises -> Int:
    return store.resolve[RT](name, reactor).len()


def main() raises:
    comptime Blocking = BlockingRuntime[NoopSink]
    var rt = Blocking.new(NoopSink(_placeholder=UInt8(0)))
    var mine = OneSecret("api/token", "abc123")
    assert_equal(secret_length[OneSecret, Blocking](mine, "api/token", rt.reactor()), 6)

    var too_long = List[UInt8](length=MAX_SECRET_LEN + 1, fill=0x41)
    with assert_raises(contains="exceeds MAX_SECRET_LEN"):
        _ = SecretValue(Span(too_long))

    var meta = SecretMeta("api/token", 1, 0)
    assert_equal(
        String(meta),
        "SecretMeta(name_handle='api/token', provider_kind=1, reachability=0)",
    )
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/secret_store`, version 0.1.0 (`mopm.toml`). The library is `src/secret_store/`, its tests are `tests/`. It depends on async_rt and crypto, sibling directories (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.async_rt >=0.1,<0.2` and `mojo-komira-ai.crypto >=0.1,<0.2` as dependencies and holds none of those packages' files: installing `secret_store` installs them with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/secret_store:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.secret_store-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:secret_store` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
