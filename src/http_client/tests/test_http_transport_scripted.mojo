# =============================================================================
# test_http_transport_scripted.mojo — the two recording doubles of the
# HttpTransport seam, called on a reactor their caller owns
# =============================================================================
#
# `ScriptedTransport` and `SharedScriptedTransport` answer `request[RT]` from
# canned rows and record each call. Each case here builds the reactor of a
# `BlockingRuntime` (the shape a synchronous program uses) and passes it in.
#
# The cases:
#   * ScriptedTransport answers the first row whose match is a substring of
#     url and body, records each call, and refuses a request no row matches
#     with its full message;
#   * SharedScriptedTransport does the same, and a handle from `share()`
#     reads the recording (url, method, header value, body) after the
#     transport was moved away, and adds rows the moved transport answers.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_client.http_transport import (
    HttpTransport,
    PM_METHOD_GET,
    PM_METHOD_POST,
    PM_METHOD_PUT,
    ScriptedTransport,
    SharedScriptedTransport,
    TransportResponse,
)


comptime _Rt = BlockingRuntime[NoopSink]


def _runtime() raises -> _Rt:
    return _Rt.new(NoopSink(_placeholder=UInt8(0)))


def _send[
    T: HttpTransport
](
    mut transport: T,
    method: Int,
    url: String,
    body: String,
    mut rt: _Rt,
) raises -> TransportResponse:
    """One request through the seam, on the reactor of `rt`."""
    ref reactor = rt.reactor()
    return transport.request[_Rt](
        method,
        url,
        String("Authorization"),
        String("Bearer t-1"),
        body,
        reactor,
    )


def _refusal[
    T: HttpTransport
](mut transport: T, url: String, mut rt: _Rt) -> String:
    """The message a request to `url` raises, or `<none>`."""
    try:
        _ = _send(transport, PM_METHOD_GET, url, String(""), rt)
    except e:
        return String(e)
    return String("<none>")


def test_scripted_transport_answers_the_first_matching_row_and_records() raises:
    var rt = _runtime()
    var t = ScriptedTransport()
    t.add(String("/v1/items"), 200, String('{"items":[]}'))
    t.add(String('"n":1'), 201, String('{"id":7}'))
    t.add(String(""), 404, String("{}"))

    var a = _send(
        t, PM_METHOD_GET, String("https://api.example.com/v1/items"),
        String(""), rt,
    )
    assert_equal(a.status, 200)
    assert_equal(a.body, '{"items":[]}')
    assert_true(a.is_success())
    var b = _send(
        t, PM_METHOD_POST, String("https://api.example.com/v2/x"),
        String('{"n":1}'), rt,
    )
    assert_equal(b.status, 201)
    assert_equal(b.body, '{"id":7}')
    var c = _send(
        t, PM_METHOD_PUT, String("https://api.example.com/v2/y"),
        String("{}"), rt,
    )
    assert_equal(c.status, 404)
    assert_false(c.is_success())

    assert_equal(t.call_count(), 3)
    assert_equal(t.calls[1].method, PM_METHOD_POST)
    assert_equal(t.calls[1].url, "https://api.example.com/v2/x")
    assert_equal(t.calls[1].header_name, "Authorization")
    assert_equal(t.calls[1].header_value, "Bearer t-1")
    assert_equal(t.calls[1].body, '{"n":1}')


def test_scripted_transport_refuses_a_request_no_row_matches() raises:
    var rt = _runtime()
    var t = ScriptedTransport()
    t.add(String("/v1/items"), 200, String("{}"))
    assert_equal(
        _refusal(t, String("https://api.example.com/v1/other"), rt),
        "ScriptedTransport: no canned reply matched request to"
        " https://api.example.com/v1/other",
    )
    # The refused call is still recorded.
    assert_equal(t.call_count(), 1)


def test_shared_scripted_transport_recording_survives_the_move() raises:
    var rt = _runtime()
    var spy = SharedScriptedTransport()
    spy.add(String("/v1/items"), 200, String('{"items":[]}'))
    var moved = spy.share()
    var holder = List[SharedScriptedTransport]()
    holder.append(moved^)
    # A row added through the spy is answered by the moved handle.
    spy.add(String("/v1/secrets"), 401, String('{"error":"denied"}'))

    var a = _send(
        holder[0], PM_METHOD_GET, String("https://api.example.com/v1/items"),
        String(""), rt,
    )
    assert_equal(a.status, 200)
    assert_equal(a.body, '{"items":[]}')
    var b = _send(
        holder[0], PM_METHOD_POST,
        String("https://api.example.com/v1/secrets"), String('{"k":"v"}'),
        rt,
    )
    assert_equal(b.status, 401)
    assert_equal(b.body, '{"error":"denied"}')

    assert_equal(spy.call_count(), 2)
    assert_equal(spy.url_at(0), "https://api.example.com/v1/items")
    assert_equal(spy.method_at(0), PM_METHOD_GET)
    assert_equal(spy.method_at(1), PM_METHOD_POST)
    assert_equal(spy.body_at(1), '{"k":"v"}')
    assert_equal(spy.header_value_at(1), "Bearer t-1")
    assert_true(spy.sent_header_value(String("Bearer t-1")))
    assert_false(spy.sent_header_value(String("Bearer other")))


def test_shared_scripted_transport_refuses_a_request_no_row_matches() raises:
    var rt = _runtime()
    var spy = SharedScriptedTransport()
    var t = spy.share()
    assert_equal(
        _refusal(t, String("https://api.example.com/v1/none"), rt),
        "SharedScriptedTransport: no canned reply matched request to"
        " https://api.example.com/v1/none",
    )
    assert_equal(spy.call_count(), 1)
    assert_equal(spy.url_at(0), "https://api.example.com/v1/none")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
