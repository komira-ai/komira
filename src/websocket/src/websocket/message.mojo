# =============================================================================
# src/websocket/src/websocket/message.mojo
#   `decode_message`: a browser's messages, one whole message per frame, with
#   every break of the protocol refused by name.
# =============================================================================
#
# What is taken: masked, final text and binary messages of at most the limit
# the caller gives; ping (the caller answers with a pong of the same payload),
# pong (the caller drops it) and close. What is refused, as a `WsRefusal`, in
# this order: a reserved bit (RESERVED_BIT), an unmasked frame (UNMASKED), a
# frame that is not final (FRAGMENTED), a control frame over 125 bytes
# (CONTROL_TOO_LONG), a data frame over the limit (TOO_BIG); then, once the
# whole frame is in, an opcode that is not taken (OPCODE_NOT_TAKEN: a bare
# continuation or a reserved opcode) and a text message that is not UTF-8
# (NOT_UTF8). No extension is negotiated, so a browser sends no compressed
# frame. A message over the limit is refused from its header: nothing of its
# payload is needed, and nothing is allocated for it.
#
# Payloads cross the public surface as `List[UInt8]`, `String` and
# `Span[UInt8, _]`; no pointer type appears in it.
# =============================================================================

from .frame import (
    WS_DECODE_ERROR,
    WS_DECODE_FRAME,
    WS_DECODE_NEED_MORE,
    WS_MAX_CONTROL_BYTES,
    WS_OP_BINARY,
    WS_OP_CLOSE,
    WS_OP_PING,
    WS_OP_PONG,
    WS_OP_TEXT,
    WsRefusal,
    _read_length,
    _unmask,
)


struct WsMessage(Movable, Deinitable):
    """A message a browser sent. `kind` is its opcode: `WS_OP_TEXT`,
    `WS_OP_BINARY`, `WS_OP_PING`, `WS_OP_PONG` or `WS_OP_CLOSE`. A text
    message's body is `text`, checked UTF-8, and its `payload` is empty; every
    other kind's body is `payload` (a close's is its status and reason), and
    its `text` is empty."""

    var kind: UInt8
    var text: String
    var payload: List[UInt8]

    def __init__(out self, kind: UInt8, var text: String, var payload: List[UInt8]):
        self.kind = kind
        self.text = text^
        self.payload = payload^


@fieldwise_init
struct WsMessageResult(Movable, Deinitable):
    """The three-state result of `decode_message`, as `WsDecodeResult` is
    `decode_frame`'s: `state` is `WS_DECODE_FRAME` with `message` and the
    `consumed` bytes it occupied; `WS_DECODE_NEED_MORE`; or `WS_DECODE_ERROR`
    with `refusal` naming why. `consumed` is 0 and `message` an empty TEXT
    unless a message was read; `refusal` is empty unless one was refused."""

    var state: UInt8
    var consumed: Int
    var message: WsMessage
    var refusal: Optional[WsRefusal]


def _empty() -> WsMessage:
    return WsMessage(WS_OP_TEXT, String(""), List[UInt8]())


def _need_more() -> WsMessageResult:
    return WsMessageResult(
        WS_DECODE_NEED_MORE, 0, _empty(), Optional[WsRefusal]()
    )


def _refused(refusal: WsRefusal) -> WsMessageResult:
    return WsMessageResult(WS_DECODE_ERROR, 0, _empty(), Optional(refusal))


def _read(consumed: Int, var message: WsMessage) -> WsMessageResult:
    return WsMessageResult(
        WS_DECODE_FRAME, consumed, message^, Optional[WsRefusal]()
    )


@no_inline
def _decode_utf8(payload: List[UInt8]) raises -> String:
    """`payload` as text; raises when it is not UTF-8. Kept out of line so the
    `try:` body of `decode_message` holds one call, whose error flag is the
    branch the branch-coverage classifier reads there."""
    return String(StringSlice(from_utf8=Span(payload)))


def decode_message(buf: Span[UInt8, _], limit: Int) -> WsMessageResult:
    """Read the message at the front of `buf`, a connection's accumulated
    receive buffer: a text or binary message of at most `limit` payload bytes
    (a negative limit is 0), or a control frame of at most 125. The result
    says how many bytes it consumed so the caller can drop them."""
    if len(buf) < 2:
        return _need_more()
    var b0 = buf[0]
    if (b0 & 0x70) != 0:
        return _refused(WsRefusal.RESERVED_BIT)
    if (buf[1] & 0x80) == 0:
        return _refused(WsRefusal.UNMASKED)
    if (b0 & 0x80) == 0:
        return _refused(WsRefusal.FRAGMENTED)
    var opcode = b0 & 0x0F
    var control = (opcode & 0x08) != 0

    var head = _read_length(buf)
    if not head.complete:
        return _need_more()
    if control and head.length > UInt64(WS_MAX_CONTROL_BYTES):
        return _refused(WsRefusal.CONTROL_TOO_LONG)
    var cap = limit if limit > 0 else 0
    if not control and head.length > UInt64(cap):
        return _refused(WsRefusal.TOO_BIG)
    var length = Int(head.length)
    var consumed = head.mask_at + 4 + length
    if len(buf) < consumed:
        return _need_more()
    var payload = _unmask(buf, head.mask_at, length)

    if opcode == WS_OP_TEXT:
        try:
            var text = _decode_utf8(payload)
            return _read(consumed, WsMessage(WS_OP_TEXT, text^, List[UInt8]()))
        except:
            return _refused(WsRefusal.NOT_UTF8)
    if (
        opcode == WS_OP_BINARY
        or opcode == WS_OP_CLOSE
        or opcode == WS_OP_PING
        or opcode == WS_OP_PONG
    ):
        return _read(consumed, WsMessage(opcode, String(""), payload^))
    return _refused(WsRefusal.OPCODE_NOT_TAKEN)
