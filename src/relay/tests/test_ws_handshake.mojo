# =============================================================================
# test_ws_handshake.mojo: the opening handshake, in memory.
#
# The accept key: the RFC 6455 section 1.3 example and two more keys whose
# values were computed outside this package. The connect request
# (`parse_connect`): a full request with its key and ticket; header names in
# any case with spaces and tabs around the value, `Upgrade` in any case and
# `upgrade` as one element of a `Connection` list; the query string ignored;
# each refusal in its order (bad_upgrade: no line end, a request line that is
# not three parts, not GET, another path, no `Upgrade: websocket`, no
# `upgrade` in `Connection`, no key, a key that is not base64 of 16 bytes;
# bad_version: another version or none; ticket_missing: no `komira-relay.v1`,
# no ticket, two tickets, an empty ticket, one over the size limit and one at
# it); the protocols split over two fields. The responses: the exact 101,
# 400 and extra-header bytes.
# =============================================================================

from std.testing import assert_equal, assert_true

from relay import (
    build_accept_response,
    build_reject_response,
    compute_accept_key,
    parse_connect,
)


def _text(b: List[UInt8]) -> String:
    var s = String("")
    for i in range(len(b)):
        s += chr(Int(b[i]))
    return s^


def _request(target: String, headers: String) -> String:
    return String("GET ") + target + " HTTP/1.1\r\n" + headers + "\r\n"


comptime _KEY = "dGhlIHNhbXBsZSBub25jZQ=="
comptime _BASE = (
    "Host: relay.example\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
    "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
    "Sec-WebSocket-Version: 13\r\n"
)
comptime _HEADERS = _BASE + "Sec-WebSocket-Protocol: komira-relay.v1, ticket.h.p.s\r\n"


def _code(head: String, max_ticket: Int = 4096) -> String:
    return parse_connect(head, max_ticket).code


def test_accept_key_vectors() raises:
    assert_equal(
        compute_accept_key("dGhlIHNhbXBsZSBub25jZQ=="), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
    )
    assert_equal(
        compute_accept_key("x3JJHMbDL1EzLkh9GBhXDw=="), "HSmrc0sMlYUkAGmm5OPpG2HaGWk="
    )
    assert_equal(
        compute_accept_key("AQIDBAUGBwgJCgsMDQ4PEA=="), "C/0nmHhBztSRGR1CwL6Tf4ZjwpY="
    )


def test_parse_a_full_connect() raises:
    var req = parse_connect(_request("/v1/connect", _HEADERS), 4096)
    assert_equal(req.code, "ok")
    assert_equal(req.sec_key, _KEY)
    assert_equal(req.ticket, "h.p.s")
    # The query string is never read: a ticket there is not a ticket.
    var q = parse_connect(_request("/v1/connect?ticket=x.y.z&a", _HEADERS), 4096)
    assert_equal(q.code, "ok")
    assert_equal(q.ticket, "h.p.s")


def test_parse_header_case_whitespace_and_lists() raises:
    var headers = String(
        "UPGRADE:\tWebSocket \r\nconnection: keep-alive,  Upgrade\r\n"
        "sec-websocket-key:   " + _KEY + "\t\r\n"
        "Sec-WebSocket-VERSION: 13\r\n"
        "sec-websocket-protocol: ticket.a.b.c ,komira-relay.v1,,\r\n"
    )
    var req = parse_connect(_request("/v1/connect", headers), 4096)
    assert_equal(req.code, "ok")
    assert_equal(req.sec_key, _KEY)
    assert_equal(req.ticket, "a.b.c")
    # The two protocols in two fields read as one list.
    var split = (
        _BASE + "Sec-WebSocket-Protocol: komira-relay.v1\r\n"
        "Sec-WebSocket-Protocol: ticket.a.b.c\r\n"
    )
    assert_equal(parse_connect(_request("/v1/connect", split), 4096).ticket, "a.b.c")


def test_bad_upgrade_refusals() raises:
    var ok = _request("/v1/connect", _HEADERS)
    var cases: List[String] = [
        "GET /v1/connect HTTP/1.1",
        "GET /v1/connect\r\n" + _HEADERS + "\r\n",
        "GET /v1/connect HTTP/1.1 x\r\n" + _HEADERS + "\r\n",
        "POST /v1/connect HTTP/1.1\r\n" + _HEADERS + "\r\n",
        _request("/relay?share=s&role=host", _HEADERS),
        _request("/v1/connect/", _HEADERS),
        ok.replace("Upgrade: websocket\r\n", ""),
        ok.replace("Upgrade: websocket", "Upgrade: h2c"),
        ok.replace("Connection: Upgrade", "Connection: keep-alive"),
        ok.replace("Connection: Upgrade\r\n", ""),
        ok.replace("Sec-WebSocket-Key: " + _KEY + "\r\n", ""),
        ok.replace(_KEY, "abc=="),
        ok.replace(_KEY, "AAAAAAAAAAAAAAAAAAAAAAAAAA=="),
        ok.replace(_KEY, "!!!!!!!!!!!!!!!!!!!!!!=="),
    ]
    for i in range(len(cases)):
        assert_equal(_code(cases[i]), "bad_upgrade", "case " + String(i))


def test_bad_version_refusals() raises:
    var ok = _request("/v1/connect", _HEADERS)
    assert_equal(_code(ok.replace("Version: 13", "Version: 8")), "bad_version")
    assert_equal(
        _code(ok.replace("Sec-WebSocket-Version: 13\r\n", "")), "bad_version"
    )


def test_ticket_missing_refusals() raises:
    var cases: List[String] = [
        _request("/v1/connect", _BASE),
        _request("/v1/connect", _BASE + "Sec-WebSocket-Protocol: ticket.a.b.c\r\n"),
        _request("/v1/connect", _BASE + "Sec-WebSocket-Protocol: komira-relay.v1\r\n"),
        _request(
            "/v1/connect",
            _BASE + "Sec-WebSocket-Protocol: komira-relay.v1, ticket.a, ticket.b\r\n",
        ),
        _request("/v1/connect", _BASE + "Sec-WebSocket-Protocol: komira-relay.v1, ticket.\r\n"),
        _request("/v1/connect", _BASE + "Sec-WebSocket-Protocol: komira-relay.v2, ticket.a\r\n"),
    ]
    for i in range(len(cases)):
        assert_equal(_code(cases[i]), "ticket_missing", "case " + String(i))
    # The size limit: at it, and one byte over.
    var head = _request("/v1/connect", _HEADERS)
    assert_equal(_code(head, 5), "ok")
    assert_equal(_code(head, 4), "ticket_missing")


def test_accept_response_bytes() raises:
    assert_equal(
        _text(build_accept_response("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")),
        "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
        "Connection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n"
        "Sec-WebSocket-Protocol: komira-relay.v1\r\n\r\n",
    )


def test_reject_response_bytes() raises:
    assert_equal(
        _text(build_reject_response("400 Bad Request", "bad_upgrade")),
        "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\n"
        "Content-Length: 11\r\nConnection: close\r\n\r\nbad_upgrade",
    )
    assert_equal(
        _text(build_reject_response("403 Forbidden", "")),
        "HTTP/1.1 403 Forbidden\r\nContent-Type: text/plain\r\n"
        "Content-Length: 0\r\nConnection: close\r\n\r\n",
    )
    assert_equal(
        _text(
            build_reject_response(
                "503 Service Unavailable", "relay_full", "Retry-After: 5"
            )
        ),
        "HTTP/1.1 503 Service Unavailable\r\nContent-Type: text/plain\r\n"
        "Content-Length: 10\r\nConnection: close\r\nRetry-After: 5\r\n\r\n"
        "relay_full",
    )


def main() raises:
    test_accept_key_vectors()
    test_parse_a_full_connect()
    test_parse_header_case_whitespace_and_lists()
    test_bad_upgrade_refusals()
    test_bad_version_refusals()
    test_ticket_missing_refusals()
    test_accept_response_bytes()
    test_reject_response_bytes()
    print("PASS relay test_ws_handshake")
