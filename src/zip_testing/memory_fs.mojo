# =============================================================================
# zip_testing/memory_fs.mojo -- a FileSystem over buffers held in memory.
# =============================================================================
#
# `MemoryFileSystem` holds whole files by path, put there by the test
# (`put`), and answers the read side of `fs.FileSystem` as an object store
# does: `IS_MMAP_BACKED` is False and every read is an owning copy. It holds
# no directories and writes nothing: a test puts each file whole, and every
# write-side call raises. `short_reads` makes every later `read_at` and
# prefetched range return that many bytes fewer than asked, as a store that
# misbehaves would.
#
# A read is checked against the file: a negative offset or length, or a
# range that runs past the end, raises naming the path, the range and the
# size, as a real store refuses a range it does not hold.
# =============================================================================

from byte_buffer.heap_region import HeapRegion
from byte_buffer.owned_aligned_buffer import OwnedAlignedBuffer
from byte_buffer.shared_aligned_buffer import SharedAlignedBuffer
from containers.slab import Slab
from fs.file_system import FileSystem, WriteMode
from fs.footer_region import FooterRegion, speculative_tail_start
from fs.shallow_dir_entry import ShallowDirEntry


struct MemoryFile(Movable, Deinitable):
    """An open file of a `MemoryFileSystem`: the index of its path."""

    var index: Int

    def __init__(out self, index: Int):
        self.index = index


struct MemoryFileSystem(FileSystem, Movable, Deinitable):
    """Files held in memory by path, read the way an object store is read."""

    comptime File = MemoryFile
    comptime WriteFile = MemoryFile
    comptime IS_MMAP_BACKED: Bool = False

    var _paths: List[String]
    var _data: List[List[UInt8]]
    var _short_by: Int

    def __init__(out self):
        """No files."""
        self._paths = List[String]()
        self._data = List[List[UInt8]]()
        self._short_by = 0

    def put(mut self, path: String, var data: List[UInt8]):
        """Hold `data` as the file `path`, replacing any file already
        there."""
        for i in range(len(self._paths)):
            if self._paths[i] == path:
                self._data[i] = data^
                return
        self._paths.append(path)
        self._data.append(data^)

    def short_reads(mut self, by: Int):
        """Make every later `read_at` and prefetched range return `by` bytes
        fewer than asked (none when the range is shorter)."""
        self._short_by = by

    def _index(self, path: String) raises -> Int:
        for i in range(len(self._paths)):
            if self._paths[i] == path:
                return i
        raise Error("MemoryFileSystem: no file " + path)

    def _copy(
        self, index: Int, offset: Int, length: Int
    ) raises -> SharedAlignedBuffer[HeapRegion]:
        ref data = self._data[index]
        if offset < 0 or length < 0 or offset + length > len(data):
            raise Error(
                "MemoryFileSystem: " + self._paths[index] + " holds "
                + String(len(data)) + " bytes, not [" + String(offset) + ", "
                + String(offset + length) + ")"
            )
        var give = max(length - self._short_by, 0)
        var part = List[UInt8](capacity=give)
        for i in range(give):
            part.append(data[offset + i])
        var buf = OwnedAlignedBuffer(max(give, 1))
        buf.copy_from_bytes_list(part)
        return SharedAlignedBuffer.from_owned(buf^)

    def clone(self) -> Self:
        """A file system holding copies of the same files."""
        var out = Self()
        out._paths = self._paths.copy()
        out._data = self._data.copy()
        out._short_by = self._short_by
        return out^

    def list(self, prefix: String) raises -> List[String]:
        """The paths that start with `prefix`, in the order they were
        first put."""
        var out = List[String]()
        for i in range(len(self._paths)):
            if self._paths[i].startswith(prefix):
                out.append(self._paths[i])
        return out^

    def open(self, path: String) raises -> Self.File:
        """A handle to `path`; raises when no file has that path."""
        return MemoryFile(self._index(path))

    def read_at(
        self, mut file: Self.File, offset: Int64, length: Int64
    ) raises -> SharedAlignedBuffer[HeapRegion]:
        """A copy of `[offset, offset + length)` of the file."""
        return self._copy(file.index, Int(offset), Int(length))

    def read_ranges_prefetched(
        self, mut file: Self.File, ranges: List[Tuple[Int64, Int64]]
    ) raises -> Slab[SharedAlignedBuffer[HeapRegion]]:
        """One copy per `(offset, length)` range, in the order given."""
        var out = Slab[SharedAlignedBuffer[HeapRegion]]()
        for i in range(len(ranges)):
            out.append(
                self._copy(file.index, Int(ranges[i][0]), Int(ranges[i][1]))
            )
        return out^

    def prefetch_depth(self) -> Int:
        """1: nothing is gained by reading ahead in memory."""
        return 1

    def supports_random_read(self) -> Bool:
        """True."""
        return True

    def read_footer(self, path: String, window: Int) raises -> FooterRegion:
        """The last `window` bytes of `path` (at least 8, as
        `speculative_tail_start` sets for every conformer; the whole file when
        it is shorter) and its size."""
        var index = self._index(path)
        var size = len(self._data[index])
        var start = speculative_tail_start(size, window)
        var bytes = List[UInt8](capacity=size - start)
        for i in range(start, size):
            bytes.append(self._data[index][i])
        return FooterRegion(bytes^, start, size)

    def is_dir(self, path: String) raises -> Bool:
        """False for a file; raises for any other path, since this file
        system holds no directories."""
        _ = self._index(path)
        return False

    def list_dir_shallow(self, dir: String) raises -> List[ShallowDirEntry]:
        """Raises: this file system holds no directories."""
        raise Error("MemoryFileSystem: no directory " + dir)

    def file_size(self, path: String) raises -> Int:
        """The size of `path`; raises when no file has that path."""
        return len(self._data[self._index(path)])

    def open_write(self, path: String, mode: WriteMode) raises -> Self.WriteFile:
        """Raises: files are put whole with `put`."""
        raise Error("MemoryFileSystem: read-only (put " + path + " instead)")

    def write_at(
        self, mut file: Self.WriteFile, data: Span[UInt8, _]
    ) raises -> Int64:
        """Raises: files are put whole with `put`."""
        raise Error("MemoryFileSystem: read-only")

    def pwrite_at(
        self, file: Self.WriteFile, offset: Int64, data: Span[UInt8, _]
    ) raises -> Int64:
        """Raises: files are put whole with `put`."""
        raise Error("MemoryFileSystem: read-only")

    def close_write(self, var file: Self.WriteFile) raises -> None:
        """Raises: files are put whole with `put`."""
        raise Error("MemoryFileSystem: read-only")
