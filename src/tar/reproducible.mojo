# =============================================================================
# tar/reproducible.mojo — the same bytes whenever the tree is the same.
# =============================================================================
#
# `pack_reproducible` writes a whole archive from a list of directories,
# files and symlinks so that nothing but their paths, kinds, data,
# execute bits and link targets reaches the bytes: the entries are sorted
# by path (bytewise, whatever order they are given in), every header has
# owner 0:0, no user or group name and time 0, and the mode is fixed by the
# kind (directories 0755, files 0644 or 0755 by their execute bit, symlinks
# 0777). The headers are GNU's, with long-name records for a path or a
# target over 100 bytes, and the archive ends with its two zero blocks.
# This is what jobscheduler's Rust bundle packer writes for a tree, byte for
# byte. The caller lists every entry, parents included: nothing is added.
# =============================================================================

from tar.error import TarError, TarErrorKind, _write_error
from tar.kind import TarKind
from tar.write import TarFormat, TarHeader, write_end, write_entry


struct TreeEntry(Copyable, Movable):
    """One entry of a tree to pack: a directory, a file or a symlink. Make
    it with `directory`, `file` or `symlink`."""

    var path: String
    var kind: TarKind
    var data: List[UInt8]
    """A file's bytes; empty for the other kinds."""
    var executable: Bool
    """Whether a file is packed with mode 0755 (else 0644)."""
    var target: String
    """A symlink's target; empty for the other kinds."""

    def __init__(
        out self,
        path: String,
        kind: TarKind,
        var data: List[UInt8],
        executable: Bool,
        target: String,
    ):
        self.path = path.copy()
        self.kind = kind
        self.data = data^
        self.executable = executable
        self.target = target.copy()

    @staticmethod
    def directory(path: String) -> Self:
        """A directory, packed with mode 0755."""
        return Self(path, TarKind.DIRECTORY, List[UInt8](), False, "")

    @staticmethod
    def file(path: String, var data: List[UInt8], executable: Bool) -> Self:
        """A regular file holding `data`, packed with mode 0755 when
        `executable`, else 0644."""
        return Self(path, TarKind.REGULAR, data^, executable, "")

    @staticmethod
    def symlink(path: String, target: String) -> Self:
        """A symlink to `target`, packed with mode 0777."""
        return Self(path, TarKind.SYMLINK, List[UInt8](), False, target)

    def mode(self) -> Int:
        """The mode the entry is packed with: 0755 for a directory, 0777 for
        a symlink, 0755 or 0644 for anything else by its execute bit."""
        if self.kind == TarKind.DIRECTORY:
            return 0o755
        if self.kind == TarKind.SYMLINK:
            return 0o777
        if self.executable:
            return 0o755
        return 0o644


def pack_reproducible(var entries: List[TreeEntry]) raises TarError -> List[UInt8]:
    """The archive of `entries`, sorted by path, with fixed metadata (see
    the top of this file). Raises a `TarError` for a path given twice, and
    for what `write_entry` refuses (an empty path, a NUL byte)."""
    var order = _sorted(entries)
    for k in range(1, len(order)):
        if entries[order[k - 1]].path == entries[order[k]].path:
            raise _write_error(
                TarErrorKind.DUPLICATE_PATH,
                String("the path '", entries[order[k]].path, "' is given twice"),
            )
    var out = List[UInt8]()
    for k in range(len(order)):
        ref entry = entries[order[k]]
        var header = TarHeader(
            entry.path, entry.kind, entry.mode(), link=entry.target
        )
        write_entry(out, header, Span(entry.data), TarFormat.GNU)
    write_end(out)
    return out^


def _less(a: String, b: String) -> Bool:
    """Whether `a` sorts before `b`, byte by byte."""
    var x = a.as_bytes()
    var y = b.as_bytes()
    for i in range(min(len(x), len(y))):
        if x[i] != y[i]:
            return x[i] < y[i]
    return len(x) < len(y)


def _sorted(entries: List[TreeEntry]) -> List[Int]:
    """The indices of `entries` in path order: a merge sort, so equal paths
    keep their order and the time is n log n."""
    var n = len(entries)
    var order = List[Int](capacity=n)
    for i in range(n):
        order.append(i)
    var merged = List[Int](length=n, fill=0)
    var width = 1
    while width < n:
        var lo = 0
        while lo < n:
            var mid = min(lo + width, n)
            var hi = min(lo + 2 * width, n)
            var i = lo
            var j = mid
            for k in range(lo, hi):
                var take_left = i < mid
                if take_left and j < hi:
                    take_left = not _less(entries[order[j]].path, entries[order[i]].path)
                if take_left:
                    merged[k] = order[i]
                    i += 1
                else:
                    merged[k] = order[j]
                    j += 1
            lo += 2 * width
        order = merged.copy()
        width *= 2
    return order^
