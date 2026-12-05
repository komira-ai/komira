# =============================================================================
# dir_walk.mojo: the entries of a directory, and of a whole tree
# =============================================================================
#
# `list_dir(path)`: the entries of one directory, each with the facts
# `lstat` gives (kind, permission bits, size, mtime, inode, device, link
# count), in byte order of their names. `walk_dir(root)`: every entry below
# `root` at any depth, each named by its path relative to `root`, a
# directory's entries before the directory itself (bottom-up), so a caller
# that builds one record per directory has every child's record first.
#
# Neither follows a symbolic link: an entry is described with
# fstatat(AT_SYMLINK_NOFOLLOW) relative to the open directory, and a link to
# a directory is reported as a `SYMLINK` and not entered. So a walk cannot
# loop, and needs no set of visited inodes.
#
# Only a missing entry is skipped: one removed between readdir and its
# fstatat is gone. Every other failure (EACCES on a directory below the
# root, EMFILE, EIO, a readdir error) raises naming the directory, because
# skipping a directory that cannot be read would drop its files from the
# answer with no error. A name that is not UTF-8 is refused by name.
#
# The C side (`komira_libc_list_dir` in native/komira_libc_posix.c) writes
# one record per entry into a buffer this module owns and says how many
# bytes all records take; when they did not fit, the buffer is made that
# large and the directory read again.
#
# FFI-BOUNDARY: `komira_libc_list_dir(const char *path, unsigned char *buf,
# long long cap, long long *out_needed, long long *out_count) -> int`
# (native/komira_libc_posix.c) takes the path and three out buffers, all
# lists `_list_dir_reading` owns and frees each read; it writes into them
# during the call and keeps no pointer. The directory it opens it also
# closes, on every path.
# =============================================================================

from std.ffi import external_call

from libc.errno_text import _errno_text
from libc.path_calls import (
    FileKind,
    FileStat,
    _STAT_FACTS,
    _quoted,
    _stat_from_facts,
    _utf8_string,
)


# The buffer of the first read of a directory, in bytes.
comptime _FIRST_BUFFER = 65536

# How many times a directory is read again because it grew while it was
# read; past that, the listing raises.
comptime _MAX_READS = 8

# The bytes of one record besides its name: the name's length (4) and the
# stat facts (8 each).
comptime _RECORD_FIXED = 4 + 8 * _STAT_FACTS


struct DirEntry(Copyable, Movable):
    """One entry of a directory: `path` and the facts of `lstat`.

    From `list_dir`, `path` is the entry's name; from `walk_dir`, it is the
    entry's path relative to the root, its parts joined with "/".
    """

    var path: String
    var stat: FileStat

    def __init__(out self, var path: String, stat: FileStat):
        self.path = path^
        self.stat = stat


def _u32_at(buf: List[UInt8], off: Int) -> Int:
    """The 4-byte unsigned integer at `off`, in the host's (little-endian)
    order: the C side writes it with memcpy."""
    var v = 0
    for i in range(4):
        v |= Int(buf[off + i]) << (8 * i)
    return v


def _i64_at(buf: List[UInt8], off: Int) -> Int64:
    """The 8-byte signed integer at `off`, in the host's (little-endian)
    order."""
    var v = UInt64(0)
    for i in range(8):
        v |= UInt64(buf[off + i]) << UInt64(8 * i)
    return Int64(v)


def _name_less(a: String, b: String) -> Bool:
    """True when `a` sorts before `b` by their bytes."""
    var x = a.as_bytes()
    var y = b.as_bytes()
    var n = min(len(x), len(y))
    for i in range(n):
        if x[i] != y[i]:
            return x[i] < y[i]
    return len(x) < len(y)


def _sorted_by_name(var entries: List[DirEntry]) -> List[DirEntry]:
    """`entries` in byte order of `path` (a stable merge sort)."""
    var n = len(entries)
    var order = List[Int](capacity=n)
    for i in range(n):
        order.append(i)
    var scratch = List[Int](length=n, fill=0)
    var width = 1
    while width < n:
        var lo = 0
        while lo < n:
            var mid = min(lo + width, n)
            var hi = min(lo + 2 * width, n)
            var i = lo
            var j = mid
            var k = lo
            while i < mid and j < hi:
                if _name_less(entries[order[j]].path, entries[order[i]].path):
                    scratch[k] = order[j]
                    j += 1
                else:
                    scratch[k] = order[i]
                    i += 1
                k += 1
            while i < mid:
                scratch[k] = order[i]
                i += 1
                k += 1
            while j < hi:
                scratch[k] = order[j]
                j += 1
                k += 1
            lo = hi
        for m in range(n):
            order[m] = scratch[m]
        width *= 2
    var out = List[DirEntry](capacity=n)
    for m in range(n):
        out.append(entries[order[m]].copy())
    return out^


def _parse_records(
    buf: List[UInt8], used: Int, count: Int, path: String
) raises -> List[DirEntry]:
    var out = List[DirEntry](capacity=count)
    var off = 0
    var facts = List[Int64](length=_STAT_FACTS, fill=Int64(0))
    while off < used:
        var name_len = _u32_at(buf, off)
        var name_start = off + 4
        var name = _utf8_string(
            Span(buf)[name_start : name_start + name_len],
            "list_dir(" + _quoted(path) + "): an entry's name",
        )
        var facts_start = name_start + name_len
        for f in range(_STAT_FACTS):
            facts[f] = _i64_at(buf, facts_start + 8 * f)
        out.append(DirEntry(name^, _stat_from_facts(Span(facts))))
        off = facts_start + 8 * _STAT_FACTS
    return out^


def list_dir(path: String) raises -> List[DirEntry]:
    """The entries of the directory `path` ("." and ".." left out), each
    with its `lstat` facts, in byte order of their names.

    Raises with the errno's name when the directory cannot be read (ENOENT
    when it does not exist, ENOTDIR when it is not a directory, EACCES), and
    by name for an entry whose name is not UTF-8.
    """
    return _list_dir_reading(path, _FIRST_BUFFER, _MAX_READS)


def _list_dir_reading(
    path: String, first_buffer: Int, max_reads: Int
) raises -> List[DirEntry]:
    """`list_dir` with the first buffer's size and the number of reads as
    arguments, so a test can make the buffer too small."""
    var p = path
    var cap = first_buffer
    for _ in range(max_reads):
        var buf = List[UInt8](length=cap, fill=UInt8(0))
        var needed_out = List[Int64](length=1, fill=Int64(0))
        var count_out = List[Int64](length=1, fill=Int64(0))
        # SAFETY: `p` owns its NUL-terminated buffer, `buf` its `cap` bytes,
        # and `needed_out` and `count_out` one slot each; all are locals that
        # outlive the synchronous call, which writes at most `cap` bytes into
        # `buf` and one value into each slot, and keeps no pointer.
        var e = external_call["komira_libc_list_dir", Int32](
            p.as_c_string_slice().unsafe_ptr(),
            buf.unsafe_ptr(),
            Int64(cap),
            needed_out.unsafe_ptr(),
            count_out.unsafe_ptr(),
        )
        var needed = Int(needed_out[0])
        if e == 0:
            return _sorted_by_name(
                _parse_records(buf, needed, Int(count_out[0]), path)
            )
        if needed > cap:
            # The records did not fit (ERANGE): read again into a buffer
            # that holds them, with room for a few more entries.
            cap = needed + 64 * _RECORD_FIXED
            continue
        raise Error("list_dir(" + _quoted(path) + "): " + _errno_text(e))
    raise Error(
        "list_dir(" + _quoted(path) + "): the entries did not fit in the"
        " buffer after " + String(max_reads) + " reads; the directory kept"
        " growing"
    )


def _join(dir: String, name: String) -> String:
    if dir == "":
        return name
    return dir + "/" + name


def _walk_into(
    root: String, rel: String, mut out: List[DirEntry]
) raises:
    var here = root
    if rel != "":
        here = root + "/" + rel
    var entries = list_dir(here)
    for i in range(len(entries)):
        var child = _join(rel, entries[i].path)
        if entries[i].stat.kind == FileKind.DIRECTORY:
            _walk_into(root, child, out)
        out.append(DirEntry(child^, entries[i].stat))


def walk_dir(root: String) raises -> List[DirEntry]:
    """Every entry below the directory `root`, at any depth, each with its
    `lstat` facts and named by its path relative to `root`.

    Bottom-up: the entries of a directory come before the directory itself,
    and the entries of one directory are in byte order of their names. The
    root itself is not listed. A symbolic link is listed as one and never
    entered. Raises as `list_dir` does, for the root or any directory below
    it.
    """
    var out = List[DirEntry]()
    _walk_into(root, "", out)
    return out^
