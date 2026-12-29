# =============================================================================
# wns/tests/test_wns_provider.mojo -- `WnsProvider` over fakes: a token
#   endpoint that answers from a script, a WNS that answers each wake from a
#   script, and a clock the test moves. Nothing is dialled.
# =============================================================================
#
# `_Tokens` records every token request (URL and form) and answers in order
# (`_DOWN` raises, with the form in its text, as a transport whose error
# echoes its request would). `_Wns` records every `WnsRequest` and answers
# each with the next status (`_DOWN` raises: no answer). `_Clock` reads a
# time the test sets through a second handle.
#
# What each test proves:
#   * test_wns_provider_serves_only_wns: `wns` is served; `fcm`, `apns`,
#     `webpush`, `WNS` and an unknown name are not.
#   * test_wns_send_on_the_wire: one send asks the token endpoint once with
#     the client-secret form, then POSTs to the channel URI exactly as given,
#     with that token and the body `{"id":..,"kind":..}`; a second send
#     reuses the token.
#   * test_wns_outcome_map_through_the_provider: each status WNS answers
#     reaches the caller as its outcome (200 ACCEPTED, 410 DEAD, 400, 403,
#     404, 406, 413, 500 and 503 TRANSIENT) and a send with no answer is
#     TRANSIENT, not a raise; none of them asks for another token.
#   * test_wns_401_drops_the_token: a 401 is TRANSIENT and the next send
#     fetches a new token and sends that one; a 500 drops nothing.
#   * test_wns_credential_failure_raises: a token endpoint that refuses the
#     client (400 invalid_client), answers 500, or cannot be reached makes
#     `send_one` raise `wns: no access token: ...` with oauth's fixed text
#     (no secret, no body byte), and no wake is sent; the next send asks
#     again and succeeds.
#   * test_wns_refused_channel_is_dead_and_never_gets_the_token: a channel
#     URI off `.notify.windows.com` (another host, userinfo naming the
#     suffix, http, a port) is DEAD with no token request and no wake.
#   * test_wns_token_refresh_follows_the_clock: the held token is used
#     until 60 s before it expires by the provider's clock, and fetched
#     again at that second.
#   * test_wns_in_the_registry: through `ProviderRegistry`, a fan-out over
#     wns and other credentials balances (accepted + dead + transient =
#     sent) with the 410, the refused channel and the unserved `fcm`
#     credential dead by position; a token failure stops the fan-out with
#     the provider's error.
# =============================================================================

from std.memory import ArcPointer
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from oauth import (
    OAUTH_REFRESH_SKEW_S,
    ClientSecretSource,
    TokenEndpointReply,
    TokenEndpointTransport,
    render_oauth_error,
    render_token_response,
)
from push_provider import (
    DeviceCredential,
    DeviceTransport,
    ProviderRegistry,
)
from secret_store import SecretValue

from wns import (
    WNS_LIVE_SCOPE,
    WNS_LIVE_TOKEN_ENDPOINT,
    WnsClock,
    WnsProvider,
    WnsRequest,
    WnsTransport,
)


comptime _RT = BlockingRuntime[NoopSink]
comptime _DOWN = -1
comptime _CLIENT = "ms-app://s-1-15-2-1111"
comptime _SECRET = "s3cr+t"
comptime _FORM = (
    "grant_type=client_credentials&client_id=ms-app%3A%2F%2Fs-1-15-2-1111"
    "&client_secret=s3cr%2Bt&scope=notify.windows.com"
)
comptime _CHANNEL = "https://db5.notify.windows.com/?token=AwYAAAB%2Bx"
comptime _ID = "evt-0001"
comptime _KIND = "job.failed"
comptime _WAKE = '{"id":"evt-0001","kind":"job.failed"}'
comptime _NOW: Int64 = 1_000_000


struct _Tokens(Movable, TokenEndpointTransport):
    var replies: List[TokenEndpointReply]
    var urls: List[String]
    var forms: List[String]

    def __init__(out self):
        self.replies = List[TokenEndpointReply]()
        self.urls = List[String]()
        self.forms = List[String]()

    def answer(mut self, status: Int, body: String):
        self.replies.append(TokenEndpointReply(status, body))

    def token(mut self, token: String, expires_in: Int64):
        self.answer(200, render_token_response(token, expires_in, ""))

    def post_form(mut self, url: String, form: String) raises -> TokenEndpointReply:
        self.urls.append(url)
        self.forms.append(form)
        if len(self.replies) == 0:
            raise Error(String("fake: no answer left for ") + form)
        var r = self.replies.pop(0)
        if r.status == _DOWN:
            raise Error(String("fake: connection refused sending ") + form)
        return r^


struct _Wns(Movable, WnsTransport):
    var statuses: List[Int]
    var sent: List[WnsRequest]

    def __init__(out self):
        self.statuses = List[Int]()
        self.sent = List[WnsRequest]()

    def answer(mut self, status: Int):
        self.statuses.append(status)

    def post_wake(mut self, request: WnsRequest) raises -> Int:
        self.sent.append(request.copy())
        if len(self.statuses) == 0:
            raise Error("fake: no answer left")
        var status = self.statuses.pop(0)
        if status == _DOWN:
            raise Error("fake: connection refused")
        return status


struct _Cell(Movable):
    var now: Int64

    def __init__(out self, now: Int64):
        self.now = now


struct _Clock(Movable, WnsClock):
    var _cell: ArcPointer[_Cell]

    def __init__(out self, cell: ArcPointer[_Cell]):
        self._cell = ArcPointer[_Cell](copy=cell)

    def now_unix_seconds(mut self) -> Int64:
        return self._cell[].now


comptime _Provider = WnsProvider[_Tokens, _Wns, _Clock]


def _provider(var tokens: _Tokens, var wns: _Wns, cell: ArcPointer[_Cell]) raises -> _Provider:
    return _Provider(
        ClientSecretSource[_Tokens](
            tokens^,
            SecretValue.from_string(_SECRET),
            client_id=_CLIENT,
            token_endpoint=WNS_LIVE_TOKEN_ENDPOINT,
            scope=WNS_LIVE_SCOPE,
        ),
        wns^,
        _Clock(cell),
    )


def _cell() -> ArcPointer[_Cell]:
    return ArcPointer[_Cell](_Cell(_NOW))


def _wns_credential(channel: String) -> DeviceCredential:
    return DeviceCredential(DeviceTransport.wns(), channel.copy(), String(""), String(""))


def _send(mut p: _Provider, channel: String = _CHANNEL) -> String:
    """The outcome's name, or `raised: <error>`."""
    try:
        var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        return p.send_one[_RT](
            _wns_credential(channel), _ID, _KIND, reactor
        ).name()
    except e:
        return String("raised: ") + String(e)


def test_wns_provider_serves_only_wns() raises:
    var p = _provider(_Tokens(), _Wns(), _cell())
    assert_true(p.serves(DeviceTransport.wns()))
    assert_true(p.serves(DeviceTransport(String("wns"))))
    assert_false(p.serves(DeviceTransport.fcm()))
    assert_false(p.serves(DeviceTransport.apns()))
    assert_false(p.serves(DeviceTransport.webpush()))
    assert_false(p.serves(DeviceTransport(String("WNS"))))
    assert_false(p.serves(DeviceTransport(String("carrier-pigeon"))))
    print("  test_wns_provider_serves_only_wns PASS")


def test_wns_send_on_the_wire() raises:
    var tokens = _Tokens()
    tokens.answer(200, '{"access_token":"tok-wns-1","token_type":"bearer","expires_in":86400}')
    var wns = _Wns()
    wns.answer(200)
    wns.answer(200)
    var p = _provider(tokens^, wns^, _cell())
    assert_equal(_send(p), "accepted")
    assert_equal(len(p.tokens().transport().forms), 1)
    assert_equal(p.tokens().transport().urls[0], "https://login.live.com/accesstoken.srf")
    assert_equal(p.tokens().transport().forms[0], _FORM)
    assert_equal(len(p.transport().sent), 1)
    assert_equal(p.transport().sent[0].channel_uri, _CHANNEL)
    assert_equal(p.transport().sent[0].access_token, "tok-wns-1")
    assert_equal(p.transport().sent[0].body, _WAKE)
    # The second send reuses the held token.
    assert_equal(_send(p), "accepted")
    assert_equal(len(p.tokens().transport().forms), 1)
    assert_equal(len(p.transport().sent), 2)
    assert_equal(p.transport().sent[1].access_token, "tok-wns-1")
    print("  test_wns_send_on_the_wire PASS")


def test_wns_outcome_map_through_the_provider() raises:
    var tokens = _Tokens()
    tokens.token("tok-1", 3600)
    var wns = _Wns()
    var statuses = [200, 410, 400, 403, 404, 406, 413, 500, 503, _DOWN]
    var expected = [
        "accepted", "dead", "transient", "transient", "transient",
        "transient", "transient", "transient", "transient", "transient",
    ]
    for i in range(len(statuses)):
        wns.answer(statuses[i])
    var p = _provider(tokens^, wns^, _cell())
    for i in range(len(statuses)):
        assert_equal(_send(p), String(expected[i]), String(statuses[i]))
    assert_equal(len(p.transport().sent), len(statuses))
    assert_equal(len(p.tokens().transport().forms), 1, "one token for every send")
    print("  test_wns_outcome_map_through_the_provider PASS")


def test_wns_401_drops_the_token() raises:
    var tokens = _Tokens()
    tokens.token("tok-1", 3600)
    tokens.token("tok-2", 3600)
    var wns = _Wns()
    wns.answer(401)
    wns.answer(200)
    wns.answer(500)
    wns.answer(200)
    var p = _provider(tokens^, wns^, _cell())
    assert_equal(_send(p), "transient", "a 401 is not a dead device")
    assert_equal(_send(p), "accepted")
    assert_equal(len(p.tokens().transport().forms), 2, "the 401 dropped tok-1")
    assert_equal(p.transport().sent[0].access_token, "tok-1")
    assert_equal(p.transport().sent[1].access_token, "tok-2")
    assert_equal(_send(p), "transient")
    assert_equal(_send(p), "accepted")
    assert_equal(len(p.tokens().transport().forms), 2, "a 500 drops nothing")
    assert_equal(p.transport().sent[3].access_token, "tok-2")
    print("  test_wns_401_drops_the_token PASS")


def test_wns_credential_failure_raises() raises:
    var tokens = _Tokens()
    tokens.answer(400, '{"error":"invalid_client","error_description":"s3cr+t is wrong"}')
    tokens.answer(500, "s3cr+t")
    tokens.answer(_DOWN, "")
    tokens.token("tok-1", 3600)
    var wns = _Wns()
    wns.answer(200)
    var p = _provider(tokens^, wns^, _cell())
    assert_equal(
        _send(p),
        "raised: wns: no access token: OAuthError: the token endpoint answered 400 invalid_client",
    )
    assert_equal(
        _send(p), "raised: wns: no access token: OAuthError: the token endpoint answered 500"
    )
    assert_equal(
        _send(p), "raised: wns: no access token: OAuthError: the token request failed"
    )
    assert_equal(len(p.transport().sent), 0, "no wake without a token")
    assert_equal(_send(p), "accepted", "the next send asks again")
    assert_equal(len(p.tokens().transport().forms), 4)
    assert_equal(len(p.transport().sent), 1)
    print("  test_wns_credential_failure_raises PASS")


def test_wns_refused_channel_is_dead_and_never_gets_the_token() raises:
    var tokens = _Tokens()
    tokens.token("tok-1", 3600)
    var p = _provider(tokens^, _Wns(), _cell())
    var channels = [
        "https://evil.example/?token=x",
        "https://db5.notify.windows.com@evil.example/",
        "http://db5.notify.windows.com/?token=x",
        "https://db5.notify.windows.com:8443/?token=x",
        "",
    ]
    for i in range(len(channels)):
        assert_equal(_send(p, String(channels[i])), "dead", String(channels[i]))
    assert_equal(len(p.tokens().transport().forms), 0, "no token was asked for")
    assert_equal(len(p.transport().sent), 0, "nothing was dialled")
    print("  test_wns_refused_channel_is_dead_and_never_gets_the_token PASS")


def test_wns_token_refresh_follows_the_clock() raises:
    var tokens = _Tokens()
    tokens.token("tok-1", 300)
    tokens.token("tok-2", 300)
    var wns = _Wns()
    for _ in range(3):
        wns.answer(200)
    var cell = _cell()
    var p = _provider(tokens^, wns^, cell)
    assert_equal(_send(p), "accepted")
    cell[].now = _NOW + 300 - OAUTH_REFRESH_SKEW_S - 1
    assert_equal(_send(p), "accepted")
    assert_equal(len(p.tokens().transport().forms), 1, "held until exp - 60")
    cell[].now = _NOW + 300 - OAUTH_REFRESH_SKEW_S
    assert_equal(_send(p), "accepted")
    assert_equal(len(p.tokens().transport().forms), 2, "fetched at exp - 60")
    assert_equal(p.transport().sent[1].access_token, "tok-1")
    assert_equal(p.transport().sent[2].access_token, "tok-2")
    print("  test_wns_token_refresh_follows_the_clock PASS")


def test_wns_in_the_registry() raises:
    var tokens = _Tokens()
    tokens.token("tok-1", 3600)
    var wns = _Wns()
    wns.answer(200)
    wns.answer(410)
    wns.answer(503)
    var registry = ProviderRegistry[_Provider](_provider(tokens^, wns^, _cell()))
    var devices = List[DeviceCredential]()
    devices.append(_wns_credential(_CHANNEL))
    devices.append(_wns_credential("https://db6.notify.windows.com/?token=gone"))
    devices.append(_wns_credential("https://evil.example/?token=x"))
    devices.append(DeviceCredential.fcm(String("fcm-token")))
    devices.append(_wns_credential("https://db7.notify.windows.com/?token=busy"))
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var r = registry.notify[_RT](devices, _ID, _KIND, reactor)
    assert_equal(r.sent(), 5)
    assert_equal(r.accepted(), 1)
    assert_equal(r.dead(), 3)
    assert_equal(r.transient(), 1)
    assert_equal(r.accepted() + r.dead() + r.transient(), r.sent())
    var dead = r.dead_positions()
    assert_equal(len(dead), 3)
    assert_equal(dead[0], 1)
    assert_equal(dead[1], 2)
    assert_equal(dead[2], 3)

    var refusing = _Tokens()
    refusing.answer(400, render_oauth_error("invalid_client"))
    var stopped = ProviderRegistry[_Provider](_provider(refusing^, _Wns(), _cell()))
    var msg = String("<no raise>")
    try:
        _ = stopped.notify[_RT](devices, _ID, _KIND, reactor)
    except e:
        msg = String(e)
    assert_equal(
        msg, "wns: no access token: OAuthError: the token endpoint answered 400 invalid_client"
    )
    print("  test_wns_in_the_registry PASS")


def main() raises:
    test_wns_provider_serves_only_wns()
    test_wns_send_on_the_wire()
    test_wns_outcome_map_through_the_provider()
    test_wns_401_drops_the_token()
    test_wns_credential_failure_raises()
    test_wns_refused_channel_is_dead_and_never_gets_the_token()
    test_wns_token_refresh_follows_the_clock()
    test_wns_in_the_registry()
    print("PASS wns provider")
