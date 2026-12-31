# oauth

OAuth 2.0 for a service that is a client of an issuer: it gets short-lived
access tokens for one audience from the issuer's token endpoint with the
`client_credentials` grant (RFC 6749 section 4.4), authenticating with a
signed assertion (`private_key_jwt`, RFC 7523 section 2.2) and naming the
audience as a `resource` (RFC 8707), or, where an endpoint takes no
assertion, with a client secret in the form (`client_secret_post`). Beside the client, the codecs of the
issuer's metadata (RFC 8414) and of a client's registration record (shaped
as RFC 7591 client metadata). Signing goes through `jose`; keys come
from `jwks`. For a device that signs in with the device authorization grant
(RFC 8628), the codec of the device authorization endpoint's answer and the
grant's error codes. The package holds no HTTP stack.

- `ClientCredentialSource[T](transport, signer, client_id=, token_endpoint=,
  assertion_audience=, resource=, scope=)` is one client asking for one
  resource. `access_token(now)` fetches on first use, serves the token it
  holds while `now < expires_at - 60` (`expires_at` is the request time plus
  the answer's `expires_in`), and fetches again from then on. The held token
  is dropped before every fetch: a fetch that fails raises, and the former
  token is never served after it, whether or not it has expired.
  `transport()` is the transport it owns.
- `fetch_client_credentials_token(transport, signer, ...)` is one request:
  it mints a client assertion (`iss = sub = client_id`, `aud` the issuer
  identifier or the token endpoint URL, 60 s, a random 128-bit `jti`), POSTs
  the form and reads a 200 answer. A transport failure, any other status
  (with the error code when the body has one `oauth_error_code` knows) and an answer
  it cannot read each raise a fixed `OAuthError: ...` text that holds no
  token, assertion or body byte.
- `ClientSecretSource[T](transport, client_secret, client_id=,
  token_endpoint=, scope=)` is the same grant for an endpoint that takes a
  client secret in the form instead of an assertion (`client_secret_post`,
  RFC 6749 section 2.3.1), with the same refresh rule; the secret is a
  `secret_store` `SecretValue`, moved in. `invalidate()` drops the held
  token so that the next `access_token(now)` fetches, for a token a
  resource server answered 401 to before its refresh time.
  `fetch_client_secret_token(transport, client_secret, ...)` is one request:
  it POSTs `client_secret_form(...)`, `grant_type=client_credentials&
  client_id=..&client_secret=..[&scope=..]`, and fails with the same fixed
  texts as the assertion client, none holding the secret. An empty client
  id or secret, or one holding a byte outside 0x20 to 0x7E (RFC 6749
  appendix A), is refused before anything is sent.
- `TokenEndpointTransport` is the one method a transport has:
  `post_form(url, form) -> TokenEndpointReply{status, body}`, a POST with
  `Content-Type: application/x-www-form-urlencoded`.
- The token endpoint's wire: `ClientCredentialsRequest(...).form()` and
  `parse_client_credentials_request(body)`, which never raises and answers
  with the RFC 6749 error code a token endpoint returns
  (`ParsedTokenRequest.error`, `reason`, `request`); `render_token_response`
  and `parse_token_response` (`TokenResponse`); `render_oauth_error` and
  `oauth_error_code`, which repeats only a code from `oauth_error_codes()`
  or `oauth_device_error_codes()`.
  `FormParams`, `parse_form` and `form_encode_value` are the form encoding.
- RFC 8628: `oauth_device_error_codes()` are the token endpoint's answers to
  a polling device (section 3.5), `authorization_pending`, `slow_down`,
  `access_denied` and `expired_token`, each also an `OAUTH_ERROR_*`
  constant. `DeviceAuthorizationResponse(...)` with `render()` and
  `parse_device_authorization_response(body)` are the device authorization
  endpoint's answer (section 3.2): `device_code`, `user_code` and
  `verification_uri` are required, `verification_uri_complete` is optional
  ("" when absent, left out when ""), `expires_in` is required and
  `interval` optional (5 when absent), each an integer from 1 to 86400. The
  user code and the URIs are shown to a person, so a byte in them other than
  0x21 to 0x7E (printable ASCII without the space) is refused.
- RFC 8414: `authorization_server_metadata_url(issuer)`,
  `AuthorizationServerMetadata(...)` with `render()`, and
  `parse_authorization_server_metadata(doc, issuer)`, which requires the
  document's `issuer` to be the one it was fetched for, byte for byte.
- RFC 7591: `ClientMetadata.with_jwks(...)` or `.with_jwks_uri(...)`, with
  `render()`, and `parse_client_metadata(doc)`. The record holds
  `client_id`, `client_name`, `token_endpoint_auth_method` (always
  `private_key_jwt`), `token_endpoint_auth_signing_alg` (ES256 or EdDSA: the
  one algorithm the token endpoint verifies the client's assertions with),
  `grant_types` (always `["client_credentials"]`), `scope`, the client's
  public keys as `jwks` or `jwks_uri` (never both), and one extension member,
  `resource_types`. Members it does not know are ignored.

Every refusal raises `OAuthError: <fixed text>`. A service builds its
transport over its own HTTP client; tests use a scripted one.

## Example

An issuer's metadata, read from where RFC 8414 puts it:

```mojo module
from std.testing import assert_equal
from oauth import authorization_server_metadata_url, parse_authorization_server_metadata


def main() raises:
    var issuer = String("https://issuer.example/a")
    assert_equal(
        authorization_server_metadata_url(issuer),
        "https://issuer.example/.well-known/oauth-authorization-server/a",
    )
    var doc = String('{"issuer":"https://issuer.example/a",') + (
        '"token_endpoint":"https://issuer.example/a/token",'
    ) + '"jwks_uri":"https://issuer.example/a/jwks"}'
    var metadata = parse_authorization_server_metadata(doc, issuer)
    assert_equal(metadata.token_endpoint, "https://issuer.example/a/token")
    assert_equal(metadata.render(), doc)
```

A registration record and a token request, as a token endpoint reads them:

```mojo module
from std.testing import assert_equal, assert_true
from oauth import ClientCredentialsRequest, ClientMetadata, parse_client_credentials_request
from oauth import parse_client_metadata, parse_token_response, render_token_response


def main() raises:
    var types = List[String]()
    types.append("doc")
    var record = ClientMetadata.with_jwks_uri(
        client_id="service-b",
        client_name="",
        signing_alg="EdDSA",
        scope="read",
        jwks_uri="https://service-b.example/keys.json",
        resource_types=types,
    )
    var back = parse_client_metadata(record.render())
    assert_equal(back.token_endpoint_auth_signing_alg, "EdDSA")
    assert_equal(back.render(), record.render())

    var form = ClientCredentialsRequest(
        client_assertion="aa.bb.cc", resource="https://pdp.example/v1", scope="read"
    ).form()
    var parsed = parse_client_credentials_request(form)
    assert_true(parsed.ok())
    assert_equal(parsed.request.resource, "https://pdp.example/v1")
    var refused = parse_client_credentials_request("grant_type=password")
    assert_equal(refused.error, "unsupported_grant_type")

    var answer = parse_token_response(render_token_response("t.o.k", 300, "read"))
    assert_equal(answer.expires_in, 300)
```

A token for a client that authenticates with a secret, fetched once and then
served from the source, over a transport that answers from a script:

```mojo module
from std.testing import assert_equal
from oauth import ClientSecretSource, TokenEndpointReply, TokenEndpointTransport, client_secret_form, fetch_client_secret_token, render_token_response
from secret_store import SecretValue


struct OneAnswer(Movable, TokenEndpointTransport):
    """Answers every request with one token, and keeps the forms sent."""

    var forms: List[String]

    def __init__(out self):
        self.forms = List[String]()

    def post_form(mut self, url: String, form: String) raises -> TokenEndpointReply:
        self.forms.append(form)
        return TokenEndpointReply(200, render_token_response("tok-1", 3600, ""))


def main() raises:
    var source = ClientSecretSource[OneAnswer](
        OneAnswer(),
        SecretValue.from_string("s3cret"),
        client_id="client-1",
        token_endpoint="https://login.example/token",
        scope="notify",
    )
    assert_equal(source.access_token(1000), "tok-1")
    assert_equal(source.access_token(1001), "tok-1")
    assert_equal(len(source.transport().forms), 1)
    assert_equal(
        source.transport().forms[0],
        "grant_type=client_credentials&client_id=client-1&client_secret=s3cret&scope=notify",
    )
    source.invalidate()
    _ = source.access_token(1002)
    assert_equal(len(source.transport().forms), 2)

    # One request on its own, and the body it sends (no scope here).
    var one = OneAnswer()
    var answer = fetch_client_secret_token(
        one, SecretValue.from_string("k"), client_id="c",
        token_endpoint="https://login.example/token", scope="",
    )
    assert_equal(answer.access_token, "tok-1")
    assert_equal(
        client_secret_form(SecretValue.from_string("k"), client_id="c", scope=""),
        "grant_type=client_credentials&client_id=c&client_secret=k",
    )
```

A device authorization answer, and the answer a polling device gets while
the person has not yet approved:

```mojo module
from std.testing import assert_equal
from oauth import DeviceAuthorizationResponse, parse_device_authorization_response
from oauth import OAUTH_DEVICE_DEFAULT_INTERVAL_S, OAUTH_ERROR_AUTHORIZATION_PENDING
from oauth import oauth_device_error_codes, oauth_error_code, render_oauth_error


def main() raises:
    var reply = DeviceAuthorizationResponse(
        device_code="0a1b",
        user_code="WDJB-MJHT",
        verification_uri="https://login.example/device",
        verification_uri_complete="",
        expires_in=300,
    )
    var read = parse_device_authorization_response(reply.render())
    assert_equal(read.user_code, "WDJB-MJHT")
    assert_equal(read.interval, OAUTH_DEVICE_DEFAULT_INTERVAL_S)

    var pending = render_oauth_error(OAUTH_ERROR_AUTHORIZATION_PENDING)
    assert_equal(pending, '{"error":"authorization_pending"}')
    assert_equal(oauth_error_code(pending), "authorization_pending")
    assert_equal(oauth_device_error_codes()[0], OAUTH_ERROR_AUTHORIZATION_PENDING)
```
