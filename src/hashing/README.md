# hashing

FNV-1a, 32 and 64 bit, and the xxh3-64 scalar reference, with no dependencies.
`fnv1a_32` and `fnv1a_64` hash a byte span with the published FNV parameters
(the four constants are exported too). `xxh3_64_scalar_span` and
`xxh3_64_scalar_bytes` hash up to `XXH3_MAX_KEY_LEN` (240) bytes with xxh3-64,
seed 0, and refuse longer input; the row format hashes its row keys with it.
The same bytes hash to the same value in every program and on every machine.
These are cheap, stable hashes for identifiers, table keys and sharding over
names you trust. Neither is a cryptographic hash, and neither resists
collisions an adversary chooses.

## Examples

The published test vectors:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from hashing import FNV1A_32_OFFSET_BASIS, fnv1a_32, fnv1a_64

assert_equal(fnv1a_32("foobar".as_bytes()), 0xBF9CF968)
assert_equal(fnv1a_64("foobar".as_bytes()), 0x85944171F73967E8)
assert_equal(fnv1a_32("".as_bytes()), FNV1A_32_OFFSET_BASIS)  # nothing hashed
```

Any byte span works, a `List[UInt8]` as well as a string's bytes. Here a key
picks one of 8 shards; the hash is stable, so it is the same shard in every
program:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from hashing import fnv1a_32

var raw: List[UInt8] = [0x61]  # the byte of "a"
assert_equal(fnv1a_32(Span(raw)), fnv1a_32("a".as_bytes()))
assert_equal(fnv1a_32("user:42".as_bytes()), 0x2F6B7B82)
assert_equal(fnv1a_32("user:42".as_bytes()) % 8, 2)
```

xxh3-64 against the published vector for the empty input, and the 240-byte
limit:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from hashing import XXH3_MAX_KEY_LEN, xxh3_64_scalar_bytes, xxh3_64_scalar_span

assert_equal(xxh3_64_scalar_span("".as_bytes()), 0x2D06800538D394C2)
var key: List[UInt8] = [1, 2, 3, 4]
assert_equal(xxh3_64_scalar_bytes(key), xxh3_64_scalar_span(Span(key)))

var too_long = List[UInt8](length=XXH3_MAX_KEY_LEN + 1, fill=7)
var refused = False
try:
    _ = xxh3_64_scalar_bytes(too_long)
except:
    refused = True
assert_true(refused)
```

## Files

| file | what it holds |
|---|---|
| `fnv1a.mojo` | `fnv1a_32`, `fnv1a_64` and the four FNV constants |
| `xxh3.mojo` | `xxh3_64_scalar_span`, `xxh3_64_scalar_bytes` and `XXH3_MAX_KEY_LEN`: the xxh3-64 scalar reference, ported from upstream xxHash (BSD-2-Clause; the notice is in the file) |

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `hashing`, version 0.1.0
(`mopm.toml`). The library is `src/hashing/` (the files of the table above), its tests are `tests/`. The
package has no native archive and calls no foreign function: it is Mojo over `Span` and integers. The files
that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, where the library and its tests are |
| `mopm.lock` | what `mopm lock` writes (with no registry reachable); the package has no dependencies, so it pins the toolchain only |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure (the branches are the compiler's IR decisions of the library's sources, `:coverage[branches]`); `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source,
a test, `mopm.toml`, `mopm.lock` or `mopm-toolchain.toml`, run `buildrules mojo sync`, commit what it
writes, and build `komira//src/hashing:lib` on the farm. (The sync writes the toolchain pins,
`mojo_pins.bzl` and `mopm_pins.bzl`, to the directory the `[cells] toolchains` line of `.buckconfig` names:
`tools/build/cells/toolchains/` here.) A test file that `buildrules mojo sync` has not listed is not
run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package
(`mojo-komira-ai.hashing-0.1.0-mojo1.1.0_0.conda`), which therefore exists only once the tests have passed.
Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:hashing` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). It also compiles and runs the
README's examples above (`[tests][readme]`) against `:lib`, which `:lib` does not do; the tests are not run again.
