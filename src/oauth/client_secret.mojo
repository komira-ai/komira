# =============================================================================
# oauth/client_secret.mojo: the `client_credentials` grant authenticated by
#   a client secret in the request body (`client_secret_post`, RFC 6749
#   sections 2.3.1 and 4.4), and `ClientSecretSource`, which holds the
#   access token it got and refreshes it before it expires.
# =============================================================================
#
# Some token endpoints take no signed assertion: they issue a client a
# secret and read it from the form. Windows Push Notification Services is
# one (its token endpoints take the app's client id, its secret and the
# scope `notify.windows.com` or `https://wns.windows.com/.default`).
#
# REQUEST. `client_secret_form(client_secret, client_id=, scope=)` writes,
# in this order,
#
#   grant_type=client_credentials&client_id=<id>&client_secret=<secret>
#   [&scope=<scope>]
#
# percent-encoded as form.mojo writes (the secret's bytes are encoded
# straight from the `SecretValue`, so no `String` of the secret alone is
# made). RFC 6749 appendix A.1 and A.2 make a client id and a client secret
# runs of VSCHAR, the bytes 0x20 to 0x7E.
#
# `fetch_client_secret_token(transport, client_secret, ...)` checks its
# arguments, POSTs that form and reads a 200 answer with
# `parse_token_response`. It fails as `fetch_client_credentials_token` does,
# through the same code (client.mojo's `_post_token_form`): the transport
# raises (`OAuthError: the token request failed`, the transport's own text
# dropped, since it may hold the request and the request holds the secret),
# any status but 200 (`OAuthError: the token endpoint answered <status>`,
# with the error code when `oauth_error_code` reads one), or a 200 that
# `parse_token_response` refuses. Refused before anything is sent: an empty
# client id or secret, either holding a byte outside 0x20 to 0x7E, a token
# endpoint that is not an https URL, and a scope that is present and not a
# scope. No text carries the secret, the access token or a byte of a body.
#
# `ClientSecretSource[T]` is one client asking for one scope, with the
# refresh rules of `ClientCredentialSource`: `access_token(now)` fetches on
# first use and serves the token it holds while `now < expires_at - 60`;
# it stops holding its token before every fetch, so a failed refresh raises
# and never serves the former token. `invalidate()` drops the held token so
# that the next call fetches: a service whose resource server answers 401
# to a token the source still holds calls it, since a token the server no
# longer takes would otherwise be served until its expiry, up to a day.
#
# ENCAPSULATION: values in and out; the secret is moved in and never leaves.
# `transport()` is a `ref` to the transport the source owns. No pointer
# crosses this file's API.
# =============================================================================

from secret_store import SecretValue

from oauth._text import _https_url_refusal, _refuse, _scope_refusal
from oauth.client import (
    OAUTH_REFRESH_SKEW_S,
    TokenEndpointTransport,
    _post_token_form,
)
from oauth.form import _encode_bytes_into, _encode_into
from oauth.token_wire import (
    OAUTH_GRANT_CLIENT_CREDENTIALS,
    OAUTH_MAX_TOKEN_LIFETIME_S,
    TokenResponse,
)


def _all_vschar(b: Span[UInt8, _]) -> Bool:
    for i in range(len(b)):
        if b[i] < 0x20 or b[i] > 0x7E:
            return False
    return True


def _check_secret_client(
    client_secret: SecretValue,
    client_id: String,
    token_endpoint: String,
    scope: String,
) raises:
    if client_id.byte_length() == 0:
        _refuse("the client_id is empty")
    if not _all_vschar(client_id.as_bytes()):
        _refuse("the client_id holds a byte outside 0x20 to 0x7E")
    if client_secret.is_empty():
        _refuse("the client secret is empty")
    if not _all_vschar(client_secret.revealed_bytes()):
        _refuse("the client secret holds a byte outside 0x20 to 0x7E")
    var why = _https_url_refusal(token_endpoint, True)
    if why != "":
        _refuse("the token endpoint " + why)
    if scope.byte_length() > 0 and _scope_refusal(scope) != "":
        _refuse("the scope is not a scope")


def client_secret_form(
    client_secret: SecretValue, *, client_id: String, scope: String
) -> String:
    """The request body of the file header; `scope` is left out when "".
    It does not check its arguments (`fetch_client_secret_token` does)."""
    var buf = List[UInt8]()
    _encode_into(buf, "grant_type")
    buf.append(0x3D)  # '='
    _encode_into(buf, OAUTH_GRANT_CLIENT_CREDENTIALS)
    buf.append(0x26)  # '&'
    _encode_into(buf, "client_id")
    buf.append(0x3D)
    _encode_into(buf, client_id)
    buf.append(0x26)
    _encode_into(buf, "client_secret")
    buf.append(0x3D)
    _encode_bytes_into(buf, client_secret.revealed_bytes())
    if scope.byte_length() > 0:
        buf.append(0x26)
        _encode_into(buf, "scope")
        buf.append(0x3D)
        _encode_into(buf, scope)
    # Every byte written is an unreserved byte, `%`, a hex digit, `=` or
    # `&`: ASCII.
    return String(unsafe_from_utf8=Span(buf))


def fetch_client_secret_token[
    T: TokenEndpointTransport
](
    mut transport: T,
    client_secret: SecretValue,
    *,
    client_id: String,
    token_endpoint: String,
    scope: String,
) raises -> TokenResponse:
    """One token request authenticated by `client_secret` (see the file
    header). `scope` is "" to ask for the client's default. Raises
    `OAuthError: ...` for each refused argument and each failure the header
    lists."""
    _check_secret_client(client_secret, client_id, token_endpoint, scope)
    return _post_token_form(
        transport,
        token_endpoint,
        client_secret_form(client_secret, client_id=client_id, scope=scope),
    )


struct ClientSecretSource[T: TokenEndpointTransport](Movable, Deinitable):
    """The access token of one client for one scope, authenticated by a
    client secret and refreshed before it expires (see the file header)."""

    var _transport: Self.T
    var _secret: SecretValue
    var _client_id: String
    var _token_endpoint: String
    var _scope: String
    var _token: String
    var _expires_at: Int64
    var _held: Bool

    def __init__(
        out self,
        var transport: Self.T,
        var client_secret: SecretValue,
        *,
        client_id: String,
        token_endpoint: String,
        scope: String,
    ) raises:
        """A source that asks `token_endpoint` for tokens for `scope`,
        authenticating with `client_secret`. Raises as
        `fetch_client_secret_token` does for its arguments."""
        _check_secret_client(client_secret, client_id, token_endpoint, scope)
        self._transport = transport^
        self._secret = client_secret^
        self._client_id = client_id.copy()
        self._token_endpoint = token_endpoint.copy()
        self._scope = scope.copy()
        self._token = String("")
        self._expires_at = 0
        self._held = False

    def transport(ref self) -> ref [self._transport] Self.T:
        """The transport this source owns."""
        return self._transport

    def invalidate(mut self):
        """Drop the held token, so the next `access_token` fetches (see the
        file header)."""
        self._held = False
        self._token = String("")

    def access_token(mut self, now: Int64) raises -> String:
        """A token for the scope at time `now` (seconds since the epoch;
        see the file header). Raises `OAuthError: ...` when a fetch is due
        and fails, and for a negative `now` or one so late that the expiry
        would not fit an Int64."""
        if now < 0:
            _refuse("the time is negative")
        if now > Int64.MAX - OAUTH_MAX_TOKEN_LIFETIME_S:
            _refuse("the time is too late for a token expiry")
        if self._held and now < self._expires_at - OAUTH_REFRESH_SKEW_S:
            return self._token.copy()
        self.invalidate()
        var r = fetch_client_secret_token(
            self._transport,
            self._secret,
            client_id=self._client_id,
            token_endpoint=self._token_endpoint,
            scope=self._scope,
        )
        self._token = r.access_token.copy()
        self._expires_at = now + r.expires_in
        self._held = True
        return self._token.copy()
