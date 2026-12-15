# =============================================================================
# test_message.mojo: `decode_message`, the reader of a browser's messages, in
# memory.
#
# Taken: masked text and binary messages in each length form (7, 16 and 64
# bits), an empty one, one of exactly the limit; ping, pong and close; text in
# UTF-8 of every sequence length; the first of two messages in one buffer.
# Each cut short of a whole message needs more bytes. Refused, each by its
# name: a message one byte over the limit, from its header alone and in each
# length form; a 64-bit length no machine holds; an unmasked frame; each
# reserved bit; a fragment (a frame that is not final, a continuation, a
# control frame that is not final); a control frame over 125 bytes; an opcode
# that is not taken; text that is not UTF-8 (a byte that never starts a
# character, an overlong form, a surrogate, a value past U+10FFFF, a cut
# sequence, a stray continuation byte). The refusals' names.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from websocket import (
    WS_DECODE_ERROR,
    WS_DECODE_FRAME,
    WS_DECODE_NEED_MORE,
    WS_MAX_CONTROL_BYTES,
    WS_OP_BINARY,
    WS_OP_CLOSE,
    WS_OP_PING,
    WS_OP_PONG,
    WS_OP_TEXT,
    WsMessageResult,
    WsRefusal,
    decode_message,
)


# The mask the tests' frames use (RFC 6455 section 5.7's).
def _mask() -> List[UInt8]:
    return [UInt8(0x37), UInt8(0xFA), UInt8(0x21), UInt8(0x3D)]


def _bytes(s: String) -> List[UInt8]:
    var b = s.as_bytes()
    var out = List[UInt8]()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _filled(n: Int, value: UInt8) -> List[UInt8]:
    var out = List[UInt8]()
    for _ in range(n):
        out.append(value)
    return out^


def _raw_frame(first: UInt8, payload: List[UInt8]) -> List[UInt8]:
    """One frame as a browser sends it: `first` is the first byte (FIN, the
    reserved bits, the opcode); the length in its shortest form with the MASK
    bit set; the payload masked with `_mask()`."""
    var out: List[UInt8] = [first]
    var n = len(payload)
    if n < 126:
        out.append(UInt8(0x80) | UInt8(n))
    elif n <= 0xFFFF:
        out.append(UInt8(0x80 | 126))
        out.append(UInt8((n >> 8) & 0xFF))
        out.append(UInt8(n & 0xFF))
    else:
        out.append(UInt8(0x80 | 127))
        var shift = 56
        while shift >= 0:
            out.append(UInt8((n >> shift) & 0xFF))
            shift -= 8
    var mask = _mask()
    for b in mask:
        out.append(b)
    for i in range(n):
        out.append(payload[i] ^ mask[i & 3])
    return out^


def _client_frame(opcode: UInt8, payload: List[UInt8]) -> List[UInt8]:
    """A final frame of `opcode` as a browser sends it."""
    return _raw_frame(UInt8(0x80) | opcode, payload)


def _prefix(buf: List[UInt8], n: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(n):
        out.append(buf[i])
    return out^


def _read(buf: List[UInt8], limit: Int) -> WsMessageResult:
    return decode_message(Span[UInt8](buf), limit)


def _refusal(r: WsMessageResult) -> String:
    """The refusal's name, or `none` when the decode refused nothing."""
    if r.refusal:
        return String(r.refusal.value())
    return String("none")


def _assert_bytes(got: List[UInt8], want: List[UInt8], what: String) raises:
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        if got[i] != want[i]:
            raise Error(what + ": byte " + String(i) + " differs")


def _assert_refused(buf: List[UInt8], limit: Int, want: String) raises:
    var r = _read(buf, limit)
    assert_equal(r.state, WS_DECODE_ERROR, want + ": the state")
    assert_equal(r.consumed, 0, want + ": nothing consumed")
    assert_equal(_refusal(r), want)


def _assert_needs_more(buf: List[UInt8], limit: Int, what: String) raises:
    var r = _read(buf, limit)
    assert_equal(r.state, WS_DECODE_NEED_MORE, what)
    assert_equal(r.consumed, 0, what + ": nothing consumed")
    assert_equal(_refusal(r), "none", what + ": no refusal")


# =============================================================================
# Taken
# =============================================================================
def test_masked_messages_of_every_length_form_are_read() raises:
    var hello = _read(_client_frame(WS_OP_TEXT, _bytes("hello")), 100)
    assert_equal(hello.state, WS_DECODE_FRAME)
    assert_equal(hello.consumed, 2 + 4 + 5)
    assert_equal(hello.message.kind, WS_OP_TEXT)
    assert_equal(hello.message.text, "hello")
    assert_equal(len(hello.message.payload), 0, "a text's bytes are its text")
    assert_equal(_refusal(hello), "none")

    var empty = _read(_client_frame(WS_OP_BINARY, List[UInt8]()), 100)
    assert_equal(empty.state, WS_DECODE_FRAME)
    assert_equal(empty.message.kind, WS_OP_BINARY)
    assert_equal(len(empty.message.payload), 0)
    assert_equal(empty.consumed, 6)

    # 300 bytes, a 16-bit length, at exactly the limit.
    var medium = List[UInt8]()
    for n in range(300):
        medium.append(UInt8(n % 251))
    var m = _read(_client_frame(WS_OP_BINARY, medium), 300)
    assert_equal(m.state, WS_DECODE_FRAME)
    assert_equal(m.message.kind, WS_OP_BINARY)
    _assert_bytes(m.message.payload, medium, "the 300-byte message")
    assert_equal(m.message.text, "", "a binary message has no text")

    # 70,000 bytes, a 64-bit length, at exactly the limit.
    var long = _filled(70000, UInt8(7))
    var wire = _client_frame(WS_OP_BINARY, long)
    assert_equal(wire[1], UInt8(0x80 | 127))
    var l = _read(wire, 70000)
    assert_equal(l.state, WS_DECODE_FRAME)
    assert_equal(l.consumed, len(wire))
    _assert_bytes(l.message.payload, long, "the 70,000-byte message")
    _assert_needs_more(_prefix(wire, len(wire) - 1), 70000, "one byte short")


def test_each_cut_needs_more_bytes() raises:
    # Nothing, the first byte, the header without its mask key, the mask key
    # without the payload, and each byte of a 16-bit and a 64-bit length.
    _assert_needs_more(List[UInt8](), 10, "an empty buffer")
    _assert_needs_more([UInt8(0x81)], 10, "one byte")
    _assert_needs_more([UInt8(0x81), UInt8(0x85)], 10, "no mask key")
    _assert_needs_more(
        [UInt8(0x81), UInt8(0x85), UInt8(1), UInt8(2), UInt8(3), UInt8(4)],
        10,
        "no payload",
    )
    var f16 = _client_frame(WS_OP_BINARY, _filled(200, UInt8(1)))
    var f64 = _client_frame(WS_OP_BINARY, _filled(70000, UInt8(1)))
    for n in range(2, 8):
        _assert_needs_more(_prefix(f16, n), 1000, "16-bit cut " + String(n))
    for n in range(2, 14):
        _assert_needs_more(_prefix(f64, n), 100000, "64-bit cut " + String(n))


def test_control_frames_are_told_apart() raises:
    # A pong is its own message, which the caller drops; the message after it
    # is read from where the pong ended.
    var wire = _client_frame(WS_OP_PONG, _bytes("x"))
    var pong_len = len(wire)
    for b in _client_frame(WS_OP_TEXT, _bytes("after")):
        wire.append(b)
    var pong = _read(wire, 10)
    assert_equal(pong.state, WS_DECODE_FRAME)
    assert_equal(pong.message.kind, WS_OP_PONG)
    assert_equal(pong.consumed, pong_len)
    var rest = List[UInt8]()
    for i in range(pong.consumed, len(wire)):
        rest.append(wire[i])
    var after = _read(rest, 10)
    assert_equal(after.message.kind, WS_OP_TEXT)
    assert_equal(after.message.text, "after")
    assert_equal(after.consumed, len(rest))

    var ping = _read(_client_frame(WS_OP_PING, _bytes("abc")), 10)
    assert_equal(ping.message.kind, WS_OP_PING)
    _assert_bytes(ping.message.payload, _bytes("abc"), "the ping's payload")

    var close = _read(_client_frame(WS_OP_CLOSE, [UInt8(3), UInt8(232)]), 10)
    assert_equal(close.state, WS_DECODE_FRAME)
    assert_equal(close.message.kind, WS_OP_CLOSE)
    _assert_bytes(close.message.payload, [UInt8(3), UInt8(232)], "the status")


def test_utf8_of_every_sequence_length_is_text() raises:
    # One, two, three and four bytes: "a", "é", "€", U+1F600, and the largest
    # scalar U+10FFFF.
    var text = String("aé€😀")
    var bytes = _bytes(text)
    bytes.append(UInt8(0xF4))
    bytes.append(UInt8(0x8F))
    bytes.append(UInt8(0xBF))
    bytes.append(UInt8(0xBF))
    var r = _read(_client_frame(WS_OP_TEXT, bytes), 100)
    assert_equal(r.state, WS_DECODE_FRAME)
    assert_equal(r.message.kind, WS_OP_TEXT)
    _assert_bytes(_bytes(r.message.text), bytes, "the text's bytes")


def test_the_first_of_two_messages_is_read() raises:
    var wire = _client_frame(WS_OP_TEXT, _bytes("one"))
    var first = len(wire)
    for b in _client_frame(WS_OP_TEXT, _bytes("two")):
        wire.append(b)
    var r = _read(wire, 10)
    assert_equal(r.consumed, first)
    assert_equal(r.message.text, "one")


# =============================================================================
# Refused
# =============================================================================
def test_a_message_over_the_limit_is_refused_from_its_header() raises:
    # Two header bytes and the mask key of an 11-byte message, limit 10: no
    # payload byte is needed to refuse it, nor the mask key.
    var eleven = _client_frame(WS_OP_BINARY, _filled(11, UInt8(0)))
    _assert_refused(_prefix(eleven, 6), 10, "TOO_BIG")
    _assert_refused(_prefix(eleven, 2), 10, "TOO_BIG")
    # Ten bytes at limit 10 is taken.
    var ten = _read(_client_frame(WS_OP_BINARY, _filled(10, UInt8(0))), 10)
    assert_equal(ten.state, WS_DECODE_FRAME)
    # The 16-bit and the 64-bit forms, one byte over, from the length alone.
    var f16 = _client_frame(WS_OP_TEXT, _filled(301, UInt8(0x61)))
    _assert_refused(_prefix(f16, 4), 300, "TOO_BIG")
    var f64 = _client_frame(WS_OP_TEXT, _filled(70001, UInt8(0x61)))
    _assert_refused(_prefix(f64, 10), 70000, "TOO_BIG")
    # A 64-bit length of 2^64 - 1 and one of 2^63: past any limit.
    var huge: List[UInt8] = [UInt8(0x82), UInt8(0x80 | 127)]
    for _ in range(8):
        huge.append(UInt8(0xFF))
    _assert_refused(huge, 10, "TOO_BIG")
    var top: List[UInt8] = [UInt8(0x82), UInt8(0x80 | 127), UInt8(0x80)]
    for _ in range(7):
        top.append(UInt8(0))
    _assert_refused(top, 10, "TOO_BIG")
    # A control frame is not held to the data limit.
    var ping = _read(_client_frame(WS_OP_PING, _filled(100, UInt8(1))), 10)
    assert_equal(ping.state, WS_DECODE_FRAME)
    assert_equal(ping.message.kind, WS_OP_PING)
    assert_equal(len(ping.message.payload), 100)
    # A limit of 0 takes empty messages only, and a negative one is 0.
    var none = _read(_client_frame(WS_OP_TEXT, List[UInt8]()), 0)
    assert_equal(none.state, WS_DECODE_FRAME)
    _assert_refused(_client_frame(WS_OP_TEXT, _bytes("a")), 0, "TOO_BIG")
    _assert_refused(_client_frame(WS_OP_TEXT, _bytes("a")), -1, "TOO_BIG")


def test_an_unmasked_frame_is_refused() raises:
    _assert_refused([UInt8(0x81), UInt8(0x01), UInt8(0x78)], 1000, "UNMASKED")
    # From its two header bytes, before any length or payload.
    _assert_refused([UInt8(0x82), UInt8(0x7F)], 1000, "UNMASKED")


def test_each_reserved_bit_is_refused() raises:
    for rsv in [UInt8(0x40), UInt8(0x20), UInt8(0x10)]:
        _assert_refused(
            _raw_frame(UInt8(0x81) | rsv, _bytes("x")), 1000, "RESERVED_BIT"
        )
    # A reserved bit is named before a missing mask.
    _assert_refused([UInt8(0xC1), UInt8(0x01), UInt8(0x78)], 1000, "RESERVED_BIT")


def test_a_break_of_the_protocol_is_refused_by_name() raises:
    # A frame that is not final (data or control), and a continuation.
    _assert_refused(_raw_frame(UInt8(0x01), _bytes("x")), 1000, "FRAGMENTED")
    _assert_refused(_raw_frame(UInt8(0x09), List[UInt8]()), 1000, "FRAGMENTED")
    _assert_refused(
        _client_frame(UInt8(0x0), _bytes("x")), 1000, "OPCODE_NOT_TAKEN"
    )
    # A control frame over 125 bytes, and one of exactly 125 taken.
    _assert_refused(
        _client_frame(WS_OP_CLOSE, _filled(126, UInt8(0))),
        1000,
        "CONTROL_TOO_LONG",
    )
    _assert_refused(
        _prefix(_client_frame(WS_OP_PING, _filled(126, UInt8(0))), 4),
        1000,
        "CONTROL_TOO_LONG",
    )
    var at = _read(
        _client_frame(WS_OP_PING, _filled(WS_MAX_CONTROL_BYTES, UInt8(0))), 10
    )
    assert_equal(at.state, WS_DECODE_FRAME)
    assert_equal(len(at.message.payload), 125)
    # Opcodes that are not taken: the reserved data and control opcodes.
    for op in [UInt8(0x3), UInt8(0x7), UInt8(0xB), UInt8(0xF)]:
        _assert_refused(_client_frame(op, _bytes("x")), 1000, "OPCODE_NOT_TAKEN")


def test_a_text_message_that_is_not_utf8_is_refused() raises:
    var cases = List[List[UInt8]]()
    cases.append([UInt8(0xFF), UInt8(0xFE)])  # never a character's start
    cases.append([UInt8(0xC0), UInt8(0x80)])  # overlong NUL
    cases.append([UInt8(0xE0), UInt8(0x80), UInt8(0xAF)])  # overlong "/"
    cases.append([UInt8(0xED), UInt8(0xA0), UInt8(0x80)])  # surrogate D800
    cases.append([UInt8(0xF4), UInt8(0x90), UInt8(0x80), UInt8(0x80)])  # 110000
    cases.append([UInt8(0x61), UInt8(0xE2), UInt8(0x82)])  # cut "€"
    cases.append([UInt8(0x80), UInt8(0x61)])  # stray continuation byte
    for i in range(len(cases)):
        var r = _read(_client_frame(WS_OP_TEXT, cases[i]), 1000)
        assert_equal(r.state, WS_DECODE_ERROR, "case " + String(i))
        assert_equal(r.consumed, 0, "case " + String(i))
        assert_equal(_refusal(r), "NOT_UTF8", "case " + String(i))
        # The same bytes as BINARY are taken: only text is read as text.
        var b = _read(_client_frame(WS_OP_BINARY, cases[i]), 1000)
        assert_equal(b.state, WS_DECODE_FRAME, "binary case " + String(i))


def test_the_refusals_write_their_names() raises:
    assert_equal(String(WsRefusal.RESERVED_BIT), "RESERVED_BIT")
    assert_equal(String(WsRefusal.UNMASKED), "UNMASKED")
    assert_equal(String(WsRefusal.FRAGMENTED), "FRAGMENTED")
    assert_equal(String(WsRefusal.CONTROL_TOO_LONG), "CONTROL_TOO_LONG")
    assert_equal(String(WsRefusal.TOO_BIG), "TOO_BIG")
    assert_equal(String(WsRefusal.OPCODE_NOT_TAKEN), "OPCODE_NOT_TAKEN")
    assert_equal(String(WsRefusal.NOT_UTF8), "NOT_UTF8")
    assert_true(WsRefusal.TOO_BIG == WsRefusal.TOO_BIG)
    assert_false(WsRefusal.TOO_BIG == WsRefusal.NOT_UTF8)
    assert_true(WsRefusal.TOO_BIG != WsRefusal.NOT_UTF8)


def main() raises:
    test_masked_messages_of_every_length_form_are_read()
    test_each_cut_needs_more_bytes()
    test_control_frames_are_told_apart()
    test_utf8_of_every_sequence_length_is_text()
    test_the_first_of_two_messages_is_read()
    test_a_message_over_the_limit_is_refused_from_its_header()
    test_an_unmasked_frame_is_refused()
    test_each_reserved_bit_is_refused()
    test_a_break_of_the_protocol_is_refused_by_name()
    test_a_text_message_that_is_not_utf8_is_refused()
    test_the_refusals_write_their_names()
    print("PASS websocket test_message")
