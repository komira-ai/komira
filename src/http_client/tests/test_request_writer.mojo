# =============================================================================
# src/http_client/tests/test_request_writer.mojo
# =============================================================================

from std.testing import assert_equal, assert_true

from http_client.body import BytesBody, EmptyBody
from http_client.client import (
    HttpClientConfig,
    build_delete_request,
    build_get_request,
    build_head_request,
    build_request_with_body,
    build_streaming_request,
)
from http_client.header_map import HeaderMap
from http_client.request_writer import (
    drain_body_into,
    method_delete,
    method_get,
    method_head,
    method_post,
    method_put,
    serialize_request_head,
)
from http_client.url import Url


def _bytes_to_str(buf: List[UInt8]) -> String:
    var out = String()
    var i = 0
    while i < buf.__len__():
        out = out + chr(Int(buf[i]))
        i = i + 1
    return out^


def test_get_minimal() raises:
    var url = Url.parse(String("http://example.com/health"))
    var hdrs = HeaderMap()
    var out = List[UInt8]()
    serialize_request_head(method_get(), url, hdrs, 0, out)
    var wire = _bytes_to_str(out)
    var expected = String(
        "GET /health HTTP/1.1\r\n"
        "Host: example.com\r\n"
        "User-Agent: komira-http/1.0\r\n"
        "Content-Length: 0\r\n"
        "\r\n"
    )
    assert_equal(wire, expected)


def test_get_with_query() raises:
    var url = Url.parse(String("http://example.com/search?q=test&n=5"))
    var hdrs = HeaderMap()
    var out = List[UInt8]()
    serialize_request_head(method_get(), url, hdrs, 0, out)
    var wire = _bytes_to_str(out)
    # First line must include the query.
    assert_true(wire.startswith(String("GET /search?q=test&n=5 HTTP/1.1\r\n")))


def test_authority_with_explicit_port() raises:
    var url = Url.parse(String("http://localhost:8080/x"))
    var hdrs = HeaderMap()
    var out = List[UInt8]()
    serialize_request_head(method_get(), url, hdrs, 0, out)
    var wire = _bytes_to_str(out)
    assert_true(wire.find(String("Host: localhost:8080\r\n")).or_else(-1) >= 0)


def test_authority_omits_default_port_for_https() raises:
    var url = Url.parse(String("https://api.example.com:443/data"))
    var hdrs = HeaderMap()
    var out = List[UInt8]()
    serialize_request_head(method_get(), url, hdrs, 0, out)
    var wire = _bytes_to_str(out)
    # 443 is default for https — must be omitted.
    assert_true(wire.find(String("Host: api.example.com\r\n")).or_else(-1) >= 0)


def test_caller_set_host_overrides() raises:
    var url = Url.parse(String("http://192.0.2.1/x"))
    var hdrs = HeaderMap()
    hdrs.insert(String("Host"), String("real-host.example.com"))
    var out = List[UInt8]()
    serialize_request_head(method_get(), url, hdrs, 0, out)
    var wire = _bytes_to_str(out)
    # Default Host should NOT be injected when the caller set one.
    # HeaderMap lowercases names on insert; emission is the lowercase
    # canonical form (HTTP is case-insensitive on the wire).
    assert_true(wire.find(String("host: real-host.example.com\r\n")).or_else(-1) >= 0)
    # And we must NOT have a separate Host line with the URL's host.
    assert_true(wire.find(String("192.0.2.1")).or_else(-1) < 0)


def test_caller_set_user_agent_overrides() raises:
    var url = Url.parse(String("http://example.com/x"))
    var hdrs = HeaderMap()
    hdrs.insert(String("User-Agent"), String("custom-agent/2.0"))
    var out = List[UInt8]()
    serialize_request_head(method_get(), url, hdrs, 0, out)
    var wire = _bytes_to_str(out)
    # Lowercase emission per HeaderMap canonicalization.
    assert_true(wire.find(String("user-agent: custom-agent/2.0\r\n")).or_else(-1) >= 0)
    # Default UA must NOT appear.
    assert_true(wire.find(String("komira-http/1.0")).or_else(-1) < 0)


def test_post_with_body() raises:
    var url = Url.parse(String("http://api.example.com/items"))
    var hdrs = HeaderMap()
    hdrs.insert(String("Content-Type"), String("application/json"))
    var out = List[UInt8]()
    serialize_request_head(method_post(), url, hdrs, 13, out)
    var wire = _bytes_to_str(out)
    assert_true(wire.startswith(String("POST /items HTTP/1.1\r\n")))
    assert_true(wire.find(String("Content-Length: 13\r\n")).or_else(-1) >= 0)
    assert_true(wire.find(String("content-type: application/json\r\n")).or_else(-1) >= 0)


def test_put_with_chunked_te() raises:
    """content_length=-1 triggers Transfer-Encoding: chunked."""
    var url = Url.parse(String("http://api.example.com/large"))
    var hdrs = HeaderMap()
    var out = List[UInt8]()
    serialize_request_head(method_put(), url, hdrs, -1, out)
    var wire = _bytes_to_str(out)
    assert_true(wire.find(String("Transfer-Encoding: chunked\r\n")).or_else(-1) >= 0)
    # No Content-Length should appear.
    assert_true(wire.find(String("Content-Length")).or_else(-1) < 0)


def test_caller_cl_overrides_injected() raises:
    var url = Url.parse(String("http://x.io/y"))
    var hdrs = HeaderMap()
    hdrs.insert(String("Content-Length"), String("42"))
    var out = List[UInt8]()
    # Caller says content_length=10, but their header says 42 — caller wins.
    serialize_request_head(method_post(), url, hdrs, 10, out)
    var wire = _bytes_to_str(out)
    assert_true(wire.find(String("content-length: 42\r\n")).or_else(-1) >= 0)
    # No second Content-Length line with 10.
    assert_true(wire.find(String("Content-Length: 10\r\n")).or_else(-1) < 0)


def test_head_method() raises:
    var url = Url.parse(String("http://example.com/"))
    var hdrs = HeaderMap()
    var out = List[UInt8]()
    serialize_request_head(method_head(), url, hdrs, 0, out)
    var wire = _bytes_to_str(out)
    assert_true(wire.startswith(String("HEAD / HTTP/1.1\r\n")))


def test_terminator_present() raises:
    var url = Url.parse(String("http://example.com/"))
    var hdrs = HeaderMap()
    var out = List[UInt8]()
    serialize_request_head(method_get(), url, hdrs, 0, out)
    # The buffer must end with CRLFCRLF.
    var n = out.__len__()
    assert_true(n >= 4)
    assert_equal(Int(out[n - 4]), 0x0D)
    assert_equal(Int(out[n - 3]), 0x0A)
    assert_equal(Int(out[n - 2]), 0x0D)
    assert_equal(Int(out[n - 1]), 0x0A)


def test_drain_empty_body() raises:
    var b = EmptyBody.new()
    var out = List[UInt8]()
    var n = drain_body_into(b, out)
    assert_equal(n, 0)
    assert_equal(out.__len__(), 0)


def test_drain_bytes_body() raises:
    var b = BytesBody.from_str(String("hello world"))
    var out = List[UInt8]()
    var n = drain_body_into(b, out)
    assert_equal(n, 11)
    assert_equal(out.__len__(), 11)
    assert_equal(_bytes_to_str(out), String("hello world"))


# -----------------------------------------------------------------------------
# The User-Agent the client adds when a request sets none
# (`HttpClientConfig.default_user_agent`).
# -----------------------------------------------------------------------------


def _config_with_user_agent(agent: Optional[String]) -> HttpClientConfig:
    var config = HttpClientConfig.defaults()
    config.default_user_agent = agent
    return config^


def _post_head(
    config: HttpClientConfig,
    request_agent: Optional[String] = None,
    signature: Bool = False,
) raises -> String:
    """The bytes `build_request_with_body` writes for a 5-byte POST whose
    request sets `request_agent` as its User-Agent (none when `None`) and,
    when `signature`, an `X-Signature` header."""
    var headers = HeaderMap()
    if request_agent:
        headers.insert(String("User-Agent"), request_agent.value())
    if signature:
        headers.insert(String("X-Signature"), String("v1=abc"))
    var url = Url.parse(String("http://example.com/hook"))
    var req = build_request_with_body(
        method_post(),
        url^,
        headers^,
        BytesBody.from_str(String("hello")),
        config,
    )
    return _bytes_to_str(req.request_bytes)


def _count(haystack: String, needle: String) -> Int:
    var n = 0
    var at = haystack.find(needle).or_else(-1)
    while at >= 0:
        n = n + 1
        at = haystack.find(needle, at + needle.byte_length()).or_else(-1)
    return n


def test_config_defaults_carry_the_komira_user_agent() raises:
    var config = HttpClientConfig.defaults()
    assert_true(Bool(config.default_user_agent))
    assert_equal(config.default_user_agent.value(), String("komira-http/1.0"))
    var serving = HttpClientConfig.for_serving_ceiling(5_000_000)
    assert_equal(serving.default_user_agent.value(), String("komira-http/1.0"))


def test_default_config_writes_the_default_user_agent_once() raises:
    var wire = _post_head(HttpClientConfig.defaults())
    assert_equal(
        wire,
        String(
            "POST /hook HTTP/1.1\r\n"
            "Host: example.com\r\n"
            "User-Agent: komira-http/1.0\r\n"
            "Content-Length: 5\r\n"
            "\r\n"
            "hello"
        ),
    )
    assert_equal(_count(wire, String("User-Agent")), 1)


def test_no_default_user_agent_writes_no_user_agent_line() raises:
    var with_default = _post_head(HttpClientConfig.defaults(), signature=True)
    var bare = _post_head(_config_with_user_agent(None), signature=True)
    assert_equal(
        bare,
        String(
            "POST /hook HTTP/1.1\r\n"
            "Host: example.com\r\n"
            "Content-Length: 5\r\n"
            "x-signature: v1=abc\r\n"
            "\r\n"
            "hello"
        ),
    )
    # Byte for byte the default head without its User-Agent line.
    assert_equal(
        bare,
        with_default.replace(
            String("User-Agent: komira-http/1.0\r\n"), String("")
        ),
    )
    assert_equal(_count(bare.lower(), String("user-agent")), 0)


def test_configured_user_agent_is_written_in_place_of_the_default() raises:
    var wire = _post_head(
        _config_with_user_agent(String("probe/3.1"))
    )
    assert_equal(
        wire,
        String(
            "POST /hook HTTP/1.1\r\n"
            "Host: example.com\r\n"
            "User-Agent: probe/3.1\r\n"
            "Content-Length: 5\r\n"
            "\r\n"
            "hello"
        ),
    )


def test_empty_configured_user_agent_is_written_verbatim() raises:
    """An empty value is a value, not "none": only `None` drops the line."""
    var wire = _post_head(_config_with_user_agent(String("")))
    assert_equal(
        wire,
        String(
            "POST /hook HTTP/1.1\r\n"
            "Host: example.com\r\n"
            "User-Agent: \r\n"
            "Content-Length: 5\r\n"
            "\r\n"
            "hello"
        ),
    )


def test_request_user_agent_wins_under_every_config() raises:
    var expected = String(
        "POST /hook HTTP/1.1\r\n"
        "Host: example.com\r\n"
        "Content-Length: 5\r\n"
        "user-agent: custom-agent/2.0\r\n"
        "\r\n"
        "hello"
    )
    var configs = List[HttpClientConfig]()
    configs.append(HttpClientConfig.defaults())
    configs.append(_config_with_user_agent(None))
    configs.append(_config_with_user_agent(String("probe/3.1")))
    for i in range(len(configs)):
        var wire = _post_head(configs[i], String("custom-agent/2.0"))
        assert_equal(wire, expected)
        assert_equal(_count(wire.lower(), String("user-agent")), 1)


def _builder_wires(
    config: HttpClientConfig, request_agent: Optional[String]
) raises -> List[String]:
    """What each builder writes for `/x` with `config`, the request setting
    `request_agent` as its User-Agent (none when `None`): GET, HEAD, DELETE,
    a buffered POST of `hi` and a streaming POST of `hi` (head only)."""
    var url = String("http://example.com/x")
    var wires = List[String]()

    def _headers(agent: Optional[String]) raises -> HeaderMap:
        var h = HeaderMap()
        if agent:
            h.insert(String("User-Agent"), agent.value())
        return h^

    var get = build_get_request(
        Url.parse(url), _headers(request_agent), config
    )
    wires.append(_bytes_to_str(get.request_bytes))
    var head = build_head_request(
        Url.parse(url), _headers(request_agent), config
    )
    wires.append(_bytes_to_str(head.request_bytes))
    var delete = build_delete_request(
        Url.parse(url), _headers(request_agent), config
    )
    wires.append(_bytes_to_str(delete.request_bytes))
    var post = build_request_with_body(
        method_post(),
        Url.parse(url),
        _headers(request_agent),
        BytesBody.from_str(String("hi")),
        config,
    )
    wires.append(_bytes_to_str(post.request_bytes))
    var stream = build_streaming_request(
        method_post(),
        Url.parse(url),
        _headers(request_agent),
        BytesBody.from_str(String("hi")),
        config,
    )
    wires.append(_bytes_to_str(stream.request_bytes))
    return wires^


def _builder_expected(agent_line: String) -> List[String]:
    """The heads `_builder_wires` should give, with `agent_line` (a whole
    header line or empty) where the default User-Agent goes and an empty
    caller header block."""
    var host = String("Host: example.com\r\n")
    var out = List[String]()
    out.append("GET /x HTTP/1.1\r\n" + host + agent_line
        + "Content-Length: 0\r\n\r\n")
    out.append("HEAD /x HTTP/1.1\r\n" + host + agent_line
        + "Content-Length: 0\r\n\r\n")
    out.append("DELETE /x HTTP/1.1\r\n" + host + agent_line
        + "Content-Length: 0\r\n\r\n")
    out.append("POST /x HTTP/1.1\r\n" + host + agent_line
        + "Content-Length: 2\r\n\r\nhi")
    # The streaming builder writes the head only; the body goes later.
    out.append("POST /x HTTP/1.1\r\n" + host + agent_line
        + "Content-Length: 2\r\n\r\n")
    return out^


def test_every_builder_writes_the_config_user_agent() raises:
    var cases = List[Tuple[Optional[String], String]]()
    cases.append((Optional[String](None), String("")))
    cases.append((
        Optional[String](String("komira-http/1.0")),
        String("User-Agent: komira-http/1.0\r\n"),
    ))
    cases.append((
        Optional[String](String("probe/3.1")),
        String("User-Agent: probe/3.1\r\n"),
    ))
    for c in range(len(cases)):
        var config = _config_with_user_agent(cases[c][0])
        var wires = _builder_wires(config, None)
        var expected = _builder_expected(cases[c][1])
        for i in range(len(wires)):
            assert_equal(wires[i], expected[i])


def test_every_builder_writes_the_request_user_agent_under_every_config(
) raises:
    var configs = List[HttpClientConfig]()
    configs.append(HttpClientConfig.defaults())
    configs.append(_config_with_user_agent(None))
    configs.append(_config_with_user_agent(String("probe/3.1")))
    for c in range(len(configs)):
        var wires = _builder_wires(configs[c], String("custom-agent/2.0"))
        var bare = _builder_expected(String(""))
        for i in range(len(wires)):
            # The request's own header follows the injected ones, at the
            # end of the head (the one blank line in these heads).
            var expected = bare[i].replace(
                String("\r\n\r\n"),
                String("\r\nuser-agent: custom-agent/2.0\r\n\r\n"),
            )
            assert_equal(wires[i], expected)
            assert_equal(_count(wires[i].lower(), String("user-agent")), 1)


def test_builders_without_a_config_write_the_default_user_agent() raises:
    var get = build_get_request(
        Url.parse(String("http://example.com/x")), HeaderMap()
    )
    assert_equal(
        _bytes_to_str(get.request_bytes),
        String(
            "GET /x HTTP/1.1\r\nHost: example.com\r\n"
            "User-Agent: komira-http/1.0\r\nContent-Length: 0\r\n\r\n"
        ),
    )


def test_writer_takes_no_default_user_agent() raises:
    var url = Url.parse(String("http://example.com/x"))
    var out = List[UInt8]()
    serialize_request_head(method_delete(), url, HeaderMap(), 0, out, None)
    assert_equal(
        _bytes_to_str(out),
        String(
            "DELETE /x HTTP/1.1\r\nHost: example.com\r\n"
            "Content-Length: 0\r\n\r\n"
        ),
    )


def main() raises:
    test_get_minimal()
    test_get_with_query()
    test_authority_with_explicit_port()
    test_authority_omits_default_port_for_https()
    test_caller_set_host_overrides()
    test_caller_set_user_agent_overrides()
    test_post_with_body()
    test_put_with_chunked_te()
    test_caller_cl_overrides_injected()
    test_head_method()
    test_terminator_present()
    test_drain_empty_body()
    test_drain_bytes_body()
    test_config_defaults_carry_the_komira_user_agent()
    test_default_config_writes_the_default_user_agent_once()
    test_no_default_user_agent_writes_no_user_agent_line()
    test_configured_user_agent_is_written_in_place_of_the_default()
    test_empty_configured_user_agent_is_written_verbatim()
    test_request_user_agent_wins_under_every_config()
    test_every_builder_writes_the_config_user_agent()
    test_every_builder_writes_the_request_user_agent_under_every_config()
    test_builders_without_a_config_write_the_default_user_agent()
    test_writer_takes_no_default_user_agent()
    print("OK: test_request_writer")
