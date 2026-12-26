# =============================================================================
# src/http_client/body_pieces.mojo -- a response body read in fixed pieces
# =============================================================================
#
# `collect_body` reads a body whole, and the body's own cap
# (`HttpClientConfig.max_response_body_bytes`, 100 MiB by default) bounds
# what that costs. A body read in pieces needs no such cap: what it holds is
# bounded by the pieces, whatever the body's size. This module is that read.
#
# `BodyPieceWindow` is a fixed number of fixed-size buffers, every one made
# when the window is made. It never makes another: a piece is lent out of it
# and given back to it, so at most `pieces()` pieces are held at any time,
# and the window's memory is `pieces() * piece_bytes()` from its first
# piece to its last. When every piece is lent out, asking for one more is
# refused by name; the caller gives one back first. That refusal is the
# back-pressure: a reader that the consumer does not keep up with stops
# reading the wire.
#
# `BodyPieceReader` reads a `RecvRingBody` into pieces of its window. It
# lifts the body's cap (`BODY_PIECES_NO_TOTAL_CAP`), so a body of any size
# passes; each piece is filled to `piece_bytes()`, the last with what is
# left. Between the wire and a piece it holds at most one data frame of the
# body, which is one read of the wire (`RecvRingBody`'s scratch, 64 KiB) or
# the bytes the head read took past the head. A body is bounded in time by
# the deadline the driver stamps on it (`RecvRingBody.set_deadline_us`); the
# reader refuses a body with none, because it would wait on a silent peer
# forever. A failed read (an error frame, the body's deadline, a park that
# fails) raises the body's error (`HttpError[<detail>]`) then and on every
# later call, and the piece it was filling goes back to the window, so a
# failure never leaves a piece lent out.
#
# Pointer discipline: no pointer in any signature, no wildcard origin. A
# piece's bytes are a `Span` over the piece's own buffer.
# =============================================================================

from async_rt.cancellation.token import CancellationToken
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from http_core.transport.io_stream import IoStream

from .response_body import RecvRingBody, _clamped_park_us


comptime BODY_PIECES_NO_TOTAL_CAP: Int = 1 << 62
"""The cap a `BodyPieceReader` sets on the body it reads: a total no body
reaches, kept far below `Int`'s top so a decoder's running sum of bytes
cannot wrap."""

comptime _SPIN_BUDGET: Int = 4
"""Consecutive Pending answers before the reader parks on the body's
descriptor, as `collect_body` does."""

comptime _PARK_US: Int32 = 50_000
"""One park's slice, clamped to what is left of the body's deadline."""


struct BodyPiece(Deinitable, Movable, Sized):
    """One piece of a body: a buffer lent by a `BodyPieceWindow` and the
    number of body bytes in it. Give it back with `BodyPieceWindow.give_back`
    when its bytes are used."""

    var _buf: List[UInt8]
    var _len: Int

    def __init__(out self, var buf: List[UInt8], length: Int):
        self._buf = buf^
        self._len = length

    def __len__(self) -> Int:
        """The number of body bytes in this piece."""
        return self._len

    def bytes(ref self) -> Span[UInt8, type_of(Span(self._buf)).origin]:
        """This piece's body bytes."""
        return Span(self._buf)[0 : self._len]

    def _into_buf(deinit self) -> List[UInt8]:
        return self._buf^


struct BodyPieceWindow(Movable, Deinitable):
    """A fixed number of fixed-size piece buffers, all made when the window
    is made (module header)."""

    var _free: List[List[UInt8]]
    var _pieces: Int
    var _piece_bytes: Int

    def __init__(out self, pieces: Int, piece_bytes: Int) raises:
        """`pieces` buffers of `piece_bytes` bytes each. Refuses a count or
        a size below one."""
        if pieces < 1:
            raise Error("a body window holds at least one piece")
        if piece_bytes < 1:
            raise Error("a body window's pieces hold at least one byte")
        self._pieces = pieces
        self._piece_bytes = piece_bytes
        self._free = List[List[UInt8]](capacity=pieces)
        for _ in range(pieces):
            self._free.append(List[UInt8](length=piece_bytes, fill=UInt8(0)))

    def pieces(self) -> Int:
        """How many pieces the window holds in all."""
        return self._pieces

    def piece_bytes(self) -> Int:
        """The size of each piece."""
        return self._piece_bytes

    def held(self) -> Int:
        """How many pieces are lent out now."""
        return self._pieces - len(self._free)

    def give_back(mut self, var piece: BodyPiece) raises:
        """Take `piece` back. Refuses a piece when none of this window's is
        lent out, and one whose size is not this window's, so the window
        never holds more than it was made with."""
        if len(self._free) == self._pieces:
            raise Error("no piece of this body window is held")
        if len(piece._buf) != self._piece_bytes:
            raise Error(
                String("a piece of ")
                + String(len(piece._buf))
                + " bytes is not one of this window's "
                + String(self._piece_bytes)
                + "-byte pieces"
            )
        self._free.append(piece^._into_buf())

    def _lend(mut self) raises -> List[UInt8]:
        if len(self._free) == 0:
            raise Error(
                String("all ")
                + String(self._pieces)
                + " pieces of the body window are held: give one back"
                " before reading the next"
            )
        return self._free.pop()

    def _return(mut self, var buf: List[UInt8]):
        self._free.append(buf^)


struct BodyPieceReader[S: IoStream](Movable, Deinitable):
    """Reads a `RecvRingBody` into the pieces of a `BodyPieceWindow`
    (module header)."""

    var _body: RecvRingBody[Self.S]
    var _frame: List[UInt8]
    var _frame_at: Int
    var _ended: Bool
    var _failed: String
    var _delivered: Int

    def __init__(out self, var body: RecvRingBody[Self.S]) raises:
        """A reader of `body`, whose cap it lifts. Refuses a body that
        carries no deadline."""
        if body.deadline_us() <= 0:
            raise Error(
                "a response body with no deadline is not read in pieces:"
                " the driver stamps every body it builds"
            )
        body.set_max_body_bytes(BODY_PIECES_NO_TOTAL_CAP)
        self._body = body^
        self._frame = List[UInt8]()
        self._frame_at = 0
        self._ended = False
        self._failed = String("")
        self._delivered = 0

    def delivered_bytes(self) -> Int:
        """The body bytes handed out in pieces so far."""
        return self._delivered

    def next_piece[RT: Runtime](
        mut self,
        mut window: BodyPieceWindow,
        mut reactor: Reactor[RT.Sink],
        ref token: CancellationToken,
    ) raises -> Optional[BodyPiece]:
        """The next piece of the body, filled to the window's piece size
        (the last piece with what is left), or None at the end of the body.
        Raises, reading nothing, when every piece of `window` is lent out;
        raises the body's error when a read fails (module header)."""
        if self._failed.byte_length() > 0:
            raise Error(self._failed)
        if self._ended and self._frame_at == len(self._frame):
            return None
        var buf = window._lend()
        var filled: Int
        try:
            filled = self._fill[RT](buf, reactor, token)
        except e:
            # Every failure, an error frame, a deadline or a park that
            # raises, gives the piece back and stays the reader's answer.
            self._failed = String(e)
            window._return(buf^)
            raise Error(self._failed)
        if filled == 0:
            window._return(buf^)
            return None
        self._delivered += filled
        return BodyPiece(buf^, filled)

    def _fill[RT: Runtime](
        mut self,
        mut buf: List[UInt8],
        mut reactor: Reactor[RT.Sink],
        ref token: CancellationToken,
    ) raises -> Int:
        """Fill `buf` from the body: to its size, or with what is left at
        the end. Returns the bytes filled; raises the body's error."""
        var want = len(buf)
        var filled = 0
        var pending_run = 0
        while filled < want:
            var left = len(self._frame) - self._frame_at
            if left > 0:
                var n = min(left, want - filled)
                for i in range(n):
                    buf[filled + i] = self._frame[self._frame_at + i]
                filled += n
                self._frame_at += n
                continue
            if self._ended:
                break
            var frame = self._body.poll_frame[RT](reactor, token)
            if frame.is_end():
                self._ended = True
                continue
            if frame.is_error():
                raise Error(
                    "HttpError["
                    + frame.error_detail()
                    + "]: the response body failed after "
                    + String(self._delivered + filled)
                    + " bytes"
                )
            if frame.is_data():
                pending_run = 0
                self._frame = frame.take_data_chunk()
                self._frame_at = 0
                continue
            if frame.is_pending():
                pending_run += 1
                if pending_run >= _SPIN_BUDGET:
                    pending_run = 0
                    # A TLS stream can hold decrypted bytes the descriptor
                    # does not show as readable; parking then would wait
                    # out the whole slice for bytes already here.
                    if not self._body.stream_has_buffered_readable():
                        var fds = List[Int32]()
                        fds.append(self._body.stream_fd())
                        _ = reactor.park_on_fds(
                            fds,
                            _clamped_park_us(
                                _PARK_US, self._body.remaining_deadline_us()
                            ),
                        )
            # A trailers frame carries no body bytes: read on.
        return filled
