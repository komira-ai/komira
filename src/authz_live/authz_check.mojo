# =============================================================================
# authz_live/authz_check.mojo: the live permission check on the wire. The
#   question an app asks, the HTTP call that carries it, the reply, and the
#   three outcomes the reply can mean.
# =============================================================================
#
# An app asks the login service, on each protected action, whether the caller
# may do it: `POST /v1/authz/check` with two credentials, each in its own
# header, and a JSON body.
#
#   Authorization: Bearer <user token>  the caller's identity token, relayed
#                                       unchanged: whose permissions are read.
#   x-komira-app-credential: <token>    the app's own identity token
#                                       (`sub == aud ==` the app): which app
#                                       is asking.
#   Content-Type: application/json
#
#   {"audience":"<app uuid>","resourceType":<ordinal>,
#    "resourceId":"<uuid>","action":"<action>"[,"workspaceId":"<uuid>"]}
#
# The members are written in that order with no whitespace, and every string
# goes through `json.write_json_string`, so no value can add a member. The
# body names no principal and no organization: the login service reads both
# from the verified user token, never from the body.
#
# `AuthzCheckRequest` is the question: a resource type ordinal, a resource id,
# an action and an optional `scope`. The scope narrows the check to a part of
# the resource's organization; it goes on the wire as `workspaceId`, the
# name the login service reads, and this package's types call it `scope`.
# The action is sent as given: the login service knows `read`, `write` and
# `delete` and answers 422 to anything else, which is an unavailable outcome
# here, never an allow.
#
# `interpret_authz_check_reply` reads the reply. Only one reply allows:
#
#   200 and a JSON object whose `allow` is `true`      allow
#   200 and a JSON object whose `allow` is `false`     deny (with `reason`,
#                                                      when it is a string)
#   200 and anything else (not JSON, not an object, a  unavailable: the login
#   member named twice, no `allow`, `allow` not a      service broke its own
#   boolean)                                           contract
#   any other status (401, 422, 503, ...)              unavailable
#
# A deny is an answer about the permission; unavailable means the question
# could not be answered. They are kept apart so an app can alert on an outage
# (a spike of unavailable) and tell it from a change of permissions (a spike
# of deny); neither is ever an allow.
#
# ENCAPSULATION: `String`, `Uuid`, `Int` and `Optional` in and out. No pointer
# crosses this file's API. `AuthzCheckCall` holds both credentials and is not
# `Writable`, so no formatting path prints it.
# =============================================================================

from json import (
    JSON_BOOL,
    JSON_OBJECT,
    JSON_STRING,
    JsonValue,
    parse_json_bytes,
    refuse_duplicate_keys,
    write_json_string,
)
from uuid import Uuid


# The check's method and path.
comptime AUTHZ_CHECK_METHOD: String = "POST"
comptime AUTHZ_CHECK_PATH: String = "/v1/authz/check"
# The header that carries the app's own credential.
comptime AUTHZ_APP_CREDENTIAL_HEADER: String = "x-komira-app-credential"
# The body member that carries `AuthzCheckRequest.scope`.
comptime AUTHZ_SCOPE_MEMBER: String = "workspaceId"
# How deep a reply may nest. A reply is one flat object.
comptime _REPLY_MAX_DEPTH: Int = 4

comptime _ALLOW: Int = 0
comptime _DENY: Int = 1
comptime _UNAVAILABLE: Int = 2


def _same_scope(a: Optional[Uuid], b: Optional[Uuid]) -> Bool:
    if a:
        if b:
            return a.value() == b.value()
        return False
    return not b


struct AuthzCheckRequest(Copyable, Movable):
    """The question: may the caller do `action` on the resource
    (`resource_type`, `resource_id`), within `scope` when one is set? The
    caller is never part of the question: it is the user token's `sub`."""

    var resource_type: Int
    var resource_id: Uuid
    var action: String
    var scope: Optional[Uuid]

    def __init__(
        out self,
        *,
        resource_type: Int,
        resource_id: Uuid,
        var action: String,
        scope: Optional[Uuid] = Optional[Uuid](),
    ):
        self.resource_type = resource_type
        self.resource_id = resource_id
        self.action = action^
        self.scope = scope

    def same_question(self, other: AuthzCheckRequest) -> Bool:
        """True when both ask about the same resource type, resource id,
        action and scope (two absent scopes are the same scope)."""
        return (
            self.resource_type == other.resource_type
            and self.resource_id == other.resource_id
            and self.action == other.action
            and _same_scope(self.scope, other.scope)
        )

    def body_json(self, audience: Uuid) -> String:
        """The request body for the app `audience` (see the file header)."""
        var buf = List[UInt8]()
        buf.extend(Span(String('{"audience":').as_bytes()))
        write_json_string(buf, audience.to_hyphenated())
        buf.extend(Span(String(',"resourceType":').as_bytes()))
        buf.extend(Span(String(self.resource_type).as_bytes()))
        buf.extend(Span(String(',"resourceId":').as_bytes()))
        write_json_string(buf, self.resource_id.to_hyphenated())
        buf.extend(Span(String(',"action":').as_bytes()))
        write_json_string(buf, self.action)
        if self.scope:
            buf.extend(Span(String(',"').as_bytes()))
            buf.extend(Span(String(AUTHZ_SCOPE_MEMBER).as_bytes()))
            buf.extend(Span(String('":').as_bytes()))
            write_json_string(buf, self.scope.value().to_hyphenated())
        buf.append(0x7D)  # '}'
        return String(unsafe_from_utf8=Span(buf))


struct AuthzCheckCall(Movable):
    """One `POST /v1/authz/check`: the headers, in order, and the body. A
    transport sends exactly these. It holds both credentials, so it is not
    `Writable` and not `Copyable`."""

    var _names: List[String]
    var _values: List[String]
    var _body: String

    def __init__(
        out self,
        *,
        user_token: String,
        app_credential: String,
        audience: Uuid,
        request: AuthzCheckRequest,
    ):
        """The call asking `request` for the app `audience`, with the
        caller's `user_token` and the app's own `app_credential`."""
        self._names = List[String]()
        self._values = List[String]()
        self._names.append(String("authorization"))
        self._values.append(String("Bearer ") + user_token)
        self._names.append(String(AUTHZ_APP_CREDENTIAL_HEADER))
        self._values.append(app_credential.copy())
        self._names.append(String("content-type"))
        self._values.append(String("application/json"))
        self._body = request.body_json(audience)

    def method(self) -> String:
        return String(AUTHZ_CHECK_METHOD)

    def path(self) -> String:
        return String(AUTHZ_CHECK_PATH)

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
struct AuthzCheckReply(Copyable, Movable):
    """What the login service answered: the HTTP status and the body."""

    var status: Int
    var body: String


struct AuthzOutcome(Copyable, Movable):
    """The result of one check: allow, deny or unavailable. Only
    `is_allowed()` allows, and an unavailable outcome is never an allow. The
    named constructors are the only way to make one; the kind constructor is
    private by naming convention only."""

    var _kind: Int
    var _status: Optional[Int]
    var _reason: String
    var _from_cache: Bool

    def __init__(
        out self,
        *,
        _kind: Int,
        _status: Optional[Int],
        var _reason: String,
        _from_cache: Bool,
    ):
        self._kind = _kind
        self._status = _status
        self._reason = _reason^
        self._from_cache = _from_cache

    @staticmethod
    def allow() -> AuthzOutcome:
        """A 200 that said `"allow":true`."""
        return AuthzOutcome(
            _kind=_ALLOW,
            _status=Optional[Int](200),
            _reason=String(""),
            _from_cache=False,
        )

    @staticmethod
    def allow_from_cache() -> AuthzOutcome:
        """An allow served from the decision cache. Only 200 allows are ever
        recorded, so its status is 200 too."""
        return AuthzOutcome(
            _kind=_ALLOW,
            _status=Optional[Int](200),
            _reason=String(""),
            _from_cache=True,
        )

    @staticmethod
    def deny(var reason: String) -> AuthzOutcome:
        """A 200 that said `"allow":false`, with its `reason` ("" when it
        gave none)."""
        return AuthzOutcome(
            _kind=_DENY,
            _status=Optional[Int](200),
            _reason=reason^,
            _from_cache=False,
        )

    @staticmethod
    def unavailable(status: Optional[Int]) -> AuthzOutcome:
        """The question could not be answered: the HTTP `status` the login
        service gave, or none when no reply came (the transport raised, or
        the app's own credential could not be minted)."""
        return AuthzOutcome(
            _kind=_UNAVAILABLE,
            _status=status,
            _reason=String(""),
            _from_cache=False,
        )

    def is_allowed(self) -> Bool:
        return self._kind == _ALLOW

    def is_denied(self) -> Bool:
        return self._kind == _DENY

    def is_unavailable(self) -> Bool:
        return self._kind == _UNAVAILABLE

    def status(self) -> Optional[Int]:
        """The HTTP status behind the outcome, or none when no reply came.
        For a reader; the outcome alone decides."""
        return self._status

    def reason(self) -> String:
        """A deny's reason, as the login service wrote it; "" otherwise."""
        return self._reason.copy()

    def from_cache(self) -> Bool:
        """True when the outcome is a cached allow, not a live answer."""
        return self._from_cache


def interpret_authz_check_reply(reply: AuthzCheckReply) -> AuthzOutcome:
    """The outcome `reply` means (see the file header). Never raises: a reply
    it cannot read is unavailable."""
    if reply.status != 200:
        return AuthzOutcome.unavailable(Optional[Int](reply.status))
    var broken = AuthzOutcome.unavailable(Optional[Int](200))
    var raw = List[UInt8]()
    raw.extend(Span(reply.body.as_bytes()))
    var doc: JsonValue
    try:
        doc = parse_json_bytes(raw, _REPLY_MAX_DEPTH)
        refuse_duplicate_keys(doc)
    except:
        return broken^
    if doc.kind != JSON_OBJECT:
        return broken^
    var allow = -1
    var reason = String("")
    for i in range(len(doc.obj_keys)):
        if doc.obj_keys[i] == "allow":
            allow = i
        elif doc.obj_keys[i] == "reason":
            if doc.children[i].kind == JSON_STRING:
                reason = doc.children[i].text.copy()
    if allow < 0 or doc.children[allow].kind != JSON_BOOL:
        return broken^
    if doc.children[allow].bool_val:
        return AuthzOutcome.allow()
    return AuthzOutcome.deny(reason^)
