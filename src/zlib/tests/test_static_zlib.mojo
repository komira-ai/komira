# =============================================================================
# test_static_zlib.mojo
# =============================================================================
#
# zlib 1.3.1 is linked into the program (//third_party/zlib, every symbol
# renamed komira_zlib_*), so a deflate, an inflate, a streaming inflate and a
# CRC-32 open no shared library: after them the loader holds no libz, the
# library a static program cannot open (musl's dlopen there returns null) and
# a host may lack. Whether a library is loaded is asked of the loader itself:
# `dlopen(soname, RTLD_NOW | RTLD_NOLOAD)` returns a handle only for a library
# the process already holds. The C library, which every process holds, is the
# probe's positive case.
#
# What it catches: a zlib entry that opens libz at run time again (a static
# program holding zlib is then refused, and an ordinary one ends on a host
# without libz), and a probe that reports nothing loaded whatever is.
# =============================================================================

from std.ffi import OwnedDLHandle, RTLD
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from zlib import (
    ZLIB_LEVEL_DEFAULT,
    ZLIB_WINDOW_BITS_GZIP,
    ZlibInflater,
    zlib_compress_bound,
    zlib_crc32,
    zlib_deflate_into,
    zlib_inflate_into,
)

# <dlfcn.h>'s RTLD_NOLOAD: 4 in glibc, 0x10 on macOS.
comptime _RTLD_NOLOAD = 0x10 if CompilationTarget.is_macos() else 4

# The soname a host's own libz has, and the C library's.
comptime _HOST_LIBZ: StaticString = (
    "libz.1.dylib" if CompilationTarget.is_macos() else "libz.so.1"
)
comptime _LIBC: StaticString = (
    "libSystem.B.dylib" if CompilationTarget.is_macos() else "libc.so.6"
)


def _loaded(soname: StaticString) -> Bool:
    """Whether the process already holds `soname`: the loader opens it
    without loading anything (RTLD_NOLOAD)."""
    try:
        _ = OwnedDLHandle(String(soname), RTLD.NOW | _RTLD_NOLOAD)
        return True
    except:
        return False


def _text(n: Int) -> List[UInt8]:
    var src = List[UInt8]()
    for i in range(n):
        src.append(UInt8(97 + i % 7))
    return src^


def test_deflate_inflate_and_crc32_load_no_libz() raises:
    var src = _text(4096)
    var packed = List[UInt8](
        length=zlib_compress_bound(len(src), ZLIB_WINDOW_BITS_GZIP), fill=0
    )
    var plen = zlib_deflate_into(
        Span(packed), Span(src), ZLIB_LEVEL_DEFAULT, ZLIB_WINDOW_BITS_GZIP
    )
    var once = List[UInt8](length=len(src), fill=0)
    assert_equal(zlib_inflate_into(Span(once), Span(packed)[0:plen]), len(src))
    var streamed = List[UInt8](length=len(src), fill=0)
    var inflater = ZlibInflater(ZLIB_WINDOW_BITS_GZIP)
    var step = inflater.inflate(Span(streamed), Span(packed)[0:plen])
    inflater.finish()
    assert_equal(step.written, len(src))
    for i in range(len(src)):
        assert_equal(once[i], src[i])
        assert_equal(streamed[i], src[i])
    # The gzip trailer's CRC-32 (RFC 1952 section 2.3.1, little-endian, the
    # four bytes before ISIZE) is the CRC-32 of the input.
    var t = plen - 8
    var trailer = (
        UInt32(packed[t])
        | (UInt32(packed[t + 1]) << 8)
        | (UInt32(packed[t + 2]) << 16)
        | (UInt32(packed[t + 3]) << 24)
    )
    assert_equal(zlib_crc32(Span(src)), trailer)
    assert_false(
        _loaded(_HOST_LIBZ),
        String(_HOST_LIBZ) + " is loaded after deflate, inflate and crc32",
    )


def test_the_probe_sees_the_c_library() raises:
    assert_true(
        _loaded(_LIBC), String(_LIBC) + " is not seen loaded in the process"
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
