# =============================================================================
# src/http_server/src/http_server/request_body.mojo — a request body the handler pulls
# =============================================================================
#
# `RequestBodyReader` hands a request's body to a streamed handler
# (`StreamedRequestDispatcher`, dispatch_streamed.mojo) one buffer at a time.
# The handler owns the buffer and calls `read` for the next piece; the reader
# reads the client's socket only inside `read`, and never more than the
# handler's buffer holds (a Content-Length body) or one receive buffer
# (`REQ_BUF_BYTES`, a chunked body). A handler that stops pulling stops the
# reads, and the client's sends wait on the full socket: that is the
# back-pressure. The body is never held whole, so no body cap applies.
#
# The bytes the server read with the request head (the `seed`) are handed
# out first. Bytes read past the body's end, the start of a pipelined
# request, stay with the reader for the serving round (`_take_leftover`).
#
# A read that finds nothing waits for the socket with `wait_readable`, for at
# most the idle wait the server was given; a body that stalls longer, one the
# client ends early, and chunk framing that does not parse each fail the read
# with a named error. That failure stays: every later read raises it again,
# and the serving round reads it (`_failure`) to drop the connection or
# answer 400 whatever the handler answered. The wait blocks the serving
# thread, as the buffered rounds' body reads do (dispatch.mojo).
#
# pointer-free: the reader holds a borrowed descriptor number (the
# connection owns and closes it) and plain lists; the handler's buffer is a
# `Span` borrowed for one call.
# =============================================================================

from std.builtin.swap import swap

from async_rt.reactor.socket_io import try_io_read
from async_rt.reactor.socket_setup import wait_readable
from http_core.codec.h1.chunked import (
    CHUNKED_RES_DONE,
    CHUNKED_RES_ERROR,
    ChunkedDecoder,
    decode_block,
)
from http_core.codec.h1.limits import ParseLimits
from http_server.connection import REQ_BUF_BYTES


comptime _FRAMING_LENGTH: UInt8 = 1
comptime _FRAMING_CHUNKED: UInt8 = 2

comptime _BODY_OPEN: UInt8 = 0
"""`_failure`: the body has not failed (it may still be unread)."""
comptime _BODY_ENDED: UInt8 = 1
"""`_failure`: the body's last byte was read off the connection."""
comptime _BODY_CUT_SHORT: UInt8 = 2
"""`_failure`: the client ended the connection, or the socket failed,
before the body ended."""
comptime _BODY_STALLED: UInt8 = 3
"""`_failure`: no byte arrived within the idle wait."""
comptime _BODY_MALFORMED: UInt8 = 4
"""`_failure`: the chunk framing does not parse."""

comptime _EMPTY_BUFFER = "RequestBodyReader.read: the buffer is empty"
comptime _CUT_SHORT = (
    "RequestBodyReader.read: the client ended the connection before the body"
    " ended"
)
comptime _MALFORMED = (
    "RequestBodyReader.read: the body's chunked framing is malformed"
)


struct RequestBodyReader(Movable):
    """A request body, pulled by the handler a buffer at a time with `read`.

    A serving round makes the reader (`_with_length`, `_chunked`) from the
    request head's framing: no body, a Content-Length, or
    `Transfer-Encoding: chunked`. `read` fills the
    caller's buffer with the next bytes of the body (chunk framing removed)
    and returns how many; 0 is the end of the body. It raises when the body
    cannot be read to its end: the client ended the connection, no byte
    arrived within the idle wait, or the chunk framing is malformed.
    """

    var _fd: Int32
    var _framing: UInt8
    var _state: UInt8
    var _remaining: Int
    var _idle_ms: Int
    var _seed: List[UInt8]
    var _seed_off: Int
    var _leftover: List[UInt8]
    var _decoder: ChunkedDecoder
    var _limits: ParseLimits
    var _pending: List[UInt8]
    var _decoded: List[UInt8]
    var _decoded_off: Int

    def __init__(
        out self,
        fd: Int32,
        framing: UInt8,
        var seed: List[UInt8],
        length: Int,
        limits: ParseLimits,
        idle_ms: Int,
    ):
        self._fd = fd
        self._framing = framing
        self._state = _BODY_OPEN
        self._remaining = length
        self._idle_ms = idle_ms
        self._seed = List[UInt8]()
        self._seed_off = 0
        self._leftover = List[UInt8]()
        self._decoder = ChunkedDecoder.init()
        self._limits = limits
        self._pending = List[UInt8]()
        self._decoded = List[UInt8]()
        self._decoded_off = 0
        if framing == _FRAMING_CHUNKED:
            self._pending = seed^
            return
        # No body, or a Content-Length one: the seed's first `length` bytes
        # are body, and the rest is what the client sent after it.
        var body_end = min(max(length, 0), len(seed))
        for i in range(body_end, len(seed)):
            self._leftover.append(seed[i])
        seed.resize(body_end, UInt8(0))
        self._seed = seed^
        if length <= 0:
            self._state = _BODY_ENDED

    @staticmethod
    def _with_length(
        fd: Int32, var seed: List[UInt8], length: Int, idle_ms: Int
    ) -> RequestBodyReader:
        """A Content-Length body of `length` bytes on socket `fd` (borrowed),
        whose first bytes, and maybe what follows the body, are `seed`; a
        `length` of 0 or less is no body. A read waits at most `idle_ms` for
        the socket."""
        return RequestBodyReader(
            fd, _FRAMING_LENGTH, seed^, length, ParseLimits.defaults(), idle_ms
        )

    @staticmethod
    def _chunked(
        fd: Int32, var seed: List[UInt8], limits: ParseLimits, idle_ms: Int
    ) -> RequestBodyReader:
        """A chunked body on socket `fd` (borrowed), whose first bytes are
        `seed`. `limits` bound the chunk-size and trailer lines; its
        `max_body_bytes` bounds the body. A read waits at most `idle_ms` for
        the socket."""
        return RequestBodyReader(
            fd, _FRAMING_CHUNKED, seed^, -1, limits, idle_ms
        )

    def read[
        o: Origin[mut=True]
    ](mut self, dst: Span[UInt8, o]) raises -> Int:
        """Fill `dst` with the body's next bytes, at most `len(dst)`, and
        return how many; 0 once the body has ended. Raises for an empty
        `dst` (nothing is read), and when the body cannot be read to its end;
        after such a failure every read raises it again."""
        if len(dst) == 0:
            raise Error(_EMPTY_BUFFER)
        if self._state > _BODY_ENDED:
            raise Error(self._failure_text())
        if self._framing == _FRAMING_CHUNKED:
            return self._read_chunked(dst)
        if self._state == _BODY_ENDED:
            return 0
        var want = min(len(dst), self._remaining)
        var n: Int
        if self._seed_off < len(self._seed):
            n = min(want, len(self._seed) - self._seed_off)
            for i in range(n):
                dst[i] = self._seed[self._seed_off + i]
            self._seed_off += n
        else:
            n = self._recv(dst[0:want])
        self._remaining -= n
        if self._remaining == 0:
            self._state = _BODY_ENDED
        return n

    def _read_chunked[
        o: Origin[mut=True]
    ](mut self, dst: Span[UInt8, o]) raises -> Int:
        """`read` for a chunked body: hand out what is decoded, decode what
        is pending, and read the socket only when the decoder needs more."""
        while True:
            if self._decoded_off < len(self._decoded):
                var n = min(len(dst), len(self._decoded) - self._decoded_off)
                for i in range(n):
                    dst[i] = self._decoded[self._decoded_off + i]
                self._decoded_off += n
                return n
            if self._state == _BODY_ENDED:
                return 0
            self._decoded.clear()
            self._decoded_off = 0
            if len(self._pending) > 0:
                var res = decode_block(
                    self._decoder,
                    Span[UInt8](self._pending),
                    self._limits,
                    self._decoded,
                )
                if res.outcome == CHUNKED_RES_ERROR:
                    self._state = _BODY_MALFORMED
                    raise Error(_MALFORMED)
                # Keep the tail the decoder did not take: a line it needs
                # whole, or (at the end) the bytes after the body.
                var tail = List[UInt8]()
                for i in range(res.consumed, len(self._pending)):
                    tail.append(self._pending[i])
                self._pending = tail^
                if res.outcome == CHUNKED_RES_DONE:
                    self._state = _BODY_ENDED
                    swap(self._leftover, self._pending)
                    continue
                if len(self._decoded) > 0:
                    continue
            # The decoder needs bytes that have not been read. A tail it
            # keeps is at most one line (the decoder bounds those), and the
            # bytes after the body come from this one read, so they never
            # exceed a receive buffer (`_take_leftover`).
            var scratch = List[UInt8](length=REQ_BUF_BYTES, fill=UInt8(0))
            var got = self._recv(Span[UInt8](scratch))
            for i in range(got):
                self._pending.append(scratch[i])

    def _recv[
        o: Origin[mut=True]
    ](mut self, dst: Span[UInt8, o]) raises -> Int:
        """Read at least one byte from the socket into `dst`, waiting at most
        the idle wait for each; the count read."""
        while True:
            var rr = try_io_read(self._fd, dst)
            if rr.is_would_block():
                if not wait_readable(self._fd, Int32(-1), self._idle_ms):
                    self._state = _BODY_STALLED
                    raise Error(self._failure_text())
                continue
            if rr.is_error() or Int(rr.value()) <= 0:
                self._state = _BODY_CUT_SHORT
                raise Error(_CUT_SHORT)
            return Int(rr.value())

    def _failure_text(self) -> String:
        if self._state == _BODY_STALLED:
            return (
                "RequestBodyReader.read: no body bytes arrived within "
                + String(self._idle_ms)
                + " ms"
            )
        if self._state == _BODY_MALFORMED:
            return _MALFORMED
        return _CUT_SHORT

    def _failure(self) -> UInt8:
        """The serving round's view: `_BODY_OPEN` (bytes may be left
        unread), `_BODY_ENDED` (the connection is past the body), or why the
        body failed."""
        return self._state

    def _take_leftover(mut self) -> List[UInt8]:
        """The bytes read after the body's end: the next request's start.
        Fewer than `REQ_BUF_BYTES`, as they come from one receive (the seed,
        or the read that found a chunked body's end). The round takes them
        only once the body has ended."""
        var out = List[UInt8]()
        swap(out, self._leftover)
        return out^
