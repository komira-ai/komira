# =============================================================================
# fuse/tests/test_requests.mojo — a frame read from the device: its header,
# its body, its opcode, and the frames refused by name.
# =============================================================================
#
# The cases are those of `crates/tsfuse/tests/wire.rs` (SHA-256
# d3dc55fff5b5d2bd92dd64134d7417a3b3e9275f216edb5913e3c6c69ecb9716) and the
# frame cases of `crates/tsfuse/tests/abi_parse.rs` (SHA-256
# 19047ed0d0613662b587027549fb564bac66c53d818e8ed8136f8499b6420d0e) of
# komira-ai/tierstore; the INIT frame of protocol 7.8 is fuser 0.18.0's
# `INIT_REQUEST` (MIT; the notice is in NOTICE). Each test holds that:
#   * fuser's 104-byte INIT frame decodes field for field, and its body reads
#     as INIT 7.8 with a readahead of 4096;
#   * every header field is little-endian at its offset, the high bits of
#     `unique` kept;
#   * a frame of 39 bytes is refused `SHORT_HEADER` and one of 40 is taken; a
#     `len` below 40 is refused `BAD_LENGTH`; a `len` one past the bytes read
#     (and `UInt32.MAX`) is refused `SHORT_FRAME`, and one equal to them is
#     taken; each message names the counts;
#   * the body is the bytes after the header up to `len`, and no further;
#   * every opcode decoded round-trips through its uapi value and its name,
#     and every other value is none; only FORGET, BATCH_FORGET and INTERRUPT
#     expect no reply.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from fuse import (
    IN_HEADER_LEN,
    UNIQUE_RESEND,
    InHeader,
    Opcode,
    parse_operation,
    parse_request,
)


def _init_request() -> List[UInt8]:
    """INIT of protocol 7.8 from fuser's request tests (`INIT_REQUEST`), 104
    bytes: 64 given, then zeros."""
    var head: List[UInt8] = [
        0x68, 0x00, 0x00, 0x00, 0x1A, 0x00, 0x00, 0x00,  # len, opcode
        0x0D, 0xF0, 0xAD, 0xBA, 0xEF, 0xBE, 0xAD, 0xDE,  # unique
        0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,  # nodeid
        0x0D, 0xD0, 0x01, 0xC0, 0xFE, 0xCA, 0x01, 0xC0,  # uid, gid
        0x5E, 0xBA, 0xDE, 0xC0, 0x00, 0x00, 0x00, 0x00,  # pid, extlen, pad
        0x07, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00,  # major, minor
        0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,  # readahead, flags
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,  # flags2, unused
    ]
    for _ in range(40):
        head.append(0)
    return head^


def _header(length: UInt32, opcode: UInt32, unique: UInt64) -> List[UInt8]:
    """A header of `wire.rs`'s tests, little-endian, written byte by byte."""
    var h = List[UInt8]()
    _le(h, UInt64(length), 4)
    _le(h, UInt64(opcode), 4)
    _le(h, unique, 8)
    _le(h, 0x1111_2222_3333_4444, 8)
    _le(h, 1000, 4)
    _le(h, 2000, 4)
    _le(h, 3000, 4)
    _le(h, 0, 4)
    return h^


def _le(mut out: List[UInt8], value: UInt64, width: Int):
    for i in range(width):
        out.append(UInt8((value >> UInt64(8 * i)) & 0xFF))


def _refusal(frame: List[UInt8], end: Int) -> String:
    """`REFUSAL: message` for `frame[:end]`, or `accepted`."""
    try:
        _ = parse_request(Span(frame)[0:end])
    except e:
        return String(e.refusal) + ": " + e.message
    return "accepted"


def test_fusers_init_frame_decodes_field_for_field() raises:
    var frame = _init_request()
    var req = parse_request(Span(frame))
    assert_equal(req.header.len, 104)
    assert_equal(req.header.opcode, 26)
    assert_equal(req.header.unique, 0xDEAD_BEEF_BAAD_F00D)
    assert_equal(req.header.nodeid, 0x1122_3344_5566_7788)
    assert_equal(req.header.uid, 0xC001_D00D)
    assert_equal(req.header.gid, 0xC001_CAFE)
    assert_equal(req.header.pid, 0xC0DE_BA5E)
    assert_equal(req.header.total_extlen, 0)
    assert_equal(len(req.body), 64)
    var op = parse_operation(req)
    assert_true(op.opcode == Opcode.INIT)
    var init = op.init_in()
    assert_equal(init.major, 7)
    assert_equal(init.minor, 8)
    assert_equal(init.max_readahead, 4096)
    assert_equal(init.flags, 0)


def test_short_read_header() raises:
    var frame = _init_request()
    assert_equal(
        _refusal(frame, 20),
        "SHORT_HEADER: FUSE request has 20 bytes; its header needs 40",
    )


def test_short_read() raises:
    # The header says 104 bytes; 48 arrived.
    var frame = _init_request()
    assert_equal(
        _refusal(frame, 48),
        "SHORT_FRAME: FUSE request header gives a length of 104; 48 bytes"
        " were read",
    )


def test_a_header_decodes_every_field_little_endian() raises:
    var buf = _header(40, 15, 0xAABB_CCDD_0102_0304)
    assert_equal(len(buf), IN_HEADER_LEN)
    var h = parse_request(Span(buf)).header
    assert_equal(h.len, 40)
    assert_equal(h.opcode, 15)
    assert_equal(h.unique, 0xAABB_CCDD_0102_0304)
    assert_equal(h.nodeid, 0x1111_2222_3333_4444)
    assert_equal(h.uid, 1000)
    assert_equal(h.gid, 2000)
    assert_equal(h.pid, 3000)
    assert_true(h.op().value() == Opcode.READ)
    # The struct writes back the bytes it was read from.
    var again = h.encode()
    assert_equal(len(again), InHeader.SIZE)
    for i in range(len(buf)):
        assert_equal(again[i], buf[i], String(i))
    assert_true(InHeader.decode(Span(buf)) == h)


def test_a_frame_shorter_than_the_header_is_refused() raises:
    var buf = _header(40, 1, 1)
    assert_equal(
        _refusal(buf, 0),
        "SHORT_HEADER: FUSE request has 0 bytes; its header needs 40",
    )
    assert_equal(
        _refusal(buf, 39),
        "SHORT_HEADER: FUSE request has 39 bytes; its header needs 40",
    )
    assert_equal(_refusal(buf, 40), "accepted")


def test_a_len_below_the_header_or_beyond_the_frame_is_refused() raises:
    var short39 = _header(39, 1, 1)
    assert_equal(
        _refusal(short39, 40),
        "BAD_LENGTH: FUSE request header gives a length of 39, less than the"
        " 40 of the header",
    )
    var zero = _header(0, 1, 1)
    assert_equal(
        _refusal(zero, 40),
        "BAD_LENGTH: FUSE request header gives a length of 0, less than the"
        " 40 of the header",
    )
    var buf = _header(45, 1, 1)
    for _ in range(5):
        buf.append(0)
    assert_equal(
        _refusal(buf, 44),
        "SHORT_FRAME: FUSE request header gives a length of 45; 44 bytes"
        " were read",
    )
    assert_equal(_refusal(buf, 45), "accepted")
    var huge = _header(UInt32.MAX, 1, 1)
    assert_equal(
        _refusal(huge, 40),
        "SHORT_FRAME: FUSE request header gives a length of 4294967295; 40"
        " bytes were read",
    )


def test_a_request_body_is_the_bytes_after_the_header_up_to_len() raises:
    var buf = _header(46, 16, 9)
    var body: List[UInt8] = [1, 2, 3, 4, 5, 6]
    for i in range(len(body)):
        buf.append(body[i])
    for _ in range(10):
        buf.append(0xFF)  # beyond len: not part of the request
    var req = parse_request(Span(buf))
    assert_equal(req.header.len, 46)
    assert_equal(len(req.body), 6)
    for i in range(6):
        assert_equal(req.body[i], body[i])
    var empty = _header(40, 3, 9)
    assert_equal(len(parse_request(Span(empty)).body), 0)


def test_a_resent_request_keeps_its_unique_with_the_resend_bit() raises:
    var buf = _header(56, 3, UNIQUE_RESEND | 77)
    for _ in range(16):
        buf.append(0)
    var req = parse_request(Span(buf))
    assert_equal(req.header.unique, UNIQUE_RESEND | 77)
    assert_equal(parse_operation(req).getattr_in().fh, 0)


def _codes() -> List[UInt32]:
    """The uapi value of every opcode decoded."""
    return [
        1,
        2,
        3,
        4,
        5,
        6,
        8,
        9,
        10,
        11,
        12,
        13,
        14,
        15,
        16,
        17,
        18,
        20,
        21,
        24,
        25,
        26,
        27,
        28,
        29,
        35,
        36,
        38,
        42,
        44,
        45,
    ]


def _names() -> List[String]:
    """The name each of `_codes()` writes."""
    return [
        "LOOKUP",
        "FORGET",
        "GETATTR",
        "SETATTR",
        "READLINK",
        "SYMLINK",
        "MKNOD",
        "MKDIR",
        "UNLINK",
        "RMDIR",
        "RENAME",
        "LINK",
        "OPEN",
        "READ",
        "WRITE",
        "STATFS",
        "RELEASE",
        "FSYNC",
        "SETXATTR",
        "REMOVEXATTR",
        "FLUSH",
        "INIT",
        "OPENDIR",
        "READDIR",
        "RELEASEDIR",
        "CREATE",
        "INTERRUPT",
        "DESTROY",
        "BATCH_FORGET",
        "READDIRPLUS",
        "RENAME2",
    ]


def test_every_opcode_round_trips_through_its_uapi_value_and_name() raises:
    var codes = _codes()
    var names = _names()
    assert_equal(len(codes), 31)
    var named: List[Opcode] = [
        Opcode.LOOKUP,
        Opcode.FORGET,
        Opcode.GETATTR,
        Opcode.SETATTR,
        Opcode.READLINK,
        Opcode.SYMLINK,
        Opcode.MKNOD,
        Opcode.MKDIR,
        Opcode.UNLINK,
        Opcode.RMDIR,
        Opcode.RENAME,
        Opcode.LINK,
        Opcode.OPEN,
        Opcode.READ,
        Opcode.WRITE,
        Opcode.STATFS,
        Opcode.RELEASE,
        Opcode.FSYNC,
        Opcode.SETXATTR,
        Opcode.REMOVEXATTR,
        Opcode.FLUSH,
        Opcode.INIT,
        Opcode.OPENDIR,
        Opcode.READDIR,
        Opcode.RELEASEDIR,
        Opcode.CREATE,
        Opcode.INTERRUPT,
        Opcode.DESTROY,
        Opcode.BATCH_FORGET,
        Opcode.READDIRPLUS,
        Opcode.RENAME2,
    ]
    for i in range(len(codes)):
        var code = codes[i]
        var op = Opcode.from_code(code).value()
        assert_equal(op.code(), code)
        assert_true(op == named[i], String(code))
        assert_equal(String(op), names[i])
        var buf = _header(40, code, 1)
        assert_true(parse_request(Span(buf)).header.op().value() == op)


def test_every_other_opcode_value_is_none() raises:
    var codes = _codes()
    for code in range(0, 64):
        var implemented = False
        for i in range(len(codes)):
            if Int(codes[i]) == code:
                implemented = True
        assert_equal(
            Bool(Opcode.from_code(UInt32(code))), implemented, String(code)
        )
    var others: List[UInt32] = [100, 4096, 4097, UInt32.MAX]
    for i in range(len(others)):
        assert_false(Bool(Opcode.from_code(others[i])))
    var buf = _header(40, 22, 1)
    assert_false(Bool(parse_request(Span(buf)).header.op()))


def test_only_forget_batch_forget_and_interrupt_expect_no_reply() raises:
    var codes = _codes()
    var names = _names()
    for i in range(len(codes)):
        var op = Opcode.from_code(codes[i]).value()
        var silent = (
            op == Opcode.FORGET
            or op == Opcode.BATCH_FORGET
            or op == Opcode.INTERRUPT
        )
        assert_equal(op.no_reply(), silent, names[i])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
