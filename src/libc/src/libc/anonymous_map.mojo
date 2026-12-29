# =============================================================================
# anonymous_map.mojo: one anonymous memory mapping, owned
# =============================================================================
#
# `AnonymousMap(size)` maps `size` bytes of private, read-write,
# zero-filled memory that no file backs (mmap with MAP_ANON). It is not
# allocator memory: no malloc arena ever holds it, and dropping the
# `AnonymousMap` returns the pages to the kernel (munmap). A pool that
# takes one mapping at start, of the size it will ever use, is bounded by
# construction.
#
# The bytes are reached through `bytes()`, a `Span` whose origin is the
# `AnonymousMap`, so the borrow checker keeps every view inside the
# mapping's life. The mapping's address never leaves this module.
#
# FFI-BOUNDARY: `komira_libc_mmap_anon(long long length, int *out_errno) ->
# void *` returns the start of a new mapping, or NULL with the errno in
# `*out_errno`; `komira_libc_munmap_anon(void *addr, long long length) ->
# int` removes it; `komira_libc_anon_mapped_bytes() -> long long` reads the
# bytes of the mappings alive now, which the two calls add and take away.
# All three are in native/komira_libc_posix.c. The mapping is owned by the
# `AnonymousMap` whose `__init__` made it, until its `__deinit__` unmaps
# it; nothing else frees it. The errno slot is a local of `__init__`,
# valid for the one call.
# =============================================================================

from std.ffi import external_call
from std.memory import UnsafePointer

from libc.errno_text import _errno_text


struct AnonymousMap(Movable):
    """One anonymous, private, read-write mapping of `size()` bytes, zero
    when created, unmapped when dropped. Movable, never copied: one owner
    per mapping, so it is unmapped once."""

    # SAFETY (the FFI-boundary field): `_addr` is what mmap(2) returned in
    # `__init__`, valid for `_size` bytes of reading and writing until
    # `__deinit__` unmaps it. mmap gives a raw address that no Mojo origin
    # describes, so the field's origin is untracked; `bytes()` rebinds it to
    # the receiver's origin, so a view cannot outlive the `AnonymousMap`.
    # The pages are the kernel's, never the allocator's, so no allocation
    # can reuse them while the mapping is alive. `_size` is at least 1.
    var _addr: UnsafePointer[UInt8, MutUntrackedOrigin]
    var _size: Int

    def __init__(out self, size: Int) raises:
        """Map `size` bytes of zero-filled, read-write memory.

        The kernel maps whole pages; `size()` is the size asked for, and
        `bytes()` covers exactly that. Raises for a size below 1 (before any
        call), and with the errno's name when mmap fails (ENOMEM when the
        address space or the memory limit cannot hold it).
        """
        if size <= 0:
            raise Error(
                "AnonymousMap(" + String(size)
                + "): the size must be at least 1 byte"
            )
        var err = List[Int32](length=1, fill=Int32(0))
        # SAFETY: `err` is a local whose one slot outlives the synchronous
        # call, which writes one errno into it and keeps no pointer. The
        # return is NULL (`None`) or a new mapping of `size` bytes that
        # `self` owns from here on.
        var addr = external_call[
            "komira_libc_mmap_anon",
            Optional[UnsafePointer[UInt8, MutUntrackedOrigin]],
        ](Int64(size), err.unsafe_ptr())
        if not addr:
            raise Error(
                "AnonymousMap(" + String(size) + "): " + _errno_text(err[0])
            )
        self._addr = addr.value()
        self._size = size

    def __deinit__(deinit self):
        """Unmap the pages. munmap fails only for an address or length that
        is not a mapping, which the mapping `__init__` made always is, so
        its answer is not read."""
        # SAFETY: `_addr` and `_size` are the mapping `__init__` made, and
        # this is its one owner's one teardown; no view outlives `self`.
        _ = external_call["komira_libc_munmap_anon", Int32](
            self._addr, Int64(self._size)
        )

    @staticmethod
    def mapped_bytes() -> Int:
        """The bytes of every `AnonymousMap` alive in this process now: the
        sizes asked for, not rounded up to pages. A pool that maps once at
        start can check it never maps more."""
        return Int(external_call["komira_libc_anon_mapped_bytes", Int64]())

    def size(self) -> Int:
        """The size asked for, in bytes."""
        return self._size

    def bytes[
        _mut: Bool, origin: Origin[mut=_mut], //,
    ](ref [origin] self) -> Span[UInt8, origin]:
        """The mapping's `size()` bytes, as a view that lives no longer than
        `self`; mutable when `self` is."""
        # SAFETY: `_addr` is valid for `_size` bytes while `self` lives. The
        # receiver `ref [origin] self` ties the view to `self`: the cast
        # sets the pointer's mutability to the receiver's and its origin to
        # the receiver's origin, and changes no address.
        var ptr = self._addr.unsafe_mut_cast[_mut]().unsafe_origin_cast[
            origin
        ]()
        return Span[UInt8, origin](unsafe_ptr=ptr, length=self._size)
