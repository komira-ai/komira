# S3ExpressSessions, the per-bucket S3 Express session cache
# (s3express.mojo), driven over a maker that counts the sessions it makes
# and how many it is making at once; and the reading of a CreateSession
# answer.
#
# Rows: concurrent requests for one bucket, on several threads at once
# (run_bounded_inflight over fork_join), share ONE CreateSession, and no
# second one is ever in flight; a second bucket gets its own; a session is
# reused while fresh and remade for another account key; `invalidate`
# forgets only the session whose token it names, so a session another
# request already renewed is kept; a maker that fails raises to its caller
# and leaves the slot usable. A CreateSession answer is read by member name
# in any order, and each missing, empty or malformed member is refused by
# name, with no credential in the message (exact equality). An expired
# session's refusal is told apart from other failures.
from std.memory import ArcPointer
from std.testing import assert_equal, assert_true

from aws_core import AwsCredential, HttpResult
from objectstore_s3 import (
    S3EXPRESS_RENEW_BEFORE_SECONDS,
    S3ExpressSession,
    S3ExpressSessionMaker,
    S3ExpressSessions,
    InflightJobs,
    run_bounded_inflight,
    s3express_session_expired,
    s3express_session_from_xml,
)
from sync import SpinMutex


comptime _T0 = 1790000000


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _account(key: String = "AKIDEXAMPLE") -> AwsCredential:
    return AwsCredential(key, String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"), String(""))


# =============================================================================
# A maker that counts.
# =============================================================================


struct _Counts(Movable, Deinitable):
    """What every copy of a `_CountingMaker` records, under one lock."""

    var mutex: SpinMutex
    var made: Int
    var in_flight: Int
    var most_in_flight: Int
    var fail_next: Bool
    var now: Int
    var tokens: List[String]

    def __init__(out self):
        self.mutex = SpinMutex()
        self.made = 0
        self.in_flight = 0
        self.most_in_flight = 0
        self.fail_next = False
        self.now = _T0
        self.tokens = List[String]()


struct _CountingMaker(S3ExpressSessionMaker, Copyable, Movable, Deinitable):
    """Makes session `tok-<n>` (the n-th made), valid 300 s from the shared
    `now`, and counts how many are being made at once."""

    var counts: ArcPointer[_Counts]

    def __init__(out self, counts: ArcPointer[_Counts]):
        self.counts = counts.copy()

    def create_s3express_session(
        mut self, bucket: String, account: AwsCredential
    ) raises -> S3ExpressSession:
        ref c = self.counts[]
        c.mutex.lock()
        if c.fail_next:
            c.fail_next = False
            c.mutex.unlock()
            raise Error("CreateSession failed for " + bucket)
        c.in_flight += 1
        c.most_in_flight = max(c.most_in_flight, c.in_flight)
        c.made += 1
        var n = c.made
        var now = c.now
        c.mutex.unlock()
        # Let the other threads reach the slot's lock while this one is
        # making the session.
        for _ in range(64):
            c.mutex.lock()
            c.mutex.unlock()
        c.mutex.lock()
        c.in_flight -= 1
        c.mutex.unlock()
        return S3ExpressSession(
            AwsCredential(
                String("EXPRESSKEY") + String(n), String("secret"), String("tok-") + String(n)
            ),
            now + 300,
            account.access_key_id,
        )

    def s3express_now_unix_seconds(mut self) -> Int:
        ref c = self.counts[]
        c.mutex.lock()
        var now = c.now
        c.mutex.unlock()
        return now


struct _Requests(InflightJobs, Movable):
    """Each job asks the shared cache for `bucket`'s session and records the
    token it got."""

    var sessions: S3ExpressSessions
    var counts: ArcPointer[_Counts]
    var bucket: String

    def __init__(out self, sessions: S3ExpressSessions, counts: ArcPointer[_Counts], bucket: String):
        self.sessions = sessions.copy()
        self.counts = counts.copy()
        self.bucket = bucket

    def run_job(self, worker: Int, job: Int) raises:
        var sessions = self.sessions.copy()
        var maker = _CountingMaker(self.counts)
        var cred = sessions.session_for(self.bucket, _account(), maker)
        ref c = self.counts[]
        c.mutex.lock()
        c.tokens.append(cred.session_token)
        c.mutex.unlock()


def test_concurrent_requests_share_one_create_session() raises:
    var sessions = S3ExpressSessions()
    var counts = ArcPointer[_Counts](_Counts())
    var jobs = _Requests(sessions, counts, String("a--use1-az4--x-s3"))
    run_bounded_inflight(jobs, 32, 8)
    ref c = counts[]
    assert_equal(c.made, 1)
    assert_equal(c.most_in_flight, 1)
    assert_equal(len(c.tokens), 32)
    for i in range(len(c.tokens)):
        assert_equal(c.tokens[i], "tok-1")
    # Another bucket has a session of its own; the first keeps its own.
    var other = _Requests(sessions, counts, String("b--use1-az4--x-s3"))
    run_bounded_inflight(other, 8, 4)
    assert_equal(counts[].made, 2)
    assert_equal(counts[].tokens[len(counts[].tokens) - 1], "tok-2")
    var maker = _CountingMaker(counts)
    var again = sessions.copy()
    assert_equal(again.session_for("a--use1-az4--x-s3", _account(), maker).session_token, "tok-1")
    assert_equal(counts[].made, 2)


def test_a_session_is_reused_while_fresh_and_renewed_before_expiry() raises:
    var sessions = S3ExpressSessions()
    var counts = ArcPointer[_Counts](_Counts())
    var maker = _CountingMaker(counts)
    var b = String("a--use1-az4--x-s3")
    assert_equal(sessions.session_for(b, _account(), maker).session_token, "tok-1")
    # One second more than the renewal window left: kept.
    counts[].now = _T0 + 300 - S3EXPRESS_RENEW_BEFORE_SECONDS - 1
    assert_equal(sessions.session_for(b, _account(), maker).session_token, "tok-1")
    assert_equal(counts[].made, 1)
    # Exactly the renewal window left: renewed before the request.
    counts[].now = _T0 + 300 - S3EXPRESS_RENEW_BEFORE_SECONDS
    assert_equal(sessions.session_for(b, _account(), maker).session_token, "tok-2")
    assert_equal(counts[].made, 2)


def test_another_account_key_gets_its_own_session() raises:
    var sessions = S3ExpressSessions()
    var counts = ArcPointer[_Counts](_Counts())
    var maker = _CountingMaker(counts)
    var b = String("a--use1-az4--x-s3")
    assert_equal(sessions.session_for(b, _account(), maker).session_token, "tok-1")
    assert_equal(sessions.session_for(b, _account("AKIDROTATED"), maker).session_token, "tok-2")
    assert_equal(sessions.session_for(b, _account("AKIDROTATED"), maker).session_token, "tok-2")


def test_invalidate_forgets_only_the_session_it_names() raises:
    var sessions = S3ExpressSessions()
    var counts = ArcPointer[_Counts](_Counts())
    var maker = _CountingMaker(counts)
    var b = String("a--use1-az4--x-s3")
    assert_equal(sessions.session_for(b, _account(), maker).session_token, "tok-1")
    # A refusal of a session already replaced keeps the current one.
    sessions.invalidate(b, "tok-0")
    assert_equal(sessions.session_for(b, _account(), maker).session_token, "tok-1")
    assert_equal(counts[].made, 1)
    sessions.invalidate(b, "tok-1")
    assert_equal(sessions.session_for(b, _account(), maker).session_token, "tok-2")
    # A bucket the cache never saw has nothing to forget.
    sessions.invalidate("c--use1-az4--x-s3", "tok-2")
    assert_equal(sessions.session_for(b, _account(), maker).session_token, "tok-2")


def test_a_failed_create_session_raises_and_the_next_caller_retries() raises:
    var sessions = S3ExpressSessions()
    var counts = ArcPointer[_Counts](_Counts())
    var maker = _CountingMaker(counts)
    var b = String("a--use1-az4--x-s3")
    counts[].fail_next = True
    var failed = String("")
    try:
        _ = sessions.session_for(b, _account(), maker)
    except e:
        failed = String(e)
    assert_equal(failed, "CreateSession failed for a--use1-az4--x-s3")
    # The slot's lock was released: the next caller makes a session.
    assert_equal(sessions.session_for(b, _account(), maker).session_token, "tok-1")


# =============================================================================
# A CreateSession answer.
# =============================================================================


def _answer(credentials: String) -> List[UInt8]:
    return _bytes(
        String('<?xml version="1.0" encoding="UTF-8"?><CreateSessionResult')
        + ' xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><Credentials>'
        + credentials
        + "</Credentials></CreateSessionResult>"
    )


def _refusal(body: List[UInt8]) -> String:
    try:
        _ = s3express_session_from_xml(body, "AKIDEXAMPLE")
    except e:
        return String(e)
    return String("")


def test_a_create_session_answer_is_read_by_member_name() raises:
    # AWS's documented order is AccessKeyId, Expiration, SecretAccessKey,
    # SessionToken; any order reads the same.
    var s = s3express_session_from_xml(
        _answer(
            "<SessionToken>TOKEN</SessionToken><Expiration>2026-09-21T14:18:20Z</Expiration>"
            + "<SecretAccessKey>SECRET</SecretAccessKey><AccessKeyId>KEY</AccessKeyId>"
        ),
        "AKIDEXAMPLE",
    )
    assert_equal(s.credential.access_key_id, "KEY")
    assert_equal(s.credential.secret_access_key, "SECRET")
    assert_equal(s.credential.session_token, "TOKEN")
    assert_equal(s.expiry_unix_seconds, _T0 + 300)
    assert_equal(s.account_key_id, "AKIDEXAMPLE")


def test_a_create_session_answer_without_a_member_is_refused() raises:
    var key = String("<AccessKeyId>KEY</AccessKeyId>")
    var secret = String("<SecretAccessKey>SECRET</SecretAccessKey>")
    var token = String("<SessionToken>TOKEN</SessionToken>")
    var expiry = String("<Expiration>2026-09-21T14:18:20Z</Expiration>")
    assert_equal(
        _refusal(_answer(secret + token + expiry)),
        "the CreateSession answer has no <AccessKeyId>",
    )
    assert_equal(
        _refusal(_answer(key + token + expiry)),
        "the CreateSession answer has no <SecretAccessKey>",
    )
    assert_equal(
        _refusal(_answer(key + secret + expiry)),
        "the CreateSession answer has no <SessionToken>",
    )
    assert_equal(
        _refusal(_answer(key + secret + token)),
        "the CreateSession answer has no <Expiration>",
    )
    assert_equal(
        _refusal(_answer(key + secret + "<SessionToken></SessionToken>" + expiry)),
        "the CreateSession answer has an empty <SessionToken>",
    )
    assert_equal(
        _refusal(_answer(key + secret + token + "<Expiration>soon</Expiration>")),
        "the CreateSession answer's <Expiration> is not an ISO 8601 time",
    )
    assert_equal(
        _refusal(_bytes("<CreateSessionResult></CreateSessionResult>")),
        "the CreateSession answer has no <Credentials>",
    )
    assert_equal(_refusal(_bytes("not xml <")), "the AWS XML body is not well-formed XML")


def _result(status: Int, body: String) -> HttpResult:
    return HttpResult(status, _bytes(body))


def test_an_expired_session_refusal_is_told_apart() raises:
    var expired = String("<Error><Code>ExpiredToken</Code><Message>m</Message></Error>")
    assert_true(s3express_session_expired(_result(400, expired)))
    assert_true(s3express_session_expired(_result(403, expired)))
    assert_true(
        not s3express_session_expired(
            _result(403, "<Error><Code>AccessDenied</Code><Message>m</Message></Error>")
        )
    )
    assert_true(not s3express_session_expired(_result(400, "")))
    assert_true(not s3express_session_expired(_result(200, "<ListBucketResult/>")))


def main() raises:
    test_concurrent_requests_share_one_create_session()
    test_a_session_is_reused_while_fresh_and_renewed_before_expiry()
    test_another_account_key_gets_its_own_session()
    test_invalidate_forgets_only_the_session_it_names()
    test_a_failed_create_session_raises_and_the_next_caller_retries()
    test_a_create_session_answer_is_read_by_member_name()
    test_a_create_session_answer_without_a_member_is_refused()
    test_an_expired_session_refusal_is_told_apart()
    print("OK")
