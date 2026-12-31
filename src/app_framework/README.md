# app_framework

The library an app links to hook into its environment's central services, as
the [app integration framework](https://github.com/komira-ai/komira/blob/main/docs/design/app_integration_framework.md#the-framework-library)
describes it: the command line, the verifier of the identity tokens that
reach the app, the live permission check, and the app's service tokens for
the central services. It adds no cryptography: signing and verifying are
`jose`'s, through `http_auth`, `identity_token` and `authz_live`.

A token says who the caller is and nothing about what the caller may do:
there is no role in it. Every permission is asked of the login service on
the call, for this app, so a permission a person holds in another app never
allows anything here.

Every example below runs as a test when the package is built.

## The command line

Every app takes four environment settings, as flags, with the same names in
every environment: `--issuer-url`, `--registry-url`, `--notifications-url` and
`--relay-url`. All four are required. `--app-id` and `--credential-key-ref`
are the library's too; the parts that verify or present a token need them.
The app declares its own settings, each with a type; anything else on the
line is refused. Nothing is read from an environment variable or a file.

`AppFlags.parse` never raises and never exits: it gives an `AppStart`, and
the app's `main` prints what it says and exits with its status.

```mojo
from std.testing import assert_equal, assert_false, assert_true
from app_framework import AppFlags, SettingDeclaration, SettingType

var declaration = List[SettingDeclaration]()
declaration.append(
    SettingDeclaration(
        name=String("database_url"),
        kind=SettingType.url(),
        required=True,
        description=String("where the ledger's database is"),
    )
)
declaration.append(
    SettingDeclaration(
        name=String("jobs_url"),
        kind=SettingType.url(),
        required=False,
        description=String("the job service; nightly exports are off without it"),
    )
)

var line = List[String]()
line.append(String("--issuer-url=https://login.demo.example"))
line.append(String("--registry-url=https://login.demo.example"))
line.append(String("--notifications-url=https://notify.demo.example"))
line.append(String("--relay-url=https://relay.demo.example"))
line.append(String("--app-id=8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06"))
line.append(String("--credential-key-ref=store:ledger/credential-key"))
line.append(String("--database-url=postgres://db.demo.example:5432/ledger"))

var start = AppFlags.parse(line, declaration, version=String("1.4.0"))
assert_true(start.runs())
var flags = start.take_flags()
assert_equal(flags.issuer_url(), "https://login.demo.example")
assert_equal(flags.app_id().to_hyphenated(), "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06")
assert_equal(flags.get_url("database_url").value(), "postgres://db.demo.example:5432/ledger")
assert_false(Bool(flags.get_url("jobs_url")))  # left out: the feature is off

# A missing environment setting stops the start: one line naming the flag on
# standard error, and status 2.
_ = line.pop(3)
var refused = AppFlags.parse(line, declaration, version=String("1.4.0"))
assert_false(refused.runs())
assert_equal(refused.exit_status(), 2)
assert_equal(refused.stderr_line(), "app_framework: missing required flag --relay-url=\n")

# --help and --version print to standard output and exit 0.
var version = List[String]()
version.append(String("--version"))
var printed = AppFlags.parse(version, declaration, version=String("1.4.0"))
assert_equal(printed.stdout_text(), "1.4.0\n")
assert_equal(printed.exit_status(), 0)
```

The types are `string`, `integer`, `boolean`, `duration` (seconds, from
`90s`, `30m` or `1h`), `url` and `secret_ref`, read with `get_string`,
`get_integer`, `get_boolean`, `get_duration`, `get_url` and
`get_secret_ref`. A setting may not take a name the library owns
(`reserved_setting_names()`).

## The app's own API

`token_verifier(flags, fetcher, clock)` is `http_auth`'s ES256 verifier for
the login service's identity tokens: issuer `--issuer-url`, key set at
`{--issuer-url}/.well-known/identity-jwks.json`, audience `--app-id`, `typ`
`JWT`, at most 300 s of life, no leeway. A token from another environment's
login service, or one minted for another app, is refused. The principal
carries `sub` as its subject and `sub_kind` and `org` as claims. An app passes
`HttpsJwksFetcher()` and `SystemAuthClock()` and puts the verifier in
`BearerJwtMiddleware`; here a scripted key set stands in.

```mojo module
from std.testing import assert_equal
from app_framework import AppFlags, SettingDeclaration, token_verifier
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_auth import FixedAuthClock, ScriptedJwksFetcher
from http_auth.testing import ec_jwks_json, sign_es256_compact

def token(iss: String, aud: String, key: List[UInt8]) raises -> String:
    return sign_es256_compact(
        String('{"alg":"ES256","typ":"JWT","kid":"k1"}'),
        String('{"iss":"') + iss + '","sub":"0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1",'
        + '"sub_kind":"user","aud":"' + aud
        + '","org":"0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2",'
        + '"iat":1800000000,"exp":1800000300}',
        key,
    )


def main() raises:
    var line = List[String]()
    line.append(String("--issuer-url=https://login.demo.example"))
    line.append(String("--registry-url=https://login.demo.example"))
    line.append(String("--notifications-url=https://notify.demo.example"))
    line.append(String("--relay-url=https://relay.demo.example"))
    line.append(String("--app-id=8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06"))
    var start = AppFlags.parse(line, List[SettingDeclaration](), version=String("1"))
    var flags = start.take_flags()

    var login_key = List[UInt8](length=32, fill=UInt8(0))
    login_key[31] = UInt8(0x40)
    var keys = ScriptedJwksFetcher()
    keys.add(200, String("max-age=300"), ec_jwks_json(login_key, String("k1")))
    var verifier = token_verifier(flags, keys^, FixedAuthClock(Int64(1800000000)))

    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var ours = verifier.verify[BlockingRuntime[NoopSink]](
        token("https://login.demo.example", "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06", login_key),
        reactor,
    )
    assert_equal(ours.reason, "ok")
    assert_equal(ours.principal.value().claims.get(String("sub_kind")).value(), "user")
    var other_env = verifier.verify[BlockingRuntime[NoopSink]](
        token("https://login.staging.example", "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06", login_key),
        reactor,
    )
    assert_equal(other_env.reason, "iss_mismatch")
    var other_app = verifier.verify[BlockingRuntime[NoopSink]](
        token("https://login.demo.example", "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60d4", login_key),
        reactor,
    )
    assert_equal(other_app.reason, "aud_mismatch")
```

## The app credential

The app proves it is itself with an app credential: an identity token whose
`iss`, `sub` and `aud` are its app id, signed with the private key of one of
its record's `credential_keys`. `credential_key[S, RT](flags, store, reactor)`
reads that key from the app's secret store, on the reactor of the caller's
runtime, through `--credential-key-ref`; the secret is
the 32-byte P-256 scalar in base64url without padding. `credential_source`
signs the credential, reusing it until 60 s before it expires. No refusal
repeats the secret.

```mojo
from std.testing import assert_equal
from app_framework import (
    CREDENTIAL_KEY_BYTES,
    AppFlags,
    SettingDeclaration,
    credential_key,
    credential_source,
)
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from secret_store import StaticSecretStore

var line = List[String]()
line.append(String("--issuer-url=https://login.demo.example"))
line.append(String("--registry-url=https://login.demo.example"))
line.append(String("--notifications-url=https://notify.demo.example"))
line.append(String("--relay-url=https://relay.demo.example"))
line.append(String("--app-id=8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06"))
line.append(String("--credential-key-ref=store:ledger/credential-key"))
var start = AppFlags.parse(line, List[SettingDeclaration](), version=String("1"))
var flags = start.take_flags()

var store = StaticSecretStore()
store.put(
    String("store:ledger/credential-key"),
    String("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEE"),
)
var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
var key = credential_key[StaticSecretStore, BlockingRuntime[NoopSink]](
    flags, store, rt.reactor()
)
assert_equal(key.len(), CREDENTIAL_KEY_BYTES)
var credentials = credential_source(flags, key^)
assert_equal(credentials.subject().to_hyphenated(), "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06")
```

## The live permission check

`permission_check(flags, key, transport, clock)` is `authz_live`'s
`LiveAuthzClient` for this app: every question carries `--app-id` as its
audience and the app credential in `x-komira-app-credential`. An allow is
kept for at most 300 s and never past the caller's token; a deny and an
outage are never kept, and an outage is never an allow. The transport posts
the call to `{--issuer-url}/v1/authz/check`; here a scripted one answers.

```mojo module
from std.testing import assert_equal, assert_true
from app_framework import AppFlags, SettingDeclaration, permission_check
from authz_live import (
    AuthzCheckCall,
    AuthzCheckReply,
    AuthzCheckRequest,
    AuthzCheckTransport,
    SystemAuthzClock,
)
from secret_store import SecretValue
from uuid.uuid import from_hyphenated

struct Allows(AuthzCheckTransport, Movable):
    var bodies: List[String]

    def __init__(out self):
        self.bodies = List[String]()

    def post_check(mut self, call: AuthzCheckCall) raises -> AuthzCheckReply:
        self.bodies.append(call.body())
        return AuthzCheckReply(200, String('{"allow":true}'))


def main() raises:
    var line = List[String]()
    line.append(String("--issuer-url=https://login.demo.example"))
    line.append(String("--registry-url=https://login.demo.example"))
    line.append(String("--notifications-url=https://notify.demo.example"))
    line.append(String("--relay-url=https://relay.demo.example"))
    line.append(String("--app-id=8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06"))
    var start = AppFlags.parse(line, List[SettingDeclaration](), version=String("1"))
    var flags = start.take_flags()

    var scalar = List[UInt8](length=32, fill=UInt8(0))
    scalar[31] = UInt8(0x41)
    var check = permission_check(flags, SecretValue(Span(scalar)), Allows(), SystemAuthzClock())
    var question = AuthzCheckRequest(
        resource_type=1,
        resource_id=from_hyphenated("0190ab1c-3d4e-7f80-8a1b-2c3d4e5f6101"),
        action=String("write"),
    )
    assert_true(check.decide(String("caller.token.bytes"), question, Int64(1800000000)).is_allowed())
    assert_true(check.transport().bodies[0].startswith(
        '{"audience":"8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06"'
    ))
```

## Service tokens

To call the registry, the notification service, the relay or an app whose
organization granted it access, the app presents a service token the login
service mints. `ServiceTokens(flags, key, transport)` asks
`POST {--issuer-url}/v1/identity/service-token` with
`{"callerDeploymentId","audience"}` and the app credential, keeps one token
per target, serves it while `now + 60 < exp`, and fetches a new one from
then on. A failed refresh raises and drops the token: it never serves the old
one. `invalidate(target)` drops it by hand after a 401 from the target. The
call is a `ServiceTokenCall`, the answer a `ServiceTokenReply`, and the
transport a `ServiceTokenTransport`; here a scripted one answers.

```mojo module
from std.testing import assert_equal
from app_framework import (
    SERVICE_TOKEN_PATH,
    AppFlags,
    ServiceTokenCall,
    ServiceTokenReply,
    ServiceTokens,
    ServiceTokenTransport,
    SettingDeclaration,
)
from secret_store import SecretValue

struct Login(ServiceTokenTransport, Movable):
    var minted: Int

    def __init__(out self):
        self.minted = 0

    def post_service_token(mut self, call: ServiceTokenCall) raises -> ServiceTokenReply:
        self.minted += 1
        return ServiceTokenReply(
            200,
            String('{"token":"t') + String(self.minted)
            + '","audience":"0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3",'
            + '"actingOrgId":"0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2",'
            + '"expiresInSeconds":300}',
        )


def main() raises:
    var line = List[String]()
    line.append(String("--issuer-url=https://login.demo.example"))
    line.append(String("--registry-url=https://login.demo.example"))
    line.append(String("--notifications-url=https://notify.demo.example"))
    line.append(String("--relay-url=https://relay.demo.example"))
    line.append(String("--app-id=8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06"))
    var start = AppFlags.parse(line, List[SettingDeclaration](), version=String("1"))
    var flags = start.take_flags()

    var scalar = List[UInt8](length=32, fill=UInt8(0))
    scalar[31] = UInt8(0x41)
    var tokens = ServiceTokens[Login](flags, SecretValue(Span(scalar)), Login())
    var now = Int64(1800000000)
    assert_equal(tokens.token_for("registry", now), "t1")
    assert_equal(tokens.token_for("registry", now + 239), "t1")  # reused
    assert_equal(tokens.token_for("registry", now + 240), "t2")  # 60 s before exp
    tokens.invalidate("registry")
    assert_equal(tokens.token_for("registry", now + 241), "t3")
    assert_equal(tokens.fetch_count(), 3)
    assert_equal(SERVICE_TOKEN_PATH, "/v1/identity/service-token")
```

## What is not here yet

The design's `publish(...)` (notifications) and `report_health(state,
detail)` (the registry's Report health) build on `ServiceTokens` and come
in a later change, as do the HTTPS transports: like `oauth` and
`authz_live`, this package reaches the login service through one-method
transport traits and holds no HTTP stack.
