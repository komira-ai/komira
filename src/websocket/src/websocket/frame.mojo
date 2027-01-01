# =============================================================================
# src/websocket/src/websocket/frame.mojo
#   The RFC 6455 frame codec, server side: client frames decoded and unmasked
#   one at a time, server frames encoded unmasked.
# =============================================================================
#
# What it does:
#   * Decodes client-to-server frames (RFC 6455 section 5.2): FIN, opcode, MASK,
#     the payload length (7, 16 or 64 bit), the 4-byte masking key and the
#     masked payload. A client must mask, so an unmasked frame is refused; the
#     codec unmasks to recover the payload.
#   * Encodes server-to-client frames: FIN, opcode, length and the unmasked
#     payload (a server must not mask, section 5.1). FIN is always set.
#   * Opcodes: CONTINUATION (0x0), TEXT (0x1), BINARY (0x2), CLOSE (0x8),
#     PING (0x9) and PONG (0xA).
#   * Every refusal is a `WsRefusal`, named.
#
# What `decode_frame` does not do (`decode_message` does, in message.mojo):
#   * Reassemble or refuse fragments: each frame is returned as it arrived.
#   * Check a control frame's size, refuse a reserved opcode, or read text as
#     UTF-8. A data frame's payload is opaque bytes.
#   * Extensions or subprotocols: a frame with an RSV bit set is refused.
#
# Payloads cross the public surface as `List[UInt8]` and `Span[UInt8, _]`; no
# pointer type appears in it.
# =============================================================================


# -----------------------------------------------------------------------------
# Opcodes (RFC 6455 section 5.2, the 4-bit opcode field).
# -----------------------------------------------------------------------------
comptime WS_OP_CONTINUATION: UInt8 = 0x0
comptime WS_OP_TEXT: UInt8 = 0x1
comptime WS_OP_BINARY: UInt8 = 0x2
comptime WS_OP_CLOSE: UInt8 = 0x8
comptime WS_OP_PING: UInt8 = 0x9
comptime WS_OP_PONG: UInt8 = 0xA


# -----------------------------------------------------------------------------
# Close statuses (RFC 6455 section 7.4.1).
# -----------------------------------------------------------------------------
comptime WS_CLOSE_NORMAL: UInt16 = 1000
"""A normal closure."""
comptime WS_CLOSE_PROTOCOL_ERROR: UInt16 = 1002
"""The peer broke the protocol."""
comptime WS_CLOSE_TOO_BIG: UInt16 = 1009
"""A message longer than the endpoint takes."""


# -----------------------------------------------------------------------------
# Decode outcome.
# -----------------------------------------------------------------------------
# A decode attempt against a (possibly partial) receive buffer is one of:
#   FRAME      a complete frame was decoded (opcode, payload, bytes consumed).
#   NEED_MORE  the buffer does not yet hold a complete frame.
#   ERROR      a protocol violation, named by the result's `refusal`.
comptime WS_DECODE_FRAME: UInt8 = 0
comptime WS_DECODE_NEED_MORE: UInt8 = 1
comptime WS_DECODE_ERROR: UInt8 = 2

# The largest payload one frame may carry through `decode_frame`; a longer one
# is refused as `TOO_BIG`, which bounds the memory one frame can take.
comptime WS_MAX_PAYLOAD_BYTES: Int = 16 * 1024 * 1024

# The most payload bytes a control frame has (RFC 6455 section 5.5).
comptime WS_MAX_CONTROL_BYTES: Int = 125

# The most bytes of a close frame's reason: a control frame's payload less the
# 2-byte status.
comptime _MAX_CLOSE_REASON_BYTES: Int = WS_MAX_CONTROL_BYTES - 2


@fieldwise_init
struct WsRefusal(Equatable, ImplicitlyCopyable, Writable):
    """Why a frame or a message was refused: one of the values below. It
    writes its name (`TOO_BIG`, `UNMASKED`, ...)."""

    var _value: Int

    comptime RESERVED_BIT = WsRefusal(0)
    """An RSV bit is set: no extension is negotiated, so none may be."""
    comptime UNMASKED = WsRefusal(1)
    """A client frame without the MASK bit (RFC 6455 section 5.1)."""
    comptime FRAGMENTED = WsRefusal(2)
    """A frame that is not final, or a continuation: `decode_message` takes
    whole messages of one frame only."""
    comptime CONTROL_TOO_LONG = WsRefusal(3)
    """A control frame with more than 125 payload bytes (section 5.5)."""
    comptime TOO_BIG = WsRefusal(4)
    """A payload longer than the limit, refused from the header alone."""
    comptime OPCODE_NOT_TAKEN = WsRefusal(5)
    """An opcode `decode_message` does not take: a reserved one, or a bare
    continuation."""
    comptime NOT_UTF8 = WsRefusal(6)
    """A text message whose payload is not UTF-8 (section 8.1)."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def __ne__(self, other: Self) -> Bool:
        return self._value != other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("RESERVED_BIT")
        elif self._value == 1:
            writer.write("UNMASKED")
        elif self._value == 2:
            writer.write("FRAGMENTED")
        elif self._value == 3:
            writer.write("CONTROL_TOO_LONG")
        elif self._value == 4:
            writer.write("TOO_BIG")
        elif self._value == 5:
            writer.write("OPCODE_NOT_TAKEN")
        else:
            writer.write("NOT_UTF8")


struct WsFrame(Movable, Deinitable):
    """A decoded WebSocket frame. `payload` is the unmasked, opaque body.
    `opcode` selects the caller's handling: a data opcode carries a payload;
    CLOSE, PING and PONG are control frames."""

    var opcode: UInt8
    var fin: Bool
    var payload: List[UInt8]

    def __init__(out self, opcode: UInt8, fin: Bool, var payload: List[UInt8]):
        self.opcode = opcode
        self.fin = fin
        self.payload = payload^

    def is_data(self) -> Bool:
        """True for TEXT, BINARY and CONTINUATION (a payload to route)."""
        return (
            self.opcode == WS_OP_TEXT
            or self.opcode == WS_OP_BINARY
            or self.opcode == WS_OP_CONTINUATION
        )

    def is_close(self) -> Bool:
        return self.opcode == WS_OP_CLOSE

    def is_ping(self) -> Bool:
        return self.opcode == WS_OP_PING

    def is_pong(self) -> Bool:
        return self.opcode == WS_OP_PONG


@fieldwise_init
struct WsDecodeResult(Movable, Deinitable):
    """The three-state decode result. When `state == WS_DECODE_FRAME`, `frame`
    holds the decoded frame and `consumed` is the number of leading buffer bytes
    it occupied (the caller drops them and keeps the tail). Otherwise `frame` is
    an empty placeholder and `consumed` is 0. `refusal` names the violation
    when `state == WS_DECODE_ERROR`, and is empty otherwise."""

    var state: UInt8
    var consumed: Int
    var frame: WsFrame
    var refusal: Optional[WsRefusal]

    @staticmethod
    def need_more() -> WsDecodeResult:
        return WsDecodeResult(
            WS_DECODE_NEED_MORE,
            0,
            WsFrame(WS_OP_CONTINUATION, False, List[UInt8]()),
            Optional[WsRefusal](),
        )

    @staticmethod
    def error(refusal: WsRefusal) -> WsDecodeResult:
        return WsDecodeResult(
            WS_DECODE_ERROR,
            0,
            WsFrame(WS_OP_CONTINUATION, False, List[UInt8]()),
            Optional(refusal),
        )

    @staticmethod
    def ok(consumed: Int, var frame: WsFrame) -> WsDecodeResult:
        return WsDecodeResult(
            WS_DECODE_FRAME, consumed, frame^, Optional[WsRefusal]()
        )


# -----------------------------------------------------------------------------
# The parts of a frame header both decoders read.
# -----------------------------------------------------------------------------
@fieldwise_init
struct _Length(ImplicitlyCopyable):
    """A frame's payload length read off `buf`: `complete` is False when the
    extended length is cut off. `length` is the length as sent, unsigned, and
    `mask_at` the offset of the masking key after it."""

    var complete: Bool
    var length: UInt64
    var mask_at: Int


def _read_length(buf: Span[UInt8, _]) -> _Length:
    """The payload length of the frame at the front of `buf`, which holds at
    least the two header bytes."""
    var len7 = buf[1] & 0x7F
    if len7 < 126:
        return _Length(True, UInt64(len7), 2)
    # 16-bit (2 bytes) or 64-bit (8 bytes) extended length, network order.
    var width = 2 if len7 == 126 else 8
    if len(buf) < 2 + width:
        return _Length(False, UInt64(0), 0)
    var length: UInt64 = 0
    for k in range(width):
        length = (length << 8) | UInt64(buf[2 + k])
    return _Length(True, length, 2 + width)


def _unmask(buf: Span[UInt8, _], mask_at: Int, length: Int) -> List[UInt8]:
    """The `length` payload bytes after the masking key at `mask_at`, unmasked
    (RFC 6455 section 5.3: unmasked[i] = masked[i] XOR key[i % 4])."""
    var start = mask_at + 4
    var payload = List[UInt8]()
    payload.reserve(length)
    for i in range(length):
        payload.append(buf[start + i] ^ buf[mask_at + (i & 3)])
    return payload^


# -----------------------------------------------------------------------------
# decode_frame: decode one frame off the front of `buf`.
#
# `buf` is a connection's accumulated receive buffer (0 or more complete frames
# and a partial tail). The first frame is decoded if it is complete, and the
# result says how many bytes it consumed so the caller can slide the tail down.
# A client frame must be masked (RFC 6455 section 5.1). Refused, in this
# order: an RSV bit, no MASK bit (both from the first two bytes), a length
# over `WS_MAX_PAYLOAD_BYTES` (from the length, before the masking key).
# -----------------------------------------------------------------------------
def decode_frame(buf: Span[UInt8, _]) -> WsDecodeResult:
    if len(buf) < 2:
        return WsDecodeResult.need_more()
    var b0 = buf[0]
    if (b0 & 0x70) != 0:  # RSV1/2/3: 0, since no extension is negotiated.
        return WsDecodeResult.error(WsRefusal.RESERVED_BIT)
    if (buf[1] & 0x80) == 0:
        return WsDecodeResult.error(WsRefusal.UNMASKED)

    var head = _read_length(buf)
    if not head.complete:
        return WsDecodeResult.need_more()
    if head.length > UInt64(WS_MAX_PAYLOAD_BYTES):
        return WsDecodeResult.error(WsRefusal.TOO_BIG)
    var payload_len = Int(head.length)
    var consumed = head.mask_at + 4 + payload_len
    if len(buf) < consumed:
        return WsDecodeResult.need_more()
    var payload = _unmask(buf, head.mask_at, payload_len)
    var fin = (b0 & 0x80) != 0
    return WsDecodeResult.ok(consumed, WsFrame(b0 & 0x0F, fin, payload^))


# -----------------------------------------------------------------------------
# encode_frame: serialize a server-to-client frame (unmasked, RFC 6455 section
# 5.1).
#
# `payload` is the body to send, with the length in its shortest form. FIN is
# always set: whole frames, never fragments.
# -----------------------------------------------------------------------------
def encode_frame(opcode: UInt8, payload: Span[UInt8, _]) -> List[UInt8]:
    var out = List[UInt8]()
    var plen = len(payload)
    out.reserve(plen + 10)
    # Byte 0: FIN=1, RSV=0, opcode.
    out.append(UInt8(0x80) | (opcode & 0x0F))
    # Byte 1 on: MASK=0 (a server never masks) and the length encoding.
    if plen < 126:
        out.append(UInt8(plen))
    elif plen <= 0xFFFF:
        out.append(UInt8(126))
        out.append(UInt8((plen >> 8) & 0xFF))
        out.append(UInt8(plen & 0xFF))
    else:
        out.append(UInt8(127))
        var shift = 56
        while shift >= 0:
            out.append(UInt8((plen >> shift) & 0xFF))
            shift -= 8
    # The unmasked payload.
    for i in range(plen):
        out.append(payload[i])
    return out^


def encode_text(payload: Span[UInt8, _]) -> List[UInt8]:
    """Encode a body as a TEXT frame."""
    return encode_frame(WS_OP_TEXT, payload)


def encode_close() -> List[UInt8]:
    """A bare CLOSE frame (no status body): the server's close."""
    var empty = List[UInt8]()
    return encode_frame(WS_OP_CLOSE, Span[UInt8](empty))


def encode_close_code(code: UInt16, reason: String = "") -> List[UInt8]:
    """A CLOSE frame whose body is the 2-byte status `code`, network order,
    then `reason` (RFC 6455 section 5.5.1). A reason longer than the 123 bytes
    a close frame holds is cut at the last character's edge at or before
    them, so the body stays UTF-8 and the frame a control frame."""
    var text = reason.as_bytes()
    var cut = min(len(text), _MAX_CLOSE_REASON_BYTES)
    # A cut inside the text moves back off continuation bytes (10xxxxxx).
    while cut < len(text) and (text[cut] & 0xC0) == 0x80:
        cut -= 1
    var body = List[UInt8]()
    body.reserve(2 + cut)
    body.append(UInt8(code >> 8))
    body.append(UInt8(code & 0xFF))
    for i in range(cut):
        body.append(text[i])
    return encode_frame(WS_OP_CLOSE, Span[UInt8](body))


def encode_pong(payload: Span[UInt8, _]) -> List[UInt8]:
    """A PONG echoing the PING's application data (RFC 6455 section 5.5.3)."""
    return encode_frame(WS_OP_PONG, payload)
