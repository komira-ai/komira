# =============================================================================
# app_framework/permission_check.mojo: the live permission check, bound to
#   this app.
# =============================================================================
#
# A token says only who the caller is; what the caller may do is asked of the
# login service on each protected action (`POST /v1/authz/check` under
# `--issuer-url`). `permission_check` builds `authz_live.LiveAuthzClient` for
# this app:
#
#   audience    --app-id: every question is asked for this app, so a
#               permission the caller holds in another app never allows
#               anything here
#   credential  the app credential (`credential.mojo`), signed with the key
#               of `--credential-key-ref`
#   cache       allows only, for at most 300 s and never past the caller's
#               token's `exp`; a deny and an outage are never kept
#
# The transport and the clock are parameters: the transport posts the call
# to `{--issuer-url}/v1/authz/check` and returns the status and body; a test
# passes a scripted one.
#
# ENCAPSULATION: `AppFlags`, a `SecretValue`, a transport and a clock in; a
# `LiveAuthzClient` out. No pointer crosses this file's API.
# =============================================================================

from authz_live import AuthzCheckTransport, AuthzClock, LiveAuthzClient
from secret_store import SecretValue

from app_framework.app_flags import AppFlags
from app_framework.credential import credential_source


def permission_check[
    T: AuthzCheckTransport, C: AuthzClock
](
    flags: AppFlags,
    var credential_key: SecretValue,
    var transport: T,
    var clock: C,
) raises -> LiveAuthzClient[T, C]:
    """The live check client of this app (see the file header). Raises
    `app_framework: --app-id is missing` when the line had no app id, and
    `JoseError: ...` for a key that is not a P-256 scalar."""
    var app = flags.app_id()
    return LiveAuthzClient[T, C](
        transport^,
        clock^,
        audience=app,
        app_tokens=credential_source(flags, credential_key^),
    )
