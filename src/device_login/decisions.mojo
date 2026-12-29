# =============================================================================
# device_login/decisions.mojo -- what a poll, an approve and a deny answer,
#   from the request as read and the time.
# =============================================================================
#
# Pure functions over a `DeviceRequest` (None when no request has the code):
# they read no store and no clock. The store (store.mojo) reads the request,
# asks here, and writes what the answer calls for.
#
# THE POLL. Checked in this order, so expiry comes before every status and a
# code's existence is never revealed:
#
#   situation                                      answer              status
#   device code missing ("")                       invalid_request     400
#   unknown, or past expires_at (any status)       expired_token       400
#   already redeemed                               expired_token       400
#   denied                                         access_denied       400
#   authorized                                     issued (the tokens) 200
#   pending, polled again under POLL_INTERVAL_US   slow_down           400
#   pending                                        authorization_pending 400
#
# The interval runs from the last poll of the pending request, and the
# authorize counts as its first poll. An authorized or denied request answers
# at any pace. A redeemed request (its tokens collected) answers as an
# unknown one: the code is spent.
#
# THE APPROVE AND THE DENY, by the user code:
#
#   situation              approve                 deny
#   user code missing ("")  missing_code 422        missing_code 422
#   unknown code            unknown_code 404        unknown_code 404
#   expired                 expired 409             expired 409
#   pending                 done 200 (authorizes)   done 200 (denies)
#   already authorized      unchanged 200           conflict 409
#   already denied          conflict 409            unchanged 200
#
# `unchanged` writes nothing: a second approve keeps the first approver and
# the first approver key.
# =============================================================================

from oauth import (
    OAUTH_ERROR_ACCESS_DENIED,
    OAUTH_ERROR_AUTHORIZATION_PENDING,
    OAUTH_ERROR_EXPIRED_TOKEN,
    OAUTH_ERROR_INVALID_REQUEST,
    OAUTH_ERROR_SLOW_DOWN,
)

from device_login.rows import POLL_INTERVAL_US, DeviceRequest

comptime _INVALID_REQUEST: Int = 0
comptime _EXPIRED_TOKEN: Int = 1
comptime _SLOW_DOWN: Int = 2
comptime _AUTHORIZATION_PENDING: Int = 3
comptime _ACCESS_DENIED: Int = 4
comptime _ISSUED: Int = 5


struct PollAnswer(ImplicitlyCopyable, Movable, Writable):
    """What a poll answers (see the file header)."""

    var _code: Int

    def __init__(out self, *, _code: Int):
        self._code = _code

    @staticmethod
    def invalid_request() -> PollAnswer:
        return PollAnswer(_code=_INVALID_REQUEST)

    @staticmethod
    def expired_token() -> PollAnswer:
        return PollAnswer(_code=_EXPIRED_TOKEN)

    @staticmethod
    def slow_down() -> PollAnswer:
        return PollAnswer(_code=_SLOW_DOWN)

    @staticmethod
    def authorization_pending() -> PollAnswer:
        return PollAnswer(_code=_AUTHORIZATION_PENDING)

    @staticmethod
    def access_denied() -> PollAnswer:
        return PollAnswer(_code=_ACCESS_DENIED)

    @staticmethod
    def issued() -> PollAnswer:
        """The request is authorized: the poll collects the tokens."""
        return PollAnswer(_code=_ISSUED)

    def is_issued(self) -> Bool:
        return self._code == _ISSUED

    def oauth_error(self) -> String:
        """The RFC 8628 section 3.5 (or RFC 6749 section 5.2) error code to
        answer with, "" for `issued`."""
        if self._code == _INVALID_REQUEST:
            return OAUTH_ERROR_INVALID_REQUEST
        if self._code == _EXPIRED_TOKEN:
            return OAUTH_ERROR_EXPIRED_TOKEN
        if self._code == _SLOW_DOWN:
            return OAUTH_ERROR_SLOW_DOWN
        if self._code == _AUTHORIZATION_PENDING:
            return OAUTH_ERROR_AUTHORIZATION_PENDING
        if self._code == _ACCESS_DENIED:
            return OAUTH_ERROR_ACCESS_DENIED
        return String("")

    def http_status(self) -> Int:
        """200 for `issued`, 400 for every error."""
        if self._code == _ISSUED:
            return 200
        return 400

    def name(self) -> String:
        """The error code, or `issued`."""
        if self._code == _ISSUED:
            return String("issued")
        return self.oauth_error()

    def __eq__(self, other: PollAnswer) -> Bool:
        return self._code == other._code

    def __ne__(self, other: PollAnswer) -> Bool:
        return self._code != other._code

    def write_to[W: Writer, //](self, mut writer: W):
        writer.write(self.name())


comptime _MISSING_CODE: Int = 0
comptime _UNKNOWN_CODE: Int = 1
comptime _EXPIRED: Int = 2
comptime _CONFLICT: Int = 3
comptime _DONE: Int = 4
comptime _UNCHANGED: Int = 5


struct DecisionAnswer(ImplicitlyCopyable, Movable, Writable):
    """What an approve or a deny answers (see the file header)."""

    var _code: Int

    def __init__(out self, *, _code: Int):
        self._code = _code

    @staticmethod
    def missing_code() -> DecisionAnswer:
        return DecisionAnswer(_code=_MISSING_CODE)

    @staticmethod
    def unknown_code() -> DecisionAnswer:
        return DecisionAnswer(_code=_UNKNOWN_CODE)

    @staticmethod
    def expired() -> DecisionAnswer:
        return DecisionAnswer(_code=_EXPIRED)

    @staticmethod
    def conflict() -> DecisionAnswer:
        """The request was decided the other way."""
        return DecisionAnswer(_code=_CONFLICT)

    @staticmethod
    def done() -> DecisionAnswer:
        """The pending request is now decided."""
        return DecisionAnswer(_code=_DONE)

    @staticmethod
    def unchanged() -> DecisionAnswer:
        """The request was already decided this way; nothing was written."""
        return DecisionAnswer(_code=_UNCHANGED)

    def is_success(self) -> Bool:
        """`done` or `unchanged`: the reply carries the request."""
        return self._code == _DONE or self._code == _UNCHANGED

    def http_status(self) -> Int:
        if self._code == _MISSING_CODE:
            return 422
        if self._code == _UNKNOWN_CODE:
            return 404
        if self._code == _EXPIRED or self._code == _CONFLICT:
            return 409
        return 200

    def name(self) -> String:
        if self._code == _MISSING_CODE:
            return String("missing_code")
        if self._code == _UNKNOWN_CODE:
            return String("unknown_code")
        if self._code == _EXPIRED:
            return String("expired")
        if self._code == _CONFLICT:
            return String("conflict")
        if self._code == _DONE:
            return String("done")
        return String("unchanged")

    def __eq__(self, other: DecisionAnswer) -> Bool:
        return self._code == other._code

    def __ne__(self, other: DecisionAnswer) -> Bool:
        return self._code != other._code

    def write_to[W: Writer, //](self, mut writer: W):
        writer.write(self.name())


def decide_poll(device_code: String, request: Optional[DeviceRequest], now_us: Int64) -> PollAnswer:
    """The poll's answer for `device_code` and the request it names (see the
    file header)."""
    if device_code.byte_length() == 0:
        return PollAnswer.invalid_request()
    if not request:
        return PollAnswer.expired_token()
    ref r = request.value()
    if r.is_expired(now_us) or r.is_redeemed():
        return PollAnswer.expired_token()
    if r.is_denied():
        return PollAnswer.access_denied()
    if r.is_authorized():
        return PollAnswer.issued()
    if now_us - r.last_polled_at < POLL_INTERVAL_US:
        return PollAnswer.slow_down()
    return PollAnswer.authorization_pending()


def _decide(user_code: String, request: Optional[DeviceRequest], now_us: Int64, approve: Bool) -> DecisionAnswer:
    if user_code.byte_length() == 0:
        return DecisionAnswer.missing_code()
    if not request:
        return DecisionAnswer.unknown_code()
    ref r = request.value()
    if r.is_expired(now_us):
        return DecisionAnswer.expired()
    if r.is_pending():
        return DecisionAnswer.done()
    if r.is_authorized() == approve:
        return DecisionAnswer.unchanged()
    return DecisionAnswer.conflict()


def decide_approve(user_code: String, request: Optional[DeviceRequest], now_us: Int64) -> DecisionAnswer:
    """The approve's answer for `user_code` and the request it names (see
    the file header)."""
    return _decide(user_code, request, now_us, True)


def decide_deny(user_code: String, request: Optional[DeviceRequest], now_us: Int64) -> DecisionAnswer:
    """The deny's answer for `user_code` and the request it names (see the
    file header)."""
    return _decide(user_code, request, now_us, False)
