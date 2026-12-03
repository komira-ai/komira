# app_registry_http

The app registry's `/v1/apps` wire: Register, Update, Retire, List, Get,
History and Report health over an
[`app_registry`](https://github.com/komira-ai/komira/blob/main/src/app_registry/README.md)
`RegistryStore`. The calls, their replies and their errors are
[docs/design/app_integration_framework.md](https://github.com/komira-ai/komira/blob/main/docs/design/app_integration_framework.md),
"The v1 wire" and "Errors".

- `RegistryService` is an `http_server` dispatcher. It checks each request in
  the design's validation order: the route and method, the token, the name,
  the query, the body, the record against the registry's environment and
  organization, the permission, then the store. The reply names the first
  failure only, as the JSON error envelope
  `{"error": {"code", "message", "field"?, "param"?, "current_version"?}}`.
- The token is checked by `http_auth`'s `BearerJwtMiddleware` over
  `app_framework.token_verifier`: ES256, issuer exactly `--issuer-url`,
  audience the registry's app id. A token from another environment's login
  service is `invalid_token`.
- A token says only who the caller is; no role is read from it. Register,
  Update, Retire and History are a person's calls, and an app's service token
  is `permission_denied` on them. Every call but Report health is then asked
  of the login service through `app_framework.permission_check` (`app` or
  `app_list`, `read`, `write` or `delete`): a deny is `permission_denied`,
  and an outage is `unavailable`, never an allow.
- Report health takes only the app's own service token (`wrong_app`
  otherwise). The state each app last reported is kept in memory and shown by
  List and Get.
- Lists are paged by an opaque cursor, good for 24 hours and for the one call
  and filters that issued it.
- The registry returns no secret: a record holds public keys only, and a
  secret-looking member or value is refused.

Every example below runs as a test when the package is built.

## The settings

The registry is an app of its environment, so it takes its command line
through `app_framework`'s `AppFlags`. It declares two required settings of
its own, `--environment-id` and `--organization-id`; neither has a default.

```mojo module
from std.testing import assert_equal, assert_false
from app_framework import AppFlags
from app_registry_http import registry_config, registry_settings


def main() raises:
    var line = List[String]()
    line.append(String("--issuer-url=https://login.demo.example"))
    line.append(String("--registry-url=https://login.demo.example"))
    line.append(String("--notifications-url=https://notify.demo.example"))
    line.append(String("--relay-url=https://relay.demo.example"))
    line.append(String("--app-id=8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06"))
    line.append(String("--environment-id=demo"))
    line.append(String("--organization-id=5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"))
    var start = AppFlags.parse(line, registry_settings(), version=String("1"))
    var config = registry_config(start.take_flags())
    assert_equal(config.environment_id, "demo")
    assert_equal(config.app_id.to_hyphenated(), "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06")

    # Without --environment-id the registry does not start.
    _ = line.pop(5)
    var refused = AppFlags.parse(line, registry_settings(), version=String("1"))
    assert_false(refused.runs())
    assert_equal(refused.exit_status(), 2)
```

## Register, then read

Here the login service is scripted to allow every check, and the identity
token is signed with a fixed key.

```mojo module
from std.testing import assert_equal
from app_framework import AppFlags, permission_check, token_verifier
from app_registry import AppKey, IssuerPort, MemoryRegistryStore, NotificationPort
from app_registry_http import (
    FixedRegistryClock,
    RegistryService,
    UuidV7AppIds,
    registry_config,
    registry_settings,
)
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from authz_live import AuthzCheckCall, AuthzCheckReply, AuthzCheckTransport, SystemAuthzClock
from db import Uuid
from http_auth import Es256JwksVerifier, FixedAuthClock, ScriptedJwksFetcher
from http_auth.testing import ec_jwks_json, sign_es256_compact
from http_core.codec.types import HttpMethod, HttpRequest
from json import parse_json_bytes
from secret_store import SecretValue

comptime Rt = BlockingRuntime[NoopSink]
comptime NOW: Int64 = 1800000000
comptime ORG = "5b0c2f8e-3d4a-4c71-9e2b-7a1f6d3c8e90"


struct Allows(AuthzCheckTransport, Movable):
    def __init__(out self):
        pass

    def post_check(mut self, call: AuthzCheckCall) raises -> AuthzCheckReply:
        return AuthzCheckReply(200, String('{"allow":true}'))


struct Ports(IssuerPort, NotificationPort, Movable):
    def __init__(out self):
        pass

    def disable_app(mut self, app_id: Uuid, key: AppKey) raises:
        pass

    def resolve_app_notifications(mut self, app_id: Uuid, key: AppKey) raises:
        pass


def key(last: Int) -> List[UInt8]:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(last)
    return d^


def main() raises:
    var line = List[String]()
    line.append(String("--issuer-url=https://login.demo.example"))
    line.append(String("--registry-url=https://login.demo.example"))
    line.append(String("--notifications-url=https://notify.demo.example"))
    line.append(String("--relay-url=https://relay.demo.example"))
    line.append(String("--app-id=8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06"))
    line.append(String("--environment-id=demo"))
    line.append(String("--organization-id=") + ORG)
    var start = AppFlags.parse(line, registry_settings(), version=String("1"))
    var flags = start.take_flags()

    var keys = ScriptedJwksFetcher()
    keys.add(200, String("max-age=300"), ec_jwks_json(key(0x40), String("k1")))
    var service = RegistryService[
        MemoryRegistryStore,
        Es256JwksVerifier[ScriptedJwksFetcher, FixedAuthClock],
        Allows,
        SystemAuthzClock,
        FixedRegistryClock,
        UuidV7AppIds,
        Ports,
        Ports,
    ](
        registry_config(flags),
        MemoryRegistryStore(),
        token_verifier(flags, keys^, FixedAuthClock(NOW)),
        permission_check(flags, SecretValue(Span(key(0x41))), Allows(), SystemAuthzClock()),
        FixedRegistryClock(NOW * 1_000_000),
        UuidV7AppIds(),
        Ports(),
        Ports(),
    )

    var token = sign_es256_compact(
        String('{"alg":"ES256","typ":"JWT","kid":"k1"}'),
        String('{"iss":"https://login.demo.example","sub":"0d6e4a2c-8f13-4b57-a9c0-2e7b5d1f4a68",')
        + '"sub_kind":"user","aud":"8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06","org":"' + ORG + '",'
        + '"iat":1800000000,"exp":1800000300}',
        key(0x40),
    )
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()

    var register = HttpRequest(HttpMethod.post(), String("/v1/apps"))
    register.headers[String("authorization")] = String("Bearer ") + token
    register.headers[String("content-type")] = String("application/json")
    var record = (
        String('{"name":"docs","environment_id":"demo","organization_id":"') + ORG + '",'
        + '"display_name":"Docs","description":"The documentation site.",'
        + '"url":"https://docs.demo.example/","owner":{"team":"' + ORG + '"},'
        + '"notification_kinds":[],"health_url":"https://docs.demo.example/","settings":[]}'
    )
    register.body = List[UInt8](record.as_bytes())
    var created = service.dispatch[Rt](reactor, register^)
    assert_equal(Int(created.status), 201)

    var get = HttpRequest(HttpMethod.get(), String("/v1/apps/docs"))
    get.headers[String("authorization")] = String("Bearer ") + token
    var read = service.dispatch[Rt](reactor, get^)
    var body = parse_json_bytes(read.body)
    assert_equal(body.get(String("version")).as_int64(), 1)
    assert_equal(body.get(String("changed_at")).as_string(), "2027-01-15T08:00:00.000Z")
    assert_equal(body.get(String("health")).get(String("state")).as_string(), "unknown")

    # No token: 401, as the JSON error envelope.
    var anonymous = service.dispatch[Rt](reactor, HttpRequest(HttpMethod.get(), String("/v1/apps")))
    assert_equal(Int(anonymous.status), 401)
    assert_equal(parse_json_bytes(anonymous.body).get(String("error")).get(String("code")).as_string(), "missing_token")
```
