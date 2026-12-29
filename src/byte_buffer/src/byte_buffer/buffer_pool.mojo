# =============================================================================
# buffer_pool.mojo: BufferPool, a fixed number of fixed-size buffers in one
# anonymous mapping, and PooledRegion, the region of one leased buffer
# =============================================================================
#
# `BufferPool(buffer_size=, count=)` maps `buffer_size * count` bytes once,
# when it is made (libc's `AnonymousMap`), and never maps again: its memory
# is bounded by construction, and no buffer comes from the allocator, so no
# malloc arena keeps a returned buffer. Buffer `i` is the bytes
# `[i * buffer_size, (i + 1) * buffer_size)` of the mapping; `buffer_size`
# is a multiple of 64 and the mapping starts on a page, so every buffer
# starts on 64 bytes.
#
# `lease()` hands out one free buffer as a `SharedAlignedBuffer[PooledRegion]`
# whose length is `buffer_size`, or `None` when every buffer is out: the
# caller waits, it does not allocate. `share`, `share_as` and
# `share_range_as` of a leased buffer clone its `ArcPointer[PooledRegion]`;
# when the last of them drops, the `PooledRegion`'s destructor runs, once,
# and puts the buffer back. A buffer is not cleared on its way back: a lease
# holds the bytes its last holder left.
#
# The pool's state (the mapping and one lease byte per buffer) is one
# `_PoolCore` behind an `ArcPointer`, held by the pool and by every
# `PooledRegion`. A lease that outlives its pool keeps its bytes; the
# mapping goes when the last of the pool and its leases drops.
#
# Threads: a buffer is leased by an atomic compare-and-swap of its lease
# byte from 0 to 1, and returned by an atomic store of 0, both sequentially
# consistent, so a buffer may be leased on one thread and returned on
# another, and what its holder wrote is visible to the next one. The lease
# bytes are never read or written any other way. `lease()` tries the
# buffers in index order. A buffer's bytes never come from the allocator;
# each lease allocates only the small block of its `ArcPointer[PooledRegion]`.
#
# No pointer is in the public surface: a `PooledRegion` gives its bytes as a
# `ByteView` tied to itself (`as_view`), as `HeapRegion` and `MmapRegion` do.
# =============================================================================

from std.memory import ArcPointer

from atomic_alias import AtomicU8
from libc.anonymous_map import AnonymousMap

from byte_buffer.byte_view import ByteView
from byte_buffer.memory_region import MemoryRegion
from byte_buffer.shared_aligned_buffer import SharedAlignedBuffer


# Every buffer starts on this many bytes: the alignment the aligned buffers
# of this package keep (`_OWNED_ALIGN`, `_SHARED_ALIGN`).
comptime _BUFFER_ALIGN: Int = 64


struct _PoolCore(Movable):
    """The mapping and the lease bytes. Shared by the pool and its leases
    through an `ArcPointer`, so it is dropped, and the mapping unmapped,
    after the last of them."""

    var _map: AnonymousMap
    # One byte per buffer: 0 free, 1 leased. Its length is `_count` from
    # `__init__` on and never changes, and every access is atomic.
    var _leased: List[UInt8]
    var _buffer_size: Int
    var _count: Int

    def __init__(out self, buffer_size: Int, count: Int) raises:
        """Map `buffer_size * count` bytes, every buffer free. The caller
        checked the arguments."""
        self._map = AnonymousMap(buffer_size * count)
        self._leased = List[UInt8](length=count, fill=UInt8(0))
        self._buffer_size = buffer_size
        self._count = count

    def take(mut self) -> Optional[Int]:
        """Lease the free buffer with the lowest index and give its index;
        `None` when every buffer is leased."""
        # SAFETY: `_leased` holds `_count` bytes and is never resized, so
        # `flags + i` for `i` in `[0, _count)` is inside it, and it lives as
        # long as `self`. The pointer's origin is `self`'s; it does not leave
        # this method.
        var flags = self._leased.unsafe_ptr()
        for i in range(self._count):
            var expected = UInt8(0)
            if AtomicU8.compare_exchange(flags + i, expected, UInt8(1)):
                return i
        return None

    def give_back(mut self, slot: Int):
        """Return leased buffer `slot`. Each lease is returned once, by its
        `PooledRegion`'s destructor."""
        # SAFETY: as in `take`; `slot` came from `take`, so it is in
        # `[0, _count)`.
        var flags = self._leased.unsafe_ptr()
        AtomicU8.store(flags + slot, UInt8(0))


struct PooledRegion(MemoryRegion, Movable):
    """The region of one leased buffer of a `BufferPool`: `length()` is the
    pool's buffer size and `as_view()` the buffer's bytes. Dropping it puts
    the buffer back in its pool.

    `BufferPool.lease` makes it and wraps it in a
    `SharedAlignedBuffer[PooledRegion]`, whose `ArcPointer` makes the last
    share the one that drops it. Movable, never copied: one region per
    lease, so a buffer is put back once.
    """

    var _core: ArcPointer[_PoolCore]
    var _slot: Int

    def __init__(out self, *, var _from_pool: ArcPointer[_PoolCore], _slot: Int):
        """The region of buffer `_slot`, which `_from_pool` has just leased.
        Only `BufferPool.lease` calls this: a region made for a buffer that
        is not leased would be a second owner of its bytes.

        Args:
            _from_pool: The pool's state; this region keeps it alive.
            _slot: The index of the leased buffer.
        """
        self._core = _from_pool^
        self._slot = _slot

    def length(self) -> Int64:
        """The buffer's size in bytes: the pool's `buffer_size`."""
        return Int64(self._core[]._buffer_size)

    def as_view[
        _mut: Bool, origin: Origin[mut=_mut], //,
    ](ref [origin] self) -> ByteView[origin]:
        """Borrow the buffer's bytes as a `ByteView` tied to `self`.

        Parameters:
            _mut: Whether the view permits mutation (inferred from
                `origin`).
            origin: The origin the returned view is tied to. Bound to
                the receiver's origin via `ref [origin] self`.
        """
        ref core = self._core[]
        var size = core._buffer_size
        # SAFETY: `core._map` is alive while `self` is: `self._core` holds a
        # count of the `ArcPointer` that owns it, and `ref [origin] self`
        # keeps `self` alive for the view's origin. `_slot` is in
        # `[0, _count)` (an index `take` gave), so the bytes
        # `[_slot * size, (_slot + 1) * size)` lie inside the mapping of
        # `_count * size` bytes. While this region lives its lease byte is 1,
        # so no other lease reaches these bytes. The cast keeps the
        # address and sets the mutability and the origin to the receiver's,
        # as `HeapRegion.as_view` does.
        var start = core._map.bytes().unsafe_ptr() + self._slot * size
        var ptr = start.unsafe_mut_cast[_mut]().unsafe_origin_cast[origin]()
        return ByteView[origin](ptr, size)

    def __deinit__(deinit self):
        """Put the buffer back in its pool. The pool's state is released
        after the body, so the mapping outlives the return."""
        self._core[].give_back(self._slot)


def _make_core(
    context: String, buffer_size: Int, count: Int
) raises -> ArcPointer[_PoolCore]:
    """The pool's state, or the mapping's refusal prefixed with `context`."""
    try:
        return ArcPointer[_PoolCore](_PoolCore(buffer_size, count))
    except e:
        raise Error(context + ": " + String(e))


struct BufferPool(Movable):
    """`count` buffers of `buffer_size` bytes each, in one anonymous mapping
    made when the pool is made, the only one it ever makes.

    `lease()` gives a free buffer, or `None` when all are out; a buffer goes
    back when its last share drops. Leases may be taken and dropped on any
    thread.

    Examples:

    ```mojo
    var pool = BufferPool(buffer_size=1 << 20, count=64)
    var leased = pool.lease()
    if leased:
        var buf = leased.take()
        buf.write_u8_at(0, 1)
        # ... read into `buf`, share it; the last share returns it ...
    ```
    """

    var _core: ArcPointer[_PoolCore]

    def __init__(out self, *, buffer_size: Int, count: Int) raises:
        """Map `buffer_size * count` bytes, all buffers free.

        Raises, naming both arguments, before any mapping when `buffer_size`
        is not a positive multiple of 64, when `count` is below 1, or when
        `buffer_size * count` does not fit in an `Int`; and with the errno's
        name when the mapping fails (ENOMEM when the address space or the
        memory limit cannot hold it).

        Args:
            buffer_size: The size of each buffer, in bytes.
            count: The number of buffers.
        """
        var context = (
            "BufferPool(buffer_size="
            + String(buffer_size)
            + ", count="
            + String(count)
            + ")"
        )
        if buffer_size < 1 or buffer_size % _BUFFER_ALIGN != 0:
            raise Error(
                context
                + ": the buffer size must be a positive multiple of 64 bytes"
            )
        if count < 1:
            raise Error(context + ": the count must be at least 1")
        if count > Int.MAX // buffer_size:
            raise Error(context + ": buffer_size * count does not fit in an Int")
        self._core = _make_core(context, buffer_size, count)

    def buffer_size(self) -> Int:
        """The size of each buffer, in bytes: the length of every lease."""
        return self._core[]._buffer_size

    def count(self) -> Int:
        """The number of buffers, leased or free."""
        return self._core[]._count

    def lease(self) -> Optional[SharedAlignedBuffer[PooledRegion]]:
        """A free buffer, `buffer_size()` bytes long, holding what its last
        holder left; `None` when every buffer is leased. The buffer goes
        back to the pool when the last of its shares drops."""
        var slot = self._core[].take()
        if not slot:
            return None
        var region = PooledRegion(
            _from_pool=ArcPointer[_PoolCore](copy=self._core),
            _slot=slot.value(),
        )
        var length = region.length()
        return SharedAlignedBuffer[PooledRegion](
            ArcPointer[PooledRegion](region^), 0, length
        )
