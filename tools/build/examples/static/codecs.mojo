# Every codec of //src/compression in a static program: zstd, the LZ4 frame,
# gzip, snappy, bzip2 and xz, each a round trip of the same bytes. Their C
# libraries (zstd, lz4, zlib, snappy, bzip2 and liblzma) are linked into the
# one file, built for musl: none is opened at run time.
from compression.bzip2_buffer import (
    BZIP2_DEFAULT_BLOCK_SIZE_100K,
    BZIP2_DEFAULT_WORK_FACTOR,
    bzip2_compress_into,
    bzip2_decompress_into,
)
from compression.compression_codecs import Gzip, Lz4Frame, Snappy, Zstd
from compression.xz_buffer import (
    XZ_CHECK_CRC64,
    XZ_DEFAULT_MEMLIMIT,
    XZ_PRESET_DEFAULT,
    xz_compress_into,
    xz_decompress_into,
)


def _same(name: String, got: List[UInt8], want: List[UInt8]) raises:
    if len(got) != len(want):
        raise Error(
            name + ": " + String(len(got)) + " bytes back, "
            + String(len(want)) + " in"
        )
    for i in range(len(want)):
        if got[i] != want[i]:
            raise Error(name + ": byte " + String(i) + " differs")
    print(name + ": ok")


def main() raises:
    var src = List[UInt8]()
    for i in range(4096):
        src.append(UInt8(97 + (i * 7) % 13))

    var zstd_frame = Zstd[3].compress(Span(src))
    _same("zstd", Zstd[3].decompress(Span(zstd_frame), len(src)), src)
    var lz4_frame = Lz4Frame.compress(Span(src))
    _same("lz4 frame", Lz4Frame.decompress(Span(lz4_frame), len(src)), src)
    var gzip_stream = Gzip[6].compress(Span(src))
    _same("gzip", Gzip[6].decompress(Span(gzip_stream), len(src)), src)
    var snappy_block = Snappy.compress(Span(src))
    _same("snappy", Snappy.decompress(Span(snappy_block), len(src)), src)

    var packed = List[UInt8](length=2 * len(src) + 1024, fill=0)
    var n = bzip2_compress_into(
        Span(packed),
        Span(src),
        BZIP2_DEFAULT_BLOCK_SIZE_100K,
        BZIP2_DEFAULT_WORK_FACTOR,
    )
    var from_bzip2 = List[UInt8](length=len(src), fill=0)
    _ = bzip2_decompress_into(Span(from_bzip2), Span(packed)[0:n]).value()
    _same("bzip2", from_bzip2, src)

    n = xz_compress_into(Span(packed), Span(src), XZ_PRESET_DEFAULT, XZ_CHECK_CRC64)
    var from_xz = List[UInt8](length=len(src), fill=0)
    _ = xz_decompress_into(
        Span(from_xz), Span(packed)[0:n], XZ_DEFAULT_MEMLIMIT
    ).value()
    _same("xz", from_xz, src)
