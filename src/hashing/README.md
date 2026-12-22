# hashing

FNV-1a, 32 and 64 bit, and CRC-32C, with no dependencies: `fnv1a_32` and
`fnv1a_64` hash a byte span with the published FNV parameters (the four
constants are exported too), so the same bytes hash to the same value in every
program and on every machine. It is a cheap, stable hash for identifiers, table
keys and sharding over names you trust. `crc32c` is the Castagnoli CRC that
checksummed formats store (iSCSI, ext4 and Btrfs metadata, Kafka record
batches, the header of tierstore's L2 tree lists), and `crc32c_append` carries
a CRC over more bytes. Neither is a cryptographic hash, and neither resists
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

CRC-32C has the catalogue check value `0xE3069283`, and a CRC can be summed in
pieces: the CRC of `a` followed by `b` is `crc32c_append(crc32c(a), b)`. Here a
header whose CRC field is read as zero is summed without copying it:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from hashing import crc32c, crc32c_append

assert_equal(crc32c("123456789".as_bytes()), 0xE3069283)
assert_equal(crc32c("".as_bytes()), 0)  # nothing summed
var first = crc32c("1234".as_bytes())
assert_equal(crc32c_append(first, "56789".as_bytes()), 0xE3069283)

var zero: List[UInt8] = [0, 0, 0, 0]  # the CRC field, read as zero
var crc = crc32c_append(crc32c("head".as_bytes()), Span(zero))
crc = crc32c_append(crc, "tail".as_bytes())
var whole: List[UInt8] = [0x68, 0x65, 0x61, 0x64, 0, 0, 0, 0, 0x74, 0x61, 0x69, 0x6C]
assert_equal(crc, crc32c(Span(whole)))  # "head", four zero bytes, "tail"
```

## Files

| file | what it holds |
|---|---|
| `crc32c.mojo` | `crc32c` and `crc32c_append`: CRC-32C (Castagnoli), one byte at a time through a compile-time table |
| `fnv1a.mojo` | `fnv1a_32`, `fnv1a_64` and the four FNV constants |

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `hashing`, version 0.1.0
(`mopm.toml`). The library is `src/hashing/` (the files of the table above), its tests are `tests/`, and
`tests/fixtures/` holds the copies of tierstore's L2 tree lists one test reads (`BUCK`'s `test_data` stages
them; the test names their origin and SHA-256). The package has no native archive and calls no foreign function: it is Mojo over `Span` and integers. The files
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
