# zlib in a static program: the zlib 1.3.1 release tarball, a gzip stream the
# zlib project published (pinned by sha256 in //third_party/zlib), is inflated
# through //src/zlib, whose libz is linked into the program built for musl.
# Both files sit beside the program (its `helpers`): the tarball, and zlib.h as
# the build's busybox tar extracted it from the same tarball. The program
# holds the inflated length to the gzip trailer's ISIZE (RFC 1952 section
# 2.3.1, the decoded length mod 2^32) and the tar's zlib-1.3.1/zlib.h to the
# busybox copy, byte for byte.
from std.pathlib import Path
from std.sys import argv

from zlib import zlib_inflate_into


def _beside(name: String) -> String:
    """`name` in the directory of the program (argv[0])."""
    var path = String(argv()[0])
    var parts = path.split("/")
    var dir = String("")
    for i in range(len(parts) - 1):
        dir += String(parts[i]) + "/"
    return dir + name


def _isize(gz: List[UInt8]) -> Int:
    var n = len(gz)
    return (
        Int(gz[n - 4])
        | (Int(gz[n - 3]) << 8)
        | (Int(gz[n - 2]) << 16)
        | (Int(gz[n - 1]) << 24)
    )


def _cstr(b: List[UInt8], at: Int, width: Int) -> String:
    var s = String()
    for i in range(width):
        var c = b[at + i]
        if c == 0:
            break
        s += chr(Int(c))
    return s^


def _octal(b: List[UInt8], at: Int, width: Int) -> Int:
    var v = 0
    for i in range(width):
        var c = Int(b[at + i])
        if c >= 0x30 and c <= 0x37:
            v = v * 8 + (c - 0x30)
        elif v > 0:
            break
    return v


def _tar_member(tar: List[UInt8], name: String) raises -> List[UInt8]:
    """The bytes of regular file `name` in a ustar archive: 512-byte headers
    (name at 0, size in octal at 124, type flag at 156, name prefix at 345),
    each followed by its data padded to 512, ended by zero blocks."""
    var at = 0
    while at + 512 <= len(tar):
        var short = _cstr(tar, at, 100)
        if short == "":
            break
        var prefix = _cstr(tar, at + 345, 155)
        var full = short if prefix == "" else prefix + "/" + short
        var size = _octal(tar, at + 124, 12)
        var kind = Int(tar[at + 156])
        var data = at + 512
        if full == name and (kind == 0x30 or kind == 0):
            var out = List[UInt8](capacity=size)
            for i in range(size):
                out.append(tar[data + i])
            return out^
        at = data + ((size + 511) // 512) * 512
    raise Error("no member " + name + " in the tarball")


def main() raises:
    var gz = Path(_beside("zlib-1.3.1.tar.gz")).read_bytes()
    var tar = List[UInt8](length=_isize(gz), fill=0)
    var n = zlib_inflate_into(Span(tar), Span(gz))
    if n != len(tar):
        raise Error(
            "inflated " + String(n) + " bytes, the trailer says "
            + String(len(tar))
        )
    print("zlib-1.3.1.tar.gz: inflated to its trailer's length")
    var got = _tar_member(tar, "zlib-1.3.1/zlib.h")
    var want = Path(_beside("zlib.h")).read_bytes()
    if len(got) != len(want):
        raise Error(
            "zlib.h: " + String(len(got)) + " bytes inflated, "
            + String(len(want)) + " extracted"
        )
    for i in range(len(want)):
        if got[i] != want[i]:
            raise Error("zlib.h: byte " + String(i) + " differs")
    print("zlib.h: equal to the extracted copy")
