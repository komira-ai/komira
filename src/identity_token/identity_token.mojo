# =============================================================================
# identity_token/identity_token.mojo: mint an identity token with jose's
#   `Keyring`, and verify one offline against a published key set with
#   jose's ES256 verifier.
# =============================================================================
#
# The token is a compact JWS signed ES256 (RFC 7518 section 3.4: ECDSA P-256
# with SHA-256, the signature the raw 64 bytes r || s) with the header
# `{"alg":"ES256","kid":...,"typ":"JWT"}`. `JWT` and ES256 because gateways
# that verify JWTs do not know private `typ` values and do not support EdDSA.
#
# Keys. `identity_signer(d)` is an ES256 signer whose `kid` is the EC key id
# `base64url(SHA-256(x || y))` of its public key (jose's
# `KidForm.ec_xy_sha256()`), so a key set names each key with no stored id.
# `identity_keyring(publish_lead_s=, now=)` is jose's `Keyring` for ES256
# with a longest token lifetime of 300 s. Rotation is the keyring's:
#
#   1. `rotate` stages the next key while the current one signs, and every
#      `render_jwks` publishes both;
#   2. `promote` lets the staged key sign only once it has been published for
#      the publish lead, which this file holds to at least 300 s (the time a
#      verifier may cache the key set);
#   3. the old key keeps being published, so a token it signed still
#      verifies;
#   4. `retire` removes it only 300 s + 60 s after it stopped signing: the
#      lifetime plus jose's fixed retirement margin. That margin is the
#      keyring's alone; verification forgives no clock skew.
#
# `mint_identity_token(keyring, claim, now)` signs the claim's payload with
# `typ` `JWT`. It refuses a keyring of any other algorithm, and the keyring
# refuses a claim whose `exp` is more than 300 s after `now`.
#
# `IdentityTokenVerifier(keys, issuer=, audience=)` pins ES256, one issuer
# and one audience. `verify(token, now)` runs jose's `verify_jwt` with `typ`
# `JWT`, leeway 0 and a longest lifetime of 300 s, which refuses, in order:
#
#   * anything but three segments; an `alg` other than ES256 (`none` and
#     `HS*` by name), a `typ` other than `JWT` and a missing or empty `kid`,
#     all before any key work;
#   * a `kid` that names no key of the set (the other keys are never tried);
#   * a signature that does not verify over the original bytes;
#   * an `iss` other than the issuer and an `aud` other than the audience,
#     byte for byte; an expired token (`exp <= now`: refused at `exp`); an
#     `iat` after `now`; and `exp - iat` above 300 s;
#
# and then refuses (`IdentityTokenError: ...`) a `sub` or `org` that is not
# a hyphenated lower-case UUID and a `sub_kind` that is not exactly `user`,
# `service` or `agent`. The returned claim's `subject_kind()` says which, so
# an app can refuse an agent for an operation it keeps for people before it
# asks anything live. Other members of the payload are ignored: the returned
# `IdentityClaim` has no place for them. A verified token proves who is
# calling and nothing about what the caller may do.
#
# Every refusal raises `JoseError: <fixed text>` (jose's) or
# `IdentityTokenError: <fixed text>`; no text carries any byte of the token
# or of a key.
#
# ENCAPSULATION: `SecretValue`, `Keyring`, `JwkSet`, `IdentityClaim`,
# `String`, `Uuid` and `Int64` in; `String`, `JwsSigner`, `Keyring` and
# `IdentityClaim` out. No pointer crosses this file's API. The private key
# never leaves its `JwsSigner`.
# =============================================================================

from jose import (
    ClaimPolicy,
    JWS_ALG_ES256,
    JWT_TYP_JWT,
    JwsSigner,
    JwsVerifier,
    Keyring,
    KidForm,
    verify_jwt,
)
from jwks import JwkSet
from secret_store import SecretValue
from uuid import Uuid

from identity_token.identity_claim import (
    IDENTITY_TOKEN_LIFETIME_S,
    IdentityClaim,
    _check_issuer,
    _claim_from_verified,
)


# The token's JOSE `alg` and `typ`.
comptime IDENTITY_TOKEN_ALG: String = "ES256"
comptime IDENTITY_TOKEN_TYP: String = "JWT"
# The shortest publish lead `identity_keyring` takes, in seconds: the time a
# verifier may cache the key set before it sees a newly published key.
comptime IDENTITY_TOKEN_MIN_PUBLISH_LEAD_S: Int64 = 300


def _refuse(reason: String) raises:
    raise Error(String("IdentityTokenError: ") + reason)


def identity_signer(var private_key: SecretValue) raises -> JwsSigner:
    """An ES256 signer from the 32-byte P-256 scalar, whose `kid` is the EC
    key id `base64url(SHA-256(x || y))`. Raises `JoseError: ...` as
    `JwsSigner.es256` does (another length, a scalar outside 1 to n - 1)."""
    return JwsSigner.es256(private_key^, KidForm.ec_xy_sha256())


def identity_keyring(*, publish_lead_s: Int64, now: Int64) raises -> Keyring:
    """An empty ES256 `Keyring` whose tokens live at most 300 s. Raises
    `IdentityTokenError: ...` for a publish lead under
    `IDENTITY_TOKEN_MIN_PUBLISH_LEAD_S`, and `JoseError: ...` as `Keyring`
    does (a lead above 86400 s, a negative time)."""
    if publish_lead_s < IDENTITY_TOKEN_MIN_PUBLISH_LEAD_S:
        _refuse("the publish lead is under 300 seconds")
    return Keyring(
        alg=JWS_ALG_ES256,
        max_token_ttl_s=IDENTITY_TOKEN_LIFETIME_S,
        publish_lead_s=publish_lead_s,
        now=now,
    )


def mint_identity_token(
    mut keyring: Keyring, claim: IdentityClaim, now: Int64
) raises -> String:
    """`claim` signed by the keyring's signing key, with `typ` `JWT`.
    Raises `IdentityTokenError: ...` for a keyring whose algorithm is not
    ES256, and `JoseError: ...` as `Keyring.sign` does (no signing key, a
    time before one the keyring has seen, an `exp` more than the keyring's
    max token TTL after `now`)."""
    if keyring.alg() != JWS_ALG_ES256:
        _refuse("the keyring does not sign ES256")
    return keyring.sign(
        claim.payload_json(), Optional[String](String(JWT_TYP_JWT)), now
    )


struct IdentityTokenVerifier(Copyable, Movable):
    """Verifies identity tokens of one issuer for one audience against a
    published key set (see the file header)."""

    var _jws: JwsVerifier
    var _issuer: String
    var _audience: Uuid

    def __init__(
        out self, keys: JwkSet, *, issuer: String, audience: Uuid
    ) raises:
        """A verifier that selects a key of `keys` by the token's `kid`.
        Raises `IdentityTokenError: ...` for an empty issuer or one holding a
        control character, and `JoseError: ...` when no key of the set suits
        ES256."""
        _check_issuer(issuer)
        self._jws = JwsVerifier(JWS_ALG_ES256, keys)
        self._issuer = issuer.copy()
        self._audience = audience

    def issuer(self) -> String:
        return self._issuer.copy()

    def audience(self) -> Uuid:
        return self._audience

    def verify(self, token: String, now: Int64) raises -> IdentityClaim:
        """The claim `token` proves at `now` (seconds since the epoch), or a
        raise naming the first check that refused it (see the file
        header)."""
        var policy = ClaimPolicy(
            issuer=self._issuer,
            audience=self._audience.to_hyphenated(),
            accept_typ=JWT_TYP_JWT,
            now=now,
            leeway_s=0,
            max_ttl_s=IDENTITY_TOKEN_LIFETIME_S,
        )
        var jwt = verify_jwt(token, self._jws, policy)
        return _claim_from_verified(
            jwt.claims, jwt.issuer, self._audience, jwt.iat, jwt.exp
        )
