# Where the generated Cloud Billing Catalog client sends.
#
# The default: `CloudCatalog` declares `option (google.api.default_host) =
# "cloudbilling.googleapis.com"`, so a client whose caller names no host
# starts there and its bearer token goes to the service it was minted for.
# The default is read off a fresh client without sending (a send would
# resolve the name, which needs outbound DNS).
#
# An override: `set_rest_host` replaces the host, and the replacement is
# what is dialled and named in the Host header (`localhost`, resolved
# without the network, through http_core's ScriptedConnector, which records
# each dial's host; no socket is used). An empty host refuses the call
# before any dial.
from std.memory import ArcPointer
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_cloudbilling.cloud_catalog import CloudCatalogClient, ListSkusRequest
from gcp_core import StaticTokenSource
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from proto_codec.codec import decode_json


comptime _RT = BlockingRuntime[NoopSink]
comptime _Client = CloudCatalogClient[ScriptedConnector, StaticTokenSource]


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _ok() -> List[UInt8]:
    var body = String('{"skus":[]}')
    return _bytes(
        String("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n")
        + "Content-Length: "
        + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n"
        + body
    )


def _request() raises -> ListSkusRequest:
    return decode_json[ListSkusRequest]('{"parent":"services/6F81-5844-456A"}')


def test_a_fresh_client_starts_at_the_default_host() raises:
    var c = _Client(
        HttpClient[ScriptedConnector].with_defaults(
            ScriptedConnector.with_stream_tls(ScriptedStream.from_read_script(_ok()))
        ),
        StaticTokenSource(String("test-access-token")),
    )
    assert_equal(c._rest_host, "cloudbilling.googleapis.com")
    assert_equal(c._client._connector.connect_call_count(), 0)


def test_set_rest_host_is_what_is_dialled() raises:
    var capture = ArcPointer[List[UInt8]](List[UInt8]())
    var c = _Client(
        HttpClient[ScriptedConnector].with_defaults(
            ScriptedConnector.with_stream_tls(
                ScriptedStream.from_read_script_with_capture(_ok(), capture)
            )
        ),
        StaticTokenSource(String("test-access-token")),
    )
    c.set_rest_host(String("localhost"))
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    _ = c.list_skus[_RT](_request(), reactor)
    assert_equal(c._client._connector.dial_hosts_len(), 1)
    assert_equal(c._client._connector.dial_host_at(0), "localhost")
    var wire = String(unsafe_from_utf8=Span(capture[]))
    assert_true(
        wire.startswith(
            "GET /v1/services/6F81-5844-456A/skus HTTP/1.1\r\nHost: localhost\r\n"
        )
    )


def test_an_empty_host_is_refused_before_a_dial() raises:
    var c = _Client(
        HttpClient[ScriptedConnector].with_defaults(
            ScriptedConnector.with_stream_tls(ScriptedStream.from_read_script(_ok()))
        ),
        StaticTokenSource(String("test-access-token")),
    )
    c.set_rest_host(String(""))
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var got = String("")
    try:
        _ = c.list_skus[_RT](_request(), reactor)
    except e:
        got = String(e)
    assert_equal(
        got,
        "CloudCatalogClient.list_skus: no REST host: the host was set empty"
        " (the service's google.api.default_host is cloudbilling.googleapis.com);"
        " call set_rest_host(host) with a host before sending",
    )
    assert_equal(c._client._connector.connect_call_count(), 0)


def main() raises:
    test_a_fresh_client_starts_at_the_default_host()
    test_set_rest_host_is_what_is_dialled()
    test_an_empty_host_is_refused_before_a_dial()
    print("OK")
