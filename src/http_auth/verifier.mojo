# =============================================================================
# http_auth/verifier.mojo: bearer token -> Principal, or a reason.
# =============================================================================
#
# `BearerVerifier` is what `BearerJwtMiddleware` is generic over: one method
# taking the token text and the caller's reactor (a JWKS fetch runs on it) and
# returning a `VerifyOutcome` (a principal, or a
# reason code from reasons.mojo). It never raises and never echoes the token.
#
# Two verifiers, one per trust-anchor kind, each checking tokens of its one
# algorithm against the anchor's JWK Set:
#
#   * `Rs256JwksVerifier[F, C]`: an RS256 anchor (`TrustAnchor.rs256`);
#   * `Es256JwksVerifier[F, C]`: an ES256 anchor (`TrustAnchor.es256`):
#     `typ` JWT, leeway 0, so a token is refused at `exp`.
#
# Each refuses, when it is built, an anchor of the other algorithm, so the
# algorithm a deployment accepts is fixed in its type as well as its
# configuration. Both run the same steps (`_AnchorVerifier`); the order is
# the point:
#
#   1. shape: three unpadded base64url segments (token.mojo);
#   2. the JOSE header gate (token.mojo): alg, jwk/jku/x5u/x5c, crit, typ,
#      kid, repeated keys. Nothing has been fetched or computed yet;
#   3. the key set (jwks_cache.mojo): refreshed if empty, stale, or missing
#      the token's kid, at most once per refetch window. A set that is not
#      usable (never fetched, or past its freshness plus max-stale with every
#      refresh failing) refuses the token as REASON_KEYS_UNAVAILABLE, an
#      outcome that is no verdict on the token (`keys_unavailable()`, with
#      `retry_after_s`); a kid still missing is refused here;
#   4. the signature: jose's `JwsVerifier`, pinned to the anchor's
#      algorithm over the cached signing keys of that algorithm (RSA keys
#      for RS256, EC P-256 keys for ES256), with `typ` pinned to JWT and
#      `kid` required
#      (jwks_cache.mojo, `verify_signature`). It repeats the alg/typ/crit/kid
#      checks over its own header gate, so a token passes only if both gates
#      agree; any jose refusal is REASON_SIGNATURE;
#   5. the payload, re-decoded from its (now authentic) segment, then the
#      claims (claims.mojo);
#   6. the principal.
#
# One verifier is one trust anchor: a verifier is never widened to a second
# issuer or algorithm (jose's verifier.mojo header says why).
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from json import JsonValue

from http_server.middleware import Principal

from http_auth.claims import (
    check_claims,
    decode_payload,
    principal_from_claims,
)
from http_auth.clock import AuthClock
from http_auth.config import ALG_ES256, ALG_RS256, BearerJwtConfig, TrustAnchor
from http_auth.jwks_cache import JwksCache
from http_auth.jwks_fetch import JwksFetcher
from http_auth.reasons import (
    REASON_INTERNAL,
    REASON_KEYS_UNAVAILABLE,
    REASON_MALFORMED_TOKEN,
    REASON_OK,
    REASON_SIGNATURE,
    REASON_UNKNOWN_KID,
)
from http_auth.token import check_jose_header, split_compact_jws


struct VerifyOutcome(Copyable, Movable, Deinitable):
    """A verified principal (and `reason` REASON_OK), or no principal and the
    reason code of the check that refused the token. A refusal with reason
    REASON_KEYS_UNAVAILABLE says nothing about the token: the verifier had no
    usable keys, and `retry_after_s` is when it may have them again."""

    var principal: Optional[Principal]
    var reason: String
    var retry_after_s: Int

    def __init__(out self, var principal: Principal):
        self.principal = Optional[Principal](principal^)
        self.reason = String(REASON_OK)
        self.retry_after_s = 0

    def __init__(out self, *, refused: String):
        self.principal = Optional[Principal]()
        self.reason = refused
        self.retry_after_s = 0

    def __init__(out self, *, keys_unavailable_retry_after_s: Int):
        """No usable keys; try again in `keys_unavailable_retry_after_s`
        seconds (at least 1 is reported)."""
        self.principal = Optional[Principal]()
        self.reason = String(REASON_KEYS_UNAVAILABLE)
        self.retry_after_s = (
            keys_unavailable_retry_after_s if keys_unavailable_retry_after_s
            >= 1 else 1
        )

    def ok(self) -> Bool:
        return Bool(self.principal)

    def keys_unavailable(self) -> Bool:
        """Refused because no usable key set exists, not because of the
        token (the middleware answers 503)."""
        return not self.principal and self.reason == REASON_KEYS_UNAVAILABLE


trait BearerVerifier(Movable, Deinitable):
    """Turns a bearer token into a principal or a refusal. Must not raise."""

    def verify[RT: Runtime](
        mut self, token: String, mut reactor: Reactor[RT.Sink]
    ) -> VerifyOutcome:
        ...


struct _AnchorVerifier[F: JwksFetcher, C: AuthClock](Movable, Deinitable):
    """The steps of the module header for one trust anchor of either
    algorithm, keys from its JWK Set through `F`, time from `C`."""

    var _anchor: TrustAnchor
    var _copy_claims: List[String]
    var _leeway_s: Int64
    var _cache: JwksCache[Self.F]
    var _clock: Self.C

    def __init__(
        out self, config: BearerJwtConfig, var fetcher: Self.F, var clock: Self.C
    ) raises:
        """Over a `config` the caller validated (`_require_alg`)."""
        self._anchor = config.anchor.copy()
        self._copy_claims = config.copy_claims.copy()
        self._leeway_s = config.leeway_s
        # The configured fetch timeout reaches the fetcher here, whatever
        # timeout the embedder built it with.
        fetcher.set_timeout_us(config.jwks_fetch_timeout_us)
        self._cache = JwksCache[Self.F](
            fetcher^,
            config.anchor.jwks_url,
            config.jwks_refetch_window_s,
            config.jwks_default_max_age_s,
            config.jwks_max_stale_s,
            config.anchor.alg,
        )
        self._clock = clock^

    def key_count(self) -> Int:
        """How many keys the cache holds now."""
        return self._cache.key_count()

    def verify[RT: Runtime](
        mut self, token: String, mut reactor: Reactor[RT.Sink]
    ) -> VerifyOutcome:
        try:
            return self._verify[RT](token, reactor)
        except:
            return VerifyOutcome(refused=REASON_INTERNAL)

    def _verify[RT: Runtime](
        mut self, token: String, mut reactor: Reactor[RT.Sink]
    ) raises -> VerifyOutcome:
        var parts_o = split_compact_jws(token)
        if not parts_o:
            return VerifyOutcome(refused=REASON_MALFORMED_TOKEN)
        var parts = parts_o.value().copy()

        var hv = check_jose_header(parts.header_seg, self._anchor)
        if hv.reason != REASON_OK:
            return VerifyOutcome(refused=hv.reason)

        var now = self._clock.now_unix_seconds()
        self._cache.ensure[RT](hv.kid, now, reactor)
        if not self._cache.keys_usable(now):
            return VerifyOutcome(
                keys_unavailable_retry_after_s=self._cache.retry_after_s(now)
            )
        if not self._cache.has_kid(hv.kid):
            return VerifyOutcome(refused=REASON_UNKNOWN_KID)

        try:
            _ = self._cache.verify_signature(token)
        except:
            return VerifyOutcome(refused=REASON_SIGNATURE)

        var payload: JsonValue
        try:
            payload = decode_payload(parts.payload_seg)
        except e:
            return VerifyOutcome(refused=String(e))

        var reason = check_claims(payload, self._anchor, self._leeway_s, now)
        if reason != REASON_OK:
            return VerifyOutcome(refused=reason)
        return VerifyOutcome(
            principal_from_claims(payload, self._anchor, self._copy_claims, token)
        )


def _require_alg(config: BearerJwtConfig, alg: String, verifier: String) raises:
    """Raises unless `config`'s anchor is of `alg`, after `validate`."""
    config.validate()
    if config.anchor.alg != alg:
        raise Error(
            String("http_auth: ")
            + verifier
            + String(" verifies ")
            + alg
            + String(" trust anchors; trust anchor ")
            + config.anchor.name
            + String(" is ")
            + config.anchor.alg
        )


struct Rs256JwksVerifier[F: JwksFetcher, C: AuthClock](
    BearerVerifier, Movable, Deinitable
):
    """RS256 bearer tokens of one trust anchor, keys from its JWK Set through
    `F`, time from `C` (module header)."""

    var _core: _AnchorVerifier[Self.F, Self.C]

    def __init__(
        out self, config: BearerJwtConfig, var fetcher: Self.F, var clock: Self.C
    ) raises:
        """Validates `config` (raising naming the first bad setting), and
        raises for an anchor that is not RS256."""
        _require_alg(config, ALG_RS256, String("Rs256JwksVerifier"))
        self._core = _AnchorVerifier[Self.F, Self.C](config, fetcher^, clock^)

    def key_count(self) -> Int:
        """How many keys the cache holds now."""
        return self._core.key_count()

    def verify[RT: Runtime](
        mut self, token: String, mut reactor: Reactor[RT.Sink]
    ) -> VerifyOutcome:
        return self._core.verify[RT](token, reactor)


struct Es256JwksVerifier[F: JwksFetcher, C: AuthClock](
    BearerVerifier, Movable, Deinitable
):
    """ES256 bearer tokens of one trust anchor (`TrustAnchor.es256`: `typ`
    JWT, leeway 0), keys from its JWK Set through `F`, time from `C` (module
    header)."""

    var _core: _AnchorVerifier[Self.F, Self.C]

    def __init__(
        out self, config: BearerJwtConfig, var fetcher: Self.F, var clock: Self.C
    ) raises:
        """Validates `config` (raising naming the first bad setting, a
        leeway other than 0 included), and raises for an anchor that is not
        ES256."""
        _require_alg(config, ALG_ES256, String("Es256JwksVerifier"))
        self._core = _AnchorVerifier[Self.F, Self.C](config, fetcher^, clock^)

    def key_count(self) -> Int:
        """How many keys the cache holds now."""
        return self._core.key_count()

    def verify[RT: Runtime](
        mut self, token: String, mut reactor: Reactor[RT.Sink]
    ) -> VerifyOutcome:
        return self._core.verify[RT](token, reactor)
