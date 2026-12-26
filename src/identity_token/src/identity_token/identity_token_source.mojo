# =============================================================================
# identity_token/identity_token_source.mojo: the caller side. An app that
#   calls another app holds one `RefreshingIdentityTokenSource` per callee:
#   it signs its own `service` tokens with its own key and hands out a cached
#   one while it has more than 60 s to live.
# =============================================================================
#
# A token lives 300 s, so a long-running caller mints at least every four
# minutes for as long as it runs. The rules:
#
#   * a cached token is served only while `now + 60 < exp` (strictly: at
#     `now + 60 == exp` a new one is minted) and `now >= iat` (a clock that
#     stepped back before the token's issue time gets a token issued under
#     the corrected clock, not one whose `iat` is in the future). So a token
#     is served for its first 240 s and replaced for its last 60, which
#     covers the time between choosing a token and the callee checking it;
#   * a refresh that fails raises and drops the cache: it never serves the
#     old token, which is still valid for a while. Serving it would turn a
#     failure the caller can name now into a refusal at the callee later,
#     with nothing to say why. The next call starts again from an empty
#     cache;
#   * the source is bound to one audience (the callee) and one subject at
#     construction. `token_at` takes only the time, so a source cannot be
#     asked for a token for another callee: a caller of two apps holds two
#     sources;
#   * every token is a `service` token (`IdentityClaim.for_service`): the
#     source signs with an app's own key, and a person has no key;
#   * the margin (60 s) and the lifetime (300 s) are fixed: nothing here
#     takes either.
#
# Not safe to share between threads: `token_at` updates the cache. Two
# workers hold two sources.
#
# ENCAPSULATION: `SecretValue`, `String`, `Uuid` and `Int64` in; `String`,
# `Uuid` and `Optional[Int64]` out. No pointer crosses this file's API. The
# private key never leaves the source's `JwsSigner`.
# =============================================================================

from jose import JWT_TYP_JWT, JwsSigner
from secret_store import SecretValue
from uuid import Uuid

from identity_token.identity_claim import IdentityClaim, _check_issuer
from identity_token.identity_token import identity_signer


# How long before `exp` a cached token stops being served, in seconds.
comptime IDENTITY_TOKEN_REFRESH_MARGIN_S: Int64 = 60


@fieldwise_init
struct _Cached(Copyable, Movable):
    var token: String
    var iat: Int64
    var exp: Int64


struct RefreshingIdentityTokenSource(Movable):
    """`service` identity tokens for one (issuer, subject, org, audience),
    signed with one key and cached until 60 s before they expire (see the
    file header)."""

    var _signer: JwsSigner
    var _issuer: String
    var _subject: Uuid
    var _org: Uuid
    var _audience: Uuid
    var _cached: Optional[_Cached]
    var _mints: Int

    def __init__(
        out self,
        var private_key: SecretValue,
        *,
        issuer: String,
        subject: Uuid,
        org: Uuid,
        audience: Uuid,
    ) raises:
        """A source signing with the 32-byte P-256 scalar `private_key`
        (`identity_signer`: its `kid` is the EC key id). Raises
        `IdentityTokenError: ...` for an empty issuer or one holding a
        control character, and `JoseError: ...` for a key `identity_signer`
        refuses."""
        _check_issuer(issuer)
        self._signer = identity_signer(private_key^)
        self._issuer = issuer.copy()
        self._subject = subject
        self._org = org
        self._audience = audience
        self._cached = Optional[_Cached]()
        self._mints = 0

    def token_at(mut self, now: Int64) raises -> String:
        """A token with more than 60 s to live at `now` (seconds since the
        epoch): the cached one when it may be served, else a new one. Raises
        `IdentityTokenError: ...` when `now` is not a time in seconds (the
        units guard of `IdentityClaim.for_service`), and `JoseError: ...`
        when signing fails; either way the cache is dropped first, so the
        failure serves nothing."""
        if self._cached:
            ref c = self._cached.value()
            if now >= c.iat and now + IDENTITY_TOKEN_REFRESH_MARGIN_S < c.exp:
                return c.token.copy()
        self._cached = Optional[_Cached]()
        var claim = IdentityClaim.for_service(
            issuer=self._issuer,
            subject=self._subject,
            org=self._org,
            audience=self._audience,
            iat=now,
        )
        var token = self._signer.sign(
            claim.payload_json().as_bytes(),
            Optional[String](String(JWT_TYP_JWT)),
        )
        self._cached = Optional[_Cached](
            _Cached(token.copy(), claim.iat(), claim.exp())
        )
        self._mints += 1
        return token^

    def mint_count(self) -> Int:
        """How many tokens this source has signed. Two tokens of one claim
        are the same bytes (ES256 here uses RFC 6979 nonces), so this, not
        the token, tells reuse from a new mint."""
        return self._mints

    def cached_expiry(self) -> Optional[Int64]:
        """The cached token's `exp`, or none when the cache is empty."""
        if self._cached:
            return Optional[Int64](self._cached.value().exp)
        return Optional[Int64]()

    def subject(self) -> Uuid:
        """Who the tokens name as `sub`. Fixed at construction."""
        return self._subject

    def audience(self) -> Uuid:
        """The one callee the tokens are for. Fixed at construction."""
        return self._audience
