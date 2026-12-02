# =============================================================================
# oauth — OAuth 2.0 for a service that is a client of an issuer: the
#   `client_credentials` grant with `private_key_jwt` client authentication,
#   the authorization server metadata, the client registration record, and
#   the device authorization grant's answer and error codes.
# =============================================================================
#
#   * `ClientCredentialSource[T]` — one client's access token for one
#     resource, fetched on first use, refreshed 60 s before it expires, and
#     never served after a failed refresh; `fetch_client_credentials_token`
#     is one request. The token endpoint is reached through the
#     `TokenEndpointTransport` trait (client.mojo).
#   * The token endpoint wire: `ClientCredentialsRequest` and
#     `parse_client_credentials_request`, `TokenResponse`,
#     `render_token_response` and `parse_token_response`,
#     `render_oauth_error` and `oauth_error_code`, which reads the codes of
#     `oauth_error_codes()` and of the device authorization grant,
#     `oauth_device_error_codes()` (token_wire.mojo); the form encoding
#     (`FormParams`, `parse_form`, form.mojo).
#   * `ClientSecretSource[T]` — the same, authenticating with a client
#     secret in the form (`client_secret_post`, RFC 6749 section 2.3.1), with
#     `invalidate()` for a token a resource server stopped taking;
#     `fetch_client_secret_token` is one request and `client_secret_form`
#     its body (client_secret.mojo).
#   * RFC 8628 section 3.2: `DeviceAuthorizationResponse` with `render()`
#     and `parse_device_authorization_response` (device_authorization.mojo).
#   * RFC 8414: `authorization_server_metadata_url`,
#     `AuthorizationServerMetadata` and `parse_authorization_server_metadata`
#     (metadata.mojo).
#   * RFC 7591: `ClientMetadata` and `parse_client_metadata`
#     (client_metadata.mojo).
#
# Every refusal raises `OAuthError: <fixed text>` (`JoseError: ...` from
# jose, `JwksError: ...` never escapes); no text carries a token, an
# assertion or a byte of a body or document.
#
# Dep closure: `jose` (the assertion mint) and its closure:
# `crypto`, `encoding`, `json`, `jwks`,
# `secret_store`.
# =============================================================================

from oauth.form import (
    OAUTH_FORM_MAX_BYTES,
    FormParams,
    form_encode_value,
    parse_form,
)
from oauth.token_wire import (
    OAUTH_ASSERTION_TYPE_JWT_BEARER,
    OAUTH_ERROR_ACCESS_DENIED,
    OAUTH_ERROR_AUTHORIZATION_PENDING,
    OAUTH_ERROR_EXPIRED_TOKEN,
    OAUTH_ERROR_INVALID_CLIENT,
    OAUTH_ERROR_INVALID_GRANT,
    OAUTH_ERROR_INVALID_REQUEST,
    OAUTH_ERROR_INVALID_SCOPE,
    OAUTH_ERROR_INVALID_TARGET,
    OAUTH_ERROR_SLOW_DOWN,
    OAUTH_ERROR_UNAUTHORIZED_CLIENT,
    OAUTH_ERROR_UNSUPPORTED_GRANT_TYPE,
    OAUTH_GRANT_CLIENT_CREDENTIALS,
    OAUTH_MAX_TOKEN_LIFETIME_S,
    OAUTH_RESPONSE_MAX_BYTES,
    OAUTH_TOKEN_TYPE_BEARER,
    ClientCredentialsRequest,
    ParsedTokenRequest,
    TokenResponse,
    oauth_device_error_codes,
    oauth_error_code,
    oauth_error_codes,
    parse_client_credentials_request,
    parse_token_response,
    render_oauth_error,
    render_token_response,
)
from oauth.device_authorization import (
    OAUTH_DEVICE_DEFAULT_INTERVAL_S,
    DeviceAuthorizationResponse,
    parse_device_authorization_response,
)
from oauth.metadata import (
    OAUTH_AUTH_METHOD_PRIVATE_KEY_JWT,
    OAUTH_METADATA_MAX_BYTES,
    OAUTH_METADATA_WELL_KNOWN,
    AuthorizationServerMetadata,
    authorization_server_metadata_url,
    parse_authorization_server_metadata,
)
from oauth.client_metadata import (
    OAUTH_CLIENT_METADATA_MAX_BYTES,
    ClientMetadata,
    parse_client_metadata,
)
from oauth.client import (
    OAUTH_ASSERTION_TTL_S,
    OAUTH_REFRESH_SKEW_S,
    ClientCredentialSource,
    TokenEndpointReply,
    TokenEndpointTransport,
    fetch_client_credentials_token,
)
from oauth.client_secret import (
    ClientSecretSource,
    client_secret_form,
    fetch_client_secret_token,
)
