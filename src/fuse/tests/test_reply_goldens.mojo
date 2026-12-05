# =============================================================================
# fuse/tests/test_reply_goldens.mojo — the bytes of every reply payload the
# package writes, byte for byte the goldens of `tsfuse`.
# =============================================================================
#
# The goldens are those of `crates/tsfuse/tests/abi_reply.rs` of
# komira-ai/tierstore (SHA-256
# 324f43e7f49480afb42d80853a069612f8601157f627db25a2c9708b4081fd6d), written
# here as hex. That file ports the Linux vectors of the tests of
# `src/ll/reply.rs` of fuser 0.18.0 (MIT; the notice is in NOTICE): a reply
# to request 0xdeadbeef with no payload, an error, data, an entry, attributes,
# an open, a write, statistics, a create and a directory list. Each test
# holds that:
#   * the header and the payload encode to the golden, every byte;
#   * each payload decodes back from the golden to the same value;
#   * a reply header counts the header in `len` (saturating at `UInt32.MAX`)
#     and negates the errno, wrapping `Int32.MIN` to itself;
#   * a directory list pads each record to 8 bytes, writes `DT_*` types,
#     stops at the request's size with the list left whole, and refuses a
#     name the kernel would refuse (empty, past `NAME_MAX`, `/` or NUL);
#   * a READDIRPLUS record is the entry, the dirent, then the padded name;
#   * a time keeps its two's complement seconds on the wire.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from fuse import (
    NAME_MAX,
    Attr,
    AttrOut,
    Dirent,
    DirentBuf,
    DirentPlus,
    DirentPlusBuf,
    EntryKind,
    EntryOut,
    Errno,
    Kstatfs,
    OpenOut,
    OutHeader,
    StatfsOut,
    Timestamp,
    WriteOut,
)


comptime UNIQUE: UInt64 = 0xDEADBEEF
"""The request every golden answers."""

comptime EMPTY = "1000000000000000efbeadde00000000"
comptime ERROR = "10000000beffffffefbeadde00000000"
comptime DATA = "1400000000000000efbeadde00000000deadbeef"
comptime ENTRY = (
    "9000000000000000efbeadde000000001100000000000000aa00000000000000"
    "6587000000000000658700000000000021430000214300001100000000000000"
    "2200000000000000330000000000000034120000000000003412000000000000"
    "3412000000000000785600007856000078560000a48100005500000066000000"
    "7700000088000000bb00000000000000"
)
comptime ATTR = (
    "7800000000000000efbeadde0000000065870000000000002143000000000000"
    "1100000000000000220000000000000033000000000000003412000000000000"
    "34120000000000003412000000000000785600007856000078560000a4810000"
    "55000000660000007700000088000000bb00000000000000"
)
comptime OPEN = (
    "2000000000000000efbeadde0000000022110000000000003300000000000000"
)
comptime WRITE = "1800000000000000efbeadde000000002211000000000000"
comptime STATFS = (
    "6000000000000000efbeadde0000000011000000000000002200000000000000"
    "3300000000000000440000000000000055000000000000006600000077000000"
    "8800000000000000000000000000000000000000000000000000000000000000"
)
comptime CREATE = (
    "a000000000000000efbeadde000000001100000000000000aa00000000000000"
    "6587000000000000658700000000000021430000214300001100000000000000"
    "2200000000000000330000000000000034120000000000003412000000000000"
    "3412000000000000785600007856000078560000a48100005500000066000000"
    "7700000088000000dd00000000000000bb00000000000000cc00000000000000"
)
comptime DIRECTORY = (
    "5000000000000000efbeadde00000000bbaa0000000000000100000000000000"
    "050000000400000068656c6c6f000000ddcc0000000000000200000000000000"
    "0800000008000000776f726c642e7273"
)


def _hex(bytes: Span[UInt8, _]) -> String:
    var out = String()
    for i in range(len(bytes)):
        out += _digit(Int(bytes[i]) >> 4)
        out += _digit(Int(bytes[i]) & 15)
    return out^


def _hex_of(bytes: List[UInt8]) -> String:
    return _hex(Span(bytes))


def _digit(v: Int) -> String:
    if v < 10:
        return chr(48 + v)
    return chr(87 + v)


def _bytes(hex: String) -> List[UInt8]:
    var b = hex.as_bytes()
    var out = List[UInt8]()
    for i in range(0, len(b), 2):
        out.append(UInt8(_nibble(b[i]) * 16 + _nibble(b[i + 1])))
    return out^


def _nibble(c: UInt8) -> Int:
    if Int(c) <= 57:
        return Int(c) - 48
    return Int(c) - 87


def _reply(payload: List[UInt8]) -> String:
    """The bytes of a successful reply to `UNIQUE` carrying `payload`."""
    var out = OutHeader.success(UNIQUE, len(payload)).encode()
    for i in range(len(payload)):
        out.append(payload[i])
    return _hex_of(out)


def _attr(blksize: UInt32) -> Attr:
    """The attributes of fuser's reply tests: times 0x1234 s and 0x5678 ns,
    a regular file of mode 0644."""
    var t = Timestamp(0x1234, 0x5678)
    return Attr(
        ino=0x11,
        size=0x22,
        blocks=0x33,
        atime=t.wire_secs(),
        mtime=t.wire_secs(),
        ctime=t.wire_secs(),
        atimensec=t.nsecs,
        mtimensec=t.nsecs,
        ctimensec=t.nsecs,
        mode=0o100644,
        nlink=0x55,
        uid=0x66,
        gid=0x77,
        rdev=0x88,
        blksize=blksize,
    )


def _entry(blksize: UInt32) -> EntryOut:
    """An entry of node 0x11, generation 0xaa, both valid 0x8765 s 0x4321
    ns."""
    return EntryOut(
        nodeid=0x11,
        generation=0xAA,
        entry_valid=0x8765,
        attr_valid=0x8765,
        entry_valid_nsec=0x4321,
        attr_valid_nsec=0x4321,
        attr=_attr(blksize),
    )


def _open() -> OpenOut:
    return OpenOut(fh=0xBB, open_flags=0xCC)


def _statfs() -> StatfsOut:
    return StatfsOut(
        st=Kstatfs(
            blocks=0x11,
            bfree=0x22,
            bavail=0x33,
            files=0x44,
            ffree=0x55,
            bsize=0x66,
            namelen=0x77,
            frsize=0x88,
        )
    )


def test_reply_empty() raises:
    assert_equal(_hex_of(OutHeader.success(UNIQUE, 0).encode()), EMPTY)


def test_reply_error() raises:
    var header = OutHeader.failure(UNIQUE, Errno(66))
    assert_equal(_hex_of(header.encode()), ERROR)


def test_reply_data() raises:
    var payload: List[UInt8] = [0xDE, 0xAD, 0xBE, 0xEF]
    assert_equal(_reply(payload), DATA)


def test_reply_entry() raises:
    assert_equal(_reply(_entry(0xBB).encode()), ENTRY)


def test_reply_attr() raises:
    var out = AttrOut(attr_valid=0x8765, attr_valid_nsec=0x4321, attr=_attr(0xBB))
    assert_equal(_reply(out.encode()), ATTR)


def test_reply_open() raises:
    assert_equal(_reply(OpenOut(fh=0x1122, open_flags=0x33).encode()), OPEN)


def test_reply_write() raises:
    assert_equal(_reply(WriteOut(size=0x1122).encode()), WRITE)


def test_reply_statfs() raises:
    assert_equal(_reply(_statfs().encode()), STATFS)


def test_reply_create() raises:
    var payload = _entry(0xDD).encode()
    _open().encode_into(payload)
    assert_equal(_reply(payload), CREATE)


def test_reply_directory() raises:
    var buf = DirentBuf(4096)
    assert_true(buf.push(0xAABB, 1, EntryKind.DIRECTORY, "hello".as_bytes()))
    assert_true(buf.push(0xCCDD, 2, EntryKind.FILE, "world.rs".as_bytes()))
    var payload = List[UInt8]()
    var bytes = buf.as_bytes()
    for i in range(len(bytes)):
        payload.append(bytes[i])
    assert_equal(_reply(payload), DIRECTORY)


def test_every_golden_payload_decodes_back_to_its_value() raises:
    var entry = _bytes(ENTRY)
    var header = OutHeader.decode(Span(entry))
    assert_equal(header.len, 144)
    assert_equal(header.error, 0)
    assert_equal(header.unique, UNIQUE)
    assert_true(EntryOut.decode(Span(entry)[16:]) == _entry(0xBB))
    var attr_bytes = _bytes(ATTR)
    var attr = AttrOut.decode(Span(attr_bytes)[16:])
    assert_true(
        attr
        == AttrOut(attr_valid=0x8765, attr_valid_nsec=0x4321, attr=_attr(0xBB))
    )
    var open_bytes = _bytes(OPEN)
    assert_true(
        OpenOut.decode(Span(open_bytes)[16:]) == OpenOut(fh=0x1122, open_flags=0x33)
    )
    var write_bytes = _bytes(WRITE)
    assert_true(WriteOut.decode(Span(write_bytes)[16:]) == WriteOut(size=0x1122))
    var statfs = _bytes(STATFS)
    assert_true(StatfsOut.decode(Span(statfs)[16:]) == _statfs())
    var create = _bytes(CREATE)
    assert_true(EntryOut.decode(Span(create)[16:]) == _entry(0xDD))
    assert_true(OpenOut.decode(Span(create)[144:]) == _open())
    var error_bytes = _bytes(ERROR)
    var error = OutHeader.decode(Span(error_bytes))
    assert_equal(error.error, -66)
    assert_equal(error.len, 16)
    # A field that differs makes two values unequal.
    assert_false(_entry(0xBB) == _entry(0xBC))


def test_a_reply_header_counts_itself_and_negates_the_errno() raises:
    assert_equal(OutHeader.success(7, 0).len, 16)
    assert_equal(OutHeader.success(7, 4096).len, 4112)
    var top: Int = 0xFFFF_FFFF  # UInt32.MAX; `Int(UInt32.MAX)` gives -1
    assert_equal(OutHeader.success(7, top - 17).len, UInt32.MAX - 1)
    assert_equal(OutHeader.success(7, top - 16).len, UInt32.MAX)
    assert_equal(OutHeader.success(7, top - 15).len, UInt32.MAX)
    assert_equal(OutHeader.success(7, top).len, UInt32.MAX)
    var eio = OutHeader.failure(9, Errno.EIO)
    assert_equal(eio.len, 16)
    assert_equal(eio.error, -5)
    assert_equal(eio.unique, 9)
    assert_equal(OutHeader.failure(9, Errno(Int32.MIN)).error, Int32.MIN)
    assert_equal(OutHeader.failure(9, Errno(0)).error, 0)


def test_entry_kinds_are_their_dt_values() raises:
    assert_equal(EntryKind.DIRECTORY.dtype(), 4)
    assert_equal(EntryKind.FILE.dtype(), 8)
    assert_equal(EntryKind.SYMLINK.dtype(), 10)
    assert_true(EntryKind.FILE == EntryKind.FILE)
    assert_false(EntryKind.FILE == EntryKind.SYMLINK)


def test_a_directory_list_stops_at_the_request_size_and_is_left_whole() raises:
    # Two records of 32 bytes fit 64 exactly; a third does not fit, and the
    # list is unchanged.
    var buf = DirentBuf(64)
    assert_equal(len(buf.as_bytes()), 0)
    assert_true(buf.push(1, 1, EntryKind.FILE, "a".as_bytes()))
    assert_true(buf.push(2, 2, EntryKind.SYMLINK, "12345678".as_bytes()))
    assert_equal(len(buf.as_bytes()), 64)
    var before = _hex(buf.as_bytes())
    assert_false(buf.push(3, 3, EntryKind.FILE, "c".as_bytes()))
    assert_equal(_hex(buf.as_bytes()), before)
    # A record of 33 bytes is padded to 40, and does not fit 39.
    var small = DirentBuf(39)
    assert_false(small.push(1, 1, EntryKind.FILE, "123456789".as_bytes()))
    assert_equal(len(small.as_bytes()), 0)
    var fits = DirentBuf(40)
    assert_true(fits.push(1, 1, EntryKind.FILE, "123456789".as_bytes()))
    var rec = fits.as_bytes()
    assert_equal(len(rec), 40)
    assert_true(
        Dirent.decode(rec) == Dirent(ino=1, off=1, namelen=9, typ=8)
    )
    assert_equal(_hex(rec[24:]), "31323334353637383900000000000000")
    # A size below one record, or below zero, holds nothing.
    var none = DirentBuf(0)
    assert_false(none.push(1, 1, EntryKind.FILE, "a".as_bytes()))
    var negative = DirentPlusBuf(-1)
    assert_false(
        negative.push(1, 1, EntryKind.FILE, "a".as_bytes(), EntryOut())
    )


def _plain_refusal(name: List[UInt8]) -> String:
    var buf = DirentBuf(1 << 16)
    try:
        _ = buf.push(1, 1, EntryKind.FILE, Span(name))
    except e:
        if len(buf.as_bytes()) != 0:
            return "written"
        return String(e.refusal) + ": " + e.message
    return "accepted"


def _plus_refusal(name: List[UInt8]) -> String:
    var buf = DirentPlusBuf(1 << 16)
    try:
        _ = buf.push(1, 1, EntryKind.FILE, Span(name), EntryOut())
    except e:
        if len(buf.as_bytes()) != 0:
            return "written"
        return String(e.refusal) + ": " + e.message
    return "accepted"


def _name(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    var b = text.as_bytes()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _repeat(count: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for _ in range(count):
        out.append(UInt8(ord("x")))
    return out^


def test_a_name_the_kernel_refuses_is_not_written() raises:
    comptime REFUSED = (
        "INVALID_NAME: the directory entry's name is empty, too long, or"
        " holds '/' or NUL"
    )
    var with_nul: List[UInt8] = [UInt8(ord("a")), 0, UInt8(ord("b"))]
    var refused: List[List[UInt8]] = [
        List[UInt8](),
        _name("a/b"),
        with_nul^,
        _repeat(NAME_MAX + 1),
    ]
    for i in range(len(refused)):
        assert_equal(_plain_refusal(refused[i]), REFUSED, String(i))
        assert_equal(_plus_refusal(refused[i]), REFUSED, String(i))
    var taken: List[List[UInt8]] = [_repeat(NAME_MAX), _name("..")]
    for i in range(len(taken)):
        assert_equal(_plain_refusal(taken[i]), "accepted", String(i))
        assert_equal(_plus_refusal(taken[i]), "accepted", String(i))
    assert_equal(NAME_MAX, 1024)


def test_a_readdirplus_record_is_the_entry_then_the_dirent_then_the_name() raises:
    var entry = EntryOut(
        nodeid=0x42,
        generation=7,
        entry_valid=3600,
        attr_valid=1,
        attr_valid_nsec=5,
        attr=_attr(4096),
    )
    var dot = EntryOut()  # nodeid 0: the name only
    var buf = DirentPlusBuf(4096)
    assert_true(buf.push(0x42, 1, EntryKind.DIRECTORY, "sub".as_bytes(), entry))
    assert_true(buf.push(1, 2, EntryKind.DIRECTORY, "..".as_bytes(), dot))
    var bytes = buf.as_bytes()
    # 152 + 3 = 155, padded to 160; 152 + 2 = 154, padded to 160.
    assert_equal(len(bytes), 320)
    var first = DirentPlus.decode(bytes)
    assert_true(first.entry_out == entry)
    assert_equal(first.entry_out.entry_valid, 3600)
    assert_equal(first.entry_out.entry_valid_nsec, 0)
    assert_equal(first.entry_out.attr_valid, 1)
    assert_equal(first.entry_out.attr_valid_nsec, 5)
    assert_true(first.dirent == Dirent(ino=0x42, off=1, namelen=3, typ=4))
    assert_equal(_hex(bytes[152:160]), "7375620000000000")
    var second = DirentPlus.decode(bytes[160:])
    assert_equal(second.entry_out.nodeid, 0)
    assert_equal(second.dirent.ino, 1)
    assert_equal(second.dirent.off, 2)
    assert_equal(_hex(bytes[312:320]), "2e2e000000000000")
    # A third does not fit 320 + 160 in 479 bytes, and the list is unchanged.
    var tight = DirentPlusBuf(479)
    assert_true(
        tight.push(0x42, 1, EntryKind.DIRECTORY, "sub".as_bytes(), entry)
    )
    assert_true(tight.push(1, 2, EntryKind.DIRECTORY, "..".as_bytes(), dot))
    var before = _hex(tight.as_bytes())
    assert_false(tight.push(5, 3, EntryKind.FILE, "x".as_bytes(), entry))
    assert_equal(_hex(tight.as_bytes()), before)


def test_a_time_keeps_its_twos_complement_seconds_on_the_wire() raises:
    assert_equal(Timestamp(-1, 0).wire_secs(), UInt64.MAX)
    assert_equal(Timestamp(0x1234, 0).wire_secs(), 0x1234)
    assert_true(Timestamp.from_wire(UInt64.MAX, 7) == Timestamp(-1, 7))
    assert_true(
        Timestamp.from_wire(0x1234, 0x5678) == Timestamp(0x1234, 0x5678)
    )
    assert_true(
        Timestamp.from_wire(Int64.MIN.cast[DType.uint64](), 0)
        == Timestamp(Int64.MIN, 0)
    )
    assert_false(Timestamp(1, 2) == Timestamp(1, 3))
    assert_false(Timestamp(1, 2) == Timestamp(2, 2))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
