# zlib

One-shot deflate and inflate, a streaming inflate, a stream skipper and CRC-32
over libz: zlib 1.3.1, linked into the program with every symbol renamed
`komira_zlib_*`, so no library is opened at run time and a static program
(`mojo_binary(static = True)`) can use the package. Every entry takes a byte
span and writes into a buffer the caller owns:

- `zlib_deflate_into(dst, src, level, window_bits)` compresses all of `src` as
  one stream and returns the bytes written; `dst` must hold
  `zlib_compress_bound(len(src), window_bits)` bytes.
- `zlib_inflate_into(dst, src, window_bits)` decodes the stream at the start of
  `src` and returns the bytes written. A stream that does not fit in `dst`, is
  corrupt, or fails its Adler-32 / CRC-32 check is refused, and so is a `src`
  that ends before the stream does (truncated). Bytes in `src` after the end
  of the first stream are not read: a gzip file of several members decodes its
  first member only.
- `zlib_inflate_once` is one `inflate` call whose return code and counts come
  back unjudged, for a caller with its own policy on a full destination.
- `zlib_skip_stream` returns how many bytes the stream at the start of `src`
  occupies, to walk concatenated streams that carry no length prefix.
- `zlib_crc32` is the CRC-32 of the gzip trailer, continuable across pieces.
- `ZlibInflater(window_bits)` decodes one stream a piece at a time, so a
  stream of any size is read through a buffer of the caller's size and never
  held whole. `inflate(dst, src)` takes what it can of `src`, writes what it
  can into `dst` (from its start) and returns a `ZlibInflateStep`: the bytes
  `consumed` and `written`, and whether the stream has `ended`. Offer the bytes
  it did not take again; with the source used up, call it with an empty `src`
  until it writes nothing (libz holds back what did not fit). Then `finish()`
  refuses a stream that has not ended (truncated). A corrupt stream, one
  whose check value does not match, or one that asks for a preset dictionary
  is refused by the call that reads it.
  Bytes after the end of the stream are not taken: a gzip file of several
  members is read by one inflater per member.

`window_bits` picks the framing: `ZLIB_WINDOW_BITS_ZLIB` (RFC 1950),
`ZLIB_WINDOW_BITS_RAW` (RFC 1951, raw deflate), `ZLIB_WINDOW_BITS_GZIP`
(RFC 1952), and, for inflate only, `ZLIB_WINDOW_BITS_AUTO` (zlib or gzip,
detected). There is no streaming deflate, and no gzip header fields (file
name, time) are written or read.

## Examples

A gzip round trip, and the empty input as a 20-byte gzip stream (the 10-byte
RFC 1952 header, a 2-byte empty deflate block and the 8-byte CRC-32 / size
trailer):

```mojo module
from std.testing import assert_equal
from zlib import ZLIB_LEVEL_DEFAULT, ZLIB_WINDOW_BITS_GZIP
from zlib import zlib_compress_bound, zlib_deflate_into, zlib_inflate_into


def main() raises:
    var text = String("to be or not to be, ") * 40
    var src = text.as_bytes()
    var packed = List[UInt8](length=zlib_compress_bound(len(src), ZLIB_WINDOW_BITS_GZIP), fill=0)
    var plen = zlib_deflate_into(Span(packed), src, ZLIB_LEVEL_DEFAULT, ZLIB_WINDOW_BITS_GZIP)
    assert_equal(packed[0], 0x1F)  # the gzip magic
    assert_equal(packed[1], 0x8B)

    var out = List[UInt8](length=len(src), fill=0)
    assert_equal(zlib_inflate_into(Span(out), Span(packed)[0:plen]), len(src))
    assert_equal(String(unsafe_from_utf8=out), text)

    var empty = List[UInt8]()
    var empty_gz = List[UInt8](length=zlib_compress_bound(0, ZLIB_WINDOW_BITS_GZIP), fill=0)
    assert_equal(zlib_deflate_into(Span(empty_gz), Span(empty), ZLIB_LEVEL_DEFAULT, ZLIB_WINDOW_BITS_GZIP), 20)
```

Two zlib streams back to back: `zlib_skip_stream` finds where the second one
starts. A destination one byte short and a stream with a flipped byte are both
refused:

```mojo module
from std.testing import assert_equal, assert_true
from zlib import ZLIB_LEVEL_DEFAULT, ZLIB_WINDOW_BITS_ZLIB
from zlib import zlib_compress_bound, zlib_deflate_into, zlib_inflate_into, zlib_skip_stream


def main() raises:
    var first = String("first stream, first stream").as_bytes()
    var second = String("second").as_bytes()
    var bound = zlib_compress_bound(len(first), ZLIB_WINDOW_BITS_ZLIB)
    bound += zlib_compress_bound(len(second), ZLIB_WINDOW_BITS_ZLIB)
    var packed = List[UInt8](length=bound, fill=0)
    var a = zlib_deflate_into(Span(packed), first, ZLIB_LEVEL_DEFAULT, ZLIB_WINDOW_BITS_ZLIB)
    var b = zlib_deflate_into(Span(packed)[a:], second, ZLIB_LEVEL_DEFAULT, ZLIB_WINDOW_BITS_ZLIB)
    var both = Span(packed)[0 : a + b]

    assert_equal(zlib_skip_stream(both), a)
    var out = List[UInt8](length=len(second), fill=0)
    assert_equal(zlib_inflate_into(Span(out), both[a:]), len(second))
    assert_equal(String(unsafe_from_utf8=out), "second")

    var short = List[UInt8](length=len(second) - 1, fill=0)
    var refused = False
    try:
        _ = zlib_inflate_into(Span(short), both[a:])
    except:
        refused = True
    assert_true(refused)

    packed[a - 1] ^= 0xFF  # the last byte of the first stream's Adler-32
    var big = List[UInt8](length=len(first), fill=0)
    refused = False
    try:
        _ = zlib_inflate_into(Span(big), Span(packed)[0:a])
    except:
        refused = True
    assert_true(refused)
```

A gzip stream decoded through a 64-byte buffer, offered 10 bytes at a time,
and the same stream cut one byte short, refused by `finish`:

```mojo module
from std.testing import assert_equal
from zlib import ZLIB_LEVEL_DEFAULT, ZLIB_WINDOW_BITS_GZIP, ZlibInflater
from zlib import zlib_compress_bound, zlib_deflate_into


def main() raises:
    var text = String("to be or not to be, ") * 40
    var src = text.as_bytes()
    var packed = List[UInt8](length=zlib_compress_bound(len(src), ZLIB_WINDOW_BITS_GZIP), fill=0)
    var plen = zlib_deflate_into(Span(packed), src, ZLIB_LEVEL_DEFAULT, ZLIB_WINDOW_BITS_GZIP)

    for cut in [0, 1]:
        var gz = Span(packed)[0 : plen - cut]
        var inflater = ZlibInflater()
        var buf = List[UInt8](length=64, fill=0)
        var out = List[UInt8]()
        var at = 0
        while True:
            var step = inflater.inflate(Span(buf), gz[at : min(at + 10, len(gz))])
            at += step.consumed
            out.extend(Span(buf)[0 : step.written])
            if step.ended or (step.consumed == 0 and step.written == 0):
                break
        var refused = False
        try:
            inflater.finish()  # the source has ended: was the stream whole?
        except:
            refused = True
        assert_equal(refused, cut == 1)
        if cut == 0:
            assert_equal(String(unsafe_from_utf8=out), text)
```

The CRC-32 check value of the digits `123456789`, whole and in two pieces:

```mojo module
from std.testing import assert_equal
from zlib import zlib_crc32


def main() raises:
    assert_equal(zlib_crc32("123456789".as_bytes()), 0xCBF43926)
    var head = zlib_crc32("1234".as_bytes())
    assert_equal(zlib_crc32("56789".as_bytes(), head), 0xCBF43926)
    assert_equal(zlib_crc32("".as_bytes()), 0)
```

## Files

| file | what it holds |
|---|---|
| `zlib_ffi.mojo` | the libz FFI: `zlib_deflate_into`, `zlib_inflate_into`, `zlib_inflate_once`, `zlib_skip_stream`, `zlib_crc32` and the framing constants |
| `zlib_stream.mojo` | the streaming inflate: `ZlibInflater`, which owns one libz `z_stream`, and `ZlibInflateStep` |

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `zlib`, version 0.1.0
(`mopm.toml`). The library is `src/zlib/`, its tests are `tests/`. It has one native library: zlib is
linked, `[native.komira_zlib]` of `mopm.toml`, whose archive `libkomira_zlib.a` is built by the `native_library`
target `//third_party/zlib:zlib_native` (zlib 1.3.1 from its pinned archive, C, every symbol renamed
`komira_zlib_*`) and named in `natives` of `BUCK`; `mopm.toml` declares it `provided = true` (mopm compiles no
source for it). It is linked into every test of the package and of the packages that depend on it, and `:conda`
holds it at `lib/libkomira_zlib.a`. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the linked zlib, where the library and its tests are |
| `mopm.lock` | what `mopm lock` writes (with no registry reachable); the package has no Mojo dependencies and opens no library at run time, so it pins the toolchain only |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a
source, a test, `mopm.toml`, `mopm.lock` or `mopm-toolchain.toml`, run `buildrules mojo sync`, commit what it
writes, and build `komira//src/zlib:lib` on the farm.

`:conda` is the `.conda` of the mopm package (`mojo-komira-ai.zlib-0.1.0-mojo1.3.0_0.conda`): the `.mojoc` and
`lib/libkomira_zlib.a`, requiring nothing. `:zlib` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`); it
names the older `//third_party/zlib:zlib` in `c_deps` with `native_static`, so `:zlib_conda` (the release set's
packaging) ships the archive and a dependent's link finds its owner.
It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`.
