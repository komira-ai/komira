# =============================================================================
# src/relay/ws_frame.mojo
#   A minimal RFC 6455 WebSocket frame codec: the framing the relay needs to
#   move opaque payloads between the connections of one share.
# =============================================================================
#
# What it does:
#   * Decodes client-to-server frames (RFC 6455 section 5.2): FIN, opcode, MASK,
#     the payload length (7, 16 or 64 bit), the 4-byte masking key and the
#     masked payload. A client must mask, so an unmasked frame is an error; the
#     codec unmasks to recover the payload.
#   * Encodes server-to-client frames: FIN, opcode, length and the unmasked
#     payload (a server must not mask, section 5.1). FIN is always set.
#   * Opcodes: CONTINUATION (0x0), TEXT (0x1), BINARY (0x2), CLOSE (0x8),
#     PING (0x9) and PONG (0xA).
#   * A data frame's payload is opaque bytes: the codec copies it and never
#     reads it.
#
# What it does not do:
#   * Reassemble fragmented messages: each frame is forwarded as it arrived.
#   * Check a control frame's size, or refuse a reserved opcode.
#   * Extensions or subprotocols. A frame with an RSV bit set is an error.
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
# Decode outcome.
# -----------------------------------------------------------------------------
# A decode attempt against a (possibly partial) receive buffer is one of:
#   FRAME      a complete frame was decoded (opcode, payload, bytes consumed).
#   NEED_MORE  the buffer does not yet hold a complete frame.
#   ERROR      a protocol violation (unmasked client frame, a length over the
#              cap or negative, an RSV bit set).
comptime WS_DECODE_FRAME: UInt8 = 0
comptime WS_DECODE_NEED_MORE: UInt8 = 1
comptime WS_DECODE_ERROR: UInt8 = 2

# The largest payload one frame may carry; a longer one is a decode error, which
# bounds the memory one frame can take.
comptime WS_MAX_PAYLOAD_BYTES: Int = 16 * 1024 * 1024


struct WsFrame(Movable, Deinitable):
    """A decoded WebSocket frame. `payload` is the unmasked, opaque body, which
    the relay never interprets. `opcode` selects the relay's handling: a data
    opcode is routed; CLOSE, PING and PONG are control frames."""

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
    an empty placeholder and `consumed` is 0."""

    var state: UInt8
    var consumed: Int
    var frame: WsFrame

    @staticmethod
    def need_more() -> WsDecodeResult:
        return WsDecodeResult(
            WS_DECODE_NEED_MORE,
            0,
            WsFrame(WS_OP_CONTINUATION, False, List[UInt8]()),
        )

    @staticmethod
    def error() -> WsDecodeResult:
        return WsDecodeResult(
            WS_DECODE_ERROR,
            0,
            WsFrame(WS_OP_CONTINUATION, False, List[UInt8]()),
        )

    @staticmethod
    def ok(consumed: Int, var frame: WsFrame) -> WsDecodeResult:
        return WsDecodeResult(WS_DECODE_FRAME, consumed, frame^)


# -----------------------------------------------------------------------------
# decode_frame: decode one frame off the front of `buf`.
#
# `buf` is a connection's accumulated receive buffer (0 or more complete frames
# and a partial tail). The first frame is decoded if it is complete, and the
# result says how many bytes it consumed so the caller can slide the tail down.
# A client frame must be masked (RFC 6455 section 5.1).
# -----------------------------------------------------------------------------
def decode_frame(buf: Span[UInt8, _]) -> WsDecodeResult:
    var n = len(buf)
    if n < 2:
        return WsDecodeResult.need_more()

    var b0 = buf[0]
    var b1 = buf[1]

    var fin = (b0 & 0x80) != 0
    var rsv = (b0 & 0x70)  # RSV1/2/3: 0, since no extension is negotiated.
    var opcode = b0 & 0x0F
    if rsv != 0:
        return WsDecodeResult.error()

    var masked = (b1 & 0x80) != 0
    if not masked:
        return WsDecodeResult.error()

    var len7 = Int(b1 & 0x7F)
    var offset = 2
    var payload_len: Int

    if len7 < 126:
        payload_len = len7
    elif len7 == 126:
        # 16-bit extended length (2 bytes, network byte order).
        if n < offset + 2:
            return WsDecodeResult.need_more()
        payload_len = (Int(buf[offset]) << 8) | Int(buf[offset + 1])
        offset += 2
    else:  # len7 == 127
        # 64-bit extended length (8 bytes, network byte order).
        if n < offset + 8:
            return WsDecodeResult.need_more()
        var plen: Int = 0
        var k = 0
        while k < 8:
            plen = (plen << 8) | Int(buf[offset + k])
            k += 1
        offset += 8
        payload_len = plen

    if payload_len < 0 or payload_len > WS_MAX_PAYLOAD_BYTES:
        return WsDecodeResult.error()

    # The 4-byte masking key follows the length.
    if n < offset + 4:
        return WsDecodeResult.need_more()
    var m0 = buf[offset]
    var m1 = buf[offset + 1]
    var m2 = buf[offset + 2]
    var m3 = buf[offset + 3]
    offset += 4

    # The masked payload.
    if n < offset + payload_len:
        return WsDecodeResult.need_more()

    var mask = Array[UInt8, 4](fill=UInt8(0))
    mask[0] = m0
    mask[1] = m1
    mask[2] = m2
    mask[3] = m3
    var payload = List[UInt8]()
    payload.reserve(payload_len)
    var i = 0
    while i < payload_len:
        # RFC 6455 section 5.3: unmasked[i] = masked[i] XOR key[i % 4].
        payload.append(buf[offset + i] ^ mask[i & 3])
        i += 1

    var consumed = offset + payload_len
    return WsDecodeResult.ok(consumed, WsFrame(opcode, fin, payload^))


# -----------------------------------------------------------------------------
# encode_frame: serialize a server-to-client frame (unmasked, RFC 6455 section
# 5.1).
#
# `payload` is the opaque body to send. FIN is always set: the relay forwards
# whole frames, never fragments.
# -----------------------------------------------------------------------------
def encode_frame(opcode: UInt8, payload: Span[UInt8, _]) -> List[UInt8]:
    var out = List[UInt8]()
    var plen = len(payload)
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
    var i = 0
    while i < plen:
        out.append(payload[i])
        i += 1
    return out^


def encode_text(payload: Span[UInt8, _]) -> List[UInt8]:
    """Encode an opaque body as a TEXT frame. The relay treats TEXT and BINARY
    alike: both are opaque."""
    return encode_frame(WS_OP_TEXT, payload)


def encode_close() -> List[UInt8]:
    """A bare CLOSE frame (no status body): the server's close."""
    var empty = List[UInt8]()
    return encode_frame(WS_OP_CLOSE, Span[UInt8](empty))


def encode_close_code(code: UInt16) -> List[UInt8]:
    """A CLOSE frame whose body is the 2-byte status `code`, network order,
    and no reason text (RFC 6455 section 5.5.1)."""
    var body = List[UInt8]()
    body.append(UInt8(code >> 8))
    body.append(UInt8(code & 0xFF))
    return encode_frame(WS_OP_CLOSE, Span[UInt8](body))


def encode_pong(payload: Span[UInt8, _]) -> List[UInt8]:
    """A PONG echoing the PING's application data (RFC 6455 section 5.5.3)."""
    return encode_frame(WS_OP_PONG, payload)
