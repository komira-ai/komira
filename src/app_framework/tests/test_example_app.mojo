# =============================================================================
# test_example_app.mojo: a small app built on the library, run against an
#   in-test login service, the way an app uses it.
# =============================================================================
#
# The app, "ledger", serves one protected action: write to a book. It reads
# its command line with `AppFlags.parse`, verifies the caller's token with
# `token_verifier`, asks `permission_check` whether the caller may write, and
# calls the registry with a token from `ServiceTokens`. The login service
# signs identity tokens with its key, publishes the key set, answers the
# permission check from a table of held permissions (per app, per person,
# per action), verifying both tokens, and mints service tokens for the
# grants it holds.
#
# What each case holds:
# - a start line without one of the four environment settings stops the app
#   with status 2 and the line naming the flag;
# - a person allowed to write in ledger gets 200;
# - a token from another issuer (another environment) gets 401, before any
#   permission check;
# - a token the login service minted for another app gets 401, even though
#   the person may write there;
# - a person who may write in another app, and holds nothing in ledger, gets
#   403 with a token for ledger: a permission for another app grants
#   nothing here;
# - the registry token is a service token naming ledger and the registry,
#   reused until 60 s before it expires and fetched again then;
# - a target with no grant is refused with the login service's status.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from app_framework import (
    AppFlags,
    ServiceTokenCall,
    ServiceTokenReply,
    ServiceTokens,
    ServiceTokenTransport,
    SettingDeclaration,
    SettingType,
    permission_check,
    token_verifier,
)
from authz_live import (
    AuthzCheckCall,
    AuthzCheckReply,
    AuthzCheckRequest,
    AuthzCheckTransport,
    AuthzClock,
    LiveAuthzClient,
)
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_auth import Es256JwksVerifier, FixedAuthClock, ScriptedJwksFetcher
from http_auth.testing import ec_jwks_json
from identity_token import (
    IDENTITY_TOKEN_TYP,
    IdentityClaim,
    IdentityTokenVerifier,
    SubjectKind,
    identity_signer,
)
from json import JSON_STRING, parse_json_bytes
from jwks import Jwk, parse_jwk_set, render_jwk_set
from secret_store import SecretValue
from uuid import Uuid
from uuid.uuid import from_hyphenated

comptime ISSUER = "https://login.demo.example"
comptime OTHER_ISSUER = "https://login.staging.example"
comptime LEDGER = "8c2d7e41-6a95-4f0b-b3d8-1e9a5c7f2b06"
comptime OTHER_APP = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60d4"
comptime REGISTRY_ID = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3"
comptime ORG = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2"
comptime ALICE = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1"
comptime BOB = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a2"
comptime BOOK = "0190ab1c-3d4e-7f80-8a1b-2c3d4e5f6101"
comptime NOW: Int64 = 1800000000
comptime _RT = BlockingRuntime[NoopSink]
# The login service's key and the ledger's credential key.
comptime LOGIN_KEY: Int = 0x40
comptime LEDGER_KEY: Int = 0x41
# The ledger's resource type ordinal for a book.
comptime BOOK_TYPE: Int = 1


def _id(s: String) raises -> Uuid:
    return from_hyphenated(s)


def _scalar(last: Int) -> List[UInt8]:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(last)
    return d^


def _key(last: Int) raises -> SecretValue:
    return SecretValue(Span(_scalar(last)))


def _keys(last: Int) raises -> List[Jwk]:
    var keys = List[Jwk]()
    keys.append(identity_signer(_key(last)).public_jwk())
    return keys^


def _member(body: String, name: String) raises -> String:
    var raw = List[UInt8]()
    raw.extend(Span(body.as_bytes()))
    var doc = parse_json_bytes(raw, 4)
    for i in range(len(doc.obj_keys)):
        if doc.obj_keys[i] == name and doc.children[i].kind == JSON_STRING:
            return doc.children[i].text.copy()
    raise Error(String("login: no member ") + name)


# --- the login service --------------------------------------------------------


def _person_token(issuer: String, person: String, app: String) raises -> String:
    var claim = IdentityClaim.for_user(
        issuer=issuer,
        subject=_id(person),
        org=_id(ORG),
        audience=_id(app),
        iat=NOW,
    )
    return identity_signer(_key(LOGIN_KEY)).sign(
        claim.payload_json().as_bytes(),
        Optional[String](String(IDENTITY_TOKEN_TYP)),
    )


def _verified_credential(token: String, app: String, now: Int64) raises:
    # The key registered for `app` is the ledger's; another app has none.
    if app != LEDGER:
        raise Error("login: no key registered")
    _ = IdentityTokenVerifier(
        parse_jwk_set(render_jwk_set(_keys(LEDGER_KEY))),
        issuer=String(app),
        audience=_id(app),
    ).verify(token, now)


struct _LoginChecks(AuthzCheckTransport, Movable):
    """`POST /v1/authz/check`: both tokens verified, then the table."""

    var held: List[String]
    var now: Int64

    def __init__(out self):
        self.held = List[String]()
        self.now = NOW

    def hold(var self, app: String, person: String, action: String) -> Self:
        self.held.append(app + " " + person + " " + action)
        return self^

    def post_check(mut self, call: AuthzCheckCall) raises -> AuthzCheckReply:
        var body = call.body()
        var app = _member(body, "audience")
        try:
            _verified_credential(
                call.header("x-komira-app-credential").value(), app, self.now
            )
            var bearer = call.header("authorization").value()
            var token = String(bearer[byte = 7 : bearer.byte_length()])
            var person = IdentityTokenVerifier(
                parse_jwk_set(render_jwk_set(_keys(LOGIN_KEY))),
                issuer=String(ISSUER),
                audience=_id(app),
            ).verify(token, self.now)
            var key = (
                app
                + " "
                + person.subject().to_hyphenated()
                + " "
                + _member(body, "action")
            )
            for i in range(len(self.held)):
                if self.held[i] == key:
                    return AuthzCheckReply(200, '{"allow":true}')
            return AuthzCheckReply(200, '{"allow":false,"reason":"no_permission"}')
        except:
            return AuthzCheckReply(401, '{"code":"unauthenticated"}')


struct _LoginTokens(ServiceTokenTransport, Movable):
    """`POST /v1/identity/service-token`: the credential verified, the grant
    looked up, a 300-second service token minted."""

    var grants: List[String]
    var now: Int64

    def __init__(out self):
        self.grants = List[String]()
        self.now = NOW

    def grant(var self, caller: String, target: String) -> Self:
        self.grants.append(caller + " " + target)
        return self^

    def post_service_token(
        mut self, call: ServiceTokenCall
    ) raises -> ServiceTokenReply:
        var body = call.body()
        var caller = _member(body, "callerDeploymentId")
        try:
            _verified_credential(
                call.header("x-komira-app-credential").value(), caller, self.now
            )
        except:
            return ServiceTokenReply(401, '{"code":"app_unauthenticated"}')
        var target = _member(body, "audience")
        var granted = False
        for i in range(len(self.grants)):
            if self.grants[i] == caller + " " + target:
                granted = True
        if not granted or target != "registry":
            return ServiceTokenReply(404, '{"code":"not_found"}')
        var claim = IdentityClaim.for_service(
            issuer=ISSUER,
            subject=_id(caller),
            org=_id(ORG),
            audience=_id(REGISTRY_ID),
            iat=self.now,
        )
        var token = identity_signer(_key(LOGIN_KEY)).sign(
            claim.payload_json().as_bytes(),
            Optional[String](String(IDENTITY_TOKEN_TYP)),
        )
        return ServiceTokenReply(
            200,
            String('{"token":"')
            + token
            + '","audience":"'
            + REGISTRY_ID
            + '","actingOrgId":"'
            + ORG
            + '","expiresInSeconds":300}',
        )


struct _Clock(AuthzClock, Movable):
    var now: Int64

    def __init__(out self, now: Int64):
        self.now = now

    def now_unix_seconds(mut self) -> Int64:
        return self.now


# --- the app -------------------------------------------------------------------


def _declaration() raises -> List[SettingDeclaration]:
    var d = List[SettingDeclaration]()
    d.append(
        SettingDeclaration(
            name=String("listen"),
            kind=SettingType.string(),
            required=True,
            description=String("the address the ledger serves on"),
        )
    )
    return d^


def _start_line() -> List[String]:
    var a = List[String]()
    a.append(String("--issuer-url=") + ISSUER)
    a.append(String("--registry-url=https://login.demo.example"))
    a.append(String("--notifications-url=https://notify.demo.example"))
    a.append(String("--relay-url=https://relay.demo.example"))
    a.append(String("--app-id=") + LEDGER)
    a.append(String("--credential-key-ref=store:ledger/credential-key"))
    a.append(String("--listen=0.0.0.0:8443"))
    return a^


struct _Ledger(Movable):
    var verifier: Es256JwksVerifier[ScriptedJwksFetcher, FixedAuthClock]
    var runtime: _RT
    var permissions: LiveAuthzClient[_LoginChecks, _Clock]
    var tokens: ServiceTokens[_LoginTokens]

    def __init__(
        out self,
        flags: AppFlags,
        var checks: _LoginChecks,
        var grants: _LoginTokens,
    ) raises:
        var fetcher = ScriptedJwksFetcher()
        fetcher.add(
            200,
            String("max-age=300"),
            ec_jwks_json(
                _scalar(LOGIN_KEY), identity_signer(_key(LOGIN_KEY)).kid()
            ),
        )
        self.verifier = token_verifier(flags, fetcher^, FixedAuthClock(NOW))
        self.runtime = _RT.new(NoopSink(_placeholder=UInt8(0)))
        self.permissions = permission_check(
            flags, _key(LEDGER_KEY), checks^, _Clock(NOW)
        )
        self.tokens = ServiceTokens[_LoginTokens](flags, _key(LEDGER_KEY), grants^)

    def write_book(mut self, token: String) raises -> Int:
        """The status of a write to the book by the bearer of `token`."""
        var verdict = self.verifier.verify[_RT](token, self.runtime.reactor())
        if not verdict.ok():
            return 401
        var outcome = self.permissions.decide(
            token,
            AuthzCheckRequest(
                resource_type=BOOK_TYPE,
                resource_id=_id(BOOK),
                action=String("write"),
            ),
            NOW,
        )
        if outcome.is_allowed():
            return 200
        if outcome.is_denied():
            return 403
        return 503


def _ledger(var checks: _LoginChecks) raises -> _Ledger:
    var start = AppFlags.parse(_start_line(), _declaration(), version=String("1"))
    return _Ledger(
        start.take_flags(), checks^, _LoginTokens().grant(LEDGER, "registry")
    )


# --- the cases -----------------------------------------------------------------


def test_a_start_line_without_an_environment_setting_stops_the_app() raises:
    var line = _start_line()
    _ = line.pop(3)  # --relay-url
    var start = AppFlags.parse(line, _declaration(), version=String("1"))
    assert_equal(start.runs(), False)
    assert_equal(start.exit_status(), 2)
    assert_equal(
        start.stderr_line(), "app_framework: missing required flag --relay-url=\n"
    )


def test_a_person_allowed_in_ledger_writes() raises:
    var app = _ledger(_LoginChecks().hold(LEDGER, ALICE, "write"))
    assert_equal(app.write_book(_person_token(ISSUER, ALICE, LEDGER)), 200)


def test_a_token_from_another_issuer_is_refused() raises:
    var app = _ledger(_LoginChecks().hold(LEDGER, ALICE, "write"))
    assert_equal(app.write_book(_person_token(OTHER_ISSUER, ALICE, LEDGER)), 401)
    assert_equal(app.permissions.live_call_count(), 0)


def test_a_token_for_another_app_is_refused() raises:
    var app = _ledger(_LoginChecks().hold(OTHER_APP, BOB, "write"))
    assert_equal(app.write_book(_person_token(ISSUER, BOB, OTHER_APP)), 401)
    assert_equal(app.permissions.live_call_count(), 0)


def test_a_permission_in_another_app_grants_nothing_here() raises:
    var app = _ledger(
        _LoginChecks()
        .hold(OTHER_APP, BOB, "write")
        .hold(LEDGER, ALICE, "write")
    )
    assert_equal(app.write_book(_person_token(ISSUER, BOB, LEDGER)), 403)
    assert_equal(app.write_book(_person_token(ISSUER, ALICE, LEDGER)), 200)
    assert_equal(app.permissions.live_call_count(), 2)


def test_the_registry_token_refreshes_60_seconds_before_it_expires() raises:
    var app = _ledger(_LoginChecks())
    var first = app.tokens.token_for("registry", NOW)
    var claim = IdentityTokenVerifier(
        parse_jwk_set(render_jwk_set(_keys(LOGIN_KEY))),
        issuer=String(ISSUER),
        audience=_id(REGISTRY_ID),
    ).verify(first, NOW)
    assert_true(claim.subject_kind() == SubjectKind.service())
    assert_equal(claim.subject().to_hyphenated(), LEDGER)
    assert_equal(app.tokens.token_for("registry", NOW + 239), first)
    assert_equal(app.tokens.fetch_count(), 1)
    app.tokens.transport().now = NOW + 240
    var second = app.tokens.token_for("registry", NOW + 240)
    assert_equal(app.tokens.fetch_count(), 2)
    assert_equal(app.tokens.cached_expiry("registry").value(), NOW + 540)
    assert_true(second != first)


def test_a_target_with_no_grant_is_refused() raises:
    var app = _ledger(_LoginChecks())
    var err = String("")
    try:
        _ = app.tokens.token_for("relay", NOW)
    except e:
        err = String(e)
    assert_equal(
        err,
        "app_framework: the login service answered 404 to the service token"
        " request for relay",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
