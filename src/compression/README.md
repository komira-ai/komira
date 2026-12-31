# compression

Byte-stream codec trait and the eight codec implementations, and the codec
API the file formats call.

This package is meant to be the one owner of the codec libraries: the snappy
C API (statically linked from `//third_party/snappy`), zstd (statically linked
from `//third_party/zstd`, every symbol renamed `komira_zstd_*`), bzip2 1.0.8
(`//third_party/bzip2`, `komira_bz2_*`) and liblzma of xz 5.8.5
(`//third_party/xz:lzma`, `komira_lzma_*`), both statically linked too. zlib is
linked by its implementation layer `zlib` (`komira_zlib_*`), and lz4 by its
implementation layer `lz4`; it re-exports both. No codec library is opened at
run time, and no host needs a libz, libbz2, liblzma, libzstd or liblz4. avro,
orc and parquet_codec still declare their own copies of the
snappy symbols; they move onto this package's API in follow-up changes.

- `compression` / `compression_codecs`: the `Compression` and
  `ArrowIpcCompression` traits and their conformers (`Snappy`, `Zstd`, `Gzip`,
  `Lz4Raw`, `Lz4Frame`, ...). The conformers that take and return only Spans
  and Lists (`Snappy`, `Gzip`, `Lz4Raw` and the scaffolds) live in
  `span_codecs`, and `compression_codecs` re-exports them.
- `snappy_block`: `snappy_compress_into`, `snappy_uncompress_into` (never
  writes past `len(dst)`), `snappy_uncompressed_length`,
  `snappy_max_compressed_length`.
- `zstd_frame`: `zstd_compress_into`, `zstd_decompress_into`,
  `zstd_decompress_once` (libzstd's error code handed back, for a
  grow-and-retry caller),
  `zstd_compress_bound`, `zstd_frame_content_size` and its two sentinels.
- `bzip2_buffer`: `bzip2_compress_into`, `bzip2_decompress_into` (None when
  the destination is too small).
- `xz_buffer`: `xz_compress_into`, `xz_decompress_into` (None on
  `LZMA_BUF_ERROR`; a truncated stream is a raise with rc=9,
  `LZMA_DATA_ERROR`).
- `zlib`: zlib's deflate API, with `zlib_inflate_once` for a
  grow-and-retry caller.
- `lz4`: lz4's raw block and frame API, with
  `lz4_frames_decompress_into` for concatenated frames.

Every entry takes Spans: the destination's length is its capacity, and no
signature holds a pointer. No codec library is opened, so none can fail to
load.

## Examples

A raw snappy block, compressed and decompressed by the snappy library this
package links (from an installed package, the static archive
`lib/libsnappy.a` it ships, linked into the program with libc++):

```mojo module
from std.testing import assert_equal
from compression.snappy_block import snappy_compress_into, snappy_max_compressed_length
from compression.snappy_block import snappy_uncompress_into, snappy_uncompressed_length


def main() raises:
    var src: List[UInt8] = [104, 105, 104, 105, 104, 105, 104, 105, 104, 105, 104, 105]
    var packed = List[UInt8](length=snappy_max_compressed_length(len(src)), fill=0)
    var n = snappy_compress_into(Span(packed), Span(src))
    packed.resize(unsafe_uninit_length=n)
    assert_equal(snappy_uncompressed_length(Span(packed)), len(src))

    var out = List[UInt8](length=len(src), fill=0)  # the destination's length is its capacity
    assert_equal(snappy_uncompress_into(Span(out), Span(packed)), len(src))
    for i in range(len(src)):
        assert_equal(out[i], src[i])
```

The other codecs, each a round trip: zstd, the LZ4 frame and gzip (zlib), all
linked into the program, through their conformers, and bzip2 and xz (liblzma),
also linked, through the block API. From an installed package, each is the
code the package's static archives hold:

```mojo module
from std.testing import assert_equal
from compression.bzip2_buffer import BZIP2_DEFAULT_BLOCK_SIZE_100K, BZIP2_DEFAULT_WORK_FACTOR
from compression.bzip2_buffer import bzip2_compress_into, bzip2_decompress_into
from compression.compression_codecs import Gzip, Lz4Frame, Zstd
from compression.xz_buffer import XZ_CHECK_CRC64, XZ_DEFAULT_MEMLIMIT, XZ_PRESET_DEFAULT
from compression.xz_buffer import xz_compress_into, xz_decompress_into


def main() raises:
    var src = List[UInt8]()
    for i in range(1000):
        src.append(UInt8(97 + i % 7))

    var zstd_frame = Zstd[3].compress(Span(src))
    var gzip_stream = Gzip[6].compress(Span(src))
    var lz4_frame = Lz4Frame.compress(Span(src))
    var decoded = List[List[UInt8]]()
    decoded.append(Zstd[3].decompress(Span(zstd_frame), len(src)))
    decoded.append(Gzip[6].decompress(Span(gzip_stream), len(src)))
    decoded.append(Lz4Frame.decompress(Span(lz4_frame), len(src)))

    var packed = List[UInt8](length=4096, fill=0)
    var n = bzip2_compress_into(
        Span(packed), Span(src), BZIP2_DEFAULT_BLOCK_SIZE_100K, BZIP2_DEFAULT_WORK_FACTOR
    )
    var from_bzip2 = List[UInt8](length=len(src), fill=0)
    assert_equal(bzip2_decompress_into(Span(from_bzip2), Span(packed)[0:n]).value(), len(src))
    decoded.append(from_bzip2^)

    n = xz_compress_into(Span(packed), Span(src), XZ_PRESET_DEFAULT, XZ_CHECK_CRC64)
    var from_xz = List[UInt8](length=len(src), fill=0)
    assert_equal(
        xz_decompress_into(Span(from_xz), Span(packed)[0:n], XZ_DEFAULT_MEMLIMIT).value(), len(src)
    )
    decoded.append(from_xz^)

    for d in range(len(decoded)):
        assert_equal(len(decoded[d]), len(src))
        for i in range(len(src)):
            assert_equal(decoded[d][i], src[i])
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `compression`, version 0.1.0
(`mopm.toml`). The library is `src/compression/`, its tests are `tests/`. It depends on `lz4` and
`zlib`, and it has four native libraries of its own, all linked:

- snappy is linked: `[native.snappy]` of `mopm.toml`, whose archive `libsnappy.a` is built by the `native_library`
  target `//third_party/snappy:snappy_native` (snappy 1.3.1 from its pinned release archive, C++17, the C API renamed
  `komira_snappy_*`, the C++ names left as they are) and named in `natives` of `BUCK`. It is linked into every test of
  the package and of the packages that depend on it, and `:conda` holds it at `lib/libsnappy.a`. `mopm.toml` declares it
  `provided = true` (mopm compiles no source for it) and `link = ["c++"]`: snappy is C++, so the link of every program
  that includes it, the package's tests and an installed user's alike, ends with `-lc++`, which `mopm pack` records in
  the package's metadata.
- zstd is linked: `[native.komira_zstd]` of `mopm.toml`, whose archive `libkomira_zstd.a` is built by the
  `native_library` target `//third_party/zstd:zstd_native` (zstd 1.5.7 from its pinned release archive, C, every
  symbol renamed `komira_zstd_*`, so the copy can share a process with any other libzstd) and named in `natives` of
  `BUCK`, `provided = true` as snappy's is. `:conda` holds it at `lib/libkomira_zstd.a`.
- bzip2 is linked: `[native.komira_bz2]` of `mopm.toml`, whose archive `libkomira_bz2.a` is built by the
  `native_library` target `//third_party/bzip2:bzip2_native` (bzip2 1.0.8 from its pinned release archive, C, every
  symbol renamed `komira_bz2_*`) and named in `natives` of `BUCK`, `provided = true` as snappy's is. `:conda` holds
  it at `lib/libkomira_bz2.a`.
- liblzma is linked: `[native.komira_lzma]` of `mopm.toml`, whose archive `libkomira_lzma.a` is built by the
  `native_library` target `//third_party/xz:lzma_native` (liblzma of xz 5.8.5 from its pinned release archive, C,
  every symbol renamed `komira_lzma_*`) and named in `natives` of `BUCK`, `provided = true` as snappy's is.
  `:conda` holds it at `lib/libkomira_lzma.a`.

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the two Mojo dependencies, the four native libraries (snappy, zstd, bzip2 and liblzma), where the library and its tests are |
| `mopm.lock` | what `mopm lock` writes (with no registry reachable): the path dependencies, and no system library |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above; `buildrules mojo check` fails when they are stale |
| `coverage_floor.txt` | the line and branch coverage the package's tests must keep (`:coverage_floor`) |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test,
`mopm.toml`, `mopm.lock` or `mopm-toolchain.toml`, run `buildrules mojo sync`, commit what it writes, and build
`komira//src/compression:lib` on the farm.

`:conda` is the `.conda` of the mopm package (`mojo-komira-ai.compression-0.1.0-mojo1.3.0_0.conda`): the `.mojoc` and
`lib/libsnappy.a`, `lib/libkomira_zstd.a`, `lib/libkomira_bz2.a` and `lib/libkomira_lzma.a`, requiring `lz4` and `zlib`;
`:conda_holds` reads it back. `:compression` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`); it
declares no `dlopen`, and it names `:komira_compression_native`, the shared library of the release set that links the older
packaging of the four codec libraries (`//third_party/snappy:snappy`, `//third_party/zstd:zstd`, `//third_party/bzip2:bzip2` and `//third_party/xz:lzma`). It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`.
