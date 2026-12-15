# =============================================================================
# test_frame.mojo: the RFC 6455 frame codec, in memory.
#
# Decode: the RFC 6455 section 5.7 masked "Hello"; each way a buffer can be too
# short (no header, a 16-bit or 64-bit length cut off, no mask key, a payload
# cut off), each by one byte; an RSV bit, an unmasked frame, a length over the
# cap and a negative 64-bit length refused, each by its name; a length of
# exactly the cap not refused; FIN and the opcode kept as sent; two frames in
# one buffer.
# Encode: the section 5.7 unmasked "Hello"; the length forms at 0, 125, 126,
# 65535 and 65536 bytes, and the exact headers of 5, 300 and 70,000 bytes; the
# opcode held to four bits; the TEXT, CLOSE and PONG helpers; a CLOSE with its
# status, and its reason cut at a character's edge to the 123 bytes a close
# frame holds. The frame kinds: which opcodes are data and which control.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from websocket import (
    WS_CLOSE_NORMAL,
    WS_CLOSE_PROTOCOL_ERROR,
    WS_CLOSE_TOO_BIG,
    WS_DECODE_ERROR,
    WS_DECODE_FRAME,
    WS_DECODE_NEED_MORE,
    WS_MAX_PAYLOAD_BYTES,
    WS_OP_BINARY,
    WS_OP_CLOSE,
    WS_OP_CONTINUATION,
    WS_OP_PING,
    WS_OP_PONG,
    WS_OP_TEXT,
    WsDecodeResult,
    WsFrame,
    WsRefusal,
    decode_frame,
    encode_close,
    encode_close_code,
    encode_frame,
    encode_pong,
    encode_text,
)


def _bytes(s: String) -> List[UInt8]:
    var b = s.as_bytes()
    var out = List[UInt8]()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _assert_bytes(got: List[UInt8], want: List[UInt8], what: String) raises:
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        if got[i] != want[i]:
            raise Error(what + ": byte " + String(i) + " differs")


def _prefix(buf: List[UInt8], n: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(n):
        out.append(buf[i])
    return out^


def _state(buf: List[UInt8]) -> UInt8:
    return decode_frame(Span[UInt8](buf)).state


def _refusal(r: WsDecodeResult) -> String:
    """The refusal's name, or `none` when the decode refused nothing."""
    if r.refusal:
        return String(r.refusal.value())
    return String("none")


def _refusal_of(buf: List[UInt8]) -> String:
    return _refusal(decode_frame(Span[UInt8](buf)))


# RFC 6455 section 5.7: a single-frame masked text message "Hello".
def _rfc_masked_hello() -> List[UInt8]:
    return [
        UInt8(0x81), UInt8(0x85), UInt8(0x37), UInt8(0xFA), UInt8(0x21),
        UInt8(0x3D), UInt8(0x7F), UInt8(0x9F), UInt8(0x4D), UInt8(0x51),
        UInt8(0x58),
    ]


def _masked_header(b0: UInt8, length: Int) -> List[UInt8]:
    """A masked client header for `length`, in the shortest form, with a zero
    mask key; the payload is not appended."""
    var out: List[UInt8] = [b0]
    if length < 126:
        out.append(UInt8(0x80) | UInt8(length))
    elif length <= 0xFFFF:
        out.append(UInt8(0x80 | 126))
        out.append(UInt8((length >> 8) & 0xFF))
        out.append(UInt8(length & 0xFF))
    else:
        out.append(UInt8(0x80 | 127))
        var shift = 56
        while shift >= 0:
            out.append(UInt8((length >> shift) & 0xFF))
            shift -= 8
    for _ in range(4):
        out.append(UInt8(0))
    return out^


# =============================================================================
# Decode
# =============================================================================
def test_decode_rfc_masked_hello() raises:
    var buf = _rfc_masked_hello()
    var r = decode_frame(Span[UInt8](buf))
    assert_equal(r.state, WS_DECODE_FRAME)
    assert_equal(r.consumed, 11)
    assert_equal(r.frame.opcode, WS_OP_TEXT)
    assert_true(r.frame.fin)
    assert_equal(_refusal(r), "none")
    _assert_bytes(r.frame.payload, _bytes("Hello"), "the unmasked payload")


def test_decode_needs_more_at_every_cut() raises:
    # A cut anywhere in the header, length or mask key (the first 16 bytes),
    # and one byte short of the end, needs more bytes and is never an error: a
    # 7-bit frame, a 16-bit frame and a 64-bit frame.
    var frames = List[List[UInt8]]()
    frames.append(_rfc_masked_hello())
    var f16 = _masked_header(UInt8(0x82), 200)
    for _ in range(200):
        f16.append(UInt8(0x5A))
    frames.append(f16^)
    var f64 = _masked_header(UInt8(0x82), 70000)
    for _ in range(70000):
        f64.append(UInt8(0x5A))
    frames.append(f64^)
    for ref f in frames:
        var cuts = List[Int]()
        for n in range(min(16, len(f))):
            cuts.append(n)
        cuts.append(len(f) - 1)
        for n in cuts:
            var cut = decode_frame(Span[UInt8](_prefix(f, n)))
            if cut.state != WS_DECODE_NEED_MORE or cut.consumed != 0:
                raise Error(
                    "a prefix of " + String(n) + " of " + String(len(f))
                    + " bytes is not NEED_MORE"
                )
            assert_equal(_refusal(cut), "none")
        var whole = decode_frame(Span[UInt8](f))
        assert_equal(whole.state, WS_DECODE_FRAME)
        assert_equal(whole.consumed, len(f))


def test_decode_16_and_64_bit_lengths() raises:
    var f16 = _masked_header(UInt8(0x82), 126)
    for i in range(126):
        f16.append(UInt8(i))
    var r16 = decode_frame(Span[UInt8](f16))
    assert_equal(r16.state, WS_DECODE_FRAME)
    assert_equal(len(r16.frame.payload), 126)
    assert_equal(r16.consumed, 2 + 2 + 4 + 126)
    assert_equal(r16.frame.payload[125], UInt8(125))

    # A 64-bit length may carry a small value: it is read as written.
    var f64: List[UInt8] = [UInt8(0x81), UInt8(0x80 | 127)]
    for _ in range(7):
        f64.append(UInt8(0))
    f64.append(UInt8(3))
    for _ in range(4):
        f64.append(UInt8(0))
    for b in _bytes("abc"):
        f64.append(b)
    var r64 = decode_frame(Span[UInt8](f64))
    assert_equal(r64.state, WS_DECODE_FRAME)
    assert_equal(r64.consumed, 2 + 8 + 4 + 3)
    _assert_bytes(r64.frame.payload, _bytes("abc"), "the 64-bit-length payload")


def test_decode_refuses_each_rsv_bit() raises:
    for rsv in [UInt8(0x40), UInt8(0x20), UInt8(0x10)]:
        var buf = _rfc_masked_hello()
        buf[0] = buf[0] | rsv
        var r = decode_frame(Span[UInt8](buf))
        assert_equal(r.state, WS_DECODE_ERROR)
        assert_equal(r.consumed, 0)
        assert_equal(_refusal(r), "RESERVED_BIT")


def test_decode_refuses_an_unmasked_frame() raises:
    # RFC 6455 section 5.7's unmasked "Hello" is a server frame: a client may
    # not send it.
    var buf: List[UInt8] = [UInt8(0x81), UInt8(0x05)]
    for b in _bytes("Hello"):
        buf.append(b)
    assert_equal(_state(buf), WS_DECODE_ERROR)
    assert_equal(_refusal_of(buf), "UNMASKED")
    # Refused from the header alone.
    assert_equal(_state(_prefix(buf, 2)), WS_DECODE_ERROR)
    assert_equal(_refusal_of(_prefix(buf, 2)), "UNMASKED")
    # A reserved bit is named before a missing mask.
    var both: List[UInt8] = [UInt8(0xC1), UInt8(0x01), UInt8(0x78)]
    assert_equal(_refusal_of(both), "RESERVED_BIT")


def test_decode_length_cap() raises:
    # One byte over the cap is refused, and from the length alone (before the
    # mask key arrives).
    var over = _masked_header(UInt8(0x82), WS_MAX_PAYLOAD_BYTES + 1)
    assert_equal(_state(over), WS_DECODE_ERROR)
    assert_equal(_refusal_of(over), "TOO_BIG")
    assert_equal(_state(_prefix(over, len(over) - 4)), WS_DECODE_ERROR)
    assert_equal(_refusal_of(_prefix(over, len(over) - 4)), "TOO_BIG")
    # Exactly the cap is not refused: it waits for its payload.
    var at = _masked_header(UInt8(0x82), WS_MAX_PAYLOAD_BYTES)
    assert_equal(_state(at), WS_DECODE_NEED_MORE)
    assert_equal(_refusal_of(at), "none")
    # A 64-bit length with the top bit set reads as negative and is refused.
    var neg: List[UInt8] = [UInt8(0x82), UInt8(0x80 | 127), UInt8(0x80)]
    for _ in range(7):
        neg.append(UInt8(0))
    assert_equal(_state(neg), WS_DECODE_ERROR)
    assert_equal(_refusal_of(neg), "TOO_BIG")


def test_decode_keeps_fin_and_opcode_as_sent() raises:
    # A first fragment (FIN clear), a continuation, and a reserved opcode: the
    # codec neither reassembles nor refuses them.
    for b0 in [UInt8(0x01), UInt8(0x80), UInt8(0x83), UInt8(0x0B)]:
        var buf = _masked_header(b0, 1)
        buf.append(UInt8(0x7A))
        var r = decode_frame(Span[UInt8](buf))
        assert_equal(r.state, WS_DECODE_FRAME)
        assert_equal(r.frame.opcode, b0 & 0x0F)
        assert_equal(r.frame.fin, (b0 & 0x80) != 0)


def test_decode_takes_the_first_of_two_frames() raises:
    var buf = _rfc_masked_hello()
    for b in _rfc_masked_hello():
        buf.append(b)
    var r = decode_frame(Span[UInt8](buf))
    assert_equal(r.state, WS_DECODE_FRAME)
    assert_equal(r.consumed, 11)
    _assert_bytes(r.frame.payload, _bytes("Hello"), "the first frame")


# =============================================================================
# Encode
# =============================================================================
def test_encode_rfc_unmasked_hello() raises:
    var want: List[UInt8] = [UInt8(0x81), UInt8(0x05)]
    for b in _bytes("Hello"):
        want.append(b)
    var hello = _bytes("Hello")
    _assert_bytes(encode_frame(WS_OP_TEXT, Span[UInt8](hello)), want, "encode_frame")
    _assert_bytes(encode_text(Span[UInt8](hello)), want, "encode_text")


def test_encode_length_forms() raises:
    for n in [0, 125, 126, 65535, 65536]:
        var payload = List[UInt8]()
        for i in range(n):
            payload.append(UInt8(i & 0xFF))
        var out = encode_frame(WS_OP_BINARY, Span[UInt8](payload))
        assert_equal(out[0], UInt8(0x82), "FIN and BINARY")
        var header: Int
        if n < 126:
            header = 2
            assert_equal(Int(out[1]), n, "a 7-bit length, no mask bit")
        elif n <= 0xFFFF:
            header = 4
            assert_equal(out[1], UInt8(126))
            assert_equal((Int(out[2]) << 8) | Int(out[3]), n)
        else:
            header = 10
            assert_equal(out[1], UInt8(127))
            var length = 0
            for k in range(8):
                length = (length << 8) | Int(out[2 + k])
            assert_equal(length, n)
        assert_equal(len(out), header + n, "header and payload, nothing else")
        for i in range(n):
            if out[header + i] != payload[i]:
                raise Error("payload byte " + String(i) + " of " + String(n))


def test_encode_holds_the_opcode_to_four_bits() raises:
    var empty = List[UInt8]()
    var out = encode_frame(UInt8(0xF9), Span[UInt8](empty))
    _assert_bytes(out, [UInt8(0x89), UInt8(0x00)], "0xF9 encodes as PING")


def test_encode_close_and_pong() raises:
    _assert_bytes(encode_close(), [UInt8(0x88), UInt8(0x00)], "a bare CLOSE")
    var data = _bytes("ping-data")
    var want: List[UInt8] = [UInt8(0x8A), UInt8(9)]
    for b in data:
        want.append(b)
    _assert_bytes(encode_pong(Span[UInt8](data)), want, "the PONG")
    var p = _bytes("p")
    _assert_bytes(
        encode_pong(Span[UInt8](p)), [UInt8(0x8A), UInt8(1), UInt8(0x70)], "pong p"
    )


def test_encode_exact_headers_of_three_sizes() raises:
    # The shortest length form, unmasked: 5 bytes of text, 300 and 70,000
    # bytes of binary.
    var hello = _bytes("hello")
    var want: List[UInt8] = [UInt8(0x81), UInt8(5)]
    for b in hello:
        want.append(b)
    _assert_bytes(encode_text(Span[UInt8](hello)), want, "text hello")
    var medium = List[UInt8]()
    for _ in range(300):
        medium.append(UInt8(9))
    var m = encode_frame(WS_OP_BINARY, Span[UInt8](medium))
    _assert_bytes(
        _prefix(m, 4),
        [UInt8(0x82), UInt8(126), UInt8(1), UInt8(44)],
        "the 300-byte header",
    )
    assert_equal(len(m), 4 + 300)
    var long = List[UInt8]()
    for _ in range(70000):
        long.append(UInt8(9))
    var l = encode_frame(WS_OP_BINARY, Span[UInt8](long))
    _assert_bytes(
        _prefix(l, 10),
        [
            UInt8(0x82), UInt8(127), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
            UInt8(0), UInt8(1), UInt8(17), UInt8(112),
        ],
        "the 70,000-byte header",
    )
    assert_equal(len(l), 10 + 70000)


def test_encode_close_codes_and_reasons() raises:
    assert_equal(WS_CLOSE_NORMAL, UInt16(1000))
    assert_equal(WS_CLOSE_PROTOCOL_ERROR, UInt16(1002))
    assert_equal(WS_CLOSE_TOO_BIG, UInt16(1009))
    _assert_bytes(
        encode_close_code(WS_CLOSE_NORMAL),
        [UInt8(0x88), UInt8(2), UInt8(3), UInt8(232)],
        "a normal close",
    )
    var want: List[UInt8] = [UInt8(0x88), UInt8(14), UInt8(0x0F), UInt8(0xA2)]
    for b in _bytes("bmc_sol_busy"):
        want.append(b)
    _assert_bytes(
        encode_close_code(4002, "bmc_sol_busy"), want, "a close with a reason"
    )
    # A reason of two-byte characters past the 123 bytes a close frame holds
    # is cut to 122 bytes, at a character's edge, never inside one.
    var long = String("")
    for _ in range(100):
        long += "é"
    var cut = encode_close_code(4001, long)
    _assert_bytes(
        _prefix(cut, 4),
        [UInt8(0x88), UInt8(124), UInt8(0x0F), UInt8(0xA1)],
        "the cut close's header",
    )
    var kept = String("")
    for _ in range(61):
        kept += "é"
    assert_equal(len(cut), 4 + 122)
    for i in range(122):
        if cut[4 + i] != kept.as_bytes()[i]:
            raise Error("reason byte " + String(i))
    # One-byte characters: 123 are kept whole, a 124th is cut off.
    var at = String("")
    for _ in range(123):
        at += "a"
    var full = encode_close_code(1000, at)
    assert_equal(len(full), 2 + 125)
    assert_equal(full[1], UInt8(125))
    var over = at + "b"
    var cut_over = encode_close_code(1000, over)
    assert_equal(len(cut_over), 2 + 125)
    assert_equal(cut_over[len(cut_over) - 1], UInt8(0x61))
    # A three-byte character across the edge goes whole: 122 + 3 bytes would
    # pass it, so it is left out.
    var euro = String("")
    for _ in range(121):
        euro += "a"
    euro += "€"
    var cut_euro = encode_close_code(1000, euro)
    assert_equal(len(cut_euro), 4 + 121)


# =============================================================================
# Frame kinds
# =============================================================================
def test_frame_kinds() raises:
    for op in [WS_OP_CONTINUATION, WS_OP_TEXT, WS_OP_BINARY]:
        var f = WsFrame(op, True, List[UInt8]())
        assert_true(f.is_data())
        assert_false(f.is_close() or f.is_ping() or f.is_pong())
    var close = WsFrame(WS_OP_CLOSE, True, List[UInt8]())
    assert_true(close.is_close())
    assert_false(close.is_data())
    var ping = WsFrame(WS_OP_PING, True, List[UInt8]())
    assert_true(ping.is_ping())
    assert_false(ping.is_data() or ping.is_pong())
    var pong = WsFrame(WS_OP_PONG, True, List[UInt8]())
    assert_true(pong.is_pong())
    assert_false(pong.is_data() or pong.is_ping() or pong.is_close())
    # A reserved opcode is none of them.
    var reserved = WsFrame(UInt8(0x3), True, List[UInt8]())
    assert_false(
        reserved.is_data() or reserved.is_close() or reserved.is_ping()
        or reserved.is_pong()
    )


def main() raises:
    test_decode_rfc_masked_hello()
    test_decode_needs_more_at_every_cut()
    test_decode_16_and_64_bit_lengths()
    test_decode_refuses_each_rsv_bit()
    test_decode_refuses_an_unmasked_frame()
    test_decode_length_cap()
    test_decode_keeps_fin_and_opcode_as_sent()
    test_decode_takes_the_first_of_two_frames()
    test_encode_rfc_unmasked_hello()
    test_encode_length_forms()
    test_encode_holds_the_opcode_to_four_bits()
    test_encode_close_and_pong()
    test_encode_exact_headers_of_three_sizes()
    test_encode_close_codes_and_reasons()
    test_frame_kinds()
    print("PASS websocket test_frame")
