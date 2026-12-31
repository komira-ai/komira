# =============================================================================
# app_framework/credential.mojo: the app's own credential: its private key,
#   read through `--credential-key-ref`, and the self-signed token that says
#   "this request comes from this app".
# =============================================================================
#
# The login service knows an app by the public keys of its record's
# `credential_keys`. The app proves it is itself with an app credential: an
# ES256 identity token whose `sub` and `aud` are both its app id, signed with
# the private key of one of those keys. It goes in the
# `x-komira-app-credential` header of the permission check and of the service
# token request.
#
# The key. `--credential-key-ref` names a secret in the app's secret store;
# the secret is the 32-byte P-256 private scalar in base64url without padding
# (the spelling the login service uses for its own signing key).
# `credential_key` resolves it on the caller's reactor and decodes it;
# nothing here reads the environment or a file, and nothing here starts a
# runtime. A refusal names the flag and never the secret.
#
# The token. `identity_token.RefreshingIdentityTokenSource` signs it, so a
# credential is reused until 60 s before it expires, like every identity
# token. Its claims:
#
#   iss       the app id (hyphenated): the app asserts its own identity, the
#             RFC 7523 shape where a client is both issuer and subject
#   sub, aud  the app id
#   sub_kind  service
#   org       the nil UUID: the app has no flag for its organization, and the
#             login service reads the credential's `sub`, `aud` and
#             signature only (it checks the key registered for `sub`)
#
# ENCAPSULATION: `AppFlags`, a `SecretStore` and the caller's `Reactor` in; `SecretValue` and
# `RefreshingIdentityTokenSource` out. No pointer crosses this file's API. The
# decoded key bytes are zeroed once they are in the `SecretValue`.
# =============================================================================

from encoding import base64_url_decode_nopad
from identity_token import RefreshingIdentityTokenSource
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from secret_store import SecretStore, SecretValue
from uuid import Uuid
from uuid.uuid import from_hyphenated

from app_framework.app_flags import FLAG_CREDENTIAL_KEY_REF, AppFlags


# The length of a P-256 private scalar, in bytes.
comptime CREDENTIAL_KEY_BYTES: Int = 32
# The `org` of an app credential.
comptime CREDENTIAL_ORG: String = "00000000-0000-0000-0000-000000000000"


def credential_key[
    S: SecretStore, RT: Runtime
](
    flags: AppFlags, mut store: S, mut reactor: Reactor[RT.Sink]
) raises -> SecretValue:
    """The app credential's private key: the secret `--credential-key-ref`
    names in `store`, resolved on `reactor` (the caller's runtime `RT`
    owns it; this starts no runtime), decoded from base64url to the 32-byte
    P-256 scalar.
    Raises `app_framework: ...` naming the flag when it is missing, when
    the store cannot resolve it, and when the secret is not 32 bytes of
    base64url; no message holds the secret, and none repeats the store's
    own error."""
    var ref_ = flags.credential_key_ref()
    var secret: SecretValue
    try:
        secret = store.resolve[RT](ref_, reactor)
    except:
        raise Error(
            String("app_framework: the secret store could not resolve ")
            + FLAG_CREDENTIAL_KEY_REF
        )
    var bytes: List[UInt8]
    try:
        bytes = base64_url_decode_nopad(secret.revealed_bytes())
    except:
        raise Error(_not_a_key())
    if len(bytes) != CREDENTIAL_KEY_BYTES:
        _zero(bytes)
        raise Error(_not_a_key())
    var key = SecretValue(Span(bytes))
    _zero(bytes)
    return key^


def _not_a_key() -> String:
    return (
        String("app_framework: the secret ")
        + FLAG_CREDENTIAL_KEY_REF
        + String(" names is not a 32-byte P-256 private key in base64url")
    )


def _zero(mut bytes: List[UInt8]):
    for i in range(len(bytes)):
        bytes[i] = UInt8(0)


def credential_source(
    flags: AppFlags, var credential_key: SecretValue
) raises -> RefreshingIdentityTokenSource:
    """The source of the app's credential (see the file header), signing
    with `credential_key`. Raises when `--app-id` is missing, and
    `JoseError: ...` for a key that is not a P-256 scalar."""
    var app = flags.app_id()
    return RefreshingIdentityTokenSource(
        credential_key^,
        issuer=app.to_hyphenated(),
        subject=app,
        org=from_hyphenated(CREDENTIAL_ORG),
        audience=app,
    )
