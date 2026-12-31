# =============================================================================
# zlib/zlib_stream.mojo
# =============================================================================
#
# The streaming inflate: `ZlibInflater` decodes one deflate stream (zlib, raw
# or gzip framing) a piece at a time, into a destination the caller chooses
# for each call and may reuse, so neither the source nor its decoded bytes are
# ever held whole. A gzip layer of hundreds of MiB is read through a buffer of
# the caller's size.
#
# One `inflateInit2_` per inflater, then one `inflate(Z_NO_FLUSH)` per call of
# `inflate`, each over the pieces that call is given, then `inflateEnd` when
# the inflater is destroyed. libz keeps what it decoded and has not yet handed
# out (its 32 KiB window) between calls; its state is allocated once by
# `inflateInit2_` and once more, at most, for the window. Nothing grows.
#
# FFI-BOUNDARY: this module owns one foreign resource, the libz `z_stream` of
# each inflater. `ZlibInflater.__init__` allocates its 112 bytes and
# `inflateInit2_` gives libz the state it points to; `ZlibInflater.__del__`
# calls `inflateEnd` (libz frees its state) and frees the 112 bytes. libz keeps
# the address of the `z_stream` in its state and refuses a stream that moved
# (`inflateStateCheck`), so it is a heap allocation the inflater points to, and
# moving the inflater moves only the pointer. The caller's buffers are lent to
# libz for one `inflate` call: `next_in` / `next_out` are set at the start of
# each call and libz dereferences them only during it. The libz handle is the
# process-lifetime slot of `zlib_ffi.mojo`, never freed. No public signature
# holds a pointer.
# =============================================================================

from std.ffi import OwnedDLHandle
from std.memory.alloc import unsafe_alloc

from .zlib_ffi import (
    ZLIB_WINDOW_BITS_AUTO,
    _UINT_MAX,
    _Z_BUF_ERROR,
    _Z_NO_FLUSH,
    _Z_OK,
    _Z_STREAM_BYTES,
    _Z_STREAM_END,
    _default_zlib_ffi_handle,
    _z_stream_avail_in,
    _z_stream_avail_out,
    _z_stream_init_zero,
    _z_stream_set_in_out,
    _z_stream_total_in,
)

# zlib.h: the stream's header asks for a preset dictionary (FDICT).
comptime _Z_NEED_DICT: Int32 = 2


@fieldwise_init
struct ZlibInflateStep(Copyable, Movable):
    """What one `ZlibInflater.inflate` call did: the bytes of the source it
    took, the bytes of the destination it wrote, and whether the stream has
    ended (its trailer and check value read and matched)."""

    var consumed: Int
    var written: Int
    var ended: Bool


struct ZlibInflater(Movable):
    """A streaming inflate of one deflate stream.

    Call `inflate(dst, src)` with the next bytes of the stream and a
    destination; it takes what it can of `src` and writes what it can into
    `dst`, and says how much of each (`ZlibInflateStep`). Offer the bytes it
    did not take again at the next call. Keep calling while a call takes or
    writes anything: with the source used up, call with an empty `src` until a
    call writes nothing, so the output libz held back for want of room comes
    out. When the source has no more bytes, call `finish()`: it refuses a
    stream that has not ended (truncated).

    A corrupt stream, or one whose Adler-32 / CRC-32 does not match, is
    refused by the `inflate` call that reads the bad bytes, and by every call
    after it; so is a zlib stream that asks for a preset dictionary. Once the stream has ended, `inflate` takes and writes nothing:
    the bytes after the end are the caller's (the next member of a gzip file
    is read by a new inflater).
    """

    # SAFETY: `_strm` is the `_Z_STREAM_BYTES` heap allocation `__init__`
    # made and `inflateInit2_` initialised; this inflater is its only owner
    # (the struct is not Copyable), and `__del__` hands it to `inflateEnd`
    # and frees it exactly once. Only libz and the `_z_stream_*` field
    # accessors of zlib_ffi.mojo dereference it.
    var _strm: Pointer[UInt8, MutUntrackedOrigin]
    # SAFETY: the process-lifetime libz handle (`zlib_ffi.mojo`'s `_Global`
    # slot), never freed, so valid for the life of every inflater.
    var _libz: Pointer[OwnedDLHandle, MutUntrackedOrigin]
    var _ended: Bool

    def __init__(out self, window_bits: Int32 = ZLIB_WINDOW_BITS_AUTO) raises:
        """An inflater of one stream framed by `window_bits`
        (`ZLIB_WINDOW_BITS_ZLIB` / `_RAW` / `_GZIP` / `_AUTO`). Raises when
        libz refuses the framing."""
        # SAFETY: `libz` points at the process-lifetime handle slot of
        # zlib_ffi.mojo (`_Global` storage, never freed): valid for as long as
        # this inflater, which keeps it.
        var libz = _default_zlib_ffi_handle()
        # SAFETY: `version` is libz's static version string, read once by
        # `inflateInit2_` below and never written or kept.
        var version = libz[].call[
            "zlibVersion", Pointer[UInt8, MutUntrackedOrigin]
        ]()
        # SAFETY: a fresh 112-byte allocation, zeroed before libz reads it
        # (NULL zalloc / zfree / opaque: libz's own allocator); owned by this
        # inflater from here, freed on the refusal below or by `__del__`.
        var strm = unsafe_alloc[UInt8](_Z_STREAM_BYTES).unsafe_origin_cast[
            MutUntrackedOrigin
        ]()
        _z_stream_init_zero(strm)
        var rc = libz[].call["inflateInit2_", Int32](
            strm, window_bits, version, Int32(_Z_STREAM_BYTES)
        )
        if Int(rc) != Int(_Z_OK):
            strm.unsafe_free()
            raise Error(
                "ZlibInflater: libz inflateInit2_ failed (rc="
                + String(Int(rc))
                + ", window_bits="
                + String(Int(window_bits))
                + ")"
            )
        self._strm = strm
        self._libz = libz
        self._ended = False

    def __del__(deinit self):
        # SAFETY: `_strm` was initialised by `inflateInit2_` and is ended and
        # freed here, once; libz keeps no pointer to it after `inflateEnd`.
        _ = self._libz[].call["inflateEnd", Int32](self._strm)
        self._strm.unsafe_free()

    def inflate[
        dori: MutOrigin
    ](
        mut self, dst: Span[UInt8, dori], src: Span[UInt8, _]
    ) raises -> ZlibInflateStep:
        """Decode what `src` holds of the stream into `dst`. Returns the bytes
        of `src` taken, the bytes of `dst` written (from its start), and
        whether the stream has ended. Raises on a corrupt stream. A source or
        destination past 4 GiB is offered as 4 GiB - 1 bytes (libz counts in
        32 bits); the step says how much was used."""
        if self._ended:
            return ZlibInflateStep(0, 0, True)
        var n = min(len(src), _UINT_MAX)
        var cap = min(len(dst), _UINT_MAX)
        # libz refuses a null `next_out` even with `avail_out == 0`, and an
        # empty Span may carry one: offer a real one-byte buffer, capacity 0.
        var scratch = Array[UInt8, 1](fill=UInt8(0))
        var rc: Int32
        if cap == 0:
            # SAFETY: `scratch` and `src` are alive across this synchronous
            # call (a local / the Span's concrete origin); libz writes 0 bytes
            # and reads at most `n` from `src`.
            rc = self._call(scratch.unsafe_ptr(), 0, src.unsafe_ptr(), n)
        else:
            # SAFETY: `dst` holds `cap` writable bytes and `src` `n` readable
            # bytes, both kept alive by their Span origins for this
            # synchronous call; libz writes at most `cap`, reads at most `n`.
            rc = self._call(dst.unsafe_ptr(), cap, src.unsafe_ptr(), n)
        # `scratch` stays alive until here, past the libz call above.
        _ = scratch^
        var step = ZlibInflateStep(
            n - _z_stream_avail_in(self._strm),
            cap - _z_stream_avail_out(self._strm),
            Int(rc) == Int(_Z_STREAM_END),
        )
        if step.ended:
            self._ended = True
            return step^
        if Int(rc) == Int(_Z_NEED_DICT):
            raise Error(
                "ZlibInflater: the stream needs a preset dictionary (libz"
                " inflate rc=2), which is not supported"
            )
        # Z_BUF_ERROR: no progress was possible (no input, or no room); the
        # caller offers more of either. Anything else but Z_OK is a refusal.
        if Int(rc) != Int(_Z_OK) and Int(rc) != Int(_Z_BUF_ERROR):
            raise Error(
                "ZlibInflater: corrupt stream (libz inflate rc="
                + String(Int(rc))
                + ", after "
                + String(_z_stream_total_in(self._strm))
                + " bytes of the source)"
            )
        return step^

    def finish(self) raises:
        """The source has no more bytes: refuse a stream that has not ended
        (it is truncated). Call it once a call has made no progress with no
        input left; a stream that ended passes."""
        if not self._ended:
            raise Error(
                "ZlibInflater: truncated stream (the source ended after "
                + String(_z_stream_total_in(self._strm))
                + " bytes, before the stream did)"
            )

    def _call[
        sori: Origin, dori: MutOrigin
    ](
        mut self,
        # SAFETY: `dst` is the start of `cap` writable bytes of origin `dori`
        # (the caller's destination Span, or `inflate`'s local one-byte
        # scratch with `cap == 0`), alive for this synchronous call; libz
        # writes at most `cap` bytes there and keeps no pointer after it.
        dst: Pointer[UInt8, dori],
        cap: Int,
        # SAFETY: `src` is the start of `n` readable bytes of origin `sori`
        # (the caller's source Span), alive for this synchronous call; libz
        # reads at most `n` bytes there, never writes them, and keeps no
        # pointer after it.
        src: Pointer[UInt8, sori],
        n: Int,
    ) -> Int32:
        """One `inflate(Z_NO_FLUSH)` over `n` bytes at `src` into `cap` bytes
        at `dst`; libz's return code. The pointers are lent for this call only:
        the cursors are set here and libz reads them during the call only.

        SAFETY: the caller guarantees `src` holds `n` readable bytes and `dst`
        `cap` writable bytes for the call (both under 4 GiB). The origins are
        cast to an untracked origin only for the libz call, as in
        zlib_ffi.mojo."""
        _z_stream_set_in_out(
            self._strm,
            src.unsafe_mut_cast[True]().unsafe_origin_cast[
                MutUntrackedOrigin
            ](),
            n,
            dst.unsafe_origin_cast[MutUntrackedOrigin](),
            cap,
        )
        return self._libz[].call["inflate", Int32](self._strm, _Z_NO_FLUSH)
