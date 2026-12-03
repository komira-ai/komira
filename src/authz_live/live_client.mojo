# =============================================================================
# authz_live/live_client.mojo: `LiveAuthzClient`, the app side of the live
#   permission check, and the `AuthzPort` an app binds in front of its
#   routes.
# =============================================================================
#
# `decide(user_token, request, now)` answers "may the bearer of this user
# token do this?" in these steps:
#
#   1. The decision cache, keyed by the user token's fingerprint and the
#      question (decision_cache.mojo). A hit is an allow and returns here,
#      before either credential is handled: that is why an entry never
#      outlives the user token's `exp`.
#   2. The app's own credential, from its `RefreshingIdentityTokenSource`
#      (identity_token). A failed mint is unavailable, never an allow and
#      never an exception: on an enforcement path an exception is more
#      likely to be swallowed by a handler than an outcome the caller must
#      read.
#   3. One `POST /v1/authz/check` through the transport, with both
#      credentials (authz_check.mojo). A transport that raises is
#      unavailable.
#   4. The reply, read by `interpret_authz_check_reply`.
#   5. Only an allow is recorded, until `min(now + 300, exp)`, where `exp` is
#      read from the user token's own payload. That read does not verify the
#      signature, and does not need to here: the login service has just
#      verified these exact bytes and allowed, so the payload read is the one
#      it authenticated, and an altered `exp` is a broken signature, hence a
#      401, hence no write. A token whose `exp` cannot be read is not
#      recorded: it costs a live call each time, never an allow.
#
# A user token that is empty or holds a byte outside 0x21 to 0x7E is
# unavailable before step 1: it could end the header it travels in.
#
# `decide` never raises: every failure is an unavailable outcome, and a deny
# and an unavailable outcome are never cached and never make an expired entry
# servable.
#
# The two credentials cannot stand in for each other. The app credential
# names the app itself (`sub == aud ==` the app's id), and the login service
# refuses that shape as a user token, so the app's own token moved one header
# over is not a principal. The constructor refuses a token source bound to
# any other subject or audience, so a wiring mistake is an error at start-up
# and not a refusal on every request.
#
# The principal under check is the user token's `sub` and nothing else: there
# is no principal argument, because the login service reads the principal
# and the organization from the verified token and ignores the body.
#
# `LiveAuthzClient` is an `AuthzPort` (authz_api). `check(reactor, principal,
# action, resource)` asks `decide` with:
#
#   * the user token: the credential the principal presented
#     (`principal.presented`, set by the bearer middleware);
#   * the resource type: `resource.kind`, a decimal ordinal;
#   * the resource id: `resource.id`, a hyphenated UUID;
#   * the action: `action.name`, sent as given;
#   * the scope: the resource attribute `AUTHZ_LIVE_SCOPE_ATTRIBUTE`
#     (`scope`), a hyphenated UUID, when it is set;
#   * the time: the client's `AuthzClock`.
#
# and returns True for an allow and False for a deny. It raises
# `AuthzLiveError: <fixed text>` for an unavailable outcome and for a
# principal or resource it cannot turn into a question, so a gate in front of
# it answers 503 (an outage, fail closed), never a 403 that reads as a
# routine deny and never an allow. The reactor is not used: the transport is
# blocking, as `oauth`'s and `http_auth`'s are.
#
# Not safe to share between threads: the cache and the app's token source
# change on each call. A worker holds its own client.
#
# ENCAPSULATION: the transport, the clock and the token source are moved in
# and owned; `transport()` and `clock()` lend them back, for tests. `String`,
# `Uuid`, `AuthzCheckRequest`, `Int64` in; `AuthzOutcome` and `Bool` out. No
# pointer crosses this file's API.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from authz_api import AuthzAction, AuthzPort, AuthzResource
from clock import now_unix_ms
from encoding import base64_url_decode_nopad
from http_server.middleware import Principal
from identity_token import RefreshingIdentityTokenSource
from json import (
    JSON_NUMBER,
    JSON_OBJECT,
    JsonValue,
    parse_int64_text,
    parse_json_bytes,
    refuse_duplicate_keys,
)
from uuid import Uuid
from uuid.uuid import from_hyphenated

from authz_live.authz_check import (
    AuthzCheckCall,
    AuthzCheckReply,
    AuthzCheckRequest,
    AuthzOutcome,
    interpret_authz_check_reply,
)
from authz_live.decision_cache import (
    AuthzDecisionCache,
    credential_fingerprint,
)


# The resource attribute `check` reads the scope from.
comptime AUTHZ_LIVE_SCOPE_ATTRIBUTE: String = "scope"
# How deep a token payload may nest when its `exp` is read.
comptime _PAYLOAD_MAX_DEPTH: Int = 16


def _refuse(reason: String) raises:
    raise Error(String("AuthzLiveError: ") + reason)


trait AuthzCheckTransport(Movable, Deinitable):
    """How the client reaches the login service: one call, one reply."""

    def post_check(mut self, call: AuthzCheckCall) raises -> AuthzCheckReply:
        """Send `call` (its method, path, headers in order and body) and
        return the status and body. Raises only when no reply came."""
        ...


trait AuthzClock(Movable, Deinitable):
    """The current time in whole Unix seconds, for `check`."""

    def now_unix_seconds(mut self) -> Int64:
        ...


struct SystemAuthzClock(AuthzClock):
    """The process wall clock (`CLOCK_REALTIME`), in whole seconds."""

    def __init__(out self):
        pass

    def now_unix_seconds(mut self) -> Int64:
        return now_unix_ms() // Int64(1000)


def _token_exp(token: String) -> Optional[Int64]:
    """The `exp` of a compact JWT's payload, without verifying anything, or
    none. `token` is printable ASCII (`decide` checks it first), so byte
    slicing never splits a character. None when the token is not three
    segments, the payload is not a JSON object of unique members, or `exp`
    is not a non-negative integer."""
    var b = token.as_bytes()
    var d1 = -1
    var d2 = -1
    for i in range(len(b)):
        if b[i] == UInt8(0x2E):  # '.'
            if d1 < 0:
                d1 = i
            elif d2 < 0:
                d2 = i
            else:
                return Optional[Int64]()
    if d2 < 0:
        return Optional[Int64]()
    try:
        var raw = base64_url_decode_nopad(String(token[byte = d1 + 1 : d2]))
        var doc = parse_json_bytes(raw, _PAYLOAD_MAX_DEPTH)
        if doc.kind != JSON_OBJECT:
            return Optional[Int64]()
        refuse_duplicate_keys(doc)
        for i in range(len(doc.obj_keys)):
            if doc.obj_keys[i] != "exp":
                continue
            ref v = doc.children[i]
            if not v.is_integral_number():
                return Optional[Int64]()
            var exp = parse_int64_text(v.text)
            if exp < 0:
                return Optional[Int64]()
            return Optional[Int64](exp)
    except:
        pass
    return Optional[Int64]()


def _printable_token(token: String) -> Bool:
    """True when `token` is non-empty and every byte is printable ASCII
    without a space (0x21 to 0x7E), so it cannot end or add a header."""
    var b = token.as_bytes()
    if len(b) == 0:
        return False
    for i in range(len(b)):
        if b[i] < UInt8(0x21) or b[i] > UInt8(0x7E):
            return False
    return True


def _resource_type(kind: String) raises -> Int:
    """`kind` as a decimal ordinal of at most 18 digits."""
    var b = kind.as_bytes()
    if len(b) == 0 or len(b) > 18:
        _refuse("the resource kind is not a resource type ordinal")
    var n = 0
    for i in range(len(b)):
        if b[i] < UInt8(0x30) or b[i] > UInt8(0x39):
            _refuse("the resource kind is not a resource type ordinal")
        n = n * 10 + Int(b[i] - UInt8(0x30))
    return n


def _uuid(text: String, refusal: String) raises -> Uuid:
    var parsed = Optional[Uuid]()
    try:
        parsed = Optional[Uuid](from_hyphenated(text))
    except:
        pass
    if not parsed:
        _refuse(refusal)
    return parsed.value()


struct LiveAuthzClient[T: AuthzCheckTransport, C: AuthzClock](
    AuthzPort, Movable
):
    """The live permission check for one app: an allow-only decision cache
    in front of `POST /v1/authz/check`, authenticated as the caller and as
    the app (see the file header)."""

    var _transport: Self.T
    var _clock: Self.C
    var _audience: Uuid
    var _app_tokens: RefreshingIdentityTokenSource
    var _cache: AuthzDecisionCache
    var _live_calls: Int

    def __init__(
        out self,
        var transport: Self.T,
        var clock: Self.C,
        *,
        audience: Uuid,
        var app_tokens: RefreshingIdentityTokenSource,
    ) raises:
        """A client for the app `audience` (its own id, sent as `audience`),
        signing its app credential with `app_tokens`. Raises
        `AuthzLiveError: ...` when `app_tokens` is not bound to `audience`
        as both its audience and its subject."""
        if app_tokens.audience() != audience:
            _refuse(
                String("the app token source is for audience ")
                + app_tokens.audience().to_hyphenated()
                + ", not for this app "
                + audience.to_hyphenated()
            )
        if app_tokens.subject() != audience:
            _refuse(
                String("the app token source signs as ")
                + app_tokens.subject().to_hyphenated()
                + ", not as this app "
                + audience.to_hyphenated()
                + ": an app credential names the app itself (sub == aud)"
            )
        self._transport = transport^
        self._clock = clock^
        self._audience = audience
        self._app_tokens = app_tokens^
        self._cache = AuthzDecisionCache()
        self._live_calls = 0

    def decide(
        mut self, user_token: String, request: AuthzCheckRequest, now: Int64
    ) -> AuthzOutcome:
        """The outcome for the bearer of `user_token` asking `request` at
        `now` (seconds since the epoch): a cached allow, or one live call
        (see the file header). A `user_token` that is empty or holds a
        byte outside 0x21 to 0x7E (a space, CR, LF, NUL, non-ASCII) is
        unavailable without a call: it could not travel in a header
        unchanged. Never raises."""
        if not _printable_token(user_token):
            return AuthzOutcome.unavailable(Optional[Int]())
        var fingerprint = credential_fingerprint(user_token)
        if self._cache.allowed_at(fingerprint, request, now):
            return AuthzOutcome.allow_from_cache()
        var app_credential: String
        try:
            app_credential = self._app_tokens.token_at(now)
        except:
            return AuthzOutcome.unavailable(Optional[Int]())
        var call = AuthzCheckCall(
            user_token=user_token,
            app_credential=app_credential,
            audience=self._audience,
            request=request,
        )
        self._live_calls += 1
        var reply: AuthzCheckReply
        try:
            reply = self._transport.post_check(call)
        except:
            return AuthzOutcome.unavailable(Optional[Int]())
        var outcome = interpret_authz_check_reply(reply)
        if outcome.is_allowed():
            var exp = _token_exp(user_token)
            if exp:
                self._cache.record_allow(
                    fingerprint, request, now, exp.value()
                )
        return outcome^

    def check[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        principal: Principal,
        action: AuthzAction,
        resource: AuthzResource,
    ) raises -> Bool:
        """The `AuthzPort` answer: True for an allow, False for a deny.
        Raises `AuthzLiveError: ...` when the check is unavailable, and when
        the principal presented no credential or the resource is not an
        ordinal kind, a UUID id and an optional UUID scope (see the file
        header)."""
        if not principal.presented:
            _refuse("the principal presented no credential")
        var resource_type = _resource_type(resource.kind)
        var resource_id = _uuid(resource.id, "the resource id is not a UUID")
        var scope = Optional[Uuid]()
        var scope_text = resource.attributes.get(
            String(AUTHZ_LIVE_SCOPE_ATTRIBUTE)
        )
        if scope_text:
            scope = Optional[Uuid](
                _uuid(scope_text.value(), "the scope is not a UUID")
            )
        var request = AuthzCheckRequest(
            resource_type=resource_type,
            resource_id=resource_id,
            action=action.name.copy(),
            scope=scope,
        )
        var now = self._clock.now_unix_seconds()
        var outcome = self.decide(
            principal.presented.value().expose(), request, now
        )
        if outcome.is_unavailable():
            _refuse("the permission check is unavailable")
        return outcome.is_allowed()

    def transport(ref self) -> ref [self._transport] Self.T:
        """The transport this client owns."""
        return self._transport

    def clock(ref self) -> ref [self._clock] Self.C:
        """The clock this client owns."""
        return self._clock

    def audience(self) -> Uuid:
        """This app's id, sent as `audience`."""
        return self._audience

    def live_call_count(self) -> Int:
        """How many calls reached the transport, counted as each is sent (a
        call whose transport raised counts). A cached allow and a live allow
        are the same outcome, so this is what tells them apart in a test."""
        return self._live_calls

    def cached_decision_count(self, user_token: String, now: Int64) -> Int:
        """How many allows of `user_token` the cache could serve at `now`."""
        return self._cache.entry_count_for(
            credential_fingerprint(user_token), now
        )
