# =============================================================================
# test_decisions.mojo -- what a poll, an approve and a deny answer, with no
#   database.
# =============================================================================
#
# Requests are built in memory, created at T0 and expiring 300 s later; the
# time is passed in.
#
#   test_each_poll_answer
#       a missing device code answers invalid_request (even with a request);
#       no request, expired_token; denied, access_denied; authorized,
#       issued (200); pending polled again under 5 s, slow_down; pending,
#       authorization_pending; every error is a 400 and names its RFC code
#   test_expiry_before_every_status
#       at expires_at and after it a pending, authorized, denied or redeemed
#       request answers expired_token; one microsecond before, each answers
#       its own status; a redeemed request answers expired_token at any time
#   test_polling_interval_boundary
#       a pending request polled 5 s minus one microsecond after its last
#       poll answers slow_down; at 5 s and later, authorization_pending; a
#       poll right after the authorize counts the authorize as the last
#       poll; an authorized or denied request answers at any pace
#   test_each_approve_and_deny_row
#       missing code 422, unknown 404, expired 409 (at expires_at, for every
#       status), pending done 200, already authorized: approve unchanged 200
#       and deny conflict 409, already denied: approve conflict 409 and deny
#       unchanged 200; one microsecond before expiry the pending row is done
#   test_answer_names
#       every answer has a distinct name, written by `write_to`, and only
#       issued, done and unchanged are successes
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from db import Uuid, from_hyphenated
from oauth import (
    OAUTH_ERROR_ACCESS_DENIED,
    OAUTH_ERROR_AUTHORIZATION_PENDING,
    OAUTH_ERROR_EXPIRED_TOKEN,
    OAUTH_ERROR_INVALID_REQUEST,
    OAUTH_ERROR_SLOW_DOWN,
)

from device_login import (
    DEVICE_AUTHORIZED,
    DEVICE_CODE_TTL_US,
    DEVICE_DENIED,
    DEVICE_PENDING,
    POLL_INTERVAL_US,
    DecisionAnswer,
    DeviceRequest,
    PollAnswer,
    decide_approve,
    decide_deny,
    decide_poll,
)

comptime T0: Int64 = 1790000000000000
comptime CODE = "a-device-code"
comptime USER = "ABCD-EFGH"


def _request(status: Int, redeemed: Bool = False, last_polled_at: Int64 = T0) raises -> Optional[DeviceRequest]:
    var approver = Optional[Uuid]()
    if status == DEVICE_AUTHORIZED:
        approver = Optional[Uuid](from_hyphenated("019a0000-0000-7000-8000-0000000000aa"))
    return Optional[DeviceRequest](
        DeviceRequest(
            device_id=from_hyphenated("019a0000-0000-7000-8000-000000000001"),
            device_code_hash=String("device-hash"),
            user_code_hash=String("user-hash"),
            status=status,
            device_label=String("laptop"),
            device_public_key=String(""),
            approver_public_key=String(""),
            approver_user_id=approver^,
            created_at=T0,
            expires_at=T0 + DEVICE_CODE_TTL_US,
            last_polled_at=last_polled_at,
            decided_at=T0 + 1 if status != DEVICE_PENDING else Int64(0),
            redeemed_at=T0 + 2 if redeemed else Int64(0),
            family_revoked_at=Int64(0),
        )
    )


def _none() -> Optional[DeviceRequest]:
    return Optional[DeviceRequest]()


def _poll(status: Int, now: Int64, redeemed: Bool = False, last: Int64 = T0) raises -> String:
    return decide_poll(CODE, _request(status, redeemed, last), now).name()


def test_each_poll_answer() raises:
    var later = T0 + 10 * POLL_INTERVAL_US
    assert_equal(decide_poll("", _request(DEVICE_AUTHORIZED), later).name(), "invalid_request")
    assert_equal(decide_poll("", _none(), later).name(), "invalid_request")
    assert_equal(decide_poll(CODE, _none(), later).name(), "expired_token")
    assert_equal(_poll(DEVICE_DENIED, later), "access_denied")
    assert_equal(_poll(DEVICE_AUTHORIZED, later), "issued")
    assert_equal(_poll(DEVICE_PENDING, later, last=later - 1), "slow_down")
    assert_equal(_poll(DEVICE_PENDING, later), "authorization_pending")

    assert_equal(PollAnswer.invalid_request().oauth_error(), OAUTH_ERROR_INVALID_REQUEST)
    assert_equal(PollAnswer.expired_token().oauth_error(), OAUTH_ERROR_EXPIRED_TOKEN)
    assert_equal(PollAnswer.slow_down().oauth_error(), OAUTH_ERROR_SLOW_DOWN)
    assert_equal(PollAnswer.authorization_pending().oauth_error(), OAUTH_ERROR_AUTHORIZATION_PENDING)
    assert_equal(PollAnswer.access_denied().oauth_error(), OAUTH_ERROR_ACCESS_DENIED)
    assert_equal(PollAnswer.issued().oauth_error(), "")
    assert_equal(PollAnswer.issued().http_status(), 200)
    for answer in [
        PollAnswer.invalid_request(),
        PollAnswer.expired_token(),
        PollAnswer.slow_down(),
        PollAnswer.authorization_pending(),
        PollAnswer.access_denied(),
    ]:
        assert_equal(answer.http_status(), 400, answer.name())
        assert_false(answer.is_issued(), answer.name())


def test_expiry_before_every_status() raises:
    var expiry = T0 + DEVICE_CODE_TTL_US
    for status in [DEVICE_PENDING, DEVICE_AUTHORIZED, DEVICE_DENIED]:
        assert_equal(_poll(status, expiry), "expired_token", "at expires_at")
        assert_equal(_poll(status, expiry + 1), "expired_token", "after expires_at")
    assert_equal(_poll(DEVICE_AUTHORIZED, expiry, redeemed=True), "expired_token")
    assert_equal(_poll(DEVICE_PENDING, expiry - 1), "authorization_pending")
    assert_equal(_poll(DEVICE_AUTHORIZED, expiry - 1), "issued")
    assert_equal(_poll(DEVICE_DENIED, expiry - 1), "access_denied")
    # A redeemed request's code is spent: unknown, whatever the time.
    assert_equal(_poll(DEVICE_AUTHORIZED, T0 + 3, redeemed=True), "expired_token")
    assert_equal(_poll(DEVICE_AUTHORIZED, expiry - 1, redeemed=True), "expired_token")


def test_polling_interval_boundary() raises:
    var last = T0 + 20 * POLL_INTERVAL_US
    assert_equal(_poll(DEVICE_PENDING, last + POLL_INTERVAL_US - 1, last=last), "slow_down")
    assert_equal(_poll(DEVICE_PENDING, last + POLL_INTERVAL_US, last=last), "authorization_pending")
    assert_equal(_poll(DEVICE_PENDING, last + POLL_INTERVAL_US + 1, last=last), "authorization_pending")
    assert_equal(_poll(DEVICE_PENDING, last, last=last), "slow_down", "a poll at the same microsecond")
    # The authorize is the first poll: last_polled_at is created_at.
    assert_equal(_poll(DEVICE_PENDING, T0 + 1), "slow_down")
    assert_equal(_poll(DEVICE_PENDING, T0 + POLL_INTERVAL_US), "authorization_pending")
    assert_equal(_poll(DEVICE_AUTHORIZED, last + 1, last=last), "issued")
    assert_equal(_poll(DEVICE_DENIED, last + 1, last=last), "access_denied")


def _approve(status: Int, now: Int64) raises -> DecisionAnswer:
    return decide_approve(USER, _request(status), now)


def _deny(status: Int, now: Int64) raises -> DecisionAnswer:
    return decide_deny(USER, _request(status), now)


def test_each_approve_and_deny_row() raises:
    var now = T0 + POLL_INTERVAL_US
    var expiry = T0 + DEVICE_CODE_TTL_US
    # user code missing
    assert_equal(decide_approve("", _request(DEVICE_PENDING), now).name(), "missing_code")
    assert_equal(decide_deny("", _request(DEVICE_PENDING), now).name(), "missing_code")
    assert_equal(DecisionAnswer.missing_code().http_status(), 422)
    # unknown code
    assert_equal(decide_approve(USER, _none(), now).name(), "unknown_code")
    assert_equal(decide_deny(USER, _none(), now).name(), "unknown_code")
    assert_equal(DecisionAnswer.unknown_code().http_status(), 404)
    # expired, whatever the status
    for status in [DEVICE_PENDING, DEVICE_AUTHORIZED, DEVICE_DENIED]:
        assert_equal(_approve(status, expiry).name(), "expired")
        assert_equal(_deny(status, expiry).name(), "expired")
    assert_equal(DecisionAnswer.expired().http_status(), 409)
    # pending
    assert_equal(_approve(DEVICE_PENDING, now).name(), "done")
    assert_equal(_deny(DEVICE_PENDING, now).name(), "done")
    assert_equal(_approve(DEVICE_PENDING, expiry - 1).name(), "done")
    assert_equal(DecisionAnswer.done().http_status(), 200)
    # already authorized
    assert_equal(_approve(DEVICE_AUTHORIZED, now).name(), "unchanged")
    assert_equal(_deny(DEVICE_AUTHORIZED, now).name(), "conflict")
    # already denied
    assert_equal(_approve(DEVICE_DENIED, now).name(), "conflict")
    assert_equal(_deny(DEVICE_DENIED, now).name(), "unchanged")
    assert_equal(DecisionAnswer.unchanged().http_status(), 200)
    assert_equal(DecisionAnswer.conflict().http_status(), 409)


def test_answer_names() raises:
    var polls = List[String]()
    for answer in [
        PollAnswer.invalid_request(),
        PollAnswer.expired_token(),
        PollAnswer.slow_down(),
        PollAnswer.authorization_pending(),
        PollAnswer.access_denied(),
        PollAnswer.issued(),
    ]:
        polls.append(String(answer))
    var want_polls = String(
        "invalid_request,expired_token,slow_down,authorization_pending,access_denied,issued"
    )
    var got = String()
    for i in range(len(polls)):
        if i > 0:
            got += ","
        got += polls[i]
    assert_equal(got, want_polls)
    assert_true(PollAnswer.issued().is_issued())
    assert_true(PollAnswer.slow_down() != PollAnswer.issued())
    assert_false(PollAnswer.slow_down() != PollAnswer.slow_down())

    var decisions = String()
    for answer in [
        DecisionAnswer.missing_code(),
        DecisionAnswer.unknown_code(),
        DecisionAnswer.expired(),
        DecisionAnswer.conflict(),
        DecisionAnswer.done(),
        DecisionAnswer.unchanged(),
    ]:
        decisions += String(answer) + ("+" if answer.is_success() else "-") + ","
    assert_equal(
        decisions, "missing_code-,unknown_code-,expired-,conflict-,done+,unchanged+,"
    )
    assert_true(DecisionAnswer.done() != DecisionAnswer.unchanged())
    assert_false(DecisionAnswer.done() != DecisionAnswer.done())


def main() raises:
    test_each_poll_answer()
    test_expiry_before_every_status()
    test_polling_interval_boundary()
    test_each_approve_and_deny_row()
    test_answer_names()
    print("PASS device_login test_decisions")
