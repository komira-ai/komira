# =============================================================================
# test_client_secret.mojo: the `client_credentials` grant with a client
#   secret in the form, and `ClientSecretSource` (client_secret.mojo), over a
#   scripted transport that records every request and replays canned
#   answers.
# =============================================================================
#
# What each test proves:
# - test_secret_request_on_the_wire: the exact form a token endpoint
#   receives (grant type, client id, secret, scope, in that order and
#   percent-encoded, the scope left out when ""), sent to the endpoint
#   asked for; the client id and secret read back from it by `parse_form`.
# - test_secret_answer_read: an answer in the shape a WNS token endpoint
#   gives (`token_type` in lower case, a lifetime of a day, a member this
#   package does not know) is read to its token and lifetime.
# - test_secret_failures: each failure's exact message, the same texts as
#   the assertion client's; the transport's own text (which holds the form,
#   and so the secret) and a body's description never appear.
# - test_secret_argument_refusals: each refused argument by its exact
#   message, for the function and the source, refused before any request is
#   sent; the accepting side of each byte bound.
# - test_secret_source_refresh: a token is fetched on first use, served
#   until 60 s before it expires (the boundary second on each side) and
#   fetched again from then on.
# - test_secret_failed_refresh_never_serves_stale: a refresh that fails
#   raises while the former token has not expired, and the source holds
#   nothing after it.
# - test_secret_invalidate: after `invalidate()` the next call fetches
#   though the held token had not reached its refresh time; with nothing
#   held it changes nothing; a failed fetch after it raises.
# - test_secret_time_bounds: a negative time and one too late for an
#   expiry, refused before any request.
#
# main runs every test and reports every failure.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from oauth import (
    OAUTH_REFRESH_SKEW_S,
    ClientSecretSource,
    TokenEndpointReply,
    TokenEndpointTransport,
    client_secret_form,
    fetch_client_secret_token,
    parse_form,
    render_oauth_error,
    render_token_response,
)
from secret_store import SecretValue


comptime CLIENT = "ms-app://s-1-15-2-1111"
comptime SECRET = "s3cr+t/=x y"
comptime ENDPOINT = "https://login.example/accesstoken.srf"
comptime SCOPE = "notify.windows.com"
comptime NOW: Int64 = 1000000
# A status the scripted transport reads as "raise instead of answering".
comptime DOWN = -1
comptime EXPECTED_FORM = (
    "grant_type=client_credentials&client_id=ms-app%3A%2F%2Fs-1-15-2-1111"
    "&client_secret=s3cr%2Bt%2F%3Dx%20y&scope=notify.windows.com"
)


struct Scripted(TokenEndpointTransport, Movable, Deinitable):
    """Answers from `replies` in order (status `DOWN` raises, with the
    request in its text); records every URL and form."""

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

    def down(mut self):
        self.answer(DOWN, "")

    def post_form(mut self, url: String, form: String) raises -> TokenEndpointReply:
        self.urls.append(url)
        self.forms.append(form)
        if len(self.replies) == 0:
            raise Error(String("scripted: no answer left for ") + form)
        var r = self.replies.pop(0)
        if r.status == DOWN:
            raise Error(String("scripted: connection refused sending ") + form)
        return r^


def _secret(text: String = SECRET) raises -> SecretValue:
    return SecretValue.from_string(text)


def _source(var t: Scripted, scope: String = SCOPE) raises -> ClientSecretSource[Scripted]:
    return ClientSecretSource[Scripted](
        t^, _secret(), client_id=CLIENT, token_endpoint=ENDPOINT, scope=scope
    )


def _fetch(
    mut t: Scripted,
    secret: String = SECRET,
    client_id: String = CLIENT,
    token_endpoint: String = ENDPOINT,
    scope: String = SCOPE,
) raises -> String:
    var r = fetch_client_secret_token(
        t,
        _secret(secret),
        client_id=client_id,
        token_endpoint=token_endpoint,
        scope=scope,
    )
    return r.access_token.copy()


def _fetch_refusal(
    mut t: Scripted,
    secret: String = SECRET,
    client_id: String = CLIENT,
    token_endpoint: String = ENDPOINT,
    scope: String = SCOPE,
) -> String:
    try:
        _ = _fetch(t, secret, client_id, token_endpoint, scope)
    except e:
        return String(e)
    return String("accepted")


def _source_refusal(
    secret: String = SECRET,
    client_id: String = CLIENT,
    token_endpoint: String = ENDPOINT,
    scope: String = SCOPE,
) -> String:
    try:
        _ = ClientSecretSource[Scripted](
            Scripted(),
            _secret(secret),
            client_id=client_id,
            token_endpoint=token_endpoint,
            scope=scope,
        )
    except e:
        return String(e)
    return String("accepted")


def _token_at(mut s: ClientSecretSource[Scripted], now: Int64) -> String:
    try:
        return s.access_token(now)
    except e:
        return String("raised: ") + String(e)


def test_secret_request_on_the_wire() raises:
    var t = Scripted()
    t.token("tok-1", 300)
    t.token("tok-2", 300)
    assert_equal(_fetch(t), "tok-1")
    assert_equal(_fetch(t, scope=""), "tok-2")
    assert_equal(len(t.urls), 2)
    assert_equal(t.urls[0], ENDPOINT)
    assert_equal(t.forms[0], EXPECTED_FORM)
    assert_equal(
        t.forms[1],
        "grant_type=client_credentials&client_id=ms-app%3A%2F%2Fs-1-15-2-1111"
        "&client_secret=s3cr%2Bt%2F%3Dx%20y",
        "no scope member when the scope is empty",
    )
    var p = parse_form(t.forms[0])
    assert_equal(len(p), 4)
    assert_equal(p.get("client_id").value(), CLIENT)
    assert_equal(p.get("client_secret").value(), SECRET)
    assert_equal(p.get("scope").value(), SCOPE)
    # The body is the one client_secret_form writes; a scope that needs
    # escaping is escaped.
    assert_equal(
        client_secret_form(_secret(), client_id=CLIENT, scope=SCOPE), EXPECTED_FORM
    )
    assert_equal(
        client_secret_form(
            _secret("k"), client_id="c", scope="https://wns.example/.default"
        ),
        "grant_type=client_credentials&client_id=c&client_secret=k"
        "&scope=https%3A%2F%2Fwns.example%2F.default",
    )


def test_secret_answer_read() raises:
    var t = Scripted()
    t.answer(
        200,
        '{"access_token":"EgAc+Q/c=","token_type":"bearer","expires_in":86400,"ext_expires_in":86400}',
    )
    var r = fetch_client_secret_token(
        t, _secret(), client_id=CLIENT, token_endpoint=ENDPOINT, scope=SCOPE
    )
    assert_equal(r.access_token, "EgAc+Q/c=")
    assert_equal(r.expires_in, 86400)
    assert_equal(r.scope, "")


def test_secret_failures() raises:
    var t = Scripted()
    t.down()
    var down = _fetch_refusal(t)
    assert_equal(down, "OAuthError: the token request failed")
    assert_false("s3cr" in down, "the transport's text, which holds the secret, is dropped")
    t.answer(400, String('{"error":"invalid_client","error_description":"s3cr+t/=x y"}'))
    assert_equal(_fetch_refusal(t), "OAuthError: the token endpoint answered 400 invalid_client")
    t.answer(401, render_oauth_error("not-a-code"))
    assert_equal(_fetch_refusal(t), "OAuthError: the token endpoint answered 401 not a known code")
    t.answer(500, "s3cr+t/=x y")
    assert_equal(_fetch_refusal(t), "OAuthError: the token endpoint answered 500")
    for status in [199, 201, 299]:
        t.answer(status, render_token_response("tok", 300, ""))
        assert_equal(
            _fetch_refusal(t),
            String("OAuthError: the token endpoint answered ") + String(status),
        )
    t.answer(200, '{"access_token":"tok","token_type":"mac","expires_in":300}')
    assert_equal(_fetch_refusal(t), "OAuthError: member token_type is not Bearer")
    t.answer(200, '{"access_token":"tok","token_type":"bearer","expires_in":86401}')
    assert_equal(
        _fetch_refusal(t),
        "OAuthError: member expires_in is not an integer from 1 to 86400",
    )
    t.answer(200, "s3cr+t/=x y")
    assert_equal(_fetch_refusal(t), "OAuthError: the token response is not JSON")
    assert_equal(len(t.replies), 0, "every answer was asked for")


def test_secret_argument_refusals() raises:
    var t = Scripted()
    assert_equal(_fetch_refusal(t, client_id=""), "OAuthError: the client_id is empty")
    assert_equal(
        _fetch_refusal(t, client_id="c\x1f"),
        "OAuthError: the client_id holds a byte outside 0x20 to 0x7E",
    )
    assert_equal(
        _fetch_refusal(t, client_id="c\x7f"),
        "OAuthError: the client_id holds a byte outside 0x20 to 0x7E",
    )
    assert_equal(_fetch_refusal(t, secret=""), "OAuthError: the client secret is empty")
    assert_equal(
        _fetch_refusal(t, secret="s3cr\n"),
        "OAuthError: the client secret holds a byte outside 0x20 to 0x7E",
    )
    assert_equal(
        _fetch_refusal(t, secret="s3cr\x7f"),
        "OAuthError: the client secret holds a byte outside 0x20 to 0x7E",
    )
    assert_equal(
        _fetch_refusal(t, secret="s3cré"),
        "OAuthError: the client secret holds a byte outside 0x20 to 0x7E",
    )
    assert_equal(
        _fetch_refusal(t, token_endpoint="http://login.example/accesstoken.srf"),
        "OAuthError: the token endpoint is not an https URL",
    )
    assert_equal(
        _fetch_refusal(t, token_endpoint="https:///token"),
        "OAuthError: the token endpoint has no host",
    )
    assert_equal(
        _fetch_refusal(t, token_endpoint="https://login.example/t#f"),
        "OAuthError: the token endpoint has a fragment",
    )
    assert_equal(_fetch_refusal(t, scope="a  b"), "OAuthError: the scope is not a scope")
    assert_equal(_fetch_refusal(t, scope="a\x7f"), "OAuthError: the scope is not a scope")
    assert_equal(len(t.forms), 0, "nothing was sent")
    # The bounds' accepting side: a space and `~` in the secret and the
    # client id, one-byte values, and a query on the endpoint.
    t.token("tok", 300)
    assert_equal(
        _fetch(t, secret=" ~", client_id=" ~", token_endpoint="https://login.example/t?x=1", scope="s"),
        "tok",
    )
    assert_equal(t.urls[0], "https://login.example/t?x=1")
    assert_equal(
        t.forms[0],
        "grant_type=client_credentials&client_id=%20~&client_secret=%20~&scope=s",
    )
    # The source refuses the same arguments.
    assert_equal(_source_refusal(client_id=""), "OAuthError: the client_id is empty")
    assert_equal(_source_refusal(secret=""), "OAuthError: the client secret is empty")
    assert_equal(
        _source_refusal(secret="a\tb"),
        "OAuthError: the client secret holds a byte outside 0x20 to 0x7E",
    )
    assert_equal(
        _source_refusal(token_endpoint="http://login.example/t"),
        "OAuthError: the token endpoint is not an https URL",
    )
    assert_equal(_source_refusal(scope=" a"), "OAuthError: the scope is not a scope")
    assert_equal(_source_refusal(), "accepted")


def test_secret_source_refresh() raises:
    var t = Scripted()
    t.token("A", 300)
    t.token("B", 300)
    t.token("C", 60)
    var s = _source(t^)
    assert_equal(len(s.transport().forms), 0, "nothing before first use")
    assert_equal(s.access_token(NOW), "A")
    assert_equal(s.transport().forms[0], EXPECTED_FORM)
    assert_equal(s.transport().urls[0], ENDPOINT)
    assert_equal(s.access_token(NOW + 300 - OAUTH_REFRESH_SKEW_S - 1), "A")
    assert_equal(len(s.transport().forms), 1, "held until exp - 60")
    var t1 = NOW + 300 - OAUTH_REFRESH_SKEW_S
    assert_equal(s.access_token(t1), "B")
    assert_equal(len(s.transport().forms), 2, "fetched at exp - 60")
    assert_equal(s.access_token(t1 + 239), "B")
    assert_equal(s.access_token(t1 + 240), "C")
    assert_equal(len(s.transport().forms), 3)


def test_secret_failed_refresh_never_serves_stale() raises:
    var t = Scripted()
    t.token("A", 300)
    t.down()
    t.answer(400, render_oauth_error("invalid_client"))
    t.token("D", 300)
    var s = _source(t^)
    assert_equal(s.access_token(NOW), "A")
    var due = NOW + 300 - OAUTH_REFRESH_SKEW_S
    assert_equal(_token_at(s, due), "raised: OAuthError: the token request failed")
    # Nothing is held after the failure, so a time before A's refresh point
    # fetches again instead of serving A.
    assert_equal(
        _token_at(s, NOW + 1),
        "raised: OAuthError: the token endpoint answered 400 invalid_client",
    )
    assert_equal(_token_at(s, NOW + 2), "D")
    assert_equal(len(s.transport().forms), 4)


def test_secret_invalidate() raises:
    var t = Scripted()
    t.token("A", 3600)
    t.token("B", 3600)
    t.down()
    t.token("C", 3600)
    var s = _source(t^)
    # With nothing held, invalidate changes nothing and sends nothing.
    s.invalidate()
    assert_equal(len(s.transport().forms), 0)
    assert_equal(s.access_token(NOW), "A")
    assert_equal(s.access_token(NOW + 1), "A")
    assert_equal(len(s.transport().forms), 1)
    # A is far from its refresh time, but once invalidated it is not served.
    s.invalidate()
    assert_equal(s.access_token(NOW + 2), "B")
    assert_equal(len(s.transport().forms), 2)
    assert_equal(s.access_token(NOW + 3), "B", "the new token is held")
    s.invalidate()
    assert_equal(_token_at(s, NOW + 4), "raised: OAuthError: the token request failed")
    assert_equal(_token_at(s, NOW + 5), "C")
    assert_equal(len(s.transport().forms), 4)


def test_secret_time_bounds() raises:
    var t = Scripted()
    t.token("late", 86400)
    var s = _source(t^)
    assert_equal(_token_at(s, -1), "raised: OAuthError: the time is negative")
    assert_equal(
        _token_at(s, Int64.MAX - 86400 + 1),
        "raised: OAuthError: the time is too late for a token expiry",
    )
    assert_equal(len(s.transport().forms), 0)
    assert_equal(_token_at(s, Int64.MAX - 86400), "late")
    assert_equal(_token_at(s, Int64.MAX - 86400), "late")
    assert_equal(len(s.transport().forms), 1)
    var t0 = Scripted()
    t0.token("zero", 300)
    var s0 = _source(t0^)
    assert_equal(_token_at(s0, 0), "zero")


def main() raises:
    var failures = String("")
    try:
        test_secret_request_on_the_wire()
    except e:
        failures += String("test_secret_request_on_the_wire: ") + String(e) + "\n"
    try:
        test_secret_answer_read()
    except e:
        failures += String("test_secret_answer_read: ") + String(e) + "\n"
    try:
        test_secret_failures()
    except e:
        failures += String("test_secret_failures: ") + String(e) + "\n"
    try:
        test_secret_argument_refusals()
    except e:
        failures += String("test_secret_argument_refusals: ") + String(e) + "\n"
    try:
        test_secret_source_refresh()
    except e:
        failures += String("test_secret_source_refresh: ") + String(e) + "\n"
    try:
        test_secret_failed_refresh_never_serves_stale()
    except e:
        failures += String("test_secret_failed_refresh_never_serves_stale: ") + String(e) + "\n"
    try:
        test_secret_invalidate()
    except e:
        failures += String("test_secret_invalidate: ") + String(e) + "\n"
    try:
        test_secret_time_bounds()
    except e:
        failures += String("test_secret_time_bounds: ") + String(e) + "\n"
    if failures != "":
        print(failures)
        raise Error("test_client_secret failed")
    print("PASS oauth test_client_secret")
