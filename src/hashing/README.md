# hashing

FNV-1a, 32 and 64 bit, the xxh3-64 scalar reference, the hash of the row
sample, and CRC-32C, with no dependencies. `fnv1a_32` and `fnv1a_64` hash a
byte span with the published FNV parameters (the four constants are exported
too). `xxh3_64_scalar_span` and `xxh3_64_scalar_bytes` hash up to
`XXH3_MAX_KEY_LEN` (240) bytes with xxh3-64, seed 0, and refuse longer input;
`xxh3_64_seeded_span` does the same with a 64-bit seed you give it. The row
format hashes its row keys with the xxh3 here, and the row sample
(`row_sample_hash`, `row_sample_key`, `row_sample_in_range`,
`row_sample_mix`) hashes an `Int64` id with it: those four are sample version
1, whose bits are a format. The same bytes hash to the same value in every
program and on every machine. These are cheap, stable hashes for identifiers, table keys and
sharding over names you trust. `crc32c` is the Castagnoli CRC that
checksummed formats store (iSCSI, ext4 and Btrfs metadata, Kafka record
batches, the header of tierstore's L2 tree lists), and `crc32c_append` carries
a CRC over more bytes. None of them is a cryptographic hash, and none resists
collisions an adversary chooses.

## Examples

The published test vectors:

```mojo module
from std.testing import assert_equal
from hashing import FNV1A_32_OFFSET_BASIS, fnv1a_32, fnv1a_64


def main() raises:
    assert_equal(fnv1a_32("foobar".as_bytes()), 0xBF9CF968)
    assert_equal(fnv1a_64("foobar".as_bytes()), 0x85944171F73967E8)
    assert_equal(fnv1a_32("".as_bytes()), FNV1A_32_OFFSET_BASIS)  # nothing hashed
```

Any byte span works, a `List[UInt8]` as well as a string's bytes. Here a key
picks one of 8 shards; the hash is stable, so it is the same shard in every
program:

```mojo module
from std.testing import assert_equal
from hashing import fnv1a_32


def main() raises:
    var raw: List[UInt8] = [0x61]  # the byte of "a"
    assert_equal(fnv1a_32(Span(raw)), fnv1a_32("a".as_bytes()))
    assert_equal(fnv1a_32("user:42".as_bytes()), 0x2F6B7B82)
    assert_equal(fnv1a_32("user:42".as_bytes()) % 8, 2)
```

CRC-32C has the catalogue check value `0xE3069283`, and a CRC can be summed in
pieces: the CRC of `a` followed by `b` is `crc32c_append(crc32c(a), b)`. Here a
header whose CRC field is read as zero is summed without copying it:

```mojo module
from std.testing import assert_equal
from hashing import crc32c, crc32c_append


def main() raises:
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

xxh3-64 against the published vector for the empty input, and the 240-byte
limit:

```mojo module
from std.testing import assert_equal, assert_true
from hashing import XXH3_MAX_KEY_LEN, xxh3_64_scalar_bytes, xxh3_64_scalar_span


def main() raises:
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

The seeded entry against upstream's published vector for the empty input at
the seed `0x9E3779B185EBCA8D`; at seed 0 it is the unseeded entry:

```mojo module
from std.testing import assert_equal
from hashing import xxh3_64_scalar_span, xxh3_64_seeded_span


def main() raises:
    assert_equal(xxh3_64_seeded_span("".as_bytes(), 0x9E3779B185EBCA8D), 0xA8A6B918B2F0364A)
    assert_equal(xxh3_64_seeded_span("".as_bytes(), 0), xxh3_64_scalar_span("".as_bytes()))
```

The row sample keeps a row when the hash `H` of its id, xxh3-64 under a seed
over the id's 8 little-endian bytes, is in `lo <= H < hi`, compared unsigned;
without an upper bound (`has_hi` False) only `lo` counts. A negative id hashes
its two's-complement bytes. `row_sample_key` is `H` with the top bit flipped,
so the signed order of keys is the unsigned order of `H`, and `row_sample_mix`
hashes two ids, in order, with seed 0:

```mojo module
from std.testing import assert_equal, assert_true, assert_false
from hashing import (
    ROW_SAMPLE_KEY_FLIP,
    ROW_SAMPLE_VERSION,
    row_sample_hash,
    row_sample_in_range,
    row_sample_key,
    row_sample_mix,
)


def main() raises:
    assert_equal(ROW_SAMPLE_VERSION, 1)
    assert_equal(row_sample_hash(0, 0), 0xC77B3ABB6F87ACD9)
    assert_equal(row_sample_hash(7, 1), 0xA6B5AA3EEF10ACC4)
    assert_equal(row_sample_hash(0, -1), 0x5111C7E47D784413)
    assert_equal(row_sample_key(0, 1), -5783649735590315730)
    assert_equal(row_sample_hash(0, 0) ^ ROW_SAMPLE_KEY_FLIP, 0x477B3ABB6F87ACD9)  # the key's bits
    assert_equal(row_sample_mix(1, 2), 571542372673154031)
    assert_true(row_sample_mix(1, 2) != row_sample_mix(2, 1))  # order matters

    var h = row_sample_hash(0, 1000)  # 0x8B128E30F237258D
    assert_true(row_sample_in_range(0, h, h + 1, True, 1000))  # lo is kept, hi is not
    assert_false(row_sample_in_range(0, h + 1, 0, False, 1000))  # below lo
    assert_false(row_sample_in_range(0, 0, h, True, 1000))  # hi is not kept
    assert_true(row_sample_in_range(0, 0, 0, False, 1000))  # no upper bound
```

## Files

| file | what it holds |
|---|---|
| `crc32c.mojo` | `crc32c` and `crc32c_append`: CRC-32C (Castagnoli), one byte at a time through a compile-time table |
| `fnv1a.mojo` | `fnv1a_32`, `fnv1a_64` and the four FNV constants |
| `row_sample.mojo` | `row_sample_hash`, `row_sample_key`, `row_sample_in_range`, `row_sample_mix`, `ROW_SAMPLE_VERSION` and `ROW_SAMPLE_KEY_FLIP`: the hash of the row sample, sample version 1 (its bits are a format) |
| `xxh3.mojo` | `xxh3_64_scalar_span`, `xxh3_64_scalar_bytes`, `xxh3_64_seeded_span` and `XXH3_MAX_KEY_LEN`: the xxh3-64 scalar reference, ported from upstream xxHash (BSD-2-Clause; the notice is in the file) |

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
