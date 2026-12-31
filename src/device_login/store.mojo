# =============================================================================
# device_login/store.mojo -- device login requests and their refresh tokens on
#   any db `Database`.
# =============================================================================
#
# `DeviceLoginStore[DB]` owns one `Database` and uses only its transaction
# verbs and structured operations. Times and device ids come from the caller,
# and every code and token is drawn from the caller's `TokenEntropy`: the
# store reads no clock.
#
# AUTHORIZE. `authorize` draws a device code and a user code (codes.mojo),
# stores only their hashes (login_tokens.hash_token) in a pending request that
# expires DEVICE_CODE_TTL_US on, and hands both codes back once, with the
# answer the device gets (`DeviceAuthorization.response`). The insert is
# conditional on the user code hash: when another request holds the code,
# both codes are drawn again, up to USER_CODE_ATTEMPTS times, and then
# ERR_USER_CODE_TAKEN is raised with nothing written. A device id that exists
# is refused by the backend's key constraint.
#
# POLL. `poll` looks the presented device code up by its hash and answers as
# decisions.mojo says. A pending request's poll stamps `last_polled_at`, best
# effort: a failed stamp is not raised and the answer stands. An authorized
# request's first poll redeems it: one transaction moves `redeemed_at` from 0
# to now, guarded on the authorized status and on `redeemed_at` being 0, and
# inserts the hash of a new refresh token; only then are an access token (a
# login_tokens.SessionToken, which the caller keeps as a session of the
# approver lasting ACCESS_TOKEN_TTL_US) and the refresh token handed back, in
# plain text, once. Of two polls at once only one passes the guard; the other
# answers expired_token. The store keeps neither token: the access token's
# hash belongs to the caller's session store.
#
# APPROVE AND DENY. `approve` and `deny` look the user code up by its hash,
# matched exactly, and answer as decisions.mojo says. Deciding a pending
# request is one update guarded on the pending status, which records the time,
# and for an approve the approving user and the opaque approver key. When the
# guard matches nothing another call decided first, and the answer is read
# again from what it wrote; a request that still reads pending after a write
# that matched nothing answers conflict, and nothing was written.
#
# REFRESH. `refresh` looks a refresh token up by its hash. It is refused when
# no row has it, when its request is gone, when the family was revoked, or
# from REFRESH_FAMILY_TTL_US after the approve. A token used before revokes
# the family (`family_revoked_at`) and answers reused: neither it nor any
# other token of the family refreshes again. Otherwise one transaction moves
# the token's `used_at` from 0 to now, guarded on 0, and inserts the hash of
# a new refresh token; a token used by another call between the read and the
# write counts as reused. A refresh hands back a new access token and the new
# refresh token, once.
# The family's revocation is read before that transaction, so a rotation
# that commits just after another call revoked the family still hands out
# its tokens; the new refresh token is then refused, and the access token
# lasts at most ACCESS_TOKEN_TTL_US.
#
# Whatever a statement or the commit of a transaction raises rolls the
# transaction back and is raised again: the request stays as it was read,
# and a refresh token stays unused. A guarded write that matched nothing
# rolls its transaction back outside that handler, so an error of that
# rollback is raised as itself.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db import Database, DbColVal, DbValue, Filter, Pred, Uuid
from login_tokens import SessionToken, TokenEntropy, hash_token
from oauth import DeviceAuthorizationResponse

from device_login.codes import generate_device_code, generate_refresh_token, generate_user_code
from device_login.decisions import DecisionAnswer, PollAnswer, decide_approve, decide_deny, decide_poll
from device_login.errors import ERR_NO_APPROVER, ERR_USER_CODE_TAKEN
from device_login.rows import (
    ACCESS_TOKEN_TTL_S,
    ACCESS_TOKEN_TTL_US,
    DEVICE_AUTHORIZED,
    DEVICE_CODE_TTL_S,
    DEVICE_CODE_TTL_US,
    DEVICE_DENIED,
    DEVICE_PENDING,
    POLL_INTERVAL_S,
    DeviceRequest,
    RefreshTokenRow,
    refresh_from_row,
    refresh_to_row,
    request_from_row,
    request_to_row,
)
from device_login.schema import DEVICE_REQUESTS, REFRESH_TOKENS, refresh_cols, request_cols

# How many pairs of codes `authorize` draws before it gives up on a user code
# no other request holds.
comptime USER_CODE_ATTEMPTS: Int = 3


@fieldwise_init
struct DeviceAuthorization(Copyable, Movable):
    """A new request and its two codes in plain text, handed out once."""

    var device_code: String
    var user_code: String
    var request: DeviceRequest

    def response(self, verification_uri: String) -> DeviceAuthorizationResponse:
        """The device authorization answer (RFC 8628 section 3.2): the two
        codes, `verification_uri`, the same with `?c=` and the user code
        appended as `verification_uri_complete`, `expires_in` 300 and
        `interval` 5."""
        return DeviceAuthorizationResponse(
            device_code=self.device_code,
            user_code=self.user_code,
            verification_uri=verification_uri,
            verification_uri_complete=verification_uri + "?c=" + self.user_code,
            expires_in=DEVICE_CODE_TTL_S,
            interval=POLL_INTERVAL_S,
        )


@fieldwise_init
struct DeviceTokens(Copyable, Movable):
    """The tokens a poll or a refresh hands out once: an access token, which
    the caller keeps as a session of `approver_user_id` lasting `expires_in`
    seconds (until `access_expires_at`, in microseconds), and the refresh
    token that renews it. `device_id` and `approver_public_key` go back to
    the device unchanged."""

    var access_token: SessionToken
    var refresh_token: String
    var device_id: Uuid
    var approver_user_id: Uuid
    var approver_public_key: String
    var expires_in: Int64
    var access_expires_at: Int64


@fieldwise_init
struct PollResult(Copyable, Movable):
    """A poll's answer, and the tokens when it is `issued`."""

    var answer: PollAnswer
    var tokens: Optional[DeviceTokens]


@fieldwise_init
struct DecisionResult(Copyable, Movable):
    """An approve's or a deny's answer, and the request as it now is when
    the answer is `done` or `unchanged` (the reply names its device id,
    label and status)."""

    var answer: DecisionAnswer
    var request: Optional[DeviceRequest]


comptime _MISSING_TOKEN: Int = 0
comptime _REFUSED: Int = 1
comptime _REUSED: Int = 2
comptime _REFRESHED: Int = 3


struct RefreshAnswer(ImplicitlyCopyable, Movable, Writable):
    """What a refresh answers. `missing_token` is a request without a token;
    `refused` and `reused` are a token that renews nothing, `reused` when it
    was used before, which has revoked its family; `refreshed` carries new
    tokens."""

    var _code: Int

    def __init__(out self, *, _code: Int):
        self._code = _code

    @staticmethod
    def missing_token() -> RefreshAnswer:
        return RefreshAnswer(_code=_MISSING_TOKEN)

    @staticmethod
    def refused() -> RefreshAnswer:
        return RefreshAnswer(_code=_REFUSED)

    @staticmethod
    def reused() -> RefreshAnswer:
        return RefreshAnswer(_code=_REUSED)

    @staticmethod
    def refreshed() -> RefreshAnswer:
        return RefreshAnswer(_code=_REFRESHED)

    def http_status(self) -> Int:
        """200 for `refreshed`, 400 otherwise."""
        if self._code == _REFRESHED:
            return 200
        return 400

    def name(self) -> String:
        if self._code == _MISSING_TOKEN:
            return String("missing_token")
        if self._code == _REFUSED:
            return String("refused")
        if self._code == _REUSED:
            return String("reused")
        return String("refreshed")

    def __eq__(self, other: RefreshAnswer) -> Bool:
        return self._code == other._code

    def __ne__(self, other: RefreshAnswer) -> Bool:
        return self._code != other._code

    def write_to[W: Writer, //](self, mut writer: W):
        writer.write(self.name())


@fieldwise_init
struct RefreshResult(Copyable, Movable):
    """A refresh's answer; the tokens when it is `refreshed`; and the device
    whose family it named when it is `refreshed` or `reused` (on `reused` the
    caller ends that device's sessions)."""

    var answer: RefreshAnswer
    var tokens: Optional[DeviceTokens]
    var device_id: Optional[Uuid]


def _uuid(id: Uuid) -> DbValue:
    return DbValue.uuid(id.bytes())


def _i64(v: Int64) -> DbValue:
    return DbValue.int8(v)


def _no_cols() -> List[String]:
    return List[String]()


struct DeviceLoginStore[DB: Database](Movable):
    """Device login requests and refresh tokens over one `Database` (see the
    module header). Owns the database by value."""

    var _db: Self.DB

    def __init__(out self, var db: Self.DB):
        self._db = db^

    def database(ref self) -> ref [self._db] Self.DB:
        """Borrow the database."""
        return self._db

    def into_database(deinit self) -> Self.DB:
        """Hand the database back."""
        return self._db^

    # ---- reads --------------------------------------------------------------

    def get_request[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], device_id: Uuid) raises -> Optional[DeviceRequest]:
        """The request of `device_id`, None when there is none. Raises
        ERR_UNKNOWN_STATUS on a stored status it does not know."""
        return self._find[RT](reactor, "device_id", _uuid(device_id))

    def _find[
        RT: Runtime
    ](
        mut self, mut reactor: Reactor[RT.Sink], col: StaticString, var val: DbValue
    ) raises -> Optional[DeviceRequest]:
        var got = self._db.get_by_key[RT](reactor, String(DEVICE_REQUESTS), request_cols(), String(col), val^)
        if not got:
            return Optional[DeviceRequest]()
        return Optional[DeviceRequest](request_from_row(got.take()))

    def _by_code[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], col: StaticString, code: String) raises -> Optional[DeviceRequest]:
        """The request whose `col` is the hash of `code`; None for "" without
        a read."""
        if code.byte_length() == 0:
            return Optional[DeviceRequest]()
        return self._find[RT](reactor, col, DbValue.text(hash_token(code)))

    # ---- authorize ----------------------------------------------------------

    def authorize[
        RT: Runtime, E: TokenEntropy
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        mut entropy: E,
        device_id: Uuid,
        device_public_key: String,
        device_label: String,
        now_us: Int64,
    ) raises -> DeviceAuthorization:
        """A new pending request for `device_id`, with the device's opaque
        public key ("" when none) and label stored as given (see the module
        header)."""
        for _ in range(USER_CODE_ATTEMPTS):
            var device_code = generate_device_code(entropy)
            var user_code = generate_user_code(entropy)
            var request = DeviceRequest(
                device_id=device_id,
                device_code_hash=hash_token(device_code),
                user_code_hash=hash_token(user_code),
                status=DEVICE_PENDING,
                device_label=String(device_label),
                device_public_key=String(device_public_key),
                approver_public_key=String(""),
                approver_user_id=Optional[Uuid](),
                created_at=now_us,
                expires_at=now_us + DEVICE_CODE_TTL_US,
                last_polled_at=now_us,
                decided_at=Int64(0),
                redeemed_at=Int64(0),
                family_revoked_at=Int64(0),
            )
            var won = self._db.create_if_absent[RT](
                reactor,
                String(DEVICE_REQUESTS),
                String("user_code_hash"),
                DbValue.text(String(request.user_code_hash)),
                request_cols(),
                request_to_row(request),
            )
            if won:
                return DeviceAuthorization(device_code=device_code^, user_code=user_code^, request=request^)
        raise Error(String(ERR_USER_CODE_TAKEN))

    # ---- poll ---------------------------------------------------------------

    def poll[
        RT: Runtime, E: TokenEntropy
    ](
        mut self, mut reactor: Reactor[RT.Sink], mut entropy: E, device_code: String, now_us: Int64
    ) raises -> PollResult:
        """The answer to a device polling with `device_code` (see the module
        header); the tokens on the poll that redeems the request."""
        var request = self._by_code[RT](reactor, "device_code_hash", device_code)
        var answer = decide_poll(device_code, request, now_us)
        if answer == PollAnswer.slow_down() or answer == PollAnswer.authorization_pending():
            self._stamp_poll[RT](reactor, request.value().device_id, now_us)
        if not answer.is_issued():
            return PollResult(answer=answer, tokens=Optional[DeviceTokens]())
        var tokens = self._redeem[RT](reactor, entropy, request.value(), now_us)
        if not tokens:
            return PollResult(answer=PollAnswer.expired_token(), tokens=Optional[DeviceTokens]())
        return PollResult(answer=answer, tokens=tokens^)

    def _stamp_poll[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], device_id: Uuid, now_us: Int64):
        """`last_polled_at` = now on a pending request, best effort."""
        var `guard` = List[Pred]()
        `guard`.append(Pred.eq(String("device_id"), _uuid(device_id)))
        `guard`.append(Pred.eq(String("status"), _i64(Int64(DEVICE_PENDING))))
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("last_polled_at"), _i64(now_us)))
        try:
            _ = self._db.conditional_update[RT](
                reactor,
                String(DEVICE_REQUESTS),
                Filter.all_of(`guard`^),
                updates^,
                False,
                Optional[String](),
                _no_cols(),
            )
        except:
            # The poll's answer was decided from the row it read; a stamp
            # that fails only leaves the interval's base where it was.
            pass

    def _tokens[
        E: TokenEntropy
    ](mut self, mut entropy: E, request: DeviceRequest, now_us: Int64) raises -> DeviceTokens:
        """A new access token and refresh token for the approver of
        `request`. Raises ERR_NO_APPROVER when the request names none."""
        if not request.approver_user_id:
            raise Error(String(ERR_NO_APPROVER))
        var access = SessionToken.generate(entropy)
        var refresh = generate_refresh_token(entropy)
        return DeviceTokens(
            access_token=access^,
            refresh_token=refresh^,
            device_id=request.device_id,
            approver_user_id=request.approver_user_id.value(),
            approver_public_key=String(request.approver_public_key),
            expires_in=ACCESS_TOKEN_TTL_S,
            access_expires_at=now_us + ACCESS_TOKEN_TTL_US,
        )

    def _redeem[
        RT: Runtime, E: TokenEntropy
    ](
        mut self, mut reactor: Reactor[RT.Sink], mut entropy: E, request: DeviceRequest, now_us: Int64
    ) raises -> Optional[DeviceTokens]:
        """Redeem an authorized request; None when another poll redeemed it
        first."""
        var tokens = self._tokens(entropy, request, now_us)
        var `guard` = List[Pred]()
        `guard`.append(Pred.eq(String("device_id"), _uuid(request.device_id)))
        `guard`.append(Pred.eq(String("status"), _i64(Int64(DEVICE_AUTHORIZED))))
        `guard`.append(Pred.eq(String("redeemed_at"), _i64(Int64(0))))
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("redeemed_at"), _i64(now_us)))
        var won = False
        self._db.begin[RT](reactor)
        try:
            won = (
                self._db.conditional_update[RT](
                    reactor,
                    String(DEVICE_REQUESTS),
                    Filter.all_of(`guard`^),
                    updates^,
                    False,
                    Optional[String](),
                    _no_cols(),
                )
                == 1
            )
            if won:
                self._insert_refresh[RT](reactor, tokens.refresh_token, request.device_id, now_us)
                self._db.commit[RT](reactor)
        except e:
            self._db.rollback[RT](reactor)
            raise e^
        if not won:
            self._db.rollback[RT](reactor)
            return Optional[DeviceTokens]()
        return Optional[DeviceTokens](tokens^)

    def _insert_refresh[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], refresh_token: String, device_id: Uuid, now_us: Int64) raises:
        var row = RefreshTokenRow(
            token_hash=hash_token(refresh_token), device_id=device_id, created_at=now_us, used_at=Int64(0)
        )
        _ = self._db.put[RT](reactor, String(REFRESH_TOKENS), refresh_cols(), refresh_to_row(row))

    # ---- approve and deny ---------------------------------------------------

    def approve[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        user_code: String,
        approver_user_id: Uuid,
        approver_public_key: String,
        now_us: Int64,
    ) raises -> DecisionResult:
        """Authorize the pending request whose user code is exactly
        `user_code`, recording `approver_user_id` and the opaque
        `approver_public_key` ("" when none) (see the module header)."""
        return self._decide[RT](reactor, user_code, Optional[Uuid](approver_user_id), approver_public_key, now_us)

    def deny[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], user_code: String, now_us: Int64) raises -> DecisionResult:
        """Deny the pending request whose user code is exactly `user_code`
        (see the module header)."""
        return self._decide[RT](reactor, user_code, Optional[Uuid](), String(""), now_us)

    def _decide[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        user_code: String,
        approver_user_id: Optional[Uuid],
        approver_public_key: String,
        now_us: Int64,
    ) raises -> DecisionResult:
        """An approve when `approver_user_id` is set, else a deny."""
        var approving = approver_user_id.__bool__()
        var request = self._by_code[RT](reactor, "user_code_hash", user_code)
        var answer = _answer(user_code, request, now_us, approving)
        if answer != DecisionAnswer.done():
            return _result(answer, request^)
        var device_id = request.value().device_id
        var `guard` = List[Pred]()
        `guard`.append(Pred.eq(String("device_id"), _uuid(device_id)))
        `guard`.append(Pred.eq(String("status"), _i64(Int64(DEVICE_PENDING))))
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("decided_at"), _i64(now_us)))
        if approving:
            updates.append(DbColVal.bind(String("status"), _i64(Int64(DEVICE_AUTHORIZED))))
            updates.append(DbColVal.bind(String("approver_user_id"), _uuid(approver_user_id.value())))
            updates.append(DbColVal.bind(String("approver_public_key"), DbValue.text(String(approver_public_key))))
        else:
            updates.append(DbColVal.bind(String("status"), _i64(Int64(DEVICE_DENIED))))
        var n = self._db.conditional_update[RT](
            reactor,
            String(DEVICE_REQUESTS),
            Filter.all_of(`guard`^),
            updates^,
            False,
            Optional[String](),
            _no_cols(),
        )
        var after = self.get_request[RT](reactor, device_id)
        if n == 1:
            return _result(answer, after^)
        # Another call decided the request first: answer from what it wrote.
        var again = _answer(user_code, after, now_us, approving)
        if again == DecisionAnswer.done():
            # The guarded write matched nothing, yet the request reads
            # pending: nothing was written.
            return _result(DecisionAnswer.conflict(), Optional[DeviceRequest]())
        return _result(again, after^)

    # ---- refresh ------------------------------------------------------------

    def refresh[
        RT: Runtime, E: TokenEntropy
    ](
        mut self, mut reactor: Reactor[RT.Sink], mut entropy: E, refresh_token: String, now_us: Int64
    ) raises -> RefreshResult:
        """Exchange `refresh_token` for new tokens, once (see the module
        header)."""
        if refresh_token.byte_length() == 0:
            return _refresh_result(RefreshAnswer.missing_token(), Optional[Uuid]())
        var token_hash = hash_token(refresh_token)
        var got = self._db.get_by_key[RT](
            reactor, String(REFRESH_TOKENS), refresh_cols(), String("token_hash"), DbValue.text(String(token_hash))
        )
        if not got:
            return _refresh_result(RefreshAnswer.refused(), Optional[Uuid]())
        var row = refresh_from_row(got.take())
        var found = self.get_request[RT](reactor, row.device_id)
        if not found:
            return _refresh_result(RefreshAnswer.refused(), Optional[Uuid]())
        var request = found.take()
        if request.family_revoked_at != 0 or now_us >= request.family_ends_at():
            return _refresh_result(RefreshAnswer.refused(), Optional[Uuid]())
        if row.used_at != 0:
            self._revoke_family[RT](reactor, row.device_id, now_us)
            return _refresh_result(RefreshAnswer.reused(), Optional[Uuid](row.device_id))
        var tokens = self._tokens(entropy, request, now_us)
        var `guard` = List[Pred]()
        `guard`.append(Pred.eq(String("token_hash"), DbValue.text(String(token_hash))))
        `guard`.append(Pred.eq(String("used_at"), _i64(Int64(0))))
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("used_at"), _i64(now_us)))
        var won = False
        self._db.begin[RT](reactor)
        try:
            won = (
                self._db.conditional_update[RT](
                    reactor,
                    String(REFRESH_TOKENS),
                    Filter.all_of(`guard`^),
                    updates^,
                    False,
                    Optional[String](),
                    _no_cols(),
                )
                == 1
            )
            if won:
                self._insert_refresh[RT](reactor, tokens.refresh_token, row.device_id, now_us)
                self._db.commit[RT](reactor)
        except e:
            self._db.rollback[RT](reactor)
            raise e^
        if not won:
            # Another call used the token between the read and the write.
            self._db.rollback[RT](reactor)
            self._revoke_family[RT](reactor, row.device_id, now_us)
            return _refresh_result(RefreshAnswer.reused(), Optional[Uuid](row.device_id))
        return RefreshResult(
            answer=RefreshAnswer.refreshed(),
            tokens=Optional[DeviceTokens](tokens^),
            device_id=Optional[Uuid](row.device_id),
        )

    def _revoke_family[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], device_id: Uuid, now_us: Int64) raises:
        """`family_revoked_at` = now, unless the family is revoked already."""
        var `guard` = List[Pred]()
        `guard`.append(Pred.eq(String("device_id"), _uuid(device_id)))
        `guard`.append(Pred.eq(String("family_revoked_at"), _i64(Int64(0))))
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("family_revoked_at"), _i64(now_us)))
        _ = self._db.conditional_update[RT](
            reactor,
            String(DEVICE_REQUESTS),
            Filter.all_of(`guard`^),
            updates^,
            False,
            Optional[String](),
            _no_cols(),
        )


def _answer(user_code: String, request: Optional[DeviceRequest], now_us: Int64, approving: Bool) -> DecisionAnswer:
    if approving:
        return decide_approve(user_code, request, now_us)
    return decide_deny(user_code, request, now_us)


def _result(answer: DecisionAnswer, var request: Optional[DeviceRequest]) -> DecisionResult:
    """The request goes with `done` and `unchanged` only."""
    if answer.is_success():
        return DecisionResult(answer=answer, request=request^)
    return DecisionResult(answer=answer, request=Optional[DeviceRequest]())


def _refresh_result(answer: RefreshAnswer, device_id: Optional[Uuid]) -> RefreshResult:
    return RefreshResult(answer=answer, tokens=Optional[DeviceTokens](), device_id=device_id.copy())
