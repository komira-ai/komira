# =============================================================================
# app_registry_http/service.mojo -- `RegistryService`, the registry's
#   `/v1/apps` wire over a `RegistryStore`.
# =============================================================================
#
# Each request is checked in the order of the design's validation order
# (docs/design/app_integration_framework.md, "Validation order"), and the
# reply names the first failure only:
#
#    1. the route and method (route_not_found, 405 with `Allow`);
#    2. the token, by http_auth's `BearerJwtMiddleware`: a missing or
#       other-scheme header is missing_token, a malformed or repeated one
#       invalid_request, a token that fails any check invalid_token (another
#       environment's issuer among them), a key set past its stale bound
#       unavailable; a token without `sub_kind` `user` or `service`, or
#       without `org`, is invalid_token too;
#    3. a `{name}` that breaks the name grammar (app_not_found);
#    4. Report health: the app must exist (app_not_found) and the token must
#       be its own service token (wrong_app);
#    5. the query parameters (invalid_param, invalid_cursor);
#    6.-9. the body (body.mojo, and app_record for a Register body);
#   10. the record against the path, the environment and the organization
#       (name_mismatch, environment_mismatch, organization_mismatch);
#   11. the permission: Register, Update, Retire and History are a person's
#       calls, so an app's service token is permission_denied; a Register's
#       token `org` must be the record's organization; then the login
#       service's live check (`app` or `app_list`, read, write or delete).
#       Its deny is permission_denied with its reason, its 401 is
#       invalid_token, and any other failure unavailable: the call fails
#       closed. `authz_live` keeps a failed check's status and not its body,
#       so a 401 `app_unauthenticated` (the registry's own credential
#       refused), which the design maps to unavailable, is invalid_token here
#       too. Report health has no check beyond step 4;
#   12. the stored state: the store's refusals (app_not_found, app_retired,
#       name_taken, name_retired, immutable_field, the base_version rule).
#
# Every reply of 400 or above is the JSON error envelope (wire_error.mojo).
# The service holds no secret and returns none: a record holds public keys
# only, and the store refuses anything secret-looking.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from app_record import AppRecord, parse_record
from app_registry import (
    AppKey,
    AppPage,
    ChangedBy,
    Envelope,
    IssuerPort,
    NotificationPort,
    RegistryError,
    RegistryStore,
    VersionPage,
    WriteResult,
)
from authz_live import AuthzCheckRequest, AuthzCheckTransport, AuthzClock, LiveAuthzClient
from http_auth import BearerJwtMiddleware, BearerVerifier
from http_auth.middleware import bearer_token_from_header
from http_core.codec.types import HttpRequest, HttpResponse
from http_server.dispatch import CtxRequestDispatcher
from http_server.middleware import RequestContext
from db import Uuid

from app_registry_http.body import check_empty_body, parse_health_body, parse_update_body
from app_registry_http.config import RESOURCE_TYPE_APP, RESOURCE_TYPE_APP_LIST, RegistryConfig, resource_id
from app_registry_http.cursor import (
    CURSOR_LIST,
    CURSOR_VERSIONS,
    FILTER_ACTIVE,
    FILTER_RETIRED,
    decode_cursor,
    encode_cursor,
)
from app_registry_http.health import Health, HealthBoard
from app_registry_http.replies import envelope_body, page_body
from app_registry_http.request import (
    CALL_GET,
    CALL_HISTORY,
    CALL_LIST,
    CALL_REGISTER,
    CALL_REPORT_HEALTH,
    CALL_RETIRE,
    CALL_UPDATE,
    OTHER_BODY_MAX_BYTES,
    QueryParam,
    RECORD_BODY_MAX_BYTES,
    check_body_shape,
    check_name,
    match_call,
    parse_query,
    query_value,
)
from app_registry_http.sources import AppIdSource, RegistryClock
from app_registry_http.wire_error import (
    APP_RETIRED,
    ENVIRONMENT_MISMATCH,
    INTERNAL,
    INVALID_JSON,
    INVALID_PARAM,
    INVALID_REQUEST,
    INVALID_TOKEN,
    MISSING_TOKEN,
    NAME_MISMATCH,
    ORGANIZATION_MISMATCH,
    PERMISSION_DENIED,
    WRONG_APP,
    WireError,
    json_bytes_response,
    no_content,
)

comptime SUB_KIND_USER: StaticString = "user"
comptime SUB_KIND_SERVICE: StaticString = "service"
comptime PAGE_DEFAULT_LIMIT: Int = 50
comptime PAGE_MAX_LIMIT: Int = 200


@fieldwise_init
struct Caller(Copyable, Movable):
    """Who made the call: the verified token, its `sub`, `sub_kind` and
    `org`."""

    var token: String
    var subject: String
    var kind: String
    var org: String

    def is_person(self) -> Bool:
        return self.kind == SUB_KIND_USER


def _positive(value: String, max_value: Int) -> Optional[Int]:
    """`value` when it is `[1-9][0-9]*` and at most `max_value`."""
    var b = value.as_bytes()
    if len(b) == 0 or len(b) > 18 or b[0] == UInt8(ord("0")):
        return Optional[Int]()
    var v = 0
    for i in range(len(b)):
        if b[i] < UInt8(ord("0")) or b[i] > UInt8(ord("9")):
            return Optional[Int]()
        v = v * 10 + Int(b[i] - UInt8(ord("0")))
    if v > max_value:
        return Optional[Int]()
    return Optional[Int](v)


def _names(*names: StaticString) -> List[String]:
    var out = List[String]()
    for n in names:
        out.append(String(n))
    return out^


def _limit(params: List[QueryParam]) raises WireError -> Int:
    var raw = query_value(params, "limit")
    if not raw:
        return PAGE_DEFAULT_LIMIT
    var limit = _positive(raw.value(), PAGE_MAX_LIMIT)
    if not limit:
        raise WireError(INVALID_PARAM, String("limit must be 1 to 200"), param=String("limit"))
    return limit.value()


def _from_middleware(refused: HttpResponse) -> WireError:
    """http_auth's refusal as the registry's error."""
    var status = Int(refused.status)
    if status == 400:
        return WireError(INVALID_REQUEST, String("the Authorization header is malformed or repeated"))
    if status == 503:
        var after = refused.headers.get(String("retry-after"))
        var seconds = 1
        if after:
            var parsed = _positive(after.value(), Int(Int32.MAX))
            if parsed:
                seconds = parsed.value()
        return WireError.unavailable(String("the identity key set cannot be read"), seconds)
    var challenge = refused.headers.get(String("www-authenticate"))
    if challenge and challenge.value() == "Bearer":
        return WireError(MISSING_TOKEN, String("the call needs an Authorization: Bearer header"))
    return WireError(INVALID_TOKEN, String("the token is not valid here"))


struct RegistryService[
    S: RegistryStore,
    V: BearerVerifier,
    T: AuthzCheckTransport,
    A: AuthzClock,
    K: RegistryClock,
    G: AppIdSource,
    I: IssuerPort & Movable & Deinitable,
    N: NotificationPort & Movable & Deinitable,
](CtxRequestDispatcher):
    """The registry's `/v1/apps` wire (see the module header): the store,
    the token check, the login service's live check, the clock, the source of
    app ids, the two ports a Retire passes on to, and the health board."""

    var _config: RegistryConfig
    var _store: Self.S
    var _auth: BearerJwtMiddleware[Self.V]
    var _authz: LiveAuthzClient[Self.T, Self.A]
    var _clock: Self.K
    var _ids: Self.G
    var _issuer: Self.I
    var _notifier: Self.N
    var _health: HealthBoard

    def __init__(
        out self,
        var config: RegistryConfig,
        var store: Self.S,
        var verifier: Self.V,
        var authz: LiveAuthzClient[Self.T, Self.A],
        var clock: Self.K,
        var ids: Self.G,
        var issuer: Self.I,
        var notifier: Self.N,
    ):
        var started = clock.now_us()
        self._config = config^
        self._store = store^
        self._auth = BearerJwtMiddleware[Self.V](verifier^)
        self._authz = authz^
        self._clock = clock^
        self._ids = ids^
        self._issuer = issuer^
        self._notifier = notifier^
        self._health = HealthBoard(started)

    def clock(ref self) -> ref [self._clock] Self.K:
        return self._clock

    def authz(ref self) -> ref [self._authz] LiveAuthzClient[Self.T, Self.A]:
        return self._authz

    def issuer(ref self) -> ref [self._issuer] Self.I:
        return self._issuer

    def notifier(ref self) -> ref [self._notifier] Self.N:
        return self._notifier

    def pass_on_retired[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises RegistryError -> Int:
        """Pass on every retirement a Retire could not pass on yet, and answer
        how many still wait. The caller schedules it (the design: after 1
        minute, then doubling to once an hour, until it answers 0); this
        package runs no timer."""
        return self._store.pass_on_retired[RT](reactor, self._issuer, self._notifier)

    def dispatch[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest) raises -> HttpResponse:
        return self.dispatch_with_ctx[RT](reactor, req, RequestContext.new())

    def dispatch_with_ctx[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], mut req: HttpRequest, ctx: RequestContext) raises -> HttpResponse:
        _ = ctx  # the service checks the token itself, after the route
        try:
            return self._serve[RT](reactor, req)
        except e:
            return e.response()

    # --- the steps ---------------------------------------------------------

    def _caller[RT: Runtime](mut self, mut req: HttpRequest, mut reactor: Reactor[RT.Sink]) raises WireError -> Caller:
        """Step 2."""
        var ctx = RequestContext.new()
        var refused: Optional[HttpResponse]
        try:
            refused = self._auth.before[RT](req, ctx, reactor)
        except:
            raise WireError(INTERNAL, String("the token could not be checked"))
        if refused:
            raise _from_middleware(refused.value())
        ref principal = ctx.principal.value()
        var kind = principal.claims.get(String("sub_kind"))
        var org = principal.claims.get(String("org"))
        if not kind or not (kind.value() == SUB_KIND_USER or kind.value() == SUB_KIND_SERVICE) or not org:
            raise WireError(INVALID_TOKEN, String("the token is not valid here"))
        var token = bearer_token_from_header(req.headers.get(String("authorization")).value())
        return Caller(token=token.value(), subject=principal.subject.copy(), kind=kind.take(), org=org.take())

    def _key(self, name: String) -> AppKey:
        return AppKey(environment_id=self._config.environment_id.copy(), name=name.copy())

    def _check_record(self, record: AppRecord, path_name: String, prefix: StaticString) raises WireError:
        """Step 10."""
        if path_name.byte_length() > 0 and record.name != path_name:
            raise WireError(
                NAME_MISMATCH, String("the record's name is not the path's"), field=String(prefix) + "/name"
            )
        if record.environment_id != self._config.environment_id:
            raise WireError(
                ENVIRONMENT_MISMATCH,
                String("the record's environment_id is not this registry's"),
                field=String(prefix) + "/environment_id",
            )
        if record.organization_id != self._config.organization_id:
            raise WireError(
                ORGANIZATION_MISMATCH,
                String("the record's organization_id is not this registry's organization"),
                field=String(prefix) + "/organization_id",
            )

    def _permit(
        mut self, caller: Caller, person_only: Bool, resource_type: Int, name: String, action: StaticString
    ) raises WireError:
        """Step 11: the caller's kind, then the login service's live check."""
        if person_only and not caller.is_person():
            raise WireError(PERMISSION_DENIED, String("this call is a person's; an app's token cannot make it"))
        var question = AuthzCheckRequest(
            resource_type=resource_type,
            resource_id=resource_id(resource_type, self._config.environment_id, name),
            action=String(action),
        )
        var now_s = self._clock.now_us() // 1_000_000
        var outcome = self._authz.decide(caller.token, question, now_s)
        if outcome.is_allowed():
            return
        if outcome.is_denied():
            var reason = outcome.reason()
            if reason.byte_length() == 0:
                reason = String("the login service denied the call")
            raise WireError(PERMISSION_DENIED, reason^)
        var status = outcome.status()
        if status and status.value() == 401:
            raise WireError(INVALID_TOKEN, String("the token is not valid here"))
        raise WireError.unavailable(String("the permission check cannot be answered"), 5)

    def _serve[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], mut req: HttpRequest) raises WireError -> HttpResponse:
        var call = match_call(req.method, req.path)
        var caller = self._caller[RT](req, reactor)
        if call.call != CALL_REGISTER and call.call != CALL_LIST:
            check_name(call.name)
        if call.call == CALL_REGISTER:
            return self._register[RT](reactor, req, caller)
        if call.call == CALL_LIST:
            return self._list[RT](reactor, req, caller)
        if call.call == CALL_UPDATE:
            return self._update[RT](reactor, req, caller, call.name)
        if call.call == CALL_GET:
            return self._get[RT](reactor, req, caller, call.name)
        if call.call == CALL_RETIRE:
            return self._retire[RT](reactor, req, caller, call.name)
        if call.call == CALL_HISTORY:
            return self._history[RT](reactor, req, caller, call.name)
        return self._report_health[RT](reactor, req, caller, call.name)

    # --- the calls ---------------------------------------------------------

    def _register[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], mut req: HttpRequest, caller: Caller) raises WireError -> HttpResponse:
        _ = parse_query(req.query_string, List[String]())
        check_body_shape(req, RECORD_BODY_MAX_BYTES)
        var record = _record_of(req.body)
        self._check_record(record, String(""), "")
        if caller.is_person() and caller.org != record.organization_id:
            raise WireError(PERMISSION_DENIED, String("the token's organization is not the record's organization_id"))
        self._permit(caller, True, RESOURCE_TYPE_APP, record.name, "write")
        var now_us = self._clock.now_us()
        var app_id: Uuid
        try:
            app_id = self._ids.next_app_id()
        except:
            raise WireError(INTERNAL, String("no app id could be drawn"))
        var result: WriteResult
        try:
            result = self._store.register[RT](reactor, app_id, record, ChangedBy.person(caller.subject.copy()), now_us)
        except e:
            raise WireError.from_store(e)
        var status = 201 if result.wrote else 200
        return json_bytes_response(
            status, envelope_body(self._config.environment_id, result.envelope, Optional[Health]())
        )

    def _list[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], mut req: HttpRequest, caller: Caller) raises WireError -> HttpResponse:
        var params = parse_query(req.query_string, _names("include_retired", "limit", "cursor"))
        var include_retired = False
        var raw = query_value(params, "include_retired")
        if raw:
            if raw.value() == "true":
                include_retired = True
            elif raw.value() != "false":
                raise WireError(
                    INVALID_PARAM, String("include_retired must be true or false"), param=String("include_retired")
                )
        var limit = _limit(params)
        var filter = String(FILTER_RETIRED) if include_retired else String(FILTER_ACTIVE)
        var now_us = self._clock.now_us()
        var after = Optional[String]()
        var cursor = query_value(params, "cursor")
        if cursor:
            after = Optional[String](decode_cursor(cursor.value(), CURSOR_LIST, filter, now_us // 1_000_000))
        check_body_shape(req, OTHER_BODY_MAX_BYTES)
        check_empty_body(req.body)
        self._permit(caller, False, RESOURCE_TYPE_APP_LIST, String(""), "read")
        var page: AppPage
        try:
            page = self._store.list[RT](reactor, self._config.environment_id, include_retired, after, limit)
        except e:
            raise WireError.from_store(e)
        var health = List[Health]()
        for i in range(len(page.apps)):
            health.append(self._health.health_of(page.apps[i].record.name))
        var next_cursor = Optional[String]()
        if page.next_after:
            next_cursor = Optional[String](
                encode_cursor(CURSOR_LIST, filter, now_us // 1_000_000, page.next_after.value())
            )
        return json_bytes_response(200, page_body(self._config.environment_id, "apps", page.apps, health, next_cursor))

    def _get[
        RT: Runtime
    ](
        mut self, mut reactor: Reactor[RT.Sink], mut req: HttpRequest, caller: Caller, name: String
    ) raises WireError -> HttpResponse:
        var params = parse_query(req.query_string, _names("version"))
        var version = Optional[Int64]()
        var raw = query_value(params, "version")
        if raw:
            var parsed = _positive(raw.value(), Int(Int64.MAX))
            if not parsed:
                raise WireError(
                    INVALID_PARAM, String("version must be an integer of at least 1"), param=String("version")
                )
            version = Optional[Int64](Int64(parsed.value()))
        check_body_shape(req, OTHER_BODY_MAX_BYTES)
        check_empty_body(req.body)
        self._permit(caller, False, RESOURCE_TYPE_APP, name, "read")
        var env: Envelope
        try:
            env = self._store.get[RT](reactor, self._key(name), version)
        except e:
            raise WireError.from_store(e)
        var health = Optional[Health]()
        if not version:
            health = Optional[Health](self._health.health_of(name))
        return json_bytes_response(200, envelope_body(self._config.environment_id, env, health))

    def _update[
        RT: Runtime
    ](
        mut self, mut reactor: Reactor[RT.Sink], mut req: HttpRequest, caller: Caller, name: String
    ) raises WireError -> HttpResponse:
        _ = parse_query(req.query_string, List[String]())
        check_body_shape(req, RECORD_BODY_MAX_BYTES)
        var body = parse_update_body(req.body)
        self._check_record(body.record, name, "/record")
        self._permit(caller, True, RESOURCE_TYPE_APP, name, "write")
        var now_us = self._clock.now_us()
        var result: WriteResult
        try:
            result = self._store.update[RT](
                reactor, body.base_version, body.record, ChangedBy.person(caller.subject.copy()), now_us
            )
        except e:
            raise WireError.from_store(e)
        return json_bytes_response(
            200, envelope_body(self._config.environment_id, result.envelope, Optional[Health]())
        )

    def _retire[
        RT: Runtime
    ](
        mut self, mut reactor: Reactor[RT.Sink], mut req: HttpRequest, caller: Caller, name: String
    ) raises WireError -> HttpResponse:
        _ = parse_query(req.query_string, List[String]())
        check_body_shape(req, OTHER_BODY_MAX_BYTES)
        check_empty_body(req.body)
        self._permit(caller, True, RESOURCE_TYPE_APP, name, "delete")
        var now_us = self._clock.now_us()
        try:
            _ = self._store.retire[RT](
                reactor, self._issuer, self._notifier, self._key(name), ChangedBy.person(caller.subject.copy()), now_us
            )
        except e:
            raise WireError.from_store(e)
        return no_content()

    def _history[
        RT: Runtime
    ](
        mut self, mut reactor: Reactor[RT.Sink], mut req: HttpRequest, caller: Caller, name: String
    ) raises WireError -> HttpResponse:
        var params = parse_query(req.query_string, _names("limit", "cursor"))
        var limit = _limit(params)
        var now_us = self._clock.now_us()
        var after = Int64(0)
        var cursor = query_value(params, "cursor")
        if cursor:
            var text = decode_cursor(cursor.value(), CURSOR_VERSIONS, name, now_us // 1_000_000)
            after = Int64(_positive(text, Int(Int64.MAX)).value())
        check_body_shape(req, OTHER_BODY_MAX_BYTES)
        check_empty_body(req.body)
        self._permit(caller, True, RESOURCE_TYPE_APP, name, "read")
        var page: VersionPage
        try:
            page = self._store.versions[RT](reactor, self._key(name), after, limit)
        except e:
            raise WireError.from_store(e)
        var next_cursor = Optional[String]()
        if page.next_after:
            next_cursor = Optional[String](
                encode_cursor(CURSOR_VERSIONS, name, now_us // 1_000_000, String(page.next_after.value()))
            )
        return json_bytes_response(
            200, page_body(self._config.environment_id, "versions", page.versions, List[Health](), next_cursor)
        )

    def _report_health[
        RT: Runtime
    ](
        mut self, mut reactor: Reactor[RT.Sink], mut req: HttpRequest, caller: Caller, name: String
    ) raises WireError -> HttpResponse:
        # Step 4: the app's own service token, and nothing else.
        var current: Envelope
        try:
            current = self._store.get[RT](reactor, self._key(name), Optional[Int64]())
        except e:
            raise WireError.from_store(e)
        if caller.kind != SUB_KIND_SERVICE or caller.subject != current.app_id.to_hyphenated():
            raise WireError(WRONG_APP, String("an app reports only its own health, with its own service token"))
        _ = parse_query(req.query_string, List[String]())
        check_body_shape(req, OTHER_BODY_MAX_BYTES)
        var body = parse_health_body(req.body)
        if current.retired:
            raise WireError(APP_RETIRED, String("the app is retired"))
        self._health.report(name, body.state.copy(), self._clock.now_us())
        return no_content()


def _record_of(body: List[UInt8]) raises WireError -> AppRecord:
    """A Register body: a bare record, checked by app_record (steps 6 to 9)."""
    var text: String
    try:
        text = String(from_utf8=Span(body))
    except:
        raise WireError(INVALID_JSON, String("the body is not one UTF-8 JSON object"))
    try:
        return parse_record(text)
    except e:
        raise WireError.from_record(e, "")
