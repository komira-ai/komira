# =============================================================================
# test_handshake.mojo: the opening handshake's checks and its accept key, in
# memory.
#
# The accept key: RFC 6455's example key and two more keys whose values were
# computed outside this package. `check_upgrade`: a request with every header
# right answers with the accept key, the `upgrade` token found among others in
# `Connection` and `websocket` among others in `Upgrade`, in any case; each
# header missing or wrong is refused by its own name, in the order Upgrade,
# Connection, Version, Key; a key that is not 16 bytes of base64 (not base64,
# 10 bytes, 19 bytes, empty) is refused; the version and the key are read
# from their first field. The header readers: names in any case, spaces and
# tabs around a value, two fields of one name joined, an absent header empty;
# the elements of a list trimmed and the empty ones left out.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from websocket import (
    WsUpgradeRefusal,
    check_upgrade,
    compute_accept_key,
    header_elements,
    header_value,
    is_websocket_key,
)


comptime _KEY = "dGhlIHNhbXBsZSBub25jZQ=="
comptime _ACCEPT = "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
comptime _UPGRADE = "Upgrade: websocket\r\n"
comptime _CONNECTION = "Connection: keep-alive, Upgrade\r\n"
comptime _VERSION = "Sec-WebSocket-Version: 13\r\n"
comptime _KEY_LINE = "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"


def _head(headers: String) -> String:
    return String("GET /terminal HTTP/1.1\r\nHost: example.test\r\n") + headers + "\r\n"


def _good() -> String:
    return _head(_UPGRADE + _CONNECTION + _VERSION + _KEY_LINE)


def _refusal(head: String) raises -> String:
    """The refusal's name, or `none` when the request is an upgrade."""
    var u = check_upgrade(head)
    if u.refusal:
        assert_equal(u.accept_key, "", "a refusal has no accept key")
        return String(u.refusal.value())
    return String("none")


def test_accept_key_vectors() raises:
    assert_equal(compute_accept_key(_KEY), _ACCEPT)
    assert_equal(
        compute_accept_key("x3JJHMbDL1EzLkh9GBhXDw=="), "HSmrc0sMlYUkAGmm5OPpG2HaGWk="
    )
    assert_equal(
        compute_accept_key("AQIDBAUGBwgJCgsMDQ4PEA=="), "C/0nmHhBztSRGR1CwL6Tf4ZjwpY="
    )


def test_a_good_upgrade_answers_with_the_accept_key() raises:
    var u = check_upgrade(_good())
    assert_false(Bool(u.refusal), "no refusal")
    assert_equal(u.accept_key, _ACCEPT)
    # Tokens in any case, among others, with spaces and tabs around them.
    var mixed = _head(
        "upgrade:\th2c ,  WebSocket \r\nCONNECTION: UPGRADE\r\n"
        "sec-websocket-version: 13\r\nsec-websocket-key:  " + _KEY + "\t\r\n"
    )
    var m = check_upgrade(mixed)
    assert_false(Bool(m.refusal), "mixed case and lists")
    assert_equal(m.accept_key, _ACCEPT)
    # `upgrade` in a second Connection field.
    var split = _head(
        _UPGRADE + "Connection: keep-alive\r\nConnection: upgrade\r\n"
        + _VERSION + _KEY_LINE
    )
    assert_equal(_refusal(split), "none")


def test_each_header_missing_is_refused_by_its_name() raises:
    var ok = _good()
    assert_equal(_refusal(ok.replace(_UPGRADE, "")), "NO_UPGRADE")
    assert_equal(_refusal(ok.replace(_CONNECTION, "")), "NO_CONNECTION_UPGRADE")
    assert_equal(_refusal(ok.replace(_VERSION, "")), "BAD_VERSION")
    assert_equal(_refusal(ok.replace(_KEY_LINE, "")), "BAD_KEY")
    # Nothing but the request line: the first check is the one named.
    assert_equal(_refusal(_head("")), "NO_UPGRADE")
    assert_equal(_refusal(_head(_UPGRADE)), "NO_CONNECTION_UPGRADE")
    assert_equal(_refusal(_head(_UPGRADE + _CONNECTION)), "BAD_VERSION")


def test_each_header_wrong_is_refused_by_its_name() raises:
    var ok = _good()
    assert_equal(
        _refusal(ok.replace("Upgrade: websocket", "Upgrade: h2c")), "NO_UPGRADE"
    )
    assert_equal(
        _refusal(ok.replace("Upgrade: websocket", "Upgrade: websockets")),
        "NO_UPGRADE",
    )
    assert_equal(
        _refusal(ok.replace("keep-alive, Upgrade", "keep-alive")),
        "NO_CONNECTION_UPGRADE",
    )
    assert_equal(
        _refusal(ok.replace("keep-alive, Upgrade", "keep-alive, upgraded")),
        "NO_CONNECTION_UPGRADE",
    )
    assert_equal(_refusal(ok.replace("Version: 13", "Version: 8")), "BAD_VERSION")
    assert_equal(_refusal(ok.replace("Version: 13", "Version: 13, 8")), "BAD_VERSION")
    var keys: List[String] = [
        "not base64!",
        "dGhlIHNhbXBsZQ==",
        "",
        "AAAAAAAAAAAAAAAAAAAAAAAAAA==",
        "ÿÿ",
    ]
    for ref key in keys:
        assert_equal(_refusal(ok.replace(_KEY, key)), "BAD_KEY", key)


def test_the_version_and_the_key_are_read_from_their_first_field() raises:
    var two_versions = _head(
        _UPGRADE + _CONNECTION + _VERSION + "Sec-WebSocket-Version: 8\r\n" + _KEY_LINE
    )
    assert_equal(_refusal(two_versions), "none")
    var eight_first = _head(
        _UPGRADE + _CONNECTION + "Sec-WebSocket-Version: 8\r\n" + _VERSION + _KEY_LINE
    )
    assert_equal(_refusal(eight_first), "BAD_VERSION")
    var two_keys = _head(
        _UPGRADE + _CONNECTION + _VERSION + _KEY_LINE
        + "Sec-WebSocket-Key: x3JJHMbDL1EzLkh9GBhXDw==\r\n"
    )
    assert_equal(check_upgrade(two_keys).accept_key, _ACCEPT)


def test_the_header_readers() raises:
    var head = _head(
        "X-One:  a \r\nx-one:\tb\r\nX-Empty:\r\nX-List: , p ,q,, r ,\r\n"
    )
    assert_equal(header_value(head, "x-one"), "a, b")
    assert_equal(header_value(head, "x-empty"), "")
    assert_equal(header_value(head, "x-absent"), "")
    var elements = header_elements(header_value(head, "x-list"))
    assert_equal(len(elements), 3)
    assert_equal(elements[0], "p")
    assert_equal(elements[1], "q")
    assert_equal(elements[2], "r")
    assert_equal(len(header_elements("")), 0)
    assert_true(is_websocket_key(_KEY))
    assert_false(is_websocket_key("abc=="))
    assert_false(is_websocket_key(""))


def test_the_refusals_write_their_names() raises:
    assert_equal(String(WsUpgradeRefusal.NO_UPGRADE), "NO_UPGRADE")
    assert_equal(
        String(WsUpgradeRefusal.NO_CONNECTION_UPGRADE), "NO_CONNECTION_UPGRADE"
    )
    assert_equal(String(WsUpgradeRefusal.BAD_VERSION), "BAD_VERSION")
    assert_equal(String(WsUpgradeRefusal.BAD_KEY), "BAD_KEY")
    assert_true(WsUpgradeRefusal.BAD_KEY == WsUpgradeRefusal.BAD_KEY)
    assert_true(WsUpgradeRefusal.BAD_KEY != WsUpgradeRefusal.BAD_VERSION)


def main() raises:
    test_accept_key_vectors()
    test_a_good_upgrade_answers_with_the_accept_key()
    test_each_header_missing_is_refused_by_its_name()
    test_each_header_wrong_is_refused_by_its_name()
    test_the_version_and_the_key_are_read_from_their_first_field()
    test_the_header_readers()
    test_the_refusals_write_their_names()
    print("PASS websocket test_handshake")
