# =============================================================================
# src/http_client/tests/test_body_pieces.mojo
# =============================================================================
# A response body read in pieces (body_pieces.mojo): `BodyPieceReader` over a
# `RecvRingBody` on a `ScriptedStream`, into a `BodyPieceWindow` of a fixed
# number of fixed-size pieces. No socket.
#
# Rows: a Content-Length, a chunked and a read-until-close body, each larger
# than the body's own response cap, pass whole in pieces of the window's size
# (the cap still refuses the same body read whole); at most N pieces are held
# at once, and asking for one more is refused by name without losing a byte;
# reads that wait (Pending) lose nothing; an empty body gives no piece; a
# short body, a cancelled read and a passed deadline raise and give the piece
# being filled back; a body with no deadline is refused; the window refuses a
# size of zero, a piece it did not lend and a piece of another size.
# =============================================================================

from std.memory import ArcPointer
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_false, assert_raises, assert_true

from async_rt.cancellation.token import CancellationToken
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.runtime import PerCoreAsyncRuntime
from clock import now_ns

from http_client.body_pieces import (
    BODY_PIECES_NO_TOTAL_CAP,
    BodyPiece,
    BodyPieceReader,
    BodyPieceWindow,
)
from http_client.response_body import RecvRingBody, collect_body
from http_core.transport.scripted import ScriptedStream


comptime _RT = PerCoreAsyncRuntime[NoopSink]
comptime _CAP = 64 * 1024
"""The response cap every body here is built with: smaller than each body
that passes in pieces."""


def _reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


def _pattern(n: Int) -> List[UInt8]:
    """`n` bytes that are not periodic in any piece size used here."""
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(UInt8((i * 7 + i // 251) % 256))
    return out^


def _text(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _stamp(mut body: RecvRingBody[ScriptedStream]):
    """The deadline the driver stamps on every body it builds: ten minutes
    from now. The rows here check bytes, never time."""
    body.set_deadline_us(Int(now_ns() // UInt64(1000)) + 600_000_000)


def _cl_body(var wire: List[UInt8], cl: Int) -> RecvRingBody[ScriptedStream]:
    var body = RecvRingBody[ScriptedStream].new_content_length(
        ScriptedStream.from_read_script(wire^),
        cl_total=cl,
        pre_body_bytes=List[UInt8](),
        max_body_bytes=_CAP,
    )
    _stamp(body)
    return body^


def _chunked_wire(data: List[UInt8], chunk: Int) -> List[UInt8]:
    """`data` as a chunked body, `chunk` bytes per chunk, then the last chunk."""
    var out = List[UInt8]()
    var at = 0
    while at < len(data):
        var n = min(chunk, len(data) - at)
        out.extend(Span(hex(n, prefix="").as_bytes()))
        out.extend(Span("\r\n".as_bytes()))
        out.extend(Span(data)[at : at + n])
        out.extend(Span("\r\n".as_bytes()))
        at += n
    out.extend(Span("0\r\n\r\n".as_bytes()))
    return out^


def _read_all(
    mut reader: BodyPieceReader[ScriptedStream],
    mut window: BodyPieceWindow,
    mut sizes: List[Int],
) raises -> List[UInt8]:
    """Every piece's bytes in order, each piece given back before the next
    is read; `sizes` gets each piece's length."""
    var reactor = _reactor()
    var tok = CancellationToken.never()
    var out = List[UInt8]()
    while True:
        var got = reader.next_piece[_RT](window, reactor, tok)
        if not got:
            break
        var piece = got.take()
        assert_true(window.held() <= window.pieces())
        sizes.append(len(piece))
        out.extend(piece.bytes())
        window.give_back(piece^)
    return out^


def test_a_content_length_body_larger_than_the_cap_passes_in_pieces() raises:
    var data = _pattern(300_000)
    # The cap is real: the same body read whole is refused.
    var whole = _cl_body(data.copy(), len(data))
    var reactor = _reactor()
    var tok = CancellationToken.never()
    with assert_raises(contains="BODY_TOO_LARGE"):
        _ = collect_body[_RT, ScriptedStream](whole, reactor, tok)

    var window = BodyPieceWindow(pieces=3, piece_bytes=16_384)
    var reader = BodyPieceReader(_cl_body(data.copy(), len(data)))
    var sizes = List[Int]()
    var got = _read_all(reader, window, sizes)
    assert_true(got == data)
    assert_equal(reader.delivered_bytes(), 300_000)
    # Every piece is full but the last: 18 of 16 KiB and one of 5,088 bytes.
    assert_equal(len(sizes), 19)
    for i in range(18):
        assert_equal(sizes[i], 16_384)
    assert_equal(sizes[18], 300_000 - 18 * 16_384)
    assert_equal(window.held(), 0)


def test_a_chunked_body_larger_than_the_cap_passes_in_pieces() raises:
    var data = _pattern(70_000)
    var stream = ScriptedStream.from_read_script(_chunked_wire(data, 7_000))
    # Reads end inside chunk-size lines and CRLFs too.
    stream.set_max_read_per_call(997)
    var body = RecvRingBody[ScriptedStream].new_chunked(
        stream^, pre_body_bytes=List[UInt8](), max_body_bytes=32 * 1024
    )
    _stamp(body)
    var window = BodyPieceWindow(pieces=2, piece_bytes=10_000)
    var reader = BodyPieceReader(body^)
    var sizes = List[Int]()
    var got = _read_all(reader, window, sizes)
    assert_true(got == data)
    assert_equal(len(sizes), 7)
    for i in range(7):
        assert_equal(sizes[i], 10_000)


def test_a_body_read_until_close_larger_than_the_cap_passes_in_pieces() raises:
    var data = _pattern(100_000)
    var body = RecvRingBody[ScriptedStream].new_read_until_eof(
        ScriptedStream.from_read_script(data.copy()),
        pre_body_bytes=List[UInt8](),
        max_body_bytes=_CAP,
    )
    _stamp(body)
    var window = BodyPieceWindow(pieces=1, piece_bytes=30_000)
    var reader = BodyPieceReader(body^)
    var sizes = List[Int]()
    var got = _read_all(reader, window, sizes)
    assert_true(got == data)
    assert_equal(len(sizes), 4)
    assert_equal(sizes[3], 10_000)


def test_at_most_n_pieces_are_held_at_once() raises:
    var data = _pattern(10_000)
    var window = BodyPieceWindow(pieces=3, piece_bytes=1_000)
    var reader = BodyPieceReader(_cl_body(data.copy(), len(data)))
    var reactor = _reactor()
    var tok = CancellationToken.never()
    var p1_got = reader.next_piece[_RT](window, reactor, tok)
    var p1 = p1_got.take()
    var p2_got = reader.next_piece[_RT](window, reactor, tok)
    var p2 = p2_got.take()
    var p3_got = reader.next_piece[_RT](window, reactor, tok)
    var p3 = p3_got.take()
    assert_equal(window.held(), 3)
    # A fourth is refused, by name, and nothing is read for it.
    with assert_raises(
        contains=(
            "all 3 pieces of the body window are held: give one back"
            " before reading the next"
        )
    ):
        _ = reader.next_piece[_RT](window, reactor, tok)
    assert_equal(window.held(), 3)
    assert_equal(reader.delivered_bytes(), 3_000)
    # Giving one back lets the next piece through; no byte was lost.
    var out = List[UInt8]()
    out.extend(p1.bytes())
    out.extend(p2.bytes())
    out.extend(p3.bytes())
    window.give_back(p1^)
    var sizes = List[Int]()
    out.extend(_read_all(reader, window, sizes))
    assert_equal(window.held(), 2)
    window.give_back(p2^)
    window.give_back(p3^)
    assert_equal(window.held(), 0)
    assert_true(out == data)
    assert_equal(len(sizes), 7)


def test_reads_that_wait_lose_nothing() raises:
    var data = _pattern(5_000)
    var stream = ScriptedStream.from_read_script(data.copy())
    stream.set_max_read_per_call(700)
    # More waits in a row than the reader spins through before it parks.
    stream.queue_read_pending(9)
    stream.queue_pending_at(2_100, 9)
    var body = RecvRingBody[ScriptedStream].new_content_length(
        stream^, cl_total=5_000, pre_body_bytes=List[UInt8](), max_body_bytes=_CAP
    )
    _stamp(body)
    var window = BodyPieceWindow(pieces=2, piece_bytes=2_048)
    var reader = BodyPieceReader(body^)
    var sizes = List[Int]()
    assert_true(_read_all(reader, window, sizes) == data)
    assert_equal(len(sizes), 3)


def test_an_empty_body_gives_no_piece() raises:
    var body = RecvRingBody[ScriptedStream].new_empty(ScriptedStream.empty())
    _stamp(body)
    var window = BodyPieceWindow(pieces=1, piece_bytes=8)
    var reader = BodyPieceReader(body^)
    var reactor = _reactor()
    var tok = CancellationToken.never()
    assert_false(reader.next_piece[_RT](window, reactor, tok))
    assert_equal(window.held(), 0)
    # And again: the end is where the body stays.
    assert_false(reader.next_piece[_RT](window, reactor, tok))
    assert_equal(reader.delivered_bytes(), 0)


def test_a_short_body_raises_and_gives_its_piece_back() raises:
    # 100 bytes promised, 30 sent, then the peer closes.
    var reader = BodyPieceReader(_cl_body(_pattern(30), 100))
    var window = BodyPieceWindow(pieces=1, piece_bytes=64)
    var reactor = _reactor()
    var tok = CancellationToken.never()
    with assert_raises(contains="HttpError[EOF_MID_RESPONSE"):
        _ = reader.next_piece[_RT](window, reactor, tok)
    assert_equal(window.held(), 0)
    # The failure stays: a second read raises the same, and reads nothing.
    with assert_raises(contains="HttpError[EOF_MID_RESPONSE"):
        _ = reader.next_piece[_RT](window, reactor, tok)
    assert_equal(window.held(), 0)
    assert_equal(reader.delivered_bytes(), 0)


def test_a_cancelled_read_raises_and_gives_its_piece_back() raises:
    var reader = BodyPieceReader(_cl_body(_pattern(100), 100))
    var window = BodyPieceWindow(pieces=1, piece_bytes=64)
    var reactor = _reactor()
    var tok = CancellationToken.new()
    tok.cancel(String("stop"))
    with assert_raises(contains="HttpError[CANCELLED]"):
        _ = reader.next_piece[_RT](window, reactor, tok)
    assert_equal(window.held(), 0)


def test_a_passed_deadline_raises_and_gives_its_piece_back() raises:
    # The body's deadline is read from a clock the test holds; it is past
    # before the first read, so the body raises (it sends no error frame).
    var body = RecvRingBody[ScriptedStream].new_content_length(
        ScriptedStream.from_read_script(_pattern(100)),
        cl_total=100,
        pre_body_bytes=List[UInt8](),
        max_body_bytes=_CAP,
    )
    var clock = ArcPointer(1_000)
    body.set_test_clock(Optional[ArcPointer[Int]](clock))
    body.set_deadline_us(100)
    var reader = BodyPieceReader(body^)
    var window = BodyPieceWindow(pieces=1, piece_bytes=64)
    var reactor = _reactor()
    var tok = CancellationToken.never()
    with assert_raises(contains="HttpError[TIMEOUT]"):
        _ = reader.next_piece[_RT](window, reactor, tok)
    assert_equal(window.held(), 0)
    # The failure stays the answer, and the window keeps every piece.
    with assert_raises(contains="HttpError[TIMEOUT]"):
        _ = reader.next_piece[_RT](window, reactor, tok)
    assert_equal(window.held(), 0)


def test_a_body_with_no_deadline_is_refused() raises:
    var body = RecvRingBody[ScriptedStream].new_content_length(
        ScriptedStream.from_read_script(_text("abc")),
        cl_total=3,
        pre_body_bytes=List[UInt8](),
        max_body_bytes=_CAP,
    )
    with assert_raises(
        contains="a response body with no deadline is not read in pieces"
    ):
        _ = BodyPieceReader(body^)


def test_the_reader_lifts_the_cap_it_was_given() raises:
    # A chunked body whose single chunk is larger than the cap the body was
    # built with: the reader's cap, not the body's, is the one that holds.
    var data = _pattern(40_000)
    var body = RecvRingBody[ScriptedStream].new_chunked(
        ScriptedStream.from_read_script(_chunked_wire(data, 40_000)),
        pre_body_bytes=List[UInt8](),
        max_body_bytes=1_000,
    )
    _stamp(body)
    var window = BodyPieceWindow(pieces=1, piece_bytes=16_384)
    var reader = BodyPieceReader(body^)
    var sizes = List[Int]()
    assert_true(_read_all(reader, window, sizes) == data)
    assert_true(BODY_PIECES_NO_TOTAL_CAP > 1 << 60)


def test_the_window_refusals() raises:
    with assert_raises(contains="a body window holds at least one piece"):
        _ = BodyPieceWindow(pieces=0, piece_bytes=8)
    with assert_raises(contains="a body window's pieces hold at least one byte"):
        _ = BodyPieceWindow(pieces=1, piece_bytes=0)

    var a = BodyPieceWindow(pieces=2, piece_bytes=20)
    assert_equal(a.pieces(), 2)
    assert_equal(a.piece_bytes(), 20)
    var b = BodyPieceWindow(pieces=1, piece_bytes=10)
    var reactor = _reactor()
    var tok = CancellationToken.never()

    # A piece of `b` given to `a`, which lent none: refused.
    var rb = BodyPieceReader(_cl_body(_pattern(10), 10))
    var piece_b_got = rb.next_piece[_RT](b, reactor, tok)
    var piece_b = piece_b_got.take()
    assert_equal(len(piece_b), 10)
    with assert_raises(contains="no piece of this body window is held"):
        a.give_back(piece_b^)
    assert_equal(a.held(), 0)

    # A piece of `b` given to `a` while `a` lends one: refused by its size.
    var ra = BodyPieceReader(_cl_body(_pattern(20), 20))
    var piece_a_got = ra.next_piece[_RT](a, reactor, tok)
    var piece_a = piece_a_got.take()
    var rb2 = BodyPieceReader(_cl_body(_pattern(10), 10))
    var b2 = BodyPieceWindow(pieces=1, piece_bytes=10)
    var other_got = rb2.next_piece[_RT](b2, reactor, tok)
    var other = other_got.take()
    with assert_raises(
        contains="a piece of 10 bytes is not one of this window's 20-byte pieces"
    ):
        a.give_back(other^)
    assert_equal(a.held(), 1)
    a.give_back(piece_a^)
    assert_equal(a.held(), 0)


def main() raises:
    test_a_content_length_body_larger_than_the_cap_passes_in_pieces()
    test_a_chunked_body_larger_than_the_cap_passes_in_pieces()
    test_a_body_read_until_close_larger_than_the_cap_passes_in_pieces()
    test_at_most_n_pieces_are_held_at_once()
    test_reads_that_wait_lose_nothing()
    test_an_empty_body_gives_no_piece()
    test_a_short_body_raises_and_gives_its_piece_back()
    test_a_cancelled_read_raises_and_gives_its_piece_back()
    test_a_passed_deadline_raises_and_gives_its_piece_back()
    test_a_body_with_no_deadline_is_refused()
    test_the_reader_lifts_the_cap_it_was_given()
    test_the_window_refusals()
