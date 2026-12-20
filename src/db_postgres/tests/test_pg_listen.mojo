"""db_postgres.wire: LISTEN and NOTIFY (`PgListener`, `pg_notify`,
`pg_notification`), against a fake server.

A loopback TCP connection on a kernel-chosen port (port 0) carries a real
TLS 1.3 session: the server end is an in-process s2n connection holding
http_core's throwaway leaf certificate, the client end is the PgConnection a
`PgListener` is handed. The fake server writes each reply before the call
that reads it; the tests read what the client sent back off the server end.

What each test holds:

  1. A notice reaches the listener: `listen_on` sends one Query holding
     every channel's LISTEN (a quoted identifier, `"` doubled) and answers
     LISTENING; a NotificationResponse the server sends is handed out by
     `next` as NOTICE with its process id, channel and payload, after the
     LISTENs ran again on the same connection; a round with no notice is
     QUIET.
  2. A reconnect listens again: a connection the server closes is LOST and
     dropped; `next` with no connection is LOST and names `listen_on`; the
     next connection handed in gets every channel's LISTEN again and answers
     LISTENING. A connection handed in while one is held replaces it, and the
     old one is closed (the server reads close_notify).
  3. Notices of one reply come out in order, the second without touching
     the connection; a notice already read behind the last ReadyForQuery is
     handed out without waiting on the socket.
  4. An ErrorResponse to the LISTENs, or a malformed notice, is LOST with
     what failed, and the connection is dropped.
  5. The queue is bounded: PG_LISTEN_PENDING_CAP notices of one round are
     all handed out in order; one more is dropped, and the listener answers
     LISTENING (look again) in place of the notices it kept.
  6. `pg_notify` sends every channel and payload in one statement, as two
     text[] parameters; lists of different lengths are refused and none
     sends nothing.
  7. A round is bounded: a reply that does not reach ReadyForQuery within
     one message per channel plus four full queues is LOST.
  8. The listener's config keeps the startup options of the one it was
     given and leaves off its time limits and synchronous_commit check.
  9. `pg_notification` reads a notice and refuses a body that ends in its
     process id, channel or payload; `pg_listen_sql` quotes each channel;
     a listener with no channel, an empty one or one holding NUL is refused.
"""

from std.pathlib import Path
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.reactor.socket_setup import close_fd, wait_readable
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from http_core.tls import (
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
    TlsConnection,
    tls_init,
)

from db_postgres.wire.connection import PgConnection
from db_postgres.wire.pg_config import PgConfig, PgSite, PgTlsMode
from db_postgres.wire.pg_listen import (
    PgListener,
    PgNotice,
    PG_HEARD_LISTENING,
    PG_HEARD_LOST,
    PG_HEARD_NOTICE,
    PG_HEARD_QUIET,
    PG_LISTEN_PENDING_CAP,
    pg_listen_sql,
    pg_notification,
    pg_notify,
)
from db_postgres.wire.pg_session import pg_session_sql
from db_postgres.wire.pg_tls import PgReactorStream
from db_postgres.wire.pg_types import PgValue
from db_postgres.wire.pgwire import (
    BackendMessage,
    encode_bind,
    encode_close_statement,
    encode_describe_statement,
    encode_execute,
    encode_parse,
    encode_query,
    encode_sync,
    put_i16_be,
    put_i32_be,
)

comptime BRT = BlockingRuntime[NoopSink]
comptime NOTIFY_SQL = (
    "SELECT pg_notify(c, p) FROM unnest($1::text[], $2::text[]) AS n(c, p)"
)


# -----------------------------------------------------------------------------
# The in-process TLS session
# -----------------------------------------------------------------------------
def _tcp_pair() raises -> Tuple[Int32, Int32]:
    """A connected loopback TCP pair on a kernel-chosen port (port 0):
    (accepted end, connecting end). The caller owns both fds."""
    var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var listener = TcpListener.bind_loopback(port=UInt16(0), backlog=Int32(1))
    var client = TcpStream.connect_loopback[NoopSink](
        reactor, listener.local_port()
    )
    var server = listener.accept[NoopSink](reactor)
    var pair = (server.release_fd(), client.release_fd())
    _ = rt^
    return pair


def _handshake(mut server: TlsConnection, mut client: TlsConnection) raises:
    """Alternate the two handshakes until both are DONE."""
    var sv_done = False
    var cl_done = False
    for _ in range(256):
        var sv_wait = Int32(-1)
        var cl_wait = Int32(-1)
        if not sv_done:
            var o = server.handshake()
            assert_true(o != TLS_OUTCOME_ERROR, "server handshake")
            sv_done = o == TLS_OUTCOME_DONE
            if o == TLS_OUTCOME_BLOCKED_ON_READ:
                sv_wait = server.fd()
        if not cl_done:
            var o = client.handshake()
            assert_true(o != TLS_OUTCOME_ERROR, "client handshake")
            cl_done = o == TLS_OUTCOME_DONE
            if o == TLS_OUTCOME_BLOCKED_ON_READ:
                cl_wait = client.fd()
        if sv_done and cl_done:
            return
        if (sv_done or sv_wait >= 0) and (cl_done or cl_wait >= 0):
            _ = wait_readable(sv_wait, cl_wait, -1)
    assert_true(False, "handshake did not finish in 256 rounds")


def _site() -> PgSite:
    return PgSite.of(
        String("localhost"), UInt16(5432), String("crm"), PgTlsMode.verify_full()
    )


struct _Rig(Movable):
    """The server half of one TLS session, and a PgConnection owning the
    client half (taken by the test)."""

    var server_config: TlsConfig
    var server: TlsConnection
    var server_fd: Int32
    var conn: Optional[PgConnection]

    def __init__(out self) raises:
        tls_init()
        var fds = _tcp_pair()
        var server_config = TlsConfig()
        server_config.load_cert(
            Path("src/http_core/tests/fixtures/tls/leaf_cert.pem").read_text(),
            Path("src/http_core/tests/fixtures/tls/leaf_key.pem").read_text(),
        )
        var server = TlsConnection(server_config)
        server.bind_fd(fds[0])
        var client_config = TlsConfig()
        client_config.wipe_trust()
        client_config.disable_verify()
        var client = TlsConnection.new_client(client_config)
        client.bind_fd(fds[1])
        client.set_server_name(String("localhost"))
        _handshake(server, client)
        self.conn = Optional[PgConnection](
            PgConnection(
                PgReactorStream(client_config^, client^, TcpStream(fds[1])),
                _site(),
            )
        )
        self.server_config = server_config^
        self.server = server^
        self.server_fd = fds[0]


def _done(var rig: _Rig):
    var fd = rig.server_fd
    if rig.conn:
        rig.conn.value().close()
    _ = rig^
    close_fd(fd)


def _send(mut server: TlsConnection, data: List[UInt8]) raises:
    var off = 0
    for _ in range(256):
        if off == len(data):
            return
        var res = server.send(Span[UInt8](data)[off : len(data)])
        assert_true(res[0] != TLS_OUTCOME_ERROR, "server send")
        if res[1] > 0:
            off += res[1]
    assert_equal(off, len(data), "server send did not finish")


def _recv_all(mut server: TlsConnection) raises -> List[UInt8]:
    """Every plaintext byte the client has sent so far."""
    var out = List[UInt8]()
    for _ in range(4096):
        var buf = List[UInt8](capacity=65536)
        var res = server.recv(buf, 65536)
        if res[0] != TLS_OUTCOME_DONE or res[1] <= 0:
            return out^
        for i in range(res[1]):
            out.append(buf[i])
    return out^


def _recv_at_least(mut rig: _Rig, n: Int) raises -> List[UInt8]:
    """What the client sent, read until there are at least `n` bytes: its
    messages may sit in several TLS records, and a record the client has
    written need not be readable on the server end yet when the client's
    call returns (on macOS loopback it can arrive a moment later). Read one
    round at a time with a wait on the socket between rounds (at most 64
    rounds)."""
    var out = _recv_all(rig.server)
    for _ in range(64):
        if len(out) >= n:
            return out^
        _ = wait_readable(rig.server_fd, Int32(-1), -1)
        for b in _recv_all(rig.server):
            out.append(b)
    return out^


def _recv_waiting(
    mut rig: _Rig, mut buf: List[UInt8], capacity: Int
) raises -> Tuple[UInt8, Int]:
    """One receive on the server end, waiting on the socket while it would
    block (at most 64 waits): what the client sent may arrive after its call
    returned."""
    for _ in range(64):
        var res = rig.server.recv(buf, capacity)
        if res[0] != TLS_OUTCOME_BLOCKED_ON_READ:
            return res
        _ = wait_readable(rig.server_fd, Int32(-1), -1)
    return rig.server.recv(buf, capacity)


def _assert_bytes(got: List[UInt8], want: List[UInt8], what: String) raises:
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        assert_equal(Int(got[i]), Int(want[i]), what + ": byte " + String(i))


def _config_at(port: UInt16) -> PgConfig:
    return PgConfig(
        String("127.0.0.1"), port, String("app"), String("pw"), String("crm")
    )


# -----------------------------------------------------------------------------
# Backend messages
# -----------------------------------------------------------------------------
def _ascii(mut out: List[UInt8], s: String):
    for c in s.as_bytes():
        out.append(c)


def _msg(mut out: List[UInt8], t: String, body: List[UInt8]):
    out.append(t.as_bytes()[0])
    put_i32_be(out, Int32(len(body) + 4))
    for b in body:
        out.append(b)


def _cstr(s: String) -> List[UInt8]:
    var b = List[UInt8]()
    _ascii(b, s)
    b.append(0)
    return b^


def _ready(mut out: List[UInt8]):
    var z: List[UInt8] = [UInt8(ord("I"))]
    _msg(out, "Z", z)


def _listened(mut out: List[UInt8], channels: Int):
    """The reply to `channels` LISTENs: a CommandComplete each, then
    ReadyForQuery."""
    for _ in range(channels):
        _msg(out, "C", _cstr("LISTEN"))
    _ready(out)


def _notification(mut out: List[UInt8], pid: Int32, channel: String, payload: String):
    var b = List[UInt8]()
    put_i32_be(b, pid)
    _ascii(b, channel)
    b.append(0)
    _ascii(b, payload)
    b.append(0)
    _msg(out, "A", b)


def _error(mut out: List[UInt8], code: String, message: String):
    var b = List[UInt8]()
    b.append(UInt8(ord("S")))
    _ascii(b, "ERROR")
    b.append(0)
    b.append(UInt8(ord("C")))
    _ascii(b, code)
    b.append(0)
    b.append(UInt8(ord("M")))
    _ascii(b, message)
    b.append(0)
    b.append(0)
    _msg(out, "E", b)


def _channels() -> List[String]:
    var c = List[String]()
    c.append(String("jobs"))
    c.append(String('we"ird'))
    return c^


def _listen_query() -> List[UInt8]:
    """The Query a listener on `_channels()` sends, spelled out."""
    return encode_query(String('LISTEN "jobs";LISTEN "we""ird";'))


def _listening(mut rig: _Rig, mut listener: PgListener, mut rt: BRT) raises:
    """Hand the rig's connection to `listener` and check it listened."""
    var reply = List[UInt8]()
    _listened(reply, 2)
    _send(rig.server, reply)
    var heard = listener.listen_on[BRT](rt.reactor(), rig.conn.take())
    assert_equal(Int(heard.kind), Int(PG_HEARD_LISTENING), "listen_on")
    assert_true(listener.connected(), "connected after listen_on")
    _assert_bytes(
        _recv_at_least(rig, len(_listen_query())),
        _listen_query(),
        "the LISTENs",
    )


def _new_rt() raises -> BRT:
    return BRT.new(NoopSink(_placeholder=UInt8(0)))


# -----------------------------------------------------------------------------
# Tests
# -----------------------------------------------------------------------------
def test_a_notice_reaches_the_listener() raises:
    var rig = _Rig()
    var rt = _new_rt()
    var listener = PgListener(_config_at(UInt16(5432)), _channels())
    assert_false(listener.connected(), "nothing connected before listen_on")
    _listening(rig, listener, rt)

    var reply = List[UInt8]()
    _notification(reply, Int32(4242), "jobs", "job-7 done")
    _listened(reply, 2)
    _send(rig.server, reply)
    var heard = listener.next[BRT](rt.reactor(), 0)
    assert_equal(Int(heard.kind), Int(PG_HEARD_NOTICE), "a notice")
    var notice = heard.notice.value().copy()
    assert_equal(Int(notice.pid), 4242, "the sender's process id")
    assert_equal(notice.channel, String("jobs"), "the channel")
    assert_equal(notice.payload, String("job-7 done"), "the payload")
    _assert_bytes(
        _recv_at_least(rig, len(_listen_query())),
        _listen_query(),
        "LISTEN again",
    )

    var quiet = List[UInt8]()
    _listened(quiet, 2)
    _send(rig.server, quiet)
    var none = listener.next[BRT](rt.reactor(), 0)
    assert_equal(Int(none.kind), Int(PG_HEARD_QUIET), "nothing heard")
    assert_true(listener.connected(), "still connected")
    _assert_bytes(
        _recv_at_least(rig, len(_listen_query())),
        _listen_query(),
        "the quiet round",
    )
    listener.close()
    assert_false(listener.connected(), "closed")
    _done(rig^)
    _ = rt^


def test_a_reconnect_listens_again() raises:
    var rig = _Rig()
    var rt = _new_rt()
    var listener = PgListener(_config_at(UInt16(5432)), _channels())
    _listening(rig, listener, rt)

    # The server ends the session (close_notify): the round finds it gone.
    _ = rig.server.shutdown()
    var lost = listener.next[BRT](rt.reactor(), 0)
    assert_equal(Int(lost.kind), Int(PG_HEARD_LOST), "a closed connection")
    assert_true(
        "connection closed by peer (EOF)" in lost.error, "the EOF: " + lost.error
    )
    assert_false(listener.connected(), "the lost connection is dropped")

    # With no connection, `next` is LOST until one is handed in.
    var unconnected = listener.next[BRT](rt.reactor(), 0)
    assert_equal(Int(unconnected.kind), Int(PG_HEARD_LOST), "no connection")
    assert_equal(
        unconnected.error,
        String("PgListener: not connected; hand a connection to listen_on"),
    )
    assert_false(listener.connected(), "still not connected")
    listener.close()
    assert_false(listener.connected(), "closing with nothing connected")

    # The connection made again listens on every channel again.
    var again = _Rig()
    _listening(again, listener, rt)
    var quiet = List[UInt8]()
    _listened(quiet, 2)
    _send(again.server, quiet)
    var heard = listener.next[BRT](rt.reactor(), 0)
    assert_equal(Int(heard.kind), Int(PG_HEARD_QUIET), "the new session")

    # A connection handed in while one is held replaces it; the old one is
    # closed.
    _ = _recv_at_least(again, len(_listen_query()))
    var third = _Rig()
    _listening(third, listener, rt)
    var eof = List[UInt8](capacity=16)
    var closed = _recv_waiting(again, eof, 16)
    assert_equal(Int(closed[0]), Int(TLS_OUTCOME_DONE), "close_notify read")
    assert_equal(closed[1], 0, "the replaced connection is closed")
    var quiet_too = List[UInt8]()
    _listened(quiet_too, 2)
    _send(third.server, quiet_too)
    var on_third = listener.next[BRT](rt.reactor(), 0)
    assert_equal(Int(on_third.kind), Int(PG_HEARD_QUIET), "the third session")
    _assert_bytes(
        _recv_at_least(third, len(_listen_query())),
        _listen_query(),
        "on the third",
    )
    listener.close()
    _done(third^)
    _done(again^)
    _done(rig^)
    _ = rt^


def test_notices_come_out_in_order() raises:
    var rig = _Rig()
    var rt = _new_rt()
    var listener = PgListener(_config_at(UInt16(5432)), _channels())
    _listening(rig, listener, rt)

    var reply = List[UInt8]()
    _notification(reply, Int32(1), "jobs", "first")
    _notification(reply, Int32(2), 'we"ird', "second")
    _listened(reply, 2)
    _send(rig.server, reply)
    var one = listener.next[BRT](rt.reactor(), 0)
    assert_equal(one.notice.value().payload, String("first"), "first")
    _assert_bytes(
        _recv_at_least(rig, len(_listen_query())), _listen_query(), "one round"
    )
    var two = listener.next[BRT](rt.reactor(), 0)
    assert_equal(Int(two.kind), Int(PG_HEARD_NOTICE), "second notice")
    assert_equal(two.notice.value().channel, String('we"ird'), "its channel")
    assert_equal(two.notice.value().payload, String("second"), "second")
    assert_equal(len(_recv_all(rig.server)), 0, "the second sends nothing")

    # A notice behind the round's ReadyForQuery, read with it: the next
    # round does not wait on the socket for it (an unlimited wait would
    # never end), and hands it out.
    var behind = List[UInt8]()
    _listened(behind, 2)
    _notification(behind, Int32(3), "jobs", "behind")
    _listened(behind, 2)
    _send(rig.server, behind)
    var quiet = listener.next[BRT](rt.reactor(), 0)
    assert_equal(Int(quiet.kind), Int(PG_HEARD_QUIET), "the round itself")
    var late = listener.next[BRT](rt.reactor(), -1)
    assert_equal(Int(late.kind), Int(PG_HEARD_NOTICE), "the buffered notice")
    assert_equal(late.notice.value().payload, String("behind"), "its payload")
    listener.close()
    _done(rig^)
    _ = rt^


def test_an_error_or_a_malformed_notice_is_lost() raises:
    var rig = _Rig()
    var rt = _new_rt()
    var listener = PgListener(_config_at(UInt16(5432)), _channels())
    var refused = List[UInt8]()
    _error(refused, "42501", "permission denied")
    _ready(refused)
    _send(rig.server, refused)
    var heard = listener.listen_on[BRT](rt.reactor(), rig.conn.take())
    assert_equal(Int(heard.kind), Int(PG_HEARD_LOST), "LISTEN refused")
    assert_equal(
        heard.error, String("PgError[ERROR 42501]: permission denied")
    )
    assert_false(listener.connected(), "dropped")
    _done(rig^)

    var bad = _Rig()
    _listening(bad, listener, rt)
    var reply = List[UInt8]()
    var body = List[UInt8]()
    put_i32_be(body, Int32(9))
    _ascii(body, "jobs")  # no NUL: the body ends in the channel
    _msg(reply, "A", body)
    _listened(reply, 2)
    _send(bad.server, reply)
    var malformed = listener.next[BRT](rt.reactor(), 0)
    assert_equal(Int(malformed.kind), Int(PG_HEARD_LOST), "malformed notice")
    assert_equal(
        malformed.error,
        String("pgwire: NotificationResponse truncated: in the channel"),
    )
    assert_false(listener.connected(), "dropped")
    _done(bad^)
    _ = rt^


def test_the_queue_is_bounded() raises:
    var rig = _Rig()
    var rt = _new_rt()
    var listener = PgListener(_config_at(UInt16(5432)), _channels())
    _listening(rig, listener, rt)

    # Exactly the cap: every notice is kept and handed out in order.
    var full = List[UInt8]()
    for i in range(PG_LISTEN_PENDING_CAP):
        _notification(full, Int32(i), "jobs", String(i))
    _listened(full, 2)
    _send(rig.server, full)
    for i in range(PG_LISTEN_PENDING_CAP):
        var heard = listener.next[BRT](rt.reactor(), 0)
        assert_equal(Int(heard.kind), Int(PG_HEARD_NOTICE), "kept notice")
        assert_equal(heard.notice.value().payload, String(i), "in order")
    _assert_bytes(
        _recv_at_least(rig, len(_listen_query())), _listen_query(), "one round"
    )

    # One past the cap: dropped, and LISTENING in place of the kept ones.
    var over = List[UInt8]()
    for i in range(PG_LISTEN_PENDING_CAP + 1):
        _notification(over, Int32(i), "jobs", String(i))
    _listened(over, 2)
    _send(rig.server, over)
    var missed = listener.next[BRT](rt.reactor(), 0)
    assert_equal(Int(missed.kind), Int(PG_HEARD_LISTENING), "look again")
    var quiet = List[UInt8]()
    _listened(quiet, 2)
    _send(rig.server, quiet)
    var after = listener.next[BRT](rt.reactor(), 0)
    assert_equal(Int(after.kind), Int(PG_HEARD_QUIET), "nothing kept")
    listener.close()
    _done(rig^)
    _ = rt^


def test_a_round_is_bounded() raises:
    var rig = _Rig()
    var rt = _new_rt()
    var listener = PgListener(_config_at(UInt16(5432)), _channels())
    _listening(rig, listener, rt)
    # One message per channel plus four full queues, none of them
    # ReadyForQuery: an empty NoticeResponse each.
    var cap = 2 + 4 * PG_LISTEN_PENDING_CAP
    var flood = List[UInt8]()
    var empty: List[UInt8] = [UInt8(0)]
    for _ in range(cap):
        _msg(flood, "N", empty)
    _ready(flood)
    _send(rig.server, flood)
    var heard = listener.next[BRT](rt.reactor(), 0)
    assert_equal(Int(heard.kind), Int(PG_HEARD_LOST), "a round past its cap")
    assert_equal(
        heard.error,
        String("PgListener: LISTEN did not reach ReadyForQuery in ")
        + String(cap)
        + " messages",
    )
    assert_false(listener.connected(), "dropped")
    _done(rig^)
    _ = rt^


def test_the_listener_config_keeps_only_the_startup_options() raises:
    var config = _config_at(UInt16(5432))
    config.session.application_name = String("listener-app")
    config.session.search_path = String("app_state")
    config.session.statement_timeout_ms = UInt32(30000)
    config.session.lock_timeout_ms = UInt32(5000)
    config.session.require_synchronous_commit = True
    var listener = PgListener(config.copy(), _channels())
    var kept = listener.config()
    assert_equal(kept.session.application_name.value(), String("listener-app"))
    assert_equal(kept.session.search_path.value(), String("app_state"))
    assert_false(Bool(kept.session.statement_timeout_ms), "no statement limit")
    assert_false(Bool(kept.session.lock_timeout_ms), "no lock limit")
    assert_false(
        kept.session.require_synchronous_commit, "no synchronous_commit check"
    )
    assert_equal(pg_session_sql(kept.session), String(""), "nothing to SET")
    assert_equal(kept.host, config.host, "the same database")
    assert_equal(Int(kept.port), Int(config.port))
    assert_equal(kept.database, config.database)
    assert_equal(kept.user, config.user)
    # The caller's config is not changed.
    assert_equal(Int(config.session.statement_timeout_ms.value()), 30000)


def test_pg_notify_sends_one_statement() raises:
    var rig = _Rig()
    var rt = _new_rt()
    var channels = _channels()
    var payloads = List[String]()
    payloads.append(String("a,b"))
    payloads.append(String('{"k": 1}'))

    var reply = List[UInt8]()
    _msg(reply, "1", List[UInt8]())
    var params = List[UInt8]()
    put_i16_be(params, Int16(2))
    put_i32_be(params, Int32(1009))
    put_i32_be(params, Int32(1009))
    _msg(reply, "t", params)
    var desc = List[UInt8]()
    put_i16_be(desc, Int16(1))
    _ascii(desc, "pg_notify")
    desc.append(0)
    put_i32_be(desc, Int32(0))
    put_i16_be(desc, Int16(0))
    put_i32_be(desc, Int32(2278))  # void
    put_i16_be(desc, Int16(4))
    put_i32_be(desc, Int32(-1))
    put_i16_be(desc, Int16(1))
    _msg(reply, "T", desc)
    _ready(reply)
    _msg(reply, "2", List[UInt8]())
    var row = List[UInt8]()
    put_i16_be(row, Int16(1))
    put_i32_be(row, Int32(0))
    _msg(reply, "D", row)
    _msg(reply, "D", row)
    _msg(reply, "C", _cstr("SELECT 2"))
    _ready(reply)
    _msg(reply, "3", List[UInt8]())
    _ready(reply)
    _send(rig.server, reply)

    var conn = rig.conn.take()
    pg_notify[BRT](conn, rt.reactor(), channels, payloads)

    var name = String("komira_pg_stmt_1")
    var want = List[UInt8]()
    for b in encode_parse(name, String(NOTIFY_SQL), List[UInt32]()):
        want.append(b)
    for b in encode_describe_statement(name):
        want.append(b)
    for b in encode_sync():
        want.append(b)
    var formats = List[Int16]()
    formats.append(Int16(1))
    formats.append(Int16(1))
    var data = List[UInt8]()
    var offsets = List[Int]()
    offsets.append(0)
    for b in PgValue.text_array(channels).binary_body():
        data.append(b)
    offsets.append(len(data))
    for b in PgValue.text_array(payloads).binary_body():
        data.append(b)
    offsets.append(len(data))
    var nulls = List[Bool]()
    nulls.append(False)
    nulls.append(False)
    for b in encode_bind(String(""), name, formats, data, offsets, nulls, True):
        want.append(b)
    for b in encode_execute(String(""), Int32(0)):
        want.append(b)
    for b in encode_sync():
        want.append(b)
    for b in encode_close_statement(name):
        want.append(b)
    for b in encode_sync():
        want.append(b)
    _assert_bytes(_recv_at_least(rig, len(want)), want, "the notify statement")

    var refused = String("")
    var one = List[String]()
    one.append(String("jobs"))
    try:
        pg_notify[BRT](conn, rt.reactor(), one, List[String]())
    except e:
        refused = String(e)
    assert_equal(refused, String("pg_notify: 1 channels and 0 payloads"))
    pg_notify[BRT](conn, rt.reactor(), List[String](), List[String]())
    assert_equal(len(_recv_all(rig.server)), 0, "nothing sent")
    assert_false(conn.closed(), "the session is still open")
    conn.close()
    _done(rig^)
    _ = rt^


def test_notification_parsing_and_listener_names() raises:
    var body = List[UInt8]()
    put_i32_be(body, Int32(-7))
    _ascii(body, "ch")
    body.append(0)
    body.append(0)  # an empty payload
    var notice = pg_notification(BackendMessage(UInt8(ord("A")), body^))
    assert_equal(Int(notice.pid), -7, "pid")
    assert_equal(notice.channel, String("ch"), "channel")
    assert_equal(notice.payload, String(""), "empty payload")

    # Bodies that end early: in the process id, in the channel (no NUL
    # after it), in the payload (no NUL after it).
    var cases = List[String]()
    cases.append(String("ab"))
    cases.append(String("ch"))
    cases.append(String("ch") + chr(0) + String("pay"))
    var wants = List[String]()
    wants.append(String("no process id"))
    wants.append(String("in the channel"))
    wants.append(String("in the payload"))
    for i in range(len(cases)):
        var b = List[UInt8]()
        if i > 0:
            put_i32_be(b, Int32(1))
        _ascii(b, cases[i])
        var raised = String("")
        try:
            _ = pg_notification(BackendMessage(UInt8(ord("A")), b^))
        except e:
            raised = String(e)
        assert_equal(
            raised, "pgwire: NotificationResponse truncated: " + wants[i]
        )

    assert_equal(
        pg_listen_sql(_channels()), String('LISTEN "jobs";LISTEN "we""ird";')
    )
    var refusals = List[String]()
    for i in range(3):
        var channels = List[String]()
        if i == 1:
            channels.append(String(""))
        if i == 2:
            channels.append(String("a") + chr(0) + String("b"))
        var raised = String("")
        try:
            _ = PgListener(_config_at(UInt16(5432)), channels)
        except e:
            raised = String(e)
        refusals.append(raised)
    assert_equal(refusals[0], String("PgListener: no channel to listen on"))
    assert_equal(refusals[1], String("PgListener: a channel name is empty"))
    assert_equal(
        refusals[2], String("PgListener: a channel name holds a NUL byte")
    )


def main() raises:
    test_a_notice_reaches_the_listener()
    test_a_reconnect_listens_again()
    test_notices_come_out_in_order()
    test_an_error_or_a_malformed_notice_is_lost()
    test_the_queue_is_bounded()
    test_a_round_is_bounded()
    test_the_listener_config_keeps_only_the_startup_options()
    test_pg_notify_sends_one_statement()
    test_notification_parsing_and_listener_names()
    print("test_pg_listen: passed")
