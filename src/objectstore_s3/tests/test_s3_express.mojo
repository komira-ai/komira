# S3Store, S3ConditionalStore and S3Fs on an S3 Express One Zone directory
# bucket, against komira_test_fake_s3's FakeS3Connector, which treats a
# bucket named `<base>--<zone-id>--x-s3` as one (its module header): it
# answers CreateSession only when signed under `s3express` with the
# account's key, refuses a data request not signed with a session it made
# (key, token header, signing name, no X-Amz-Security-Token), refuses a
# session as ExpiredToken after `expire_session_after` requests, records how
# many sessions it made as `lake/~fake/sessions`, and lists a directory
# bucket out of key order. No socket, no cloud.
#
# Rows:
#   * a directory bucket's GET is signed with its session, the session
#     being made once, with the account key, and reused;
#   * a plain bucket on the same store is signed with the account's key and
#     its STS token, and makes no session;
#   * a session the fake refuses as expired is renewed once and the request
#     resent, and a second refusal is raised, not resent again;
#   * a session is renewed before it expires, by the store's clock;
#   * stores built from one `S3ExpressSessions` share a session, a store
#     signing with another account key makes its own, and a store with a
#     handle of its own makes its own;
#   * a create-only PUT and an If-Match PUT on a directory bucket win and
#     lose (412, PRECONDITION) as on a plain bucket, and a create-only PUT
#     refused as expired is resent with a new session and creates;
#   * a listing of a directory bucket in no key order is read whole
#     (S3Store.list, S3Fs.list and list_dir_shallow), and PathDiscovery
#     over it is in key order;
#   * the zonal endpoint and signing of a sample bucket name, from S3's
#     endpoint ruleset: data requests on `sigv4-s3express`, CreateSession on
#     plain `sigv4` under `s3express`, both at
#     `<bucket>.s3express-<zone-id>.<region>.amazonaws.com`; a name that is
#     not a directory bucket's grammar is refused by the ruleset;
#   * the CreateSession request on the wire (AwsEchoConnector): `GET
#     /<bucket>?session`, signed under `s3express` with the account's key;
#   * a failed CreateSession is the store's named error.
from std.memory import ArcPointer
from std.testing import assert_equal, assert_true

from aws_core import (
    AwsClock,
    AwsCredential,
    AwsEchoConnector,
    FixedClock,
    StaticCredsSource,
    aws_signing_target,
)
from aws_s3.aws_s3 import (
    S3GetObjectRequest,
    S3_SERVICE,
    aws_s3_endpoint_rules,
    resolve_get_object_endpoint,
)
from fs.path_discovery import PathDiscovery
from http_client.client import HttpClientConfig
from objectstore.path import Path
from objectstore.types import STORE_ERR_PRECONDITION, WritePrecondition
from objectstore_s3 import (
    AddressingStyle,
    S3Config,
    S3ConditionalStore,
    S3ExpressSessions,
    S3Fs,
    S3Store,
    s3express_create_session_target,
    store_error_kind_from_message,
)
from retry import Backoff, Jitter, RetryPolicy
from komira_test_fake_s3 import FakeS3Connector


comptime _T0 = 1790000000  # 2026-09-21T14:13:20Z
comptime _DIR = "lake--use1-az4--x-s3"
comptime _KEY = "AKIDEXAMPLE"


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _text(b: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(b))


def _config() raises -> S3Config:
    return S3Config(
        "us-east-1",
        endpoint="http://127.0.0.1:9000",
        addressing=AddressingStyle.path(),
        retry=RetryPolicy(
            Backoff(initial_ms=1, multiplier=2.0, max_ms=2, jitter=Jitter.full()),
            max_attempts=3,
            deadline_ms=Int64(60_000),
        ),
    )


def _creds(key: String = _KEY, token: String = "") -> StaticCredsSource:
    return StaticCredsSource(
        AwsCredential(key, String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"), token)
    )


struct _CellClock(AwsClock, Copyable, Movable, Deinitable):
    """A clock a test moves: it reads the shared cell."""

    var cell: ArcPointer[Int]

    def __init__(out self, cell: ArcPointer[Int]):
        self.cell = cell.copy()

    def now_unix_seconds(mut self) -> Int:
        return self.cell[]


comptime _Store = S3Store[FakeS3Connector, StaticCredsSource, FixedClock]


def _store(
    mk: def () raises thin -> FakeS3Connector,
    creds: StaticCredsSource = _creds(),
    sessions: S3ExpressSessions = S3ExpressSessions(),
) raises -> _Store:
    return _Store(_config(), mk, HttpClientConfig.defaults(), creds.copy(), FixedClock(_T0), sessions)


def _seed(mut c: FakeS3Connector):
    c.seed_in(_DIR, "a/k", _bytes("v1"))
    c.seed_in(_DIR, "a/m", _bytes("v2"))
    c.seed_in(_DIR, "b/n", _bytes("v3"))
    c.seed("plain/k", "p1")


def _mk_express() raises -> FakeS3Connector:
    # Every CreateSession and plain request must be signed with the
    # account's key; a directory bucket's data request, with a session's.
    var c = FakeS3Connector(key_id=_KEY)
    _seed(c)
    return c^


def _mk_expire_after_one() raises -> FakeS3Connector:
    var c = FakeS3Connector(key_id=_KEY, expire_session_after=1)
    _seed(c)
    return c^


def _mk_always_expired() raises -> FakeS3Connector:
    var c = FakeS3Connector(key_id=_KEY, expire_session_after=0)
    _seed(c)
    return c^


def _mk_two_lifetimes() raises -> FakeS3Connector:
    # Session 1 expires at _T0 + 300, session 2 at _T0 + 600.
    var c = FakeS3Connector(
        key_id=_KEY, session_expirations="2026-09-21T14:18:20Z,2026-09-21T14:23:20Z"
    )
    _seed(c)
    return c^


def _sessions_made[K: AwsClock & Movable & Deinitable](
    mut store: S3Store[FakeS3Connector, StaticCredsSource, K]
) raises -> String:
    """How many CreateSessions the store's fake answered ("none" before the
    first)."""
    try:
        return _text(store.get("lake", "~fake/sessions"))
    except e:
        assert_true(String(e).startswith("StoreError[NOT_FOUND] GetObject"), String(e))
        return String("none")


def test_a_directory_bucket_get_is_signed_with_its_session() raises:
    # The account credential carries an STS token: the fake refuses a
    # directory bucket's request that sends it as X-Amz-Security-Token.
    var s = _store(_mk_express, _creds(token="STS-TOKEN"))
    assert_equal(_text(s.get(_DIR, "a/k")), "v1")
    assert_equal(_sessions_made(s), "1")
    assert_equal(_text(s.get(_DIR, "a/m")), "v2")
    assert_equal(s.head(_DIR, "b/n").size, 3)
    assert_equal(_sessions_made(s), "1")


def test_a_plain_bucket_still_signs_with_the_account_key() raises:
    var s = _store(_mk_express, _creds(token="STS-TOKEN"))
    assert_equal(_text(s.get("lake", "plain/k")), "p1")
    assert_equal(_sessions_made(s), "none")


def test_an_expired_session_is_renewed_once_and_the_request_resent() raises:
    var s = _store(_mk_expire_after_one)
    assert_equal(_text(s.get(_DIR, "a/k")), "v1")
    # Session 1 has signed its one request: the fake refuses it, the store
    # makes session 2 and sends the GET again.
    assert_equal(_text(s.get(_DIR, "a/m")), "v2")
    assert_equal(_sessions_made(s), "2")


def test_a_second_expired_refusal_is_raised() raises:
    var s = _store(_mk_always_expired)
    try:
        _ = s.get(_DIR, "a/k")
        raise Error("a request refused twice as expired succeeded")
    except e:
        assert_equal(
            String(e),
            "StoreError[MALFORMED] GetObject s3://lake--use1-az4--x-s3/a/k status=400"
            " s3_code=ExpiredToken s3_message=fake",
        )
    # One session for the first send, one for the single resend.
    assert_equal(_sessions_made(s), "2")


def test_a_session_is_renewed_before_it_expires() raises:
    var cell = ArcPointer[Int](_T0)
    var s = S3Store[FakeS3Connector, StaticCredsSource, _CellClock](
        _config(), _mk_two_lifetimes, HttpClientConfig.defaults(), _creds(), _CellClock(cell)
    )
    assert_equal(_text(s.get(_DIR, "a/k")), "v1")
    # 46 s of session 1 left: still used.
    cell[] = _T0 + 254
    assert_equal(_text(s.get(_DIR, "a/k")), "v1")
    assert_equal(_sessions_made(s), "1")
    # 45 s left: renewed before the GET is signed.
    cell[] = _T0 + 255
    assert_equal(_text(s.get(_DIR, "a/k")), "v1")
    assert_equal(_sessions_made(s), "2")
    # Session 2 lives to _T0 + 600.
    cell[] = _T0 + 500
    assert_equal(_text(s.get(_DIR, "a/k")), "v1")
    assert_equal(_sessions_made(s), "2")


def test_stores_built_from_one_handle_share_a_session() raises:
    # Each store dials a fake of its own, which counts only the sessions it
    # made; a fake honours a session another fake made (module header).
    var shared = S3ExpressSessions()
    var first = _store(_mk_express, _creds(), shared)
    assert_equal(_text(first.get(_DIR, "a/k")), "v1")
    assert_equal(_sessions_made(first), "1")
    var second = _store(_mk_express, _creds(), shared)
    assert_equal(_text(second.get(_DIR, "a/k")), "v1")
    assert_equal(_sessions_made(second), "none")
    # Another account key: its own session, made on its own fake (which
    # checks no key, as the store signs with another).
    var rotated = _Store(
        _config(), _mk_no_key, HttpClientConfig.defaults(), _creds("AKIDROTATED"), FixedClock(_T0), shared
    )
    assert_equal(_text(rotated.get(_DIR, "a/k")), "v1")
    assert_equal(_sessions_made(rotated), "1")
    # A handle of its own: its own session.
    var alone = _store(_mk_express)
    assert_equal(_text(alone.get(_DIR, "a/k")), "v1")
    assert_equal(_sessions_made(alone), "1")


def _mk_no_key() raises -> FakeS3Connector:
    var c = FakeS3Connector()
    _seed(c)
    return c^


comptime _Cond = S3ConditionalStore[FakeS3Connector, StaticCredsSource, FixedClock]


def test_create_only_and_compare_and_swap_puts_on_a_directory_bucket() raises:
    var store = _Cond.built(_DIR, _config(), _mk_express, HttpClientConfig.defaults(), _creds(), FixedClock(_T0))
    var meta = store.conditional_put(
        Path.parse("m.json"), _bytes("1"), WritePrecondition.if_none_match_star()
    )
    try:
        _ = store.conditional_put(
            Path.parse("m.json"), _bytes("2"), WritePrecondition.if_none_match_star()
        )
        raise Error("a second create-only PUT won")
    except e:
        assert_equal(store_error_kind_from_message(String(e)), STORE_ERR_PRECONDITION)
        assert_true(String(e).find("status=412") >= 0, String(e))
    try:
        _ = store.conditional_put(
            Path.parse("m.json"), _bytes("3"), WritePrecondition.if_match('"stale"')
        )
        raise Error("an If-Match PUT with a stale ETag won")
    except e:
        assert_equal(store_error_kind_from_message(String(e)), STORE_ERR_PRECONDITION)
    _ = store.conditional_put(Path.parse("m.json"), _bytes("4"), WritePrecondition.if_match(meta.etag))
    assert_equal(_text(store.get(Path.parse("m.json"))), "4")
    # A clone shares the sessions; its own fake still honours the session.
    var clone = store.clone()
    assert_equal(_text(clone.get(Path.parse("a/k"))), "v1")


def test_an_expired_create_only_put_is_resent_with_a_new_session() raises:
    var s = _store(_mk_expire_after_one)
    assert_equal(_text(s.get(_DIR, "a/k")), "v1")
    # Session 1 is spent: the create-only PUT is refused before S3 acts on
    # it, and resent with session 2.
    _ = s.conditional_put(_DIR, "new", _bytes("n"), WritePrecondition.if_none_match_star())
    assert_equal(_sessions_made(s), "2")
    assert_equal(_text(s.get(_DIR, "new")), "n")


def _sorted(var xs: List[String]) -> List[String]:
    sort(xs)
    return xs^


def test_a_directory_bucket_lists_in_no_order() raises:
    var s = _store(_mk_express)
    var all = s.list(_DIR, "", "")
    var keys = List[String]()
    for i in range(len(all.objects)):
        keys.append(all.objects[i].location.copy())
    # The fake lists a directory bucket in reverse key order.
    assert_equal(len(keys), 3)
    assert_equal(keys[0], "b/n")
    var got = _sorted(keys^)
    assert_equal(got[0], "a/k")
    assert_equal(got[1], "a/m")
    assert_equal(got[2], "b/n")
    var fs = S3Fs[FakeS3Connector, StaticCredsSource, FixedClock].built(
        _DIR, _config(), _mk_express, HttpClientConfig.defaults(), _creds(), FixedClock(_T0)
    )
    var listed = fs.list("a/")
    assert_equal(len(listed), 2)
    assert_equal(listed[0], "a/m")
    var shallow = fs.list_dir_shallow("")
    assert_equal(len(shallow), 2)
    var disc = PathDiscovery.open(fs, "a/")
    assert_equal(disc.num_paths(), 2)
    assert_equal(disc.path_at(0), "a/k")
    assert_equal(disc.path_at(1), "a/m")


def test_the_zonal_endpoint_of_a_directory_bucket() raises:
    var rules = aws_s3_endpoint_rules()
    var config = S3Config.aws("us-west-2").endpoint_config()
    var bucket = String("mybucket--usw2-az1--x-s3")
    var data = aws_signing_target(
        resolve_get_object_endpoint(rules, config, S3GetObjectRequest(bucket, "a/k")),
        "us-west-2",
        String(S3_SERVICE),
        allow_s3express_session=True,
    )
    assert_equal(data.endpoint.scheme, "https")
    assert_equal(data.endpoint.host, "mybucket--usw2-az1--x-s3.s3express-usw2-az1.us-west-2.amazonaws.com")
    assert_true(data.s3express_session)
    assert_equal(data.signing_name, "s3express")
    assert_equal(data.signing_region, "us-west-2")
    var create = s3express_create_session_target(rules, config, bucket, "us-west-2")
    assert_equal(create.endpoint.host, "mybucket--usw2-az1--x-s3.s3express-usw2-az1.us-west-2.amazonaws.com")
    assert_equal(create.endpoint.target_for("/?session"), "/?session")
    assert_true(not create.s3express_session)
    assert_equal(create.signing_name, "s3express")
    # A Local Zone id is longer than an Availability Zone's.
    var east = S3Config.aws("us-east-1").endpoint_config()
    var lz = s3express_create_session_target(rules, east, "b--use1-az4--x-s3", "us-east-1")
    assert_equal(lz.endpoint.host, "b--use1-az4--x-s3.s3express-use1-az4.us-east-1.amazonaws.com")
    # A name ending --x-s3 without a zone is refused by the ruleset.
    try:
        _ = s3express_create_session_target(rules, config, "mybucket--x-s3", "us-west-2")
        raise Error("a directory bucket name without a zone resolved")
    except e:
        assert_equal(
            String(e),
            "objectstore_s3: the endpoint ruleset chose no endpoint for CreateSession:"
            " Unrecognized S3Express bucket name format.",
        )


comptime _Echo = S3Store[AwsEchoConnector, StaticCredsSource, FixedClock]


def _mk_echo() raises -> AwsEchoConnector:
    return AwsEchoConnector.xml()


def test_the_create_session_request_on_the_wire() raises:
    var s = _Echo(_config(), _mk_echo, HttpClientConfig.defaults(), _creds(token="STS-TOKEN"), FixedClock(_T0))
    try:
        _ = s.get(_DIR, "a/k")
        raise Error("the echo answered with a success")
    except e:
        var text = String(e)
        var marker = String("StoreError[MALFORMED] CreateSession s3://lake--use1-az4--x-s3/ status=400 s3_code=Echo s3_message=")
        assert_true(text.startswith(marker), text)
        var wire = String(text[byte = marker.byte_length() : text.byte_length()]).lower()
        assert_true(wire.startswith("get /lake--use1-az4--x-s3?session http/1.1 | "), wire)
        assert_true(wire.find("credential=akidexample/20260921/us-east-1/s3express/aws4_request") >= 0, wire)
        # CreateSession is signed with the account credential, STS token
        # included, and carries no session token.
        assert_true(wire.find("x-amz-security-token: sts-token") >= 0, wire)
        assert_true(wire.find("x-amz-s3session-token") < 0, wire)


def _mk_denied() raises -> FakeS3Connector:
    # The fake checks the account key on CreateSession: another one is
    # refused 403.
    var c = FakeS3Connector(key_id="AKIDSOMEONEELSE")
    _seed(c)
    return c^


def test_a_failed_create_session_is_a_named_error() raises:
    var s = _store(_mk_denied)
    try:
        _ = s.get(_DIR, "a/k")
        raise Error("a request whose CreateSession was refused succeeded")
    except e:
        assert_equal(
            String(e),
            "StoreError[PERMISSION_DENIED] CreateSession s3://lake--use1-az4--x-s3/ status=403"
            " s3_code=InvalidAccessKeyId s3_message=fake",
        )


def main() raises:
    test_a_directory_bucket_get_is_signed_with_its_session()
    test_a_plain_bucket_still_signs_with_the_account_key()
    test_an_expired_session_is_renewed_once_and_the_request_resent()
    test_a_second_expired_refusal_is_raised()
    test_a_session_is_renewed_before_it_expires()
    test_stores_built_from_one_handle_share_a_session()
    test_create_only_and_compare_and_swap_puts_on_a_directory_bucket()
    test_an_expired_create_only_put_is_resent_with_a_new_session()
    test_a_directory_bucket_lists_in_no_order()
    test_the_zonal_endpoint_of_a_directory_bucket()
    test_the_create_session_request_on_the_wire()
    test_a_failed_create_session_is_a_named_error()
    print("OK")
