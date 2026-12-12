# =============================================================================
# test_serve_routing.mojo: the relay's routing over real loopback sockets.
#
# A relay listener on 127.0.0.1 port 0 and client sockets made with async_rt's
# socket helpers; each client connects with a ticket the test issuer signed.
# The tests prove:
#   - the handshake answers each client's key with the exact 101 response;
#   - a host's data frame reaches every joiner of its share, byte for byte,
#     and nothing else;
#   - a joiner's data frame reaches the host only;
#   - a frame on one share never reaches a joiner of another, and a joiner that
#     leaves is dropped from the table;
#   - the opcode and a 16-bit length survive routing;
#   - a head or a frame that arrives in two pieces is handled once complete,
#     and a frame sent in the same write as the upgrade is routed on the next
#     step.
#
# Waiting: after a client writes, the test blocks in `wait_readable` (no time
# limit) on the relay's end of that connection, then runs one serve step and
# asserts the step's exact counts (`ServeOutcome`). A client blocks the same way
# on its own socket before it reads. No test reads a clock or sleeps.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.reactor.socket_io import try_io_connect, try_io_read, try_io_write
from async_rt.reactor.socket_setup import (
    close_fd,
    inet_loopback_be,
    sockaddr_in_bytes,
    socket_tcp_nonblocking,
    wait_readable,
)

from http_auth import FixedAuthClock
from jose import JwsVerifier
from jwks import parse_jwk_set
from komira_test_issuer import TestIssuer
from relay import (
    TICKET_TYP,
    Relay,
    TicketPolicy,
    ServeOutcome,
    bind_relay_listener_check,
    relay_bound_port,
    serve_one_iteration,
)
from websocket import WS_OP_BINARY, WS_OP_TEXT


# =============================================================================
# The relay under test: tickets signed by the test issuer, with the relay's
# clock past its start window. A ticket's app is `demo` and its one share
# `demo/<share>`; a host's ticket names the app itself as its sub, a joiner's
# a person.
# =============================================================================
comptime _ISS = "https://id.example.test"
comptime _AUD = "https://relay.example.test"
comptime _ENV = "example"
comptime _START: Int64 = 1800000000
comptime _LEEWAY: Int64 = 30


struct _Rig(Movable):
    """The relay, the issuer that signs its tickets, a handle on the relay's
    clock, and a count that makes each ticket id unique."""

    var relay: Relay[FixedAuthClock]
    var iss: TestIssuer
    var clock: FixedAuthClock
    var tickets: Int

    def __init__(out self, seed: String = "relay-serve-tests") raises:
        var iss = TestIssuer(
            issuer=_ISS,
            alg="ES256",
            typ="at+jwt",
            max_ttl_s=3600,
            leeway_s=0,
            publish_lead_s=0,
            seed=seed,
            now=_START,
        )
        var clock = FixedAuthClock(_START)
        var relay = Relay[FixedAuthClock](
            TicketPolicy(issuer=_ISS, audience=_AUD, environment_id=_ENV),
            JwsVerifier("ES256", parse_jwk_set(iss.jwks())),
            clock.share(),
        )
        clock.advance(_LEEWAY)
        iss.advance(_LEEWAY)
        self.relay = relay^
        self.iss = iss^
        self.clock = clock^
        self.tickets = 0

    def ticket(mut self, share: String, role: String, exp_in: Int64 = 60) raises -> String:
        self.tickets += 1
        var sub = String("demo") if role == "host" else String("u-") + String(self.tickets)
        var now = self.iss.now()
        var claims = (
            String('{"iss":"') + _ISS + '","aud":"' + _AUD + '","env":"' + _ENV
            + '","sub":"' + sub + '","app":"demo","shares":["demo/' + share
            + '"],"max_age":7200,"iat":' + String(now) + ',"exp":'
            + String(now + exp_in) + ',"jti":"relay-test-ticket-'
            + String(self.tickets) + '"}'
        )
        return self.iss.sign_claims(claims, Optional[String](TICKET_TYP))


# =============================================================================
# Harness
# =============================================================================
@fieldwise_init
struct _Client(Copyable, Movable):
    """A client socket and the relay's id for its end of the connection."""

    var fd: Int32
    var conn_id: Int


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


def _connect(mut reg: _Rig, listen_fd: Int32) raises -> _Client:
    """Connect a client and run one serve step, which accepts it."""
    var port = relay_bound_port(listen_fd)
    var fd = socket_tcp_nonblocking()
    var addr = sockaddr_in_bytes(inet_loopback_be(), port)
    var r = try_io_connect(fd, Span[UInt8](addr))
    if r.is_error():
        close_fd(fd)
        raise Error("test: connect failed, errno " + String(r.value()))
    # The listener is readable once the kernel has completed the TCP handshake.
    _ = wait_readable(listen_fd, Int32(-1), -1)
    var out = serve_one_iteration(reg.relay, listen_fd)
    assert_equal(out.accepted, 1, "one connection accepted")
    var newest = 0
    for cid in reg.relay.registry().all_conn_ids():
        if cid > newest:
            newest = cid
    return _Client(fd, newest)


def _send(fd: Int32, bytes: List[UInt8]) raises:
    """One write that the kernel takes whole (every write here is small)."""
    var w = try_io_write(fd, Span[UInt8](bytes))
    if not w.is_ready() or Int(w.value()) != len(bytes):
        raise Error("test: a client write was short or failed")


def _relay_reads(
    mut reg: _Rig, listen_fd: Int32, c: _Client
) raises -> ServeOutcome:
    """Block until the relay's end of `c` is readable, then run one step."""
    _ = wait_readable(reg.relay.registry().fd_of(c.conn_id), Int32(-1), -1)
    return serve_one_iteration(reg.relay, listen_fd)


def _recv(fd: Int32) raises -> List[UInt8]:
    """Block until `fd` is readable, then read what is there (empty at EOF)."""
    _ = wait_readable(fd, Int32(-1), -1)
    var buf = List[UInt8]()
    buf.resize(unsafe_uninit_length=65536)
    var r = try_io_read(fd, Span[UInt8](buf))
    if not r.is_ready():
        raise Error("test: a client read failed")
    var out = List[UInt8]()
    for i in range(Int(r.value())):
        out.append(buf[i])
    return out^


def _close_all(mut reg: _Rig, listen_fd: Int32):
    """Close the relay's end of every connection, and the listener."""
    for cid in reg.relay.registry().all_conn_ids():
        close_fd(reg.relay.registry().drop(cid))
    close_fd(listen_fd)


def _flush_then_recv(
    mut reg: _Rig, listen_fd: Int32, c: _Client
) raises -> List[UInt8]:
    """Run steps until the relay's queue for `c` is written, then read it. A
    frame routed to a connection the step already served waits for the next
    step; every write here is small, so one more step writes it."""
    while reg.relay.registry().tx_len(c.conn_id) > 0:
        _ = serve_one_iteration(reg.relay, listen_fd)
    return _recv(c.fd)


def _nothing_to_read(fd: Int32) raises -> Bool:
    return not wait_readable(fd, Int32(-1), 0)


def _upgrade(
    mut reg: _Rig, share: String, role: String, key: String
) raises -> List[UInt8]:
    """The connect request with a fresh ticket for `demo/<share>`."""
    var s = String("GET /v1/connect HTTP/1.1\r\nHost: 127.0.0.1\r\n")
    s += "Upgrade: websocket\r\nConnection: Upgrade\r\n"
    s += "Sec-WebSocket-Key: " + key + "\r\nSec-WebSocket-Version: 13\r\n"
    s += "Sec-WebSocket-Protocol: komira-relay.v1, ticket."
    s += reg.ticket(share, role) + "\r\n\r\n"
    return _bytes(s)


def _expected_101(accept: String) -> List[UInt8]:
    var s = String("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n")
    s += "Connection: Upgrade\r\nSec-WebSocket-Accept: " + accept + "\r\n"
    s += "Sec-WebSocket-Protocol: komira-relay.v1\r\n\r\n"
    return _bytes(s)


def _masked(opcode: UInt8, payload: List[UInt8]) -> List[UInt8]:
    """A client frame: FIN, `opcode`, MASK, a fixed key, the masked payload."""
    var out = List[UInt8]()
    var n = len(payload)
    out.append(UInt8(0x80) | opcode)
    if n < 126:
        out.append(UInt8(0x80) | UInt8(n))
    else:
        out.append(UInt8(0x80 | 126))
        out.append(UInt8((n >> 8) & 0xFF))
        out.append(UInt8(n & 0xFF))
    var key: List[UInt8] = [UInt8(0xA1), UInt8(0xB2), UInt8(0xC3), UInt8(0xD4)]
    for k in key:
        out.append(k)
    for i in range(n):
        out.append(payload[i] ^ key[i & 3])
    return out^


def _server_frame(opcode: UInt8, payload: List[UInt8]) -> List[UInt8]:
    """The bytes the relay must send: FIN, `opcode`, no mask, the payload."""
    var out = List[UInt8]()
    var n = len(payload)
    out.append(UInt8(0x80) | opcode)
    if n < 126:
        out.append(UInt8(n))
    else:
        out.append(UInt8(126))
        out.append(UInt8((n >> 8) & 0xFF))
        out.append(UInt8(n & 0xFF))
    for i in range(n):
        out.append(payload[i])
    return out^


# The RFC 6455 section 1.3 key and its accept value, and two more keys with
# accept values computed independently of this package.
comptime _KEY_1 = "dGhlIHNhbXBsZSBub25jZQ=="
comptime _ACCEPT_1 = "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
comptime _KEY_2 = "x3JJHMbDL1EzLkh9GBhXDw=="
comptime _ACCEPT_2 = "HSmrc0sMlYUkAGmm5OPpG2HaGWk="
comptime _KEY_3 = "AQIDBAUGBwgJCgsMDQ4PEA=="
comptime _ACCEPT_3 = "C/0nmHhBztSRGR1CwL6Tf4ZjwpY="


def _open(
    mut reg: _Rig,
    listen_fd: Int32,
    share: String,
    role: String,
    key: String,
    accept: String,
) raises -> _Client:
    """Connect, upgrade, and check the exact 101 the client receives."""
    var c = _connect(reg, listen_fd)
    _send(c.fd, _upgrade(reg, share, role, key))
    var out = _relay_reads(reg, listen_fd, c)
    assert_equal(out.handshakes_completed, 1, "one handshake completed")
    _assert_bytes(_recv(c.fd), _expected_101(accept), "the 101 response")
    return c^


# =============================================================================
# Tests
# =============================================================================
def test_host_frame_reaches_every_joiner_byte_identical() raises:
    var listen_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
    var reg = _Rig()
    var host = _open(reg, listen_fd, "A", "host", _KEY_1, _ACCEPT_1)
    var j1 = _open(reg, listen_fd, "A", "joiner", _KEY_2, _ACCEPT_2)
    var j2 = _open(reg, listen_fd, "A", "joiner", _KEY_3, _ACCEPT_3)

    var stats = reg.relay.registry().stats_for("demo/A")
    assert_true(stats.has_host, "share A has a host")
    assert_equal(stats.joiner_count, 2, "share A has two joiners")

    # A body holding bytes that read like a request, a zero byte and 0xFF: the
    # relay copies it and never reads it.
    var opaque = _bytes("GET /relay?share=B&role=host Upgrade: websocket\r\n\r\n")
    opaque.append(UInt8(0x00))
    opaque.append(UInt8(0xFF))
    _send(host.fd, _masked(WS_OP_TEXT, opaque))
    var out = _relay_reads(reg, listen_fd, host)
    assert_equal(out.frames_routed, 2, "one delivery to each joiner")

    var want = _server_frame(WS_OP_TEXT, opaque)
    _assert_bytes(_recv(j1.fd), want, "joiner 1's frame")
    _assert_bytes(_recv(j2.fd), want, "joiner 2's frame")
    assert_true(_nothing_to_read(host.fd), "the host gets no copy of its own frame")
    assert_equal(reg.relay.registry().frames_in_of(host.conn_id), 1, "the host sent one data frame")

    close_fd(host.fd)
    close_fd(j1.fd)
    close_fd(j2.fd)
    _close_all(reg, listen_fd)


def test_joiner_frame_reaches_host_only() raises:
    var listen_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
    var reg = _Rig()
    var host = _open(reg, listen_fd, "B", "host", _KEY_1, _ACCEPT_1)
    var j1 = _open(reg, listen_fd, "B", "joiner", _KEY_2, _ACCEPT_2)
    var j2 = _open(reg, listen_fd, "B", "joiner", _KEY_3, _ACCEPT_3)

    var input = _bytes("joiner input 42")
    _send(j1.fd, _masked(WS_OP_TEXT, input))
    var out = _relay_reads(reg, listen_fd, j1)
    assert_equal(out.frames_routed, 1, "one delivery: the host")

    # The host is served before joiner 1 in a step, so the frame routed to it
    # waits in its queue and is written on the next step.
    assert_true(reg.relay.registry().tx_len(host.conn_id) > 0, "the host's frame is queued")
    assert_true(_nothing_to_read(host.fd), "and not yet written")
    var next = serve_one_iteration(reg.relay, listen_fd)
    assert_equal(next.frames_routed, 0, "the next step routes nothing new")
    assert_equal(reg.relay.registry().tx_len(host.conn_id), 0, "the next step writes it")
    _assert_bytes(_recv(host.fd), _server_frame(WS_OP_TEXT, input), "the host's frame")
    assert_true(_nothing_to_read(j2.fd), "the other joiner gets nothing")
    assert_true(_nothing_to_read(j1.fd), "the sender gets no echo")
    assert_equal(reg.relay.registry().frames_in_of(j1.conn_id), 1, "joiner 1 sent one data frame")

    close_fd(host.fd)
    close_fd(j1.fd)
    close_fd(j2.fd)
    _close_all(reg, listen_fd)


def test_share_isolation_and_leave() raises:
    var listen_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
    var reg = _Rig()
    var host_x = _open(reg, listen_fd, "X", "host", _KEY_1, _ACCEPT_1)
    var join_x = _open(reg, listen_fd, "X", "joiner", _KEY_2, _ACCEPT_2)
    var join_y = _open(reg, listen_fd, "Y", "joiner", _KEY_3, _ACCEPT_3)
    assert_equal(reg.relay.registry().stats_for("demo/X").joiner_count, 1, "share X has one joiner")
    assert_equal(reg.relay.registry().stats_for("demo/Y").joiner_count, 1, "share Y has one joiner")
    assert_false(reg.relay.registry().stats_for("demo/Y").has_host, "share Y has no host")

    var p = _bytes("only for share X")
    _send(host_x.fd, _masked(WS_OP_TEXT, p))
    var out = _relay_reads(reg, listen_fd, host_x)
    assert_equal(out.frames_routed, 1, "one delivery: the joiner of share X")
    _assert_bytes(_recv(join_x.fd), _server_frame(WS_OP_TEXT, p), "share X's frame")
    assert_true(_nothing_to_read(join_y.fd), "share Y's joiner gets nothing")

    # Leave: the client closes; the relay's end turns readable at end of
    # stream, and the next step drops the connection.
    assert_equal(reg.relay.registry().conn_count(), 3, "three connections before the leave")
    var server_end = reg.relay.registry().fd_of(join_x.conn_id)
    close_fd(join_x.fd)
    _ = wait_readable(server_end, Int32(-1), -1)
    var left = serve_one_iteration(reg.relay, listen_fd)
    assert_equal(left.conns_dropped, 1, "the step drops the joiner that left")
    assert_false(reg.relay.registry().has(join_x.conn_id), "the joiner is gone from the table")
    assert_equal(reg.relay.registry().conn_count(), 2, "two connections after the leave")
    assert_equal(reg.relay.registry().stats_for("demo/X").joiner_count, 0, "share X has no joiner")

    # A frame after the leave reaches nobody.
    _send(host_x.fd, _masked(WS_OP_TEXT, p))
    var after = _relay_reads(reg, listen_fd, host_x)
    assert_equal(after.frames_routed, 0, "no joiner left on share X")

    close_fd(host_x.fd)
    close_fd(join_y.fd)
    _close_all(reg, listen_fd)


def test_binary_opcode_and_16_bit_length_survive_routing() raises:
    var listen_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
    var reg = _Rig()
    var host = _open(reg, listen_fd, "C", "host", _KEY_1, _ACCEPT_1)
    var joiner = _open(reg, listen_fd, "C", "joiner", _KEY_2, _ACCEPT_2)

    var body = List[UInt8]()
    for i in range(300):
        body.append(UInt8(i & 0xFF))
    _send(host.fd, _masked(WS_OP_BINARY, body))
    var out = _relay_reads(reg, listen_fd, host)
    assert_equal(out.frames_routed, 1, "one delivery")
    _assert_bytes(
        _recv(joiner.fd), _server_frame(WS_OP_BINARY, body), "a BINARY frame of 300 bytes"
    )

    close_fd(host.fd)
    close_fd(joiner.fd)
    _close_all(reg, listen_fd)


def test_head_and_frame_in_two_pieces() raises:
    var listen_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
    var reg = _Rig()

    # The head in two writes: nothing completes until the blank line arrives.
    var host = _connect(reg, listen_fd)
    var head = _upgrade(reg, "D", "host", _KEY_1)
    var first = List[UInt8]()
    var rest = List[UInt8]()
    for i in range(len(head)):
        if i < 20:
            first.append(head[i])
        else:
            rest.append(head[i])
    _send(host.fd, first)
    var partial = _relay_reads(reg, listen_fd, host)
    assert_equal(partial.handshakes_completed, 0, "no handshake on half a head")
    assert_equal(reg.relay.registry().rx_len(host.conn_id), 20, "the half head is kept")
    _send(host.fd, rest)
    var done = _relay_reads(reg, listen_fd, host)
    assert_equal(done.handshakes_completed, 1, "the handshake completes")
    _assert_bytes(_recv(host.fd), _expected_101(_ACCEPT_1), "the 101 response")

    var joiner = _open(reg, listen_fd, "D", "joiner", _KEY_2, _ACCEPT_2)

    # A frame in two writes: the first byte alone, then the rest.
    var p = _bytes("split frame")
    var frame = _masked(WS_OP_TEXT, p)
    var one: List[UInt8] = [frame[0]]
    var tail = List[UInt8]()
    for i in range(1, len(frame)):
        tail.append(frame[i])
    _send(host.fd, one)
    var half = _relay_reads(reg, listen_fd, host)
    assert_equal(half.frames_routed, 0, "one byte is not a frame")
    _send(host.fd, tail)
    var whole = _relay_reads(reg, listen_fd, host)
    assert_equal(whole.frames_routed, 1, "the completed frame is routed")
    _assert_bytes(_recv(joiner.fd), _server_frame(WS_OP_TEXT, p), "the split frame")

    # A frame after its header but before its payload: the header and key
    # alone.
    var frame2 = _masked(WS_OP_TEXT, p)
    var header = List[UInt8]()
    var payload = List[UInt8]()
    for i in range(len(frame2)):
        if i < 6:
            header.append(frame2[i])
        else:
            payload.append(frame2[i])
    _send(host.fd, header)
    var no_payload = _relay_reads(reg, listen_fd, host)
    assert_equal(no_payload.frames_routed, 0, "a header without its payload waits")
    _send(host.fd, payload)
    var with_payload = _relay_reads(reg, listen_fd, host)
    assert_equal(with_payload.frames_routed, 1, "the payload completes the frame")
    _assert_bytes(_recv(joiner.fd), _server_frame(WS_OP_TEXT, p), "the second split frame")

    close_fd(host.fd)
    close_fd(joiner.fd)
    _close_all(reg, listen_fd)


def test_frame_in_the_upgrade_write_routes_on_the_next_step() raises:
    var listen_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
    var reg = _Rig()
    var joiner = _open(reg, listen_fd, "E", "joiner", _KEY_2, _ACCEPT_2)

    var host = _connect(reg, listen_fd)
    var p = _bytes("sent with the upgrade")
    var both = _upgrade(reg, "E", "host", _KEY_1)
    for b in _masked(WS_OP_TEXT, p):
        both.append(b)
    _send(host.fd, both)
    var first = _relay_reads(reg, listen_fd, host)
    assert_equal(first.handshakes_completed, 1, "the handshake completes")
    assert_equal(first.frames_routed, 0, "the frame waits for the next step")
    assert_true(reg.relay.registry().rx_len(host.conn_id) > 0, "the frame's bytes are kept")
    # Nothing new arrives, so the next step runs without waiting.
    var second = serve_one_iteration(reg.relay, listen_fd)
    assert_equal(second.frames_routed, 1, "the kept frame is routed")
    assert_equal(reg.relay.registry().rx_len(host.conn_id), 0, "the rx buffer is drained")
    # The joiner comes first in the table, so its frame is written a step later.
    _assert_bytes(
        _flush_then_recv(reg, listen_fd, joiner), _server_frame(WS_OP_TEXT, p), "the joiner's frame"
    )

    close_fd(host.fd)
    close_fd(joiner.fd)
    _close_all(reg, listen_fd)


def main() raises:
    test_host_frame_reaches_every_joiner_byte_identical()
    test_joiner_frame_reaches_host_only()
    test_share_isolation_and_leave()
    test_binary_opcode_and_16_bit_length_survive_routing()
    test_head_and_frame_in_two_pieces()
    test_frame_in_the_upgrade_write_routes_on_the_next_step()
    print("PASS relay test_serve_routing")
