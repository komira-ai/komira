"""db_postgres.wire: what a session is opened with (`PgSessionOptions`): the
startup options, the session time limits and the `synchronous_commit` check,
against a fake server.

A loopback TCP connection on a kernel-chosen port (port 0) carries a real
TLS 1.3 session: the server end is an in-process s2n connection holding
http_core's throwaway leaf certificate, the client end is the PgConnection
under test. The fake server writes each reply before the call that reads
it; the tests read what the client sent back off the server end.

What each test holds:

  1. A statement past `statement_timeout` answers its SQLSTATE: the session
     sends `SET statement_timeout = 50; SET lock_timeout = 20` once
     authenticated; a statement the server ends at either limit raises with
     57014 or 55P03, and the session reads its next result as its own.
  2. The StartupMessage carries `application_name` and `search_path` after
     the fixed parameters, each only when set; with neither it is the
     message `encode_startup(user, database)` builds; a value holding a NUL
     byte is refused.
  3. `pg_session_sql` holds the parts asked for, in order, and is empty when
     none is: `open_session` then sends nothing.
  4. The `synchronous_commit` check passes `on` and `remote_apply` and
     refuses `off`, `local`, `remote_write` and a reply with no row, by name
     (DATABASE_SERVER_ERROR) with the value and no server text; the session
     stays at ReadyForQuery. Without the check the reply is not read for it.
  5. A session setting the server refuses raises its SQLSTATE and leaves
     the session usable.
  6. `PgConfig` opens a session with no options by default.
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
from db_postgres.wire.pg_config import (
    PgConfig,
    PgSessionOptions,
    PgSite,
    PgTlsMode,
)
from db_postgres.wire.pg_session import pg_session_sql
from db_postgres.wire.pg_tls import PgReactorStream
from db_postgres.wire.pgwire import encode_query, encode_startup, put_i16_be, put_i32_be

comptime BRT = BlockingRuntime[NoopSink]
comptime LOC = "postgres://localhost:5432/crm"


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


def _recv_at_least(
    mut server: TlsConnection, server_fd: Int32, n: Int
) raises -> List[UInt8]:
    """What the client sent, read until there are at least `n` bytes: a
    record the client has written need not be readable on the server end yet
    when the client's call returns (on macOS loopback it can arrive a moment
    later). Read one round at a time with a wait on `server_fd` between
    rounds (at most 64 rounds)."""
    var out = _recv_all(server)
    for _ in range(64):
        if len(out) >= n:
            return out^
        _ = wait_readable(server_fd, Int32(-1), -1)
        for b in _recv_all(server):
            out.append(b)
    return out^


def _assert_bytes(got: List[UInt8], want: List[UInt8], what: String) raises:
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        assert_equal(Int(got[i]), Int(want[i]), what + ": byte " + String(i))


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


def _one_text_column(mut out: List[UInt8], name: String, value: String):
    """A RowDescription of one text column, then one DataRow holding
    `value`."""
    var desc = List[UInt8]()
    put_i16_be(desc, Int16(1))
    _ascii(desc, name)
    desc.append(0)
    put_i32_be(desc, Int32(0))
    put_i16_be(desc, Int16(0))
    put_i32_be(desc, Int32(25))  # text
    put_i16_be(desc, Int16(-1))
    put_i32_be(desc, Int32(-1))
    put_i16_be(desc, Int16(0))  # text format
    _msg(out, "T", desc)
    var row = List[UInt8]()
    put_i16_be(row, Int16(1))
    put_i32_be(row, Int32(len(value.as_bytes())))
    _ascii(row, value)
    _msg(out, "D", row)


def _new_rt() raises -> BRT:
    return BRT.new(NoopSink(_placeholder=UInt8(0)))


def _limits() -> PgSessionOptions:
    var o = PgSessionOptions()
    o.statement_timeout_ms = Optional[UInt32](UInt32(50))
    o.lock_timeout_ms = Optional[UInt32](UInt32(20))
    return o^


def _durable() -> PgSessionOptions:
    var o = PgSessionOptions()
    o.require_synchronous_commit = True
    return o^


def _durability_refusal(setting: String) raises -> String:
    """Open a session that checks durability against a server whose
    `synchronous_commit` is `setting` ("" for a reply with no row): what it
    raised ("" when it passed). Checks that the session still reads its next
    result as its own."""
    var rig = _Rig()
    var rt = _new_rt()
    var reply = List[UInt8]()
    if len(setting.as_bytes()) > 0:
        _one_text_column(reply, "synchronous_commit", setting)
    _msg(reply, "C", _cstr("SHOW"))
    _ready(reply)
    _one_text_column(reply, "x", "next")
    _msg(reply, "C", _cstr("SELECT 1"))
    _ready(reply)
    _send(rig.server, reply)
    var conn = rig.conn.take()
    var raised = String("")
    try:
        conn.open_session[BRT](rt.reactor(), _durable())
    except e:
        raised = String(e)
    var check = encode_query(String("SHOW synchronous_commit"))
    _assert_bytes(
        _recv_at_least(rig.server, rig.server_fd, len(check)),
        check,
        "the check",
    )
    var rows = conn.query[BRT](rt.reactor(), String("SELECT 'next'"))
    assert_equal(rows.row(0).get_text(0), String("next"), "the next result")
    conn.close()
    _done(rig^)
    _ = rt^
    return raised


# -----------------------------------------------------------------------------
# Tests
# -----------------------------------------------------------------------------
def test_a_statement_past_its_limit_answers_its_sqlstate() raises:
    var rig = _Rig()
    var rt = _new_rt()
    var reply = List[UInt8]()
    _msg(reply, "C", _cstr("SET"))
    _msg(reply, "C", _cstr("SET"))
    _ready(reply)
    _error(reply, "57014", "canceling statement due to statement timeout")
    _ready(reply)
    _error(reply, "55P03", "canceling statement due to lock timeout")
    _ready(reply)
    _one_text_column(reply, "x", "after")
    _msg(reply, "C", _cstr("SELECT 1"))
    _ready(reply)
    _send(rig.server, reply)
    var conn = rig.conn.take()
    conn.open_session[BRT](rt.reactor(), _limits())
    var limits = encode_query(
        String("SET statement_timeout = 50; SET lock_timeout = 20")
    )
    _assert_bytes(
        _recv_at_least(rig.server, rig.server_fd, len(limits)),
        limits,
        "the session limits",
    )
    var slow = String("")
    try:
        _ = conn.query[BRT](rt.reactor(), String("SELECT pg_sleep(1)"))
    except e:
        slow = String(e)
    assert_equal(
        slow,
        String("PgError[ERROR 57014]: canceling statement due to statement timeout"),
    )
    var waited = String("")
    try:
        _ = conn.execute[BRT](rt.reactor(), String("UPDATE t SET a = 1"))
    except e:
        waited = String(e)
    assert_equal(
        waited, String("PgError[ERROR 55P03]: canceling statement due to lock timeout")
    )
    var rows = conn.query[BRT](rt.reactor(), String("SELECT 'after'"))
    assert_equal(rows.row(0).get_text(0), String("after"), "still usable")
    conn.close()
    _done(rig^)
    _ = rt^


def test_startup_carries_the_session_options() raises:
    var app = Optional[String](String("app-server"))
    var path = Optional[String](String("app_state, public"))
    var got = encode_startup(String("app"), String("crm"), app, path)
    var body = List[UInt8]()
    put_i32_be(body, Int32(196608))
    var kvs: List[String] = [
        "user", "app", "database", "crm", "client_encoding", "UTF8",
        "application_name", "app-server", "search_path", "app_state, public",
    ]
    for kv in kvs:
        _ascii(body, kv)
        body.append(0)
    body.append(0)
    var want = List[UInt8]()
    put_i32_be(want, Int32(len(body) + 4))
    for b in body:
        want.append(b)
    _assert_bytes(got, want, "StartupMessage with both options")

    var only_path = encode_startup(
        String("app"), String("crm"), Optional[String](), path
    )
    var tail = List[UInt8]()
    _ascii(tail, "search_path")
    tail.append(0)
    _ascii(tail, "app_state, public")
    tail.append(0)
    tail.append(0)
    var plain = encode_startup(String("app"), String("crm"))
    assert_equal(
        len(only_path), len(plain) + len(tail) - 1, "only search_path added"
    )
    for i in range(len(tail)):
        assert_equal(
            Int(only_path[len(only_path) - len(tail) + i]),
            Int(tail[i]),
            "search_path at the end",
        )
    _assert_bytes(
        encode_startup(
            String("app"), String("crm"), Optional[String](), Optional[String]()
        ),
        plain,
        "no options: the plain StartupMessage",
    )

    var raised = String("")
    try:
        _ = encode_startup(
            String("app"),
            String("crm"),
            Optional[String](String("a") + chr(0) + String("b")),
            Optional[String](),
        )
    except e:
        raised = String(e)
    assert_equal(raised, String("StartupMessage: application_name holds a NUL byte"))
    var raised_path = String("")
    try:
        _ = encode_startup(
            String("app"),
            String("crm"),
            Optional[String](),
            Optional[String](String("x") + chr(0)),
        )
    except e:
        raised_path = String(e)
    assert_equal(raised_path, String("StartupMessage: search_path holds a NUL byte"))


def test_session_sql_holds_what_is_asked() raises:
    assert_equal(pg_session_sql(PgSessionOptions()), String(""), "nothing")
    assert_equal(
        pg_session_sql(_limits()),
        String("SET statement_timeout = 50; SET lock_timeout = 20"),
    )
    var lock_only = PgSessionOptions()
    lock_only.lock_timeout_ms = Optional[UInt32](UInt32(0))
    assert_equal(pg_session_sql(lock_only), String("SET lock_timeout = 0"))
    var every = _limits()
    every.require_synchronous_commit = True
    assert_equal(
        pg_session_sql(every),
        String(
            "SET statement_timeout = 50; SET lock_timeout = 20;"
            + " SHOW synchronous_commit"
        ),
    )
    # Startup options are not session statements.
    var startup_only = PgSessionOptions()
    startup_only.application_name = Optional[String](String("js"))
    startup_only.search_path = Optional[String](String("s"))
    assert_equal(pg_session_sql(startup_only), String(""), "startup only")

    var rig = _Rig()
    var rt = _new_rt()
    var conn = rig.conn.take()
    conn.open_session[BRT](rt.reactor(), startup_only)
    assert_equal(len(_recv_all(rig.server)), 0, "nothing sent")
    conn.close()
    _done(rig^)
    _ = rt^


def test_synchronous_commit_check() raises:
    assert_equal(_durability_refusal("on"), String(""), "on passes")
    assert_equal(_durability_refusal("remote_apply"), String(""), "remote_apply")
    var tail = String(
        " on this session; a commit must be flushed before the server"
        + " acknowledges it (on or remote_apply)"
    )
    var head = String("DATABASE_SERVER_ERROR: connect ") + LOC
    assert_equal(
        _durability_refusal("off"), head + ": synchronous_commit is off" + tail
    )
    assert_equal(
        _durability_refusal("local"), head + ": synchronous_commit is local" + tail
    )
    assert_equal(
        _durability_refusal("remote_write"),
        head + ": synchronous_commit is remote_write" + tail,
    )
    assert_equal(
        _durability_refusal(""), head + ": synchronous_commit is unset" + tail
    )

    # Without the check, the limits' reply is not read for a setting.
    var rig = _Rig()
    var rt = _new_rt()
    var reply = List[UInt8]()
    _msg(reply, "C", _cstr("SET"))
    _msg(reply, "C", _cstr("SET"))
    _ready(reply)
    _send(rig.server, reply)
    var conn = rig.conn.take()
    conn.open_session[BRT](rt.reactor(), _limits())
    assert_false(conn.closed(), "open")
    conn.close()
    _done(rig^)
    _ = rt^


def test_a_refused_setting_raises_its_sqlstate() raises:
    var rig = _Rig()
    var rt = _new_rt()
    var reply = List[UInt8]()
    _error(reply, "22023", "invalid value for parameter")
    _ready(reply)
    _one_text_column(reply, "x", "usable")
    _msg(reply, "C", _cstr("SELECT 1"))
    _ready(reply)
    _send(rig.server, reply)
    var conn = rig.conn.take()
    var raised = String("")
    try:
        conn.open_session[BRT](rt.reactor(), _limits())
    except e:
        raised = String(e)
    assert_equal(raised, String("PgError[ERROR 22023]: invalid value for parameter"))
    var rows = conn.query[BRT](rt.reactor(), String("SELECT 'usable'"))
    assert_equal(rows.row(0).get_text(0), String("usable"), "still usable")
    conn.close()
    _done(rig^)
    _ = rt^


def test_config_opens_no_options_by_default() raises:
    var c = PgConfig(
        String("localhost"), UInt16(5432), String("app"), String("pw"), String("crm")
    )
    assert_false(Bool(c.session.application_name), "no application_name")
    assert_false(Bool(c.session.search_path), "no search_path")
    assert_false(Bool(c.session.statement_timeout_ms), "no statement_timeout")
    assert_false(Bool(c.session.lock_timeout_ms), "no lock_timeout")
    assert_false(c.session.require_synchronous_commit, "no durability check")
    assert_equal(pg_session_sql(c.session), String(""), "nothing to run")


def main() raises:
    test_a_statement_past_its_limit_answers_its_sqlstate()
    test_startup_carries_the_session_options()
    test_session_sql_holds_what_is_asked()
    test_synchronous_commit_check()
    test_a_refused_setting_raises_its_sqlstate()
    test_config_opens_no_options_by_default()
    print("test_pg_session: 6 passed")
