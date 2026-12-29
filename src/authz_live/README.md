# authz_live

The live permission check, on the app side. An identity token says only who
the caller is (`identity_token`); on each protected action the app asks the
login service whether the caller may do it, and may remember an allow for at
most 300 seconds. A deny, an outage and every failure are never remembered
and never an allow.

## The check

`POST /v1/authz/check`, with two credentials in their own headers:

- `Authorization: Bearer <user token>`: the caller's identity token, relayed
  unchanged;
- `x-komira-app-credential: <token>`: the app's own identity token, whose
  `sub` and `aud` are both the app's id.

The body is `{"audience","resourceType","resourceId","action"}`, plus
`"workspaceId"` when the request has a scope, in that order with no
whitespace. `AuthzCheckRequest(resource_type=, resource_id=, action=,
scope=)` is the question; the principal is never part of it (the login
service reads it from the verified token). `AuthzCheckCall` is the HTTP call
a transport sends: `method()`, `path()`, the headers in order and `body()`.

`interpret_authz_check_reply(AuthzCheckReply(status, body))` gives an
`AuthzOutcome`:

| reply | outcome |
|---|---|
| 200, a JSON object with `"allow":true` | allow |
| 200, a JSON object with `"allow":false` | deny, with `reason()` when the reply has a string `reason` |
| 200, anything else (not JSON, not an object, a member named twice, no boolean `allow`) | unavailable |
| any other status | unavailable, with `status()` |

Only `is_allowed()` allows. Unavailable is kept apart from deny so an outage
can be told from a change of permissions.

## The decision cache

`AuthzDecisionCache` holds allows only:

- an allow recorded at `now` is served while `now <= t < min(now + 300,
  credential_exp)`, where `credential_exp` is the user token's own `exp`. The
  300 s is `AUTHZ_DECISION_CACHE_TTL_S` and nothing takes another; a later
  `exp` never lengthens the window;
- a clock behind the recording declines the entry and keeps it;
- an allow for a credential already at its `exp` writes nothing;
- the key is `credential_fingerprint(user_token)` (the SHA-256 of the exact
  token, lower-case hex) with the resource type, resource id, action and
  scope, each compared on its own. A forged token is other bytes, so it
  never reaches another's allow;
- at most `AUTHZ_DECISION_CACHE_MAX_CREDENTIALS` (512) credentials of
  `AUTHZ_DECISION_CACHE_MAX_ENTRIES_PER_CREDENTIAL` (64) entries. An entry is
  evicted only from its own credential's bucket; a new credential first
  reclaims buckets with nothing unexpired, then the least recently used. A
  miss costs a live call and never allows.

A revoked permission therefore stops working within 300 seconds of the
app's last recorded allow. Nothing is pushed to apps.

## The client

`LiveAuthzClient[T, C](transport, clock, audience=, app_tokens=)` holds an
`AuthzCheckTransport` (`post_check(call) -> AuthzCheckReply`, raising only
when no reply came), an `AuthzClock`, the app's id and the app's
`RefreshingIdentityTokenSource`, which must be bound to the app as both
subject and audience (the constructor raises otherwise).

`decide(user_token, request, now)` serves a cached allow, or makes one live
call: the app credential from the token source, the call, the reply. Only
an allow is recorded, until `min(now + 300, exp)` with `exp` read from the
user token (a token whose `exp` cannot be read is never recorded). A failed
app credential or a transport that raises is unavailable with no status.
`decide` never raises. `live_call_count()` and `cached_decision_count(token,
now)` say what it did.

The client is an `AuthzPort`. `check(reactor, principal, action, resource)`
reads the user token from `principal.presented`, the resource type from
`resource.kind` (a decimal ordinal), the resource id from `resource.id` (a
UUID), the scope from the attribute `AUTHZ_LIVE_SCOPE_ATTRIBUTE` (`scope`,
a UUID, optional) and the time from the clock (`SystemAuthzClock` reads the
wall clock). It returns True for an allow and False for a deny, and raises
`AuthzLiveError: ...` for an unavailable check and for a principal or
resource it cannot turn into a question, so a gate in front of it answers
503, never an allow.

One client per worker: the cache and the token source change on each call.

## Examples

A reply read three ways:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from authz_live import AuthzCheckReply, interpret_authz_check_reply


def main() raises:
    var allow = interpret_authz_check_reply(AuthzCheckReply(200, '{"allow":true}'))
    assert_true(allow.is_allowed())

    var deny = interpret_authz_check_reply(
        AuthzCheckReply(200, '{"allow":false,"reason":"no_membership"}')
    )
    assert_true(deny.is_denied())
    assert_equal(deny.reason(), "no_membership")

    var down = interpret_authz_check_reply(AuthzCheckReply(503, ""))
    assert_true(down.is_unavailable())
    assert_false(down.is_allowed())
    assert_equal(down.status().value(), 503)
```

An allow served from the cache until 300 s after it was recorded, then
asked again; the transport here answers allow and then 503:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from authz_live import (
    AuthzCheckCall,
    AuthzCheckReply,
    AuthzCheckRequest,
    AuthzCheckTransport,
    LiveAuthzClient,
    SystemAuthzClock,
)
from identity_token import IdentityClaim, RefreshingIdentityTokenSource
from identity_token import identity_signer
from secret_store import SecretValue
from uuid.uuid import from_hyphenated


struct TwoReplies(AuthzCheckTransport, Movable):
    var calls: Int

    def __init__(out self):
        self.calls = 0

    def post_check(mut self, call: AuthzCheckCall) raises -> AuthzCheckReply:
        self.calls += 1
        if self.calls == 1:
            return AuthzCheckReply(200, '{"allow":true}')
        return AuthzCheckReply(503, "")


def key(last: Int) -> List[UInt8]:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(last)
    return d^


def main() raises:
    var app = from_hyphenated("0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3")
    var org = from_hyphenated("0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2")
    var person = from_hyphenated("0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1")
    var source = RefreshingIdentityTokenSource(
        SecretValue(Span(key(0x41))),
        issuer="https://app.example.com",
        subject=app,
        org=org,
        audience=app,
    )
    var client = LiveAuthzClient[TwoReplies, SystemAuthzClock](
        TwoReplies(), SystemAuthzClock(), audience=app, app_tokens=source^
    )

    var now: Int64 = 1800000000
    var claim = IdentityClaim.for_user(
        issuer="https://login.example.com",
        subject=person,
        org=org,
        audience=app,
        iat=now,
    )
    var token = identity_signer(SecretValue(Span(key(0x40)))).sign(
        claim.payload_json().as_bytes(), Optional[String](String("JWT"))
    )
    var question = AuthzCheckRequest(
        resource_type=3,
        resource_id=from_hyphenated("0190ab1c-3d4e-7f80-8a1b-2c3d4e5f6101"),
        action="write",
    )

    assert_true(client.decide(token, question, now).is_allowed())
    var cached = client.decide(token, question, now + 299)
    assert_true(cached.from_cache())
    assert_equal(client.live_call_count(), 1)

    # 300 s on, the entry is gone; the login service is down: not an allow.
    var later = client.decide(token, question, now + 300)
    assert_true(later.is_unavailable())
    assert_false(later.is_allowed())
    assert_equal(client.live_call_count(), 2)
    assert_equal(client.cached_decision_count(token, now + 300), 0)
```
