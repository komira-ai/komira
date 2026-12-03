# =============================================================================
# app_framework/service_tokens.mojo: the app's service tokens for the central
#   services (and any app that granted it access), from the login service.
# =============================================================================
#
# To call another app (the registry, the notification service, the relay or
# any app whose organization granted it access), an app presents a service
# token: an identity token the login service mints with `sub_kind` `service`,
# `sub` the calling app and `aud` the target. The app asks for one with its
# own credential:
#
#   POST {--issuer-url}/v1/identity/service-token
#   x-komira-app-credential: <the app credential>
#   Content-Type: application/json
#
#   {"callerDeploymentId":"<app id>","audience":"<target>"}
#
# The target is an app name (`registry`, `notifications`, `relay`) or an
# app id, as the caller knows it; the login service resolves it. The members
# are written in that order with no whitespace, and each string goes through
# `json.write_json_string`, so a target cannot add a member.
#
# A 200 reply is one JSON object with `token`, `audience` (the target's id),
# `actingOrgId` and `expiresInSeconds`; other members are ignored, so the
# login service may add some. Read strictly: a member named twice, a token
# that is empty or holds a byte outside 0x21 to 0x7E, an `audience` or
# `actingOrgId` that is not a UUID, an `audience` equal to the app itself
# (a token with `sub == aud` is the shape of a credential, never of a service
# token) or, when the target was asked by its app id, other than that id,
# or an `expiresInSeconds` that is not an integer from 1 to 300 is a
# failure, never a token. Any other status is a failure naming the status.
#
# `ServiceTokens` keeps one token per target and serves it while
# `now + 60 < exp` and `now >= fetched` (a clock that stepped back before the
# fetch gets a new token), where `exp` is the fetch time plus
# `expiresInSeconds`. So a 300-second token is served for its first 240 s
# and replaced for its last 60. A failed refresh raises and drops that
# target's token: it never serves the old one. `invalidate(target)` drops it
# by hand, for an app that saw a 401 from the target.
#
# The token endpoint is reached through a one-method transport trait, so
# the package holds no HTTP stack: a transport posts the call to
# `{--issuer-url}` + `path()` and returns the status and the body, raising
# only when no reply came. Not safe to share between threads.
#
# ENCAPSULATION: `AppFlags`, `SecretValue`, `String` and `Int64` in; `String`
# and `Optional[Int64]` out. No pointer crosses this file's API.
# `ServiceTokenCall` holds the app credential and is neither `Writable` nor
# `Copyable`.
# =============================================================================

from identity_token import (
    IDENTITY_TOKEN_LIFETIME_S,
    IDENTITY_TOKEN_REFRESH_MARGIN_S,
    RefreshingIdentityTokenSource,
)
from json import (
    JSON_NUMBER,
    JSON_OBJECT,
    JSON_STRING,
    JsonValue,
    parse_int64_text,
    parse_json_bytes,
    refuse_duplicate_keys,
    write_json_string,
)
from secret_store import SecretValue
from uuid import Uuid
from uuid.uuid import from_hyphenated

from app_framework.app_flags import AppFlags
from app_framework.credential import credential_source


comptime SERVICE_TOKEN_METHOD: String = "POST"
comptime SERVICE_TOKEN_PATH: String = "/v1/identity/service-token"
# The header that carries the app's own credential.
comptime APP_CREDENTIAL_HEADER: String = "x-komira-app-credential"
# The longest target name a call carries, in bytes.
comptime SERVICE_TOKEN_TARGET_MAX_BYTES: Int = 64
# How deep a reply may nest. A reply is one flat object.
comptime _REPLY_MAX_DEPTH: Int = 4


struct ServiceTokenCall(Movable):
    """One `POST /v1/identity/service-token`: the headers, in order, and the
    body. A transport sends exactly these."""

    var _names: List[String]
    var _values: List[String]
    var _body: String

    def __init__(
        out self, *, app_credential: String, caller: Uuid, target: String
    ):
        """The call asking a token for `target`, from the app `caller`
        proving itself with `app_credential`."""
        self._names = List[String]()
        self._values = List[String]()
        self._names.append(String(APP_CREDENTIAL_HEADER))
        self._values.append(app_credential.copy())
        self._names.append(String("content-type"))
        self._values.append(String("application/json"))
        var buf = List[UInt8]()
        buf.extend(Span(String('{"callerDeploymentId":').as_bytes()))
        write_json_string(buf, caller.to_hyphenated())
        buf.extend(Span(String(',"audience":').as_bytes()))
        write_json_string(buf, target)
        buf.append(0x7D)  # '}'
        self._body = String(unsafe_from_utf8=Span(buf))

    def method(self) -> String:
        return String(SERVICE_TOKEN_METHOD)

    def path(self) -> String:
        return String(SERVICE_TOKEN_PATH)

    def header_count(self) -> Int:
        return len(self._names)

    def header_name(self, i: Int) -> String:
        """The `i`-th header name, lower case. The caller keeps `i` in
        range."""
        return self._names[i].copy()

    def header_value(self, i: Int) -> String:
        """The `i`-th header value. The caller keeps `i` in range."""
        return self._values[i].copy()

    def header(self, name: String) -> Optional[String]:
        """The value of the header `name` (lower case), or none."""
        for i in range(len(self._names)):
            if self._names[i] == name:
                return Optional[String](self._values[i].copy())
        return Optional[String]()

    def body(self) -> String:
        return self._body.copy()


@fieldwise_init
struct ServiceTokenReply(Copyable, Movable):
    """What the login service answered: the HTTP status and the body."""

    var status: Int
    var body: String


trait ServiceTokenTransport(Movable, Deinitable):
    """Sends a `ServiceTokenCall` to the login service."""

    def post_service_token(
        mut self, call: ServiceTokenCall
    ) raises -> ServiceTokenReply:
        """The reply to `call`. Raises only when no reply came."""
        ...


@fieldwise_init
struct _Held(Copyable, Movable):
    var target: String
    var token: String
    var fetched: Int64
    var exp: Int64


def _refuse(reason: String) raises:
    raise Error(String("app_framework: ") + reason)


def _printable_token(token: String) -> Bool:
    var b = token.as_bytes()
    if len(b) == 0:
        return False
    for i in range(len(b)):
        if b[i] < UInt8(0x21) or b[i] > UInt8(0x7E):
            return False
    return True


def _member(doc: JsonValue, name: String) -> Int:
    for i in range(len(doc.obj_keys)):
        if doc.obj_keys[i] == name:
            return i
    return -1


def _uuid_member(doc: JsonValue, name: String, what: String) raises -> Uuid:
    var at = _member(doc, name)
    var bad = String("the service token reply's ") + name + " is not " + what
    if at < 0 or doc.children[at].kind != JSON_STRING:
        _refuse(bad)
    ref text = doc.children[at].text
    var id: Uuid
    try:
        id = from_hyphenated(text)
    except:
        raise Error(String("app_framework: ") + bad)
    if id.to_hyphenated() != text:
        _refuse(bad)
    return id


@fieldwise_init
struct _Granted(Copyable, Movable):
    var token: String
    var audience: Uuid
    var lifetime_s: Int64


def _read_reply(body: String, caller: Uuid) raises -> _Granted:
    """The token and its lifetime from a 200 reply (see the file header)."""
    var raw = List[UInt8]()
    raw.extend(Span(body.as_bytes()))
    var doc: JsonValue
    try:
        doc = parse_json_bytes(raw, _REPLY_MAX_DEPTH)
        refuse_duplicate_keys(doc)
    except:
        raise Error(
            String("app_framework: the service token reply is not one JSON")
            + String(" object with each member once")
        )
    if doc.kind != JSON_OBJECT:
        _refuse("the service token reply is not a JSON object")
    var at = _member(doc, "token")
    if (
        at < 0
        or doc.children[at].kind != JSON_STRING
        or not _printable_token(doc.children[at].text)
    ):
        _refuse("the service token reply's token is not a token")
    var token = doc.children[at].text.copy()
    var audience = _uuid_member(doc, "audience", "a UUID")
    if audience == caller:
        _refuse(
            String("the service token reply's audience is the app itself")
        )
    _ = _uuid_member(doc, "actingOrgId", "a UUID")
    var bad_lifetime = String(
        "the service token reply's expiresInSeconds is not an integer from 1"
        " to 300"
    )
    var life_at = _member(doc, "expiresInSeconds")
    if life_at < 0 or doc.children[life_at].kind != JSON_NUMBER:
        _refuse(bad_lifetime)
    var lifetime: Int64
    try:
        lifetime = parse_int64_text(doc.children[life_at].text)
    except:
        raise Error(String("app_framework: ") + bad_lifetime)
    if lifetime < 1 or lifetime > IDENTITY_TOKEN_LIFETIME_S:
        _refuse(bad_lifetime)
    return _Granted(token^, audience, lifetime)


def _is_canonical_uuid(text: String) -> Bool:
    try:
        return from_hyphenated(text).to_hyphenated() == text
    except:
        return False


def _check_target(target: String) raises:
    var b = target.as_bytes()
    if len(b) == 0 or len(b) > SERVICE_TOKEN_TARGET_MAX_BYTES:
        _refuse(
            String("a service token target is 1 to 64 bytes: an app name or")
            + String(" an app id")
        )
    for i in range(len(b)):
        var c = b[i]
        var ok = (
            (c >= UInt8(0x61) and c <= UInt8(0x7A))
            or (c >= UInt8(0x30) and c <= UInt8(0x39))
            or c == UInt8(0x2D)
        )
        if not ok:
            _refuse(
                String("a service token target is lowercase letters, digits")
                + String(" and -: an app name or an app id")
            )


struct ServiceTokens[T: ServiceTokenTransport](Movable):
    """One service token per target for this app, fetched from the login
    service and reused until 60 s before it expires (see the file
    header)."""

    var _transport: Self.T
    var _caller: Uuid
    var _credentials: RefreshingIdentityTokenSource
    var _held: List[_Held]
    var _fetches: Int

    def __init__(
        out self,
        flags: AppFlags,
        var credential_key: SecretValue,
        var transport: Self.T,
    ) raises:
        """The tokens of the app `--app-id`, proving itself with a credential
        signed by `credential_key`. Raises `app_framework: --app-id is
        missing` when the line had no app id, and `JoseError: ...` for a key
        that is not a P-256 scalar."""
        self._caller = flags.app_id()
        self._credentials = credential_source(flags, credential_key^)
        self._transport = transport^
        self._held = List[_Held]()
        self._fetches = 0

    def token_for(mut self, target: String, now: Int64) raises -> String:
        """A service token for `target` with more than 60 s to live at `now`
        (seconds since the epoch): the held one when it may be served, else a
        new one from the login service. Raises `app_framework: ...` for a
        target that is not an app name or id, and when the fetch fails (no
        reply, a status other than 200, a reply that is not a token);
        `IdentityTokenError: ...` when `now` is not a time in seconds. On a
        failure the target's token is dropped first, so it serves
        nothing."""
        _check_target(target)
        var at = self._index(target)
        if at >= 0:
            ref h = self._held[at]
            if now >= h.fetched and now + IDENTITY_TOKEN_REFRESH_MARGIN_S < h.exp:
                return h.token.copy()
            _ = self._held.pop(at)
        var call = ServiceTokenCall(
            app_credential=self._credentials.token_at(now),
            caller=self._caller,
            target=target,
        )
        self._fetches += 1
        var reply: ServiceTokenReply
        try:
            reply = self._transport.post_service_token(call)
        except:
            raise Error(
                String("app_framework: the service token request for ")
                + target
                + String(" got no reply")
            )
        if reply.status != 200:
            raise Error(
                String("app_framework: the login service answered ")
                + String(reply.status)
                + String(" to the service token request for ")
                + target
            )
        var granted = _read_reply(reply.body, self._caller)
        var asked_by_id = _is_canonical_uuid(target)
        if asked_by_id and granted.audience.to_hyphenated() != target:
            _refuse(
                String("the service token reply's audience is not the target ")
                + target
            )
        self._held.append(
            _Held(
                target.copy(),
                granted.token.copy(),
                now,
                now + granted.lifetime_s,
            )
        )
        return granted.token.copy()

    def invalidate(mut self, target: String):
        """Drop the token held for `target`, so the next `token_for` fetches
        one (for an app the target answered 401)."""
        var at = self._index(target)
        if at >= 0:
            _ = self._held.pop(at)

    def cached_expiry(self, target: String) -> Optional[Int64]:
        """The `exp` of the token held for `target`, or none."""
        var at = self._index(target)
        if at >= 0:
            return Optional[Int64](self._held[at].exp)
        return Optional[Int64]()

    def fetch_count(self) -> Int:
        """How many calls this source has sent to the login service."""
        return self._fetches

    def transport(ref self) -> ref [self._transport] Self.T:
        return self._transport

    def _index(self, target: String) -> Int:
        for i in range(len(self._held)):
            if self._held[i].target == target:
                return i
        return -1
