# =============================================================================
# test_ws_handshake.mojo: the opening handshake, in memory.
#
# The accept key: the RFC 6455 section 1.3 example and two more keys whose
# values were computed outside this package. Parsing: a full upgrade with its
# share id, role, token, key and version; each role spelling; header names in
# any case with spaces and tabs around the value; an `Upgrade` value in any
# case; each reason a request is not valid (no line end, a request line of two
# parts, not GET, no key, `Upgrade` missing or another word, no share id or an
# empty one); the query read without a `?`, with a pair that has no `=`, with
# the key repeated, and with the share id last. The responses: the exact 101
# and 400 bytes.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from relay import (
    ROLE_HOST,
    ROLE_JOINER,
    build_accept_response,
    build_reject_response,
    compute_accept_key,
    parse_handshake,
)


def _text(b: List[UInt8]) -> String:
    var s = String("")
    for i in range(len(b)):
        s += chr(Int(b[i]))
    return s^


def _request(target: String, headers: String) -> String:
    return String("GET ") + target + " HTTP/1.1\r\n" + headers + "\r\n"


comptime _HEADERS = (
    "Host: relay.example\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
    "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
    "Sec-WebSocket-Version: 13\r\n"
)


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


def test_parse_a_full_upgrade() raises:
    var hs = parse_handshake(
        _request("/relay?share=s-1&role=host&token=t.0_k", _HEADERS)
    )
    assert_true(hs.valid)
    assert_equal(hs.share_id, "s-1")
    assert_equal(hs.role, ROLE_HOST)
    assert_equal(hs.token, "t.0_k")
    assert_equal(hs.sec_key, "dGhlIHNhbXBsZSBub25jZQ==")
    assert_true(hs.version_ok)


def test_parse_roles() raises:
    assert_equal(parse_handshake(_request("/r?share=s&role=host", _HEADERS)).role, ROLE_HOST)
    assert_equal(parse_handshake(_request("/r?share=s&role=joiner", _HEADERS)).role, ROLE_JOINER)
    # Anything else, and no role at all, reads as a joiner.
    assert_equal(parse_handshake(_request("/r?share=s&role=HOST", _HEADERS)).role, ROLE_JOINER)
    assert_equal(parse_handshake(_request("/r?share=s", _HEADERS)).role, ROLE_JOINER)


def test_parse_header_case_and_whitespace() raises:
    var headers = String(
        "UPGRADE:\tWebSocket \r\nsec-websocket-key:   abc==\t\r\n"
        "Sec-WebSocket-VERSION: 13\r\n"
    )
    var hs = parse_handshake(_request("/r?share=s", headers))
    assert_true(hs.valid)
    assert_equal(hs.sec_key, "abc==")
    assert_true(hs.version_ok)


def test_parse_version_other_than_13_is_still_valid() raises:
    var headers = String(
        "Upgrade: websocket\r\nSec-WebSocket-Key: k\r\nSec-WebSocket-Version: 8\r\n"
    )
    var hs = parse_handshake(_request("/r?share=s", headers))
    assert_true(hs.valid, "the version is read and does not refuse")
    assert_false(hs.version_ok)
    var none = parse_handshake(
        _request("/r?share=s", "Upgrade: websocket\r\nSec-WebSocket-Key: k\r\n")
    )
    assert_true(none.valid)
    assert_false(none.version_ok)


def test_parse_refusals() raises:
    # No line end at all.
    assert_false(parse_handshake("GET /r?share=s HTTP/1.1").valid)
    # A request line of two parts.
    assert_false(parse_handshake("GET /r?share=s\r\n" + _HEADERS + "\r\n").valid)
    # Not GET.
    var post = String("POST /r?share=s HTTP/1.1\r\n") + _HEADERS + "\r\n"
    assert_false(parse_handshake(post).valid)
    # No key.
    assert_false(
        parse_handshake(_request("/r?share=s", "Upgrade: websocket\r\n")).valid
    )
    # No Upgrade header, and an Upgrade to something else.
    assert_false(
        parse_handshake(_request("/r?share=s", "Sec-WebSocket-Key: k\r\n")).valid
    )
    assert_false(
        parse_handshake(
            _request("/r?share=s", "Upgrade: h2c\r\nSec-WebSocket-Key: k\r\n")
        ).valid
    )
    # No share id, and an empty one.
    assert_false(parse_handshake(_request("/r?role=host", _HEADERS)).valid)
    assert_false(parse_handshake(_request("/r?share=&role=host", _HEADERS)).valid)
    assert_false(parse_handshake(_request("/r", _HEADERS)).valid)


def test_parse_query_shapes() raises:
    # A pair without `=` is skipped; the first of a repeated key wins; the share
    # id may come last.
    var hs = parse_handshake(
        _request("/r?flag&role=host&share=first&share=second", _HEADERS)
    )
    assert_true(hs.valid)
    assert_equal(hs.share_id, "first")
    assert_equal(hs.role, ROLE_HOST)
    assert_equal(hs.token, "")
    # No percent-decoding.
    var pct = parse_handshake(_request("/r?share=a%2Fb", _HEADERS))
    assert_equal(pct.share_id, "a%2Fb")


def test_accept_response_bytes() raises:
    assert_equal(
        _text(build_accept_response("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")),
        "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
        "Connection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n",
    )


def test_reject_response_bytes() raises:
    assert_equal(
        _text(build_reject_response("400 Bad Request", "malformed upgrade")),
        "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\n"
        "Content-Length: 17\r\nConnection: close\r\n\r\nmalformed upgrade",
    )
    assert_equal(
        _text(build_reject_response("403 Forbidden", "")),
        "HTTP/1.1 403 Forbidden\r\nContent-Type: text/plain\r\n"
        "Content-Length: 0\r\nConnection: close\r\n\r\n",
    )


def main() raises:
    test_accept_key_vectors()
    test_parse_a_full_upgrade()
    test_parse_roles()
    test_parse_header_case_and_whitespace()
    test_parse_version_other_than_13_is_still_valid()
    test_parse_refusals()
    test_parse_query_shapes()
    test_accept_response_bytes()
    test_reject_response_bytes()
    print("PASS relay test_ws_handshake")
