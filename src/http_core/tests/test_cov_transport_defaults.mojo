# =============================================================================
# src/http_core/tests/test_cov_transport_defaults.mojo
# =============================================================================
#
# The parts of the transport seam that a conformer inherits or a test drives
# through the scripted fake:
#
#   * IoStream.unread, the trait's default: an empty pushback is a no-op and a
#     non-empty one raises, naming the byte count, because a conformer with no
#     pushback buffer must make its caller close the connection;
#   * IoStream.wire_bytes_moved, the trait's default: no wire progress is seen,
#     so two samples are equal;
#   * Pending.from_token / Pending.token: the token comes back as given;
#   * ScriptedStream.advance_clock_on_read: a read that answers Pending moves
#     the shared clock by the pending step, a read that delivers bytes by the
#     data step, an EOF by nothing, and a stream without a cell moves nothing;
#   * ScriptedConnector.ignores_dial_address: a connector with no socket says
#     so.
# =============================================================================

from std.memory import ArcPointer
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.runtime.runtime import PerCoreAsyncRuntime
from async_rt.runtime.runtime_trait import Runtime

from http_core.transport.io_stream import (
    IoStream,
    NEGOTIATED_HTTP_1_1,
    Pending,
    StreamIo,
)
from http_core.transport.scripted import ScriptedConnector, ScriptedStream

comptime RT = PerCoreAsyncRuntime[NoopSink]


def _reactor() raises -> Reactor[NoopSink]:
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK)


struct _BareStream(IoStream):
    """A conformer that implements only the required methods, so `unread`
    and `has_buffered_readable` are the trait's defaults."""

    def __init__(out self):
        pass

    def try_read[
        RT: Runtime, o: Origin[mut=True]
    ](
        mut self, mut reactor: Reactor[RT.Sink], dst: Span[UInt8, o]
    ) raises -> StreamIo:
        return StreamIo.eof()

    def try_write[
        RT: Runtime
    ](
        mut self, mut reactor: Reactor[RT.Sink], src: Span[UInt8, _]
    ) raises -> StreamIo:
        return StreamIo.ready(Int64(src.__len__()))

    def close(var self):
        pass

    def negotiated_protocol(self) -> UInt8:
        return NEGOTIATED_HTTP_1_1

    def fd(self) -> Int32:
        return Int32(-1)


def test_default_unread_of_nothing_is_a_no_op() raises:
    var s = _BareStream()
    var empty = List[UInt8]()
    s.unread(Span(empty))
    assert_false(s.has_buffered_readable())


def test_default_wire_progress_is_a_constant_zero() raises:
    var s = _BareStream()
    assert_equal(s.wire_bytes_moved(), 0)
    assert_equal(s.wire_bytes_moved(), s.wire_bytes_moved())


def test_default_unread_of_bytes_raises_so_the_connection_is_not_cached() raises:
    var s = _BareStream()
    var bytes = List[UInt8](length=3, fill=UInt8(7))
    var message = String("")
    try:
        s.unread(Span(bytes))
    except e:
        message = String(e)
    assert_equal(
        message,
        String(
            "IoStream.unread: this conformer holds no pushback buffer, so the"
            " 3 byte(s) read past the message boundary cannot be returned to"
            " the connection. The connection must be CLOSED, not cached for"
            " reuse."
        ),
    )


def test_pending_keeps_the_token_it_was_made_from() raises:
    var p = Pending.from_token(UInt64(0xABCDEF0123))
    assert_equal(Pending.token(p), UInt64(0xABCDEF0123))
    var zero = Pending.from_token(UInt64(0))
    assert_equal(Pending.token(zero), UInt64(0))


def _read(
    mut s: ScriptedStream, mut r: Reactor[NoopSink], cap: Int
) raises -> StreamIo:
    var buf = List[UInt8](length=cap, fill=UInt8(0))
    return s.try_read[RT](reactor=r, dst=Span[UInt8](buf))


def test_scripted_clock_advances_by_the_step_of_each_kind_of_read() raises:
    var cell = ArcPointer[Int](100)
    var s = ScriptedStream.from_read_script(List[UInt8](length=4, fill=UInt8(1)))
    s.advance_clock_on_read(cell, 10, 3)
    s.queue_read_pending(2)
    var r = _reactor()
    assert_true(_read(s, r, 2).is_pending())
    assert_equal(cell[], 110)
    assert_true(_read(s, r, 2).is_pending())
    assert_equal(cell[], 120)
    var a = _read(s, r, 2)
    assert_true(a.is_ready())
    assert_equal(cell[], 123)
    assert_true(_read(s, r, 2).is_ready())
    assert_equal(cell[], 126)
    assert_true(_read(s, r, 2).is_eof())
    assert_equal(cell[], 126)


def test_scripted_clock_steps_default_to_nothing_for_data() raises:
    var cell = ArcPointer[Int](0)
    var s = ScriptedStream.from_read_script(List[UInt8](length=2, fill=UInt8(1)))
    s.advance_clock_on_read(cell, 5)
    s.set_pending_after_script(1)
    var r = _reactor()
    assert_true(_read(s, r, 8).is_ready())
    assert_equal(cell[], 0)
    assert_true(_read(s, r, 8).is_pending())
    assert_equal(cell[], 5)
    assert_true(_read(s, r, 8).is_eof())
    assert_equal(cell[], 5)


def test_scripted_stream_without_a_clock_leaves_every_cell_alone() raises:
    var cell = ArcPointer[Int](42)
    var s = ScriptedStream.from_read_script(List[UInt8](length=2, fill=UInt8(1)))
    s.queue_read_pending(1)
    var r = _reactor()
    assert_true(_read(s, r, 8).is_pending())
    assert_true(_read(s, r, 8).is_ready())
    assert_equal(cell[], 42)


def test_scripted_connector_ignores_the_dial_address() raises:
    var c = ScriptedConnector()
    assert_true(c.ignores_dial_address())


def main() raises:
    test_default_unread_of_nothing_is_a_no_op()
    test_default_unread_of_bytes_raises_so_the_connection_is_not_cached()
    test_default_wire_progress_is_a_constant_zero()
    test_pending_keeps_the_token_it_was_made_from()
    test_scripted_clock_advances_by_the_step_of_each_kind_of_read()
    test_scripted_clock_steps_default_to_nothing_for_data()
    test_scripted_stream_without_a_clock_leaves_every_cell_alone()
    test_scripted_connector_ignores_the_dial_address()
