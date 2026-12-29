# =============================================================================
# identity_token/identity_claim.mojo: the identity claim. Who the caller is,
#   for which audience, in which organization, until when, and nothing that
#   could name a permission.
# =============================================================================
#
# The payload is exactly seven members, written in this order with no
# whitespace (the order is fixed so the same claim always signs to the same
# bytes):
#
#   iss       the issuer, a non-empty string;
#   sub       the principal, a hyphenated UUID;
#   sub_kind  "user", "service" or "agent": whether `sub` is a person, an
#             app, or an agent acting as its own principal (never as the
#             person who started it);
#   aud       the audience (the app the token is for), a hyphenated UUID;
#   org       the organization, a hyphenated UUID;
#   iat, exp  seconds since the epoch (RFC 7519 NumericDate).
#
# There is no `jti`, `scope`, role or any member a gate could read as a
# permission: a permission written into a token would stay usable after it
# is revoked, until the token expires, and nothing would fail. Permissions
# are checked live, on each call; the token says only who is calling.
#
# The lifetime is fixed: `exp = iat + IDENTITY_TOKEN_LIFETIME_S` (300 s),
# computed inside `IdentityClaim.for_user`, `IdentityClaim.for_service` and
# `IdentityClaim.for_agent`, the constructors callers use (the parts
# constructor is private by naming convention only; Mojo has no private
# constructors). None takes a lifetime. All three refuse an `iat` that is
# not a plausible time in seconds (`iat <= 0` or
# `iat >= IDENTITY_TOKEN_IAT_CEILING_S`): a time in microseconds would make
# `exp` a date far in the future, a token no expiry check refuses.
#
# The three constructors name the kind in the call: there is no constructor
# that takes the kind as a value, so a mint cannot label a person's token
# as an app's or an agent's by passing the wrong ordinal.
#
# An agent's claim has the same seven members, lifetime and checks as a
# person's; only `sub_kind` differs. A verified claim exposes the kind
# (`subject_kind()`), so an app that reserves an operation for people
# refuses any caller whose kind is not `SubjectKind.user()`, from the token
# alone, before it asks anything live.
#
# Every refusal raises `IdentityTokenError: <fixed text>`; no text carries
# any byte of a claim value.
#
# ENCAPSULATION: `Uuid`, `String` and `Int64` in and out. No pointer crosses
# this file's API.
# =============================================================================

from json import JSON_STRING, JsonValue, write_json_string
from uuid import Uuid
from uuid.uuid import from_hyphenated


# The token lifetime, in seconds. Fixed: no constructor takes another.
comptime IDENTITY_TOKEN_LIFETIME_S: Int64 = 300
# The units guard: an `iat` at or above this is not a time in seconds (1e11
# seconds is after the year 5000; 1e11 microseconds is a day after the epoch).
comptime IDENTITY_TOKEN_IAT_CEILING_S: Int64 = 100_000_000_000
# The private claim that says what kind of principal `sub` is, and its three
# values.
comptime SUB_KIND_CLAIM: String = "sub_kind"
comptime SUB_KIND_USER: String = "user"
comptime SUB_KIND_SERVICE: String = "service"
comptime SUB_KIND_AGENT: String = "agent"

comptime _KIND_USER: Int = 1
comptime _KIND_SERVICE: Int = 2
comptime _KIND_AGENT: Int = 3
# The refusal of any other `sub_kind`.
comptime _KIND_REFUSED: String = "claim sub_kind is not user, service or agent"


def _refuse(reason: String) raises:
    raise Error(String("IdentityTokenError: ") + reason)


struct SubjectKind(ImplicitlyCopyable, Movable, Equatable):
    """Whether a token's `sub` is a person (`user`), an app (`service`) or
    an agent acting as its own principal (`agent`). It says what the
    principal is, not what it may do, and it cannot change within the
    token's lifetime. `user()`, `service()` and `agent()` are the three
    values; the code constructor is private by naming convention only. A
    payload that names none of them is refused."""

    var _code: Int

    def __init__(out self, *, _code: Int):
        self._code = _code

    @staticmethod
    def user() -> SubjectKind:
        """A person."""
        return SubjectKind(_code=_KIND_USER)

    @staticmethod
    def service() -> SubjectKind:
        """An app."""
        return SubjectKind(_code=_KIND_SERVICE)

    @staticmethod
    def agent() -> SubjectKind:
        """An agent acting as its own principal, not as the person who
        started it."""
        return SubjectKind(_code=_KIND_AGENT)

    @staticmethod
    def from_wire(wire: String) raises -> SubjectKind:
        """The kind `wire` spells: exactly `user`, `service` or `agent`.
        Raises `IdentityTokenError: ...` for anything else, the empty string
        and other spellings of the three included."""
        if wire == SUB_KIND_USER:
            return SubjectKind.user()
        if wire == SUB_KIND_SERVICE:
            return SubjectKind.service()
        if wire == SUB_KIND_AGENT:
            return SubjectKind.agent()
        raise Error(String("IdentityTokenError: ") + _KIND_REFUSED)

    def wire(self) -> String:
        """`user`, `service` or `agent`."""
        if self._code == _KIND_USER:
            return String(SUB_KIND_USER)
        if self._code == _KIND_AGENT:
            return String(SUB_KIND_AGENT)
        return String(SUB_KIND_SERVICE)

    def __eq__(self, other: Self) -> Bool:
        return self._code == other._code

    def __ne__(self, other: Self) -> Bool:
        return self._code != other._code


@fieldwise_init
struct _ClaimParts(Copyable, Movable):
    """The members of an `IdentityClaim` (private)."""

    var iss: String
    var sub: Uuid
    var sub_kind: SubjectKind
    var aud: Uuid
    var org: Uuid
    var iat: Int64
    var exp: Int64


def _check_issuer(issuer: String) raises:
    if issuer.byte_length() == 0:
        _refuse("the issuer is empty")
    var b = issuer.as_bytes()
    for i in range(len(b)):
        if b[i] < 0x20 or b[i] == 0x7F:
            _refuse("the issuer holds a control character")


def _check_iat(iat: Int64) raises:
    if iat <= 0 or iat >= IDENTITY_TOKEN_IAT_CEILING_S:
        _refuse(
            "iat is not a time in seconds (1 to 99999999999): a time in"
            " microseconds would never expire"
        )


struct IdentityClaim(Copyable, Movable):
    """Who is calling (`sub`, `sub_kind`), for which app (`aud`), in which
    organization (`org`), issued by whom (`iss`), from `iat` until `exp`
    (seconds). Built by `for_user`, `for_service` or `for_agent`, which fix
    `exp = iat + 300`, or returned by `IdentityTokenVerifier.verify`."""

    var _p: _ClaimParts

    def __init__(out self, *, var _parts: _ClaimParts):
        """Takes parts as given and runs no check. The parts type is private
        by naming convention only: callers use `for_user`, `for_service` or
        `for_agent`, or the verifier, which check first."""
        self._p = _parts^

    @staticmethod
    def _fixed(
        issuer: String,
        subject: Uuid,
        kind: SubjectKind,
        org: Uuid,
        audience: Uuid,
        iat: Int64,
    ) raises -> IdentityClaim:
        _check_issuer(issuer)
        _check_iat(iat)
        return IdentityClaim(
            _parts=_ClaimParts(
                issuer.copy(),
                subject,
                kind,
                audience,
                org,
                iat,
                iat + IDENTITY_TOKEN_LIFETIME_S,
            )
        )

    @staticmethod
    def for_user(
        *,
        issuer: String,
        subject: Uuid,
        org: Uuid,
        audience: Uuid,
        iat: Int64,
    ) raises -> IdentityClaim:
        """A person's claim: `sub` is a user id, `sub_kind` `user`, and
        `exp = iat + 300`. Raises `IdentityTokenError: ...` for an empty
        issuer, one holding a control character, or an `iat` outside 1 to
        `IDENTITY_TOKEN_IAT_CEILING_S - 1`."""
        return IdentityClaim._fixed(
            issuer, subject, SubjectKind.user(), org, audience, iat
        )

    @staticmethod
    def for_service(
        *,
        issuer: String,
        subject: Uuid,
        org: Uuid,
        audience: Uuid,
        iat: Int64,
    ) raises -> IdentityClaim:
        """An app's claim: `sub` is an app id, `sub_kind` `service`, and
        `exp = iat + 300`. Raises as `for_user` does."""
        return IdentityClaim._fixed(
            issuer, subject, SubjectKind.service(), org, audience, iat
        )

    @staticmethod
    def for_agent(
        *,
        issuer: String,
        subject: Uuid,
        org: Uuid,
        audience: Uuid,
        iat: Int64,
    ) raises -> IdentityClaim:
        """An agent's claim: `sub` is the agent principal's id (not the
        person who started it), `sub_kind` `agent`, and `exp = iat + 300`.
        Raises as `for_user` does."""
        return IdentityClaim._fixed(
            issuer, subject, SubjectKind.agent(), org, audience, iat
        )

    def issuer(self) -> String:
        return self._p.iss.copy()

    def subject(self) -> Uuid:
        return self._p.sub

    def subject_kind(self) -> SubjectKind:
        return self._p.sub_kind

    def audience(self) -> Uuid:
        return self._p.aud

    def org(self) -> Uuid:
        return self._p.org

    def iat(self) -> Int64:
        return self._p.iat

    def exp(self) -> Int64:
        return self._p.exp

    def payload_json(self) -> String:
        """The JWT claims object: the seven members in the order of the file
        header, no whitespace, the UUIDs hyphenated and lower case."""
        var buf = List[UInt8]()
        buf.extend(Span(String('{"iss":').as_bytes()))
        write_json_string(buf, self._p.iss)
        buf.extend(Span(String(',"sub":').as_bytes()))
        write_json_string(buf, self._p.sub.to_hyphenated())
        buf.extend(Span(String(',"sub_kind":').as_bytes()))
        write_json_string(buf, self._p.sub_kind.wire())
        buf.extend(Span(String(',"aud":').as_bytes()))
        write_json_string(buf, self._p.aud.to_hyphenated())
        buf.extend(Span(String(',"org":').as_bytes()))
        write_json_string(buf, self._p.org.to_hyphenated())
        buf.extend(Span(String(',"iat":').as_bytes()))
        buf.extend(Span(String(self._p.iat).as_bytes()))
        buf.extend(Span(String(',"exp":').as_bytes()))
        buf.extend(Span(String(self._p.exp).as_bytes()))
        buf.append(0x7D)  # '}'
        return String(unsafe_from_utf8=Span(buf))


def _member(obj: JsonValue, name: String) -> Int:
    for i in range(len(obj.obj_keys)):
        if obj.obj_keys[i] == name:
            return i
    return -1


def _uuid_claim(obj: JsonValue, name: String) raises -> Uuid:
    """The member `name` of `obj` as a UUID. It must be a string in the
    canonical form the mint writes: hyphenated and lower case."""
    var at = _member(obj, name)
    if at < 0 or obj.children[at].kind != JSON_STRING:
        _refuse(String("claim ") + name + " is missing or not a string")
    var text = obj.children[at].text.copy()
    var id: Uuid
    try:
        id = from_hyphenated(text)
    except:
        raise Error(
            String("IdentityTokenError: claim ") + name + " is not a UUID"
        )
    if id.to_hyphenated() != text:
        _refuse(String("claim ") + name + " is not a UUID")
    return id


def _claim_from_verified(
    claims: JsonValue, issuer: String, audience: Uuid, iat: Int64, exp: Int64
) raises -> IdentityClaim:
    """The claim of a payload whose signature, `iss`, `aud`, `iat` and `exp`
    jose has already checked. Reads `sub`, `sub_kind` and `org`; raises
    `IdentityTokenError: ...` when one is missing or malformed."""
    var sub = _uuid_claim(claims, "sub")
    var at = _member(claims, SUB_KIND_CLAIM)
    if at < 0 or claims.children[at].kind != JSON_STRING:
        _refuse(_KIND_REFUSED)
    var kind = SubjectKind.from_wire(claims.children[at].text)
    var org = _uuid_claim(claims, "org")
    return IdentityClaim(
        _parts=_ClaimParts(issuer.copy(), sub, kind, audience, org, iat, exp)
    )
