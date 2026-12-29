# =============================================================================
# src/zlib/tests/test_zlib_stream.mojo
#   ZlibInflater, the streaming inflate: a stream decoded a piece at a time
#   into a destination the caller chose and reuses.
# =============================================================================
#
# The reference is the one-shot `zlib_inflate_into` over the same bytes. The
# known-answer stream is the zlib 1.3.1 release tarball, a gzip stream pinned
# by sha256 in //third_party/zlib and staged at golden/zlib-1.3.1.tar.gz, whose
# gzip trailer ends with ISIZE (RFC 1952 section 2.3.1), the decoded length
# mod 2^32, which sizes the one-shot destination exactly. The streaming side
# never has a destination that size: it decodes into a fixed buffer and the
# test compares each piece with the one-shot result as it comes out.
# =============================================================================

from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from zlib import (
    ZLIB_LEVEL_DEFAULT,
    ZLIB_WINDOW_BITS_AUTO,
    ZLIB_WINDOW_BITS_GZIP,
    ZLIB_WINDOW_BITS_RAW,
    ZLIB_WINDOW_BITS_ZLIB,
    ZlibInflater,
    zlib_compress_bound,
    zlib_deflate_into,
    zlib_inflate_into,
)

comptime _TARBALL = "golden/zlib-1.3.1.tar.gz"
comptime _README = "golden/zlib/README"


def _read(path: String) raises -> List[UInt8]:
    return Path(path).read_bytes()


def _filled(n: Int, value: UInt8) -> List[UInt8]:
    return List[UInt8](length=n, fill=value)


def _isize(gz: List[UInt8]) -> Int:
    var n = len(gz)
    return (
        Int(gz[n - 4])
        | (Int(gz[n - 3]) << 8)
        | (Int(gz[n - 2]) << 16)
        | (Int(gz[n - 1]) << 24)
    )


def _one_shot(gz: List[UInt8]) raises -> List[UInt8]:
    var out = _filled(_isize(gz), 0)
    assert_equal(zlib_inflate_into(Span(out), Span(gz)), len(out))
    return out^


def _varied(n: Int) -> List[UInt8]:
    var data = List[UInt8](capacity=n)
    for i in range(n):
        data.append(UInt8(((i * 31 + 5) ^ (i >> 7)) & 0xFF))
    return data^


def _packed(data: List[UInt8], window_bits: Int32) raises -> List[UInt8]:
    var out = _filled(zlib_compress_bound(len(data), window_bits), 0)
    var n = zlib_deflate_into(
        Span(out), Span(data), ZLIB_LEVEL_DEFAULT, window_bits
    )
    out.resize(n, UInt8(0))
    return out^


@fieldwise_init
struct _Streamed(Movable):
    """What `_stream` decoded, and how far into the source the stream went."""

    var out: List[UInt8]
    var consumed: Int


def _stream(
    src: Span[UInt8, _], piece: Int, out_cap: Int, window_bits: Int32
) raises -> _Streamed:
    """Decode `src` the way a reader of a file or a socket does: offer at most
    `piece` bytes at a time, decode into one `out_cap`-byte buffer that is
    reused for every call, and once the inflater makes no progress with no
    input left, tell it the source has ended (`finish`). Raises what the
    inflater raises."""
    var inflater = ZlibInflater(window_bits)
    var buf = _filled(out_cap, 0)
    var out = List[UInt8]()
    var at = 0
    while True:
        var end = min(at + piece, len(src))
        var step = inflater.inflate(Span(buf), src[at:end])
        assert_true(step.consumed <= end - at, "consumed past the offer")
        assert_true(step.written <= out_cap, "wrote past the buffer")
        at += step.consumed
        out.extend(Span(buf)[0 : step.written])
        if step.ended:
            break
        if step.consumed == 0 and step.written == 0:
            # No progress with input on offer cannot happen while the buffer
            # has room; with none left the source has ended.
            assert_equal(at, len(src), "no progress with input left")
            break
    inflater.finish()
    return _Streamed(out^, at)


def _assert_same(got: Span[UInt8, _], want: Span[UInt8, _]) raises:
    assert_equal(len(got), len(want))
    for i in range(len(want)):
        if got[i] != want[i]:
            assert_equal(Int(got[i]), Int(want[i]), "byte " + String(i))


def _refused(
    src: Span[UInt8, _], piece: Int, window_bits: Int32, needle: String
) raises:
    var raised = False
    try:
        _ = _stream(src, piece, 4096, window_bits)
    except e:
        raised = True
        assert_true(needle in String(e), String(e))
    assert_true(raised, "expected a refusal containing '" + needle + "'")


# --- the stream equals the one-shot result -----------------------------------


def test_tarball_fed_one_byte_at_a_time_equals_the_one_shot_result() raises:
    var gz = _read(_TARBALL)
    var want = _one_shot(gz)
    var got = _stream(Span(gz), 1, 65536, ZLIB_WINDOW_BITS_AUTO)
    _assert_same(Span(got.out), Span(want))
    assert_equal(got.consumed, len(gz))


def test_tarball_into_a_one_byte_buffer_equals_the_one_shot_result() raises:
    """The whole source is on offer at every call and the destination holds
    one byte: the inflater keeps what it decoded and has not handed out."""
    var gz = _read(_TARBALL)
    var want = _one_shot(gz)
    var got = _stream(Span(gz), len(gz), 1, ZLIB_WINDOW_BITS_GZIP)
    _assert_same(Span(got.out), Span(want))
    assert_equal(got.consumed, len(gz))


def test_every_framing_streams_in_uneven_pieces() raises:
    var text = _read(_README)
    var data = _varied(200000)
    for wb in [ZLIB_WINDOW_BITS_ZLIB, ZLIB_WINDOW_BITS_GZIP, ZLIB_WINDOW_BITS_RAW]:
        for piece_and_cap in [(1, 1), (7, 13), (4096, 1000), (1 << 20, 1 << 20)]:
            var piece = piece_and_cap[0]
            var cap = piece_and_cap[1]
            var packed = _packed(text, wb)
            var got = _stream(Span(packed), piece, cap, wb)
            _assert_same(Span(got.out), Span(text))
            assert_equal(got.consumed, len(packed))
            packed = _packed(data, wb)
            got = _stream(Span(packed), piece, cap, wb)
            _assert_same(Span(got.out), Span(data))
            assert_equal(got.consumed, len(packed))
            if wb != ZLIB_WINDOW_BITS_RAW:
                got = _stream(Span(packed), piece, cap, ZLIB_WINDOW_BITS_AUTO)
                _assert_same(Span(got.out), Span(data))


def test_the_empty_stream_decodes_to_nothing() raises:
    var empty = List[UInt8]()
    for wb in [ZLIB_WINDOW_BITS_ZLIB, ZLIB_WINDOW_BITS_GZIP, ZLIB_WINDOW_BITS_RAW]:
        var packed = _packed(empty, wb)
        var got = _stream(Span(packed), 1, 8, wb)
        assert_equal(len(got.out), 0)
        assert_equal(got.consumed, len(packed))


# --- the end of the stream -----------------------------------------------------


def test_bytes_after_the_end_are_not_read() raises:
    """Two zlib streams back to back: the inflater stops at the end of the
    first, says how much of the offer the first took, and reads nothing more;
    a second inflater over the rest decodes the second stream (how a gzip file
    of several members is read)."""
    var first = _varied(3000)
    var second = _read(_README)
    var a = _packed(first, ZLIB_WINDOW_BITS_ZLIB)
    var b = _packed(second, ZLIB_WINDOW_BITS_ZLIB)
    var both = a.copy()
    both.extend(Span(b))

    var got = _stream(Span(both), 5, 64, ZLIB_WINDOW_BITS_AUTO)
    _assert_same(Span(got.out), Span(first))
    assert_equal(got.consumed, len(a))

    var inflater = ZlibInflater()
    var buf = _filled(len(first), 0)
    var step = inflater.inflate(Span(buf), Span(both))
    assert_true(step.ended)
    assert_equal(step.consumed, len(a))
    assert_equal(step.written, len(first))
    var after = inflater.inflate(Span(buf), Span(both)[len(a) :])
    assert_true(after.ended)
    assert_equal(after.consumed, 0)
    assert_equal(after.written, 0)
    inflater.finish()

    var rest = _stream(Span(both)[got.consumed :], 3, 7, ZLIB_WINDOW_BITS_AUTO)
    _assert_same(Span(rest.out), Span(second))
    assert_equal(rest.consumed, len(b))


def test_an_empty_destination_takes_input_and_writes_nothing() raises:
    """A call with no room for output still reads the header; the bytes it
    decoded come out at the next call that has room."""
    var data = _varied(100)
    var packed = _packed(data, ZLIB_WINDOW_BITS_GZIP)
    var inflater = ZlibInflater()
    var none = List[UInt8]()
    var step = inflater.inflate(Span(none), Span(packed))
    assert_true(step.consumed > 0, "the header is read without room")
    assert_equal(step.written, 0)
    assert_false(step.ended)
    var buf = _filled(len(data), 0)
    var at = step.consumed
    var out = List[UInt8]()
    while True:
        var more = inflater.inflate(Span(buf), Span(packed)[at:])
        at += more.consumed
        out.extend(Span(buf)[0 : more.written])
        if more.ended:
            break
        assert_true(more.consumed > 0 or more.written > 0, "no progress")
    inflater.finish()
    _assert_same(Span(out), Span(data))
    assert_equal(at, len(packed))


def _drain(
    mut inflater: ZlibInflater,
    src: Span[UInt8, _],
    mut at: Int,
    mut out: List[UInt8],
    stop_at: Int,
) raises:
    """Feed `src` from `at` in 3-byte pieces through a 5-byte buffer until the
    stream ends or `stop_at` bytes of it have been taken."""
    var buf = _filled(5, 0)
    while at < stop_at:
        var step = inflater.inflate(Span(buf), src[at : min(at + 3, stop_at)])
        at += step.consumed
        out.extend(Span(buf)[0 : step.written])
        if step.ended:
            return
        assert_true(step.consumed > 0 or step.written > 0, "no progress")
    # Hand out what libz still holds for the bytes taken so far.
    while True:
        var step = inflater.inflate(Span(buf), src[at:at])
        out.extend(Span(buf)[0 : step.written])
        if step.written == 0:
            return


def test_a_moved_inflater_and_two_at_once_keep_their_streams() raises:
    """Two inflaters decode two streams in turns, and one is moved to a new
    variable halfway through: each keeps its own state (libz refuses a
    z_stream whose address changed, so the inflater must own it apart from
    itself)."""
    var first = _varied(20000)
    var second = _read(_README)
    var a_src = _packed(first, ZLIB_WINDOW_BITS_GZIP)
    var b_src = _packed(second, ZLIB_WINDOW_BITS_ZLIB)
    var a = ZlibInflater()
    var b = ZlibInflater()
    var a_at = 0
    var b_at = 0
    var a_out = List[UInt8]()
    var b_out = List[UInt8]()
    _drain(a, Span(a_src), a_at, a_out, len(a_src) // 2)
    _drain(b, Span(b_src), b_at, b_out, len(b_src) // 2)
    var moved = a^
    _drain(b, Span(b_src), b_at, b_out, len(b_src))
    _drain(moved, Span(a_src), a_at, a_out, len(a_src))
    moved.finish()
    b.finish()
    _assert_same(Span(a_out), Span(first))
    _assert_same(Span(b_out), Span(second))


# --- truncated streams ---------------------------------------------------------


def test_truncated_stream_is_refused() raises:
    """The source ends before the stream does, wherever it is cut: in the
    deflate data, inside the 8-byte gzip trailer (CRC-32, ISIZE), right
    before ISIZE (the output is then whole: only the trailer can tell), and
    inside the 10-byte header. Offered whole, and one byte at a time where
    the cut is in the trailer or the header."""
    var gz = _read(_TARBALL)
    var n = len(gz)
    for cut in [n // 2, n - 9, n - 8, n - 4, n - 1, 5]:
        _refused(Span(gz)[0:cut], n, ZLIB_WINDOW_BITS_AUTO, "truncated")
    for cut in [n - 4, 5]:
        _refused(Span(gz)[0:cut], 1, ZLIB_WINDOW_BITS_AUTO, "truncated")


def test_zlib_and_raw_streams_cut_short_are_refused() raises:
    var data = _varied(4096)
    for wb in [ZLIB_WINDOW_BITS_ZLIB, ZLIB_WINDOW_BITS_RAW]:
        var packed = _packed(data, wb)
        _refused(
            Span(packed)[0 : len(packed) - 1], 1, wb, "truncated"
        )
    # The zlib stream whose 4-byte Adler-32 trailer is missing: every byte
    # of output is there.
    var packed = _packed(data, ZLIB_WINDOW_BITS_ZLIB)
    _refused(
        Span(packed)[0 : len(packed) - 4], 64, ZLIB_WINDOW_BITS_AUTO, "truncated"
    )


def test_an_empty_source_is_refused() raises:
    var empty = List[UInt8]()
    _refused(Span(empty), 1, ZLIB_WINDOW_BITS_AUTO, "truncated")
    var inflater = ZlibInflater()
    var raised = False
    try:
        inflater.finish()
    except e:
        raised = True
        assert_equal(
            String(e),
            "ZlibInflater: truncated stream (the source ended after 0 bytes,"
            " before the stream did)",
        )
    assert_true(raised, "a stream that never started is truncated")


# --- corrupt streams -----------------------------------------------------------


def test_gzip_crc_mismatch_is_refused() raises:
    var gz = _read(_TARBALL)
    gz[len(gz) - 8] ^= 0x01
    _refused(Span(gz), 4096, ZLIB_WINDOW_BITS_AUTO, "corrupt")


def test_gzip_isize_mismatch_is_refused() raises:
    """The last byte of ISIZE, the decoded length mod 2^32: every output
    byte and the CRC-32 are right, only the length check is not."""
    var gz = _read(_TARBALL)
    gz[len(gz) - 1] ^= 0x01
    _refused(Span(gz), 4096, ZLIB_WINDOW_BITS_AUTO, "corrupt")


def test_damaged_deflate_data_is_refused() raises:
    """A byte in the middle of the compressed data: whether it breaks a
    Huffman code at once or decodes to other bytes the CRC-32 then refuses,
    the stream is refused as corrupt and never ends."""
    var gz = _read(_TARBALL)
    gz[len(gz) // 2] ^= 0xFF
    _refused(Span(gz), 4096, ZLIB_WINDOW_BITS_AUTO, "corrupt")


def test_preset_dictionary_stream_is_refused() raises:
    """A zlib header with FDICT set (0x78 0xBB, a multiple of 31) and a
    dictionary id: libz stops for a dictionary, which is not supported, at
    this call and the next."""
    var fdict = List[UInt8]()
    for b in [0x78, 0xBB, 0x00, 0x00, 0x00, 0x01, 0x03, 0x00]:
        fdict.append(UInt8(b))
    var inflater = ZlibInflater(ZLIB_WINDOW_BITS_ZLIB)
    var buf = _filled(16, 0)
    for _ in range(2):
        var raised = False
        try:
            _ = inflater.inflate(Span(buf), Span(fdict))
        except e:
            raised = True
            assert_equal(
                String(e),
                "ZlibInflater: the stream needs a preset dictionary (libz"
                " inflate rc=2), which is not supported",
            )
        assert_true(raised, "a preset dictionary is refused at every call")


def test_bad_header_is_refused_and_stays_refused() raises:
    var gz = _read(_TARBALL)
    gz[0] = 0x00  # gzip's first magic byte is 0x1f
    var inflater = ZlibInflater()
    var buf = _filled(64, 0)
    for _ in range(2):
        var raised = False
        try:
            _ = inflater.inflate(Span(buf), Span(gz))
        except e:
            raised = True
            assert_true("corrupt" in String(e), String(e))
        assert_true(raised, "a bad header is refused at every call")


def test_gzip_stream_under_zlib_framing_is_refused() raises:
    var gz = _read(_TARBALL)
    _refused(Span(gz), 1, ZLIB_WINDOW_BITS_ZLIB, "corrupt")


def test_bad_window_bits_are_refused() raises:
    var raised = False
    try:
        _ = ZlibInflater(99)
    except e:
        raised = True
        assert_true("window_bits=99" in String(e), String(e))
    assert_true(raised, "window_bits 99 is no framing")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
