# =============================================================================
# fuse/replier.mojo — the right to answer one request, on the descriptor that
# read it.
# =============================================================================
#
# Ported from `Replier` of `crates/tsfuse/src/reply.rs` (komira-ai/tierstore).
# Every cloned `/dev/fuse` descriptor has its own processing queue, and the
# kernel matches a reply by `unique` against the queue of the descriptor it
# is written to: a reply written to any other descriptor is refused (ENOENT)
# and the request is never answered. So a `Replier` holds the descriptor that
# read its request (shared, `ArcPointer[FuseDevice]`) and writes only there,
# from whichever thread completes it.
#
# Answering consumes it: `ok` and `error` write one reply, `leave` writes
# none (the request stays with the kernel, for the next server of a hand-over
# to read again after its RESEND, handover.mojo). A replier dropped without
# any of them answers EIO on its descriptor, so a request is never left
# unanswered by mistake; a write that fails there is ignored, since the
# connection is gone or the kernel refused the reply.
#
# `tsfuse`'s replier also leaves a table of cancel tokens, which an INTERRUPT
# reads; this one has no table, and an INTERRUPT is the caller's to answer.
# =============================================================================

from std.memory import ArcPointer

from fuse.device import FuseDevice
from fuse.error import Errno
from fuse.header import OutHeader
from fuse.mount_error import MountError


struct Replier(Movable):
    """The right to answer request `unique()` on the descriptor that read
    it. `ok`, `error` and `leave` consume it; dropped without them, it
    answers EIO."""

    var _unique: UInt64
    var _device: ArcPointer[FuseDevice]

    def __init__(out self, unique: UInt64, device: ArcPointer[FuseDevice]):
        """The replier of request `unique`, read from `device` (a share of
        it is kept)."""
        self._unique = unique
        self._device = ArcPointer[FuseDevice](copy=device)

    def unique(self) -> UInt64:
        """The request's `unique`, as read (with `UNIQUE_RESEND` when the
        kernel resent it)."""
        return self._unique

    def ok(deinit self, payload: Span[UInt8, _]) raises MountError:
        """Answers with success and `payload`, the header and the payload in
        one write. Refuses `WRITE` with the errno when the descriptor refuses
        it; the request is then left unanswered (no EIO follows: the
        descriptor took nothing)."""
        var head = OutHeader.success(self._unique, len(payload)).encode()
        self._device[]._write_parts(Span(head), payload)

    def error(deinit self, errno: Errno) raises MountError:
        """Answers with `errno` and no payload. Refuses `WRITE` with the
        errno when the descriptor refuses it; the request is then left
        unanswered."""
        var head = OutHeader.failure(self._unique, errno).encode()
        self._device[].write_reply(Span(head))

    def leave(deinit self):
        """Writes nothing: the request stays on its descriptor's processing
        queue. For a server handing its connection over: the next server's
        RESEND gives the request back to be answered there."""
        pass

    def __deinit__(deinit self):
        """Dropped unanswered: answers EIO; a failed write is ignored."""
        var head = OutHeader.failure(self._unique, Errno.EIO).encode()
        try:
            self._device[].write_reply(Span(head))
        except:
            pass
