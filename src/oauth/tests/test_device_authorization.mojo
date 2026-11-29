# =============================================================================
# test_device_authorization.mojo: the device authorization endpoint's answer
#   of device_authorization.mojo (RFC 8628 section 3.2): its exact bytes, its
#   round trip, the RFC's own example, the defaults of the two optional
#   members, and every refusal of the parse at its boundary.
# =============================================================================
#
# main runs every test and reports every failure.
# =============================================================================

from std.testing import assert_equal

from oauth import (
    OAUTH_DEVICE_DEFAULT_INTERVAL_S,
    OAUTH_RESPONSE_MAX_BYTES,
    DeviceAuthorizationResponse,
    parse_device_authorization_response,
)


comptime DC = '"device_code":"d1"'
comptime UC = '"user_code":"BCDF-GHJK"'
comptime VU = '"verification_uri":"https://login.example/device"'
comptime EX = '"expires_in":300'


def _doc(
    dc: String = DC,
    uc: String = UC,
    vu: String = VU,
    ex: String = EX,
    extra: String = "",
) -> String:
    """A JSON object of the members given, in this order; "" leaves one out."""
    var parts = List[String]()
    for p in [dc, uc, vu, ex, extra]:
        if p.byte_length() > 0:
            parts.append(p)
    var out = String("{")
    for i in range(len(parts)):
        if i > 0:
            out += ","
        out += parts[i]
    return out + "}"


def _refusal(body: String) -> String:
    try:
        _ = parse_device_authorization_response(body)
    except e:
        return String(e)
    return String("accepted")


def _full() -> DeviceAuthorizationResponse:
    return DeviceAuthorizationResponse(
        device_code="0a1b",
        user_code="WDJB-MJHT",
        verification_uri="https://login.example/device",
        verification_uri_complete="https://login.example/device?c=WDJB-MJHT",
        expires_in=300,
        interval=5,
    )


def test_render_bytes() raises:
    """All six members in the documented order; an empty
    `verification_uri_complete` is left out and `interval` is always
    written, its default 5."""
    assert_equal(
        _full().render(),
        String('{"device_code":"0a1b","user_code":"WDJB-MJHT",')
        + '"verification_uri":"https://login.example/device",'
        + '"verification_uri_complete":"https://login.example/device?c=WDJB-MJHT",'
        + '"expires_in":300,"interval":5}',
    )
    var bare = DeviceAuthorizationResponse(
        device_code="0a1b",
        user_code="WDJB-MJHT",
        verification_uri="https://login.example/device",
        verification_uri_complete="",
        expires_in=1,
    )
    assert_equal(
        bare.render(),
        String('{"device_code":"0a1b","user_code":"WDJB-MJHT",')
        + '"verification_uri":"https://login.example/device",'
        + '"expires_in":1,"interval":5}',
    )
    assert_equal(OAUTH_DEVICE_DEFAULT_INTERVAL_S, 5)
    # A string is escaped as JSON.
    var quoted = DeviceAuthorizationResponse(
        device_code='a"b',
        user_code="U",
        verification_uri="V",
        verification_uri_complete="",
        expires_in=2,
        interval=3,
    )
    assert_equal(
        quoted.render(),
        '{"device_code":"a\\"b","user_code":"U","verification_uri":"V","expires_in":2,"interval":3}',
    )


def test_round_trip() raises:
    """What `render` writes, the parse reads back member for member."""
    var back = parse_device_authorization_response(_full().render())
    assert_equal(back.device_code, "0a1b")
    assert_equal(back.user_code, "WDJB-MJHT")
    assert_equal(back.verification_uri, "https://login.example/device")
    assert_equal(
        back.verification_uri_complete,
        "https://login.example/device?c=WDJB-MJHT",
    )
    assert_equal(back.expires_in, 300)
    assert_equal(back.interval, 5)
    assert_equal(back.render(), _full().render())
    # Without `verification_uri_complete`, and with the default interval.
    var bare = DeviceAuthorizationResponse(
        device_code="0a1b",
        user_code="WDJB-MJHT",
        verification_uri="https://login.example/device",
        verification_uri_complete="",
        expires_in=300,
    )
    var bare_back = parse_device_authorization_response(bare.render())
    assert_equal(bare_back.verification_uri_complete, "")
    assert_equal(bare_back.interval, 5)
    assert_equal(bare_back.render(), bare.render())


def test_rfc_example() raises:
    """The example answer of RFC 8628 section 3.2, with its line breaks."""
    var doc = String("{\n")
    doc += '  "device_code": "GmRhmhcxhwAzkoEqiMEg_DnyEysNkuNhszIySk9eS",\n'
    doc += '  "user_code": "WDJB-MJHT",\n'
    doc += '  "verification_uri": "https://example.com/device",\n'
    doc += '  "verification_uri_complete":\n'
    doc += '      "https://example.com/device?user_code=WDJB-MJHT",\n'
    doc += '  "expires_in": 1800,\n'
    doc += '  "interval": 5\n'
    doc += "}"
    var r = parse_device_authorization_response(doc)
    assert_equal(r.device_code, "GmRhmhcxhwAzkoEqiMEg_DnyEysNkuNhszIySk9eS")
    assert_equal(r.user_code, "WDJB-MJHT")
    assert_equal(r.verification_uri, "https://example.com/device")
    assert_equal(
        r.verification_uri_complete,
        "https://example.com/device?user_code=WDJB-MJHT",
    )
    assert_equal(r.expires_in, 1800)
    assert_equal(r.interval, 5)


def test_optional_members() raises:
    """Without `interval` the device polls every 5 s; without
    `verification_uri_complete` it reads as ""; an unknown member is
    ignored; the members may come in any order; the bounds 1 and 86400 are
    accepted."""
    var r = parse_device_authorization_response(_doc())
    assert_equal(r.interval, OAUTH_DEVICE_DEFAULT_INTERVAL_S)
    assert_equal(r.verification_uri_complete, "")
    assert_equal(r.expires_in, 300)
    var x = parse_device_authorization_response(
        _doc(extra='"interval":1,"unknown":[1,{"a":2}]')
    )
    assert_equal(x.interval, 1)
    var top = parse_device_authorization_response(
        _doc(ex='"expires_in":86400', extra='"interval":86400')
    )
    assert_equal(top.expires_in, 86400)
    assert_equal(top.interval, 86400)
    var low = parse_device_authorization_response(
        _doc(ex='"expires_in":1')
    )
    assert_equal(low.expires_in, 1)
    var reordered = parse_device_authorization_response(
        String('{"interval":7,') + EX + "," + VU + "," + UC + "," + DC + "}"
    )
    assert_equal(reordered.device_code, "d1")
    assert_equal(reordered.interval, 7)
    # Printable ASCII from 0x21 to 0x7E is accepted in the shown members.
    var edge = parse_device_authorization_response(
        _doc(uc='"user_code":"!~"', vu='"verification_uri":"!~"')
    )
    assert_equal(edge.user_code, "!~")
    assert_equal(edge.verification_uri, "!~")


def test_document_refusals() raises:
    """A body that is not one JSON object with distinct member names."""
    var what = String("OAuthError: the device authorization response")
    assert_equal(_refusal("nope"), what + " is not JSON")
    assert_equal(_refusal(""), what + " is not JSON")
    assert_equal(_refusal("[]"), what + " is not a JSON object")
    assert_equal(_refusal('"x"'), what + " is not a JSON object")
    assert_equal(
        _refusal(_doc(extra='"device_code":"d2"')),
        what + " names a member twice",
    )
    assert_equal(
        _refusal(_doc(extra='"x":{"k":1,"k":2}')),
        what + " names a member twice",
    )


def test_required_string_refusals() raises:
    """Each of the three required strings, missing, not a string and
    empty, in the order the members are read."""
    var misses = String("")
    for name in ["device_code", "user_code", "verification_uri"]:
        var n = String(name)
        var missing = String("")
        var wrong = String('"') + n + '":1'
        var empty = String('"') + n + '":""'
        var cases = List[String]()
        var wants = List[String]()
        for v in [missing, wrong, empty]:
            if n == "device_code":
                cases.append(_doc(dc=v))
            elif n == "user_code":
                cases.append(_doc(uc=v))
            else:
                cases.append(_doc(vu=v))
        wants.append(String("OAuthError: member ") + n + " is missing")
        wants.append(String("OAuthError: member ") + n + " is not a string")
        wants.append(String("OAuthError: member ") + n + " is empty")
        for i in range(len(cases)):
            var got = _refusal(cases[i])
            if got != wants[i]:
                misses += cases[i] + " -> " + got + "\n"
    assert_equal(misses, "")
    # Read in order: the device code before the user code before the URI.
    assert_equal(
        _refusal(_doc(dc="", uc="", vu="")),
        "OAuthError: member device_code is missing",
    )
    assert_equal(
        _refusal(_doc(uc="", vu="")), "OAuthError: member user_code is missing"
    )
    # A member is found by its exact name only.
    assert_equal(
        _refusal(_doc(dc='"Device_code":"d1"')),
        "OAuthError: member device_code is missing",
    )


def test_optional_string_refusals() raises:
    """A `verification_uri_complete` that is present is a non-empty
    string."""
    assert_equal(
        _refusal(_doc(extra='"verification_uri_complete":""')),
        "OAuthError: member verification_uri_complete is empty",
    )
    assert_equal(
        _refusal(_doc(extra='"verification_uri_complete":null')),
        "OAuthError: member verification_uri_complete is not a string",
    )


def test_unprintable_refusals() raises:
    """The user code and both URIs are shown to a person: a space, a
    control byte, DEL or a byte past ASCII in any of them is refused; the
    device code is opaque and may hold one."""
    var misses = String("")
    for bad in ["a b", "a\\u0000", "\\u001b[2J", "a\\u007f", "caf\\u00e9", "\\t"]:
        var b = String(bad)
        var got = _refusal(_doc(uc=String('"user_code":"') + b + '"'))
        if got != "OAuthError: member user_code holds a byte that is not printable ASCII":
            misses += String("user_code ") + b + " -> " + got + "\n"
        got = _refusal(_doc(vu=String('"verification_uri":"') + b + '"'))
        if got != "OAuthError: member verification_uri holds a byte that is not printable ASCII":
            misses += String("verification_uri ") + b + " -> " + got + "\n"
        got = _refusal(
            _doc(extra=String('"verification_uri_complete":"') + b + '"')
        )
        if got != "OAuthError: member verification_uri_complete holds a byte that is not printable ASCII":
            misses += String("verification_uri_complete ") + b + " -> " + got + "\n"
    assert_equal(misses, "")
    # Read in order: the user code is checked before the URI is read, the
    # URI before the complete URI, and the complete URI before expires_in.
    assert_equal(
        _refusal(_doc(uc='"user_code":"a b"', vu="")),
        "OAuthError: member user_code holds a byte that is not printable ASCII",
    )
    assert_equal(
        _refusal(
            _doc(
                vu='"verification_uri":"a b"',
                extra='"verification_uri_complete":"c d"',
            )
        ),
        "OAuthError: member verification_uri holds a byte that is not printable ASCII",
    )
    assert_equal(
        _refusal(_doc(ex="", extra='"verification_uri_complete":"c d"')),
        "OAuthError: member verification_uri_complete holds a byte that is not printable ASCII",
    )
    var opaque = parse_device_authorization_response(
        _doc(dc='"device_code":"a b\\u00e9"')
    )
    assert_equal(opaque.device_code, "a bé")


def test_seconds_refusals() raises:
    """`expires_in` is required and `interval` optional; each, when
    present, is an integer from 1 to 86400."""
    assert_equal(
        _refusal(_doc(ex="")), "OAuthError: member expires_in is missing"
    )
    assert_equal(
        _refusal(_doc(ex='"Expires_in":300')),
        "OAuthError: member expires_in is missing",
    )
    var misses = String("")
    for v in [
        "0",
        "-1",
        "86401",
        '"300"',
        "300.5",
        "3e2",
        "null",
        "true",
        "[300]",
        "99999999999999999999",
    ]:
        var val = String(v)
        var got = _refusal(_doc(ex=String('"expires_in":') + val))
        if got != "OAuthError: member expires_in is not an integer from 1 to 86400":
            misses += String("expires_in ") + val + " -> " + got + "\n"
        got = _refusal(_doc(extra=String('"interval":') + val))
        if got != "OAuthError: member interval is not an integer from 1 to 86400":
            misses += String("interval ") + val + " -> " + got + "\n"
    assert_equal(misses, "")
    # expires_in is read before interval.
    assert_equal(
        _refusal(_doc(ex='"expires_in":0', extra='"interval":0')),
        "OAuthError: member expires_in is not an integer from 1 to 86400",
    )


def test_size_limit() raises:
    """A body of exactly `OAUTH_RESPONSE_MAX_BYTES` is read; one byte more
    is refused before it is parsed."""
    var head = String('{"device_code":"')
    var tail = String('",') + UC + "," + VU + "," + EX + "}"
    var buf = List[UInt8]()
    buf.extend(Span(head.as_bytes()))
    while len(buf) < OAUTH_RESPONSE_MAX_BYTES - tail.byte_length():
        buf.append(0x61)
    buf.extend(Span(tail.as_bytes()))
    var at_limit = String(unsafe_from_utf8=Span(buf))
    assert_equal(at_limit.byte_length(), OAUTH_RESPONSE_MAX_BYTES)
    assert_equal(parse_device_authorization_response(at_limit).expires_in, 300)
    var over = head + "a" + String(at_limit[byte = head.byte_length() :])
    assert_equal(
        _refusal(over),
        "OAuthError: the device authorization response is longer than 65536 bytes",
    )


def test_refusal_holds_no_body_byte() raises:
    """A refusal names the member, never a byte of the body."""
    var got = _refusal(_doc(ex='"expires_in":"secret-xyz"'))
    assert_equal(
        got, "OAuthError: member expires_in is not an integer from 1 to 86400"
    )
    assert_equal(
        _refusal("secret-xyz"),
        "OAuthError: the device authorization response is not JSON",
    )


def main() raises:
    var failures = String("")
    try:
        test_render_bytes()
    except e:
        failures += String("test_render_bytes: ") + String(e) + "\n"
    try:
        test_round_trip()
    except e:
        failures += String("test_round_trip: ") + String(e) + "\n"
    try:
        test_rfc_example()
    except e:
        failures += String("test_rfc_example: ") + String(e) + "\n"
    try:
        test_optional_members()
    except e:
        failures += String("test_optional_members: ") + String(e) + "\n"
    try:
        test_document_refusals()
    except e:
        failures += String("test_document_refusals: ") + String(e) + "\n"
    try:
        test_required_string_refusals()
    except e:
        failures += String("test_required_string_refusals: ") + String(e) + "\n"
    try:
        test_optional_string_refusals()
    except e:
        failures += String("test_optional_string_refusals: ") + String(e) + "\n"
    try:
        test_unprintable_refusals()
    except e:
        failures += String("test_unprintable_refusals: ") + String(e) + "\n"
    try:
        test_seconds_refusals()
    except e:
        failures += String("test_seconds_refusals: ") + String(e) + "\n"
    try:
        test_size_limit()
    except e:
        failures += String("test_size_limit: ") + String(e) + "\n"
    try:
        test_refusal_holds_no_body_byte()
    except e:
        failures += String("test_refusal_holds_no_body_byte: ") + String(e) + "\n"
    if failures != "":
        print(failures)
        raise Error("test_device_authorization failed")
    print("PASS oauth test_device_authorization")
