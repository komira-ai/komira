# =============================================================================
# app_framework/token_verifier.mojo: the verifier for the identity tokens
#   that reach the app's own API.
# =============================================================================
#
# `token_verifier(flags, fetcher, clock)` is `http_auth`'s ES256 verifier with
# one trust anchor taken from the flags:
#
#   issuer      --issuer-url, compared with `iss` byte for byte
#   key set     {--issuer-url}/.well-known/identity-jwks.json
#   audience    --app-id: a token the login service minted for another app
#               is refused (`aud_mismatch`)
#   typ         JWT
#   lifetime    at most 300 s (`exp - iat`)
#   leeway      0: a token is refused at its `exp`
#
# So a token from another issuer (another environment) is refused
# (`iss_mismatch`), as is one for another app. The principal carries `sub` as
# its subject and copies `sub_kind` and `org`; a token says who the caller
# is and nothing about what it may do, so the principal holds nothing that
# grants. What the caller may do is asked live (`permission_check`).
#
# The fetcher and the clock are parameters so a test runs with a scripted
# key set and a fixed time; an app passes `http_auth.HttpsJwksFetcher()` and
# `http_auth.SystemAuthClock()`, and puts the verifier in
# `http_auth.BearerJwtMiddleware`.
#
# ENCAPSULATION: `AppFlags`, a fetcher and a clock in; an `Es256JwksVerifier`
# out. No pointer crosses this file's API.
# =============================================================================

from http_auth import (
    AuthClock,
    BearerJwtConfig,
    Es256JwksVerifier,
    JwksFetcher,
    TrustAnchor,
)

from app_framework.app_flags import AppFlags


# Where the login service publishes its identity key set, under its issuer.
comptime IDENTITY_JWKS_PATH: String = "/.well-known/identity-jwks.json"
# The trust anchor's name, which `http_auth` puts in its messages.
comptime TOKEN_ANCHOR_NAME: String = "login"


def token_verifier[
    F: JwksFetcher, C: AuthClock
](flags: AppFlags, var fetcher: F, var clock: C) raises -> Es256JwksVerifier[
    F, C
]:
    """The verifier of the app's own API (see the file header). Raises
    `app_framework: --app-id is missing` when the line had no app id."""
    var app = flags.app_id()
    var issuer = flags.issuer_url()
    var anchor = TrustAnchor.es256(
        String(TOKEN_ANCHOR_NAME),
        issuer,
        app.to_hyphenated(),
        issuer + IDENTITY_JWKS_PATH,
    )
    var config = (
        BearerJwtConfig(anchor^)
        .with_copy_claim(String("sub_kind"))
        .with_copy_claim(String("org"))
    )
    return Es256JwksVerifier[F, C](config, fetcher^, clock^)
