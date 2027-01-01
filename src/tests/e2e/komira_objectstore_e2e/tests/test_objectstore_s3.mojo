"""The `komira` package's frames over `s3://` sources, read by libkomira from
s3_server's FakeS3: an S3 on 127.0.0.1, port 0, served from a thread of its
own in this process, which checks every request's SigV4 signature against the
one key it knows.

Each test writes the table as local Parquet files (`lake`), puts the same
bytes in the fake's bucket `lake`, and reads them back through
`files("s3://lake/...", credential=..., endpoint=..., region=...,
url_style="path")`. The fake checks signatures at the time it was started
with, within S3's 15 minutes of skew, and libkomira signs at the wall clock,
so each fake starts at the wall clock's time.

What it holds:
- one object and a glob of two, read with `aws_keys`, give the rows in id
  order and the aggregate (a count, a sum, a minimum and a maximum) of the
  same frame over the local files, and temporary keys with a session token
  read the object too;
- a wrong secret (SignatureDoesNotMatch) and an access key id the store does
  not know (InvalidAccessKeyId) are refused when the source is bound, as the
  store's refusal word for word, naming the object and no key id, secret or
  token; the same store then reads the object with the right keys;
- a key the bucket does not hold is the store's NoSuchKey, naming the object;
- `ambient()`, `anonymous()` and `aws_profile(...)` are refused by name when
  the source is bound (CREDENTIALS_NOT_FOUND, then BIND_SOURCE_UNSUPPORTED
  twice), before any request reaches the store.
"""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import SystemAwsClock
from komira import Credential, LazyFrame, ambient, anonymous, aws_keys, aws_profile, files, scan_parquet
from komira_error import KomiraError, Stage
from objectstore import Path
from s3_server import FakeS3, S3AccessKey, S3ServerConfig

from komira_objectstore_e2e.lake import CUT, ROWS, Lake, assert_same_answers, object_bytes

comptime _Fake = FakeS3[BlockingRuntime[NoopSink]]

comptime _BUCKET = "lake"
comptime _REGION = "eu-west-1"
comptime _KEY_ID = "AKIDKOMIRAEXAMPLE"
comptime _SECRET = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYKOMIRAKEY"
comptime _WRONG_KEY_ID = "AKIDOTHERKEYEXAMPLE"
comptime _WRONG_SECRET = "not-the-secret-0123456789abcdef"
comptime _TOKEN = "komira-test-session-token-0123"


def _secrets() -> List[String]:
    """Every value a test hands a credential: none may be in any error text."""
    return [String(_KEY_ID), String(_SECRET), String(_WRONG_KEY_ID), String(_WRONG_SECRET), String(_TOKEN)]


def _fake(lake: Lake) raises -> _Fake:
    """A FakeS3 of the bucket `lake` that knows the one key `_KEY_ID`, at the
    wall clock's time, holding `readings.parquet` and the two parts."""
    var keys = List[S3AccessKey]()
    keys.append(S3AccessKey(String(_KEY_ID), String(_SECRET)))
    var clock = SystemAwsClock()
    var fake = _Fake.start(S3ServerConfig(String(_REGION), String(_BUCKET), keys^), clock.now_unix_seconds())
    _ = fake.store().put(Path.parse("readings.parquet"), object_bytes(lake.readings))
    _ = fake.store().put(Path.parse("parts/part-0.parquet"), object_bytes(lake.parts[0]))
    _ = fake.store().put(Path.parse("parts/part-1.parquet"), object_bytes(lake.parts[1]))
    return fake^


def _keys() raises -> Credential:
    return aws_keys("lake-reader", key_id=_KEY_ID, secret=_SECRET)


def _remote(fake: _Fake, key: String, var credential: Credential) raises KomiraError -> LazyFrame:
    return scan_parquet(
        files("s3://lake/" + key, credential=credential^, endpoint=fake.endpoint(), region=_REGION, url_style="path")
    )


def _refusal(fake: _Fake, key: String, var credential: Credential) -> KomiraError:
    try:
        _ = _remote(fake, key, credential^).collect()
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "the frame was not refused")


def _assert_bind_refusal(e: KomiraError, code: Optional[String], message: String) raises:
    """`e` is a refusal of the library at step `bind`, with `code` and the
    text `message` exactly, and no value any credential of the test holds."""
    assert_true(e.stage == Stage.BIND, String(e))
    assert_equal(e.step.value(), "bind")
    assert_equal(e.status.value(), -3)
    assert_equal(Bool(e.code), Bool(code))
    if code:
        assert_equal(e.code.value(), code.value())
    assert_equal(String(e), message)
    for secret in _secrets():
        assert_false(secret in String(e), "an error text holds a credential value")


def test_one_object_reads_the_rows_and_the_aggregate_of_the_local_file() raises:
    var lake = Lake.write("s3_one")
    var fake = _fake(lake)
    assert_same_answers(_remote(fake, "readings.parquet", _keys()), scan_parquet(lake.readings), ROWS)
    assert_true(fake^.stop() > 0)


def test_a_glob_of_two_objects_reads_the_rows_of_the_local_glob() raises:
    var lake = Lake.write("s3_glob")
    var fake = _fake(lake)
    assert_same_answers(_remote(fake, "parts/*.parquet", _keys()), scan_parquet(lake.parts_glob), ROWS)
    assert_same_answers(_remote(fake, "parts/part-1.parquet", _keys()), scan_parquet(lake.parts[1]), ROWS - CUT)
    assert_true(fake^.stop() > 0)


def test_temporary_keys_with_a_session_token_read_the_object() raises:
    var lake = Lake.write("s3_token")
    var fake = _fake(lake)
    var keys = aws_keys("lake-session", key_id=_KEY_ID, secret=_SECRET, session_token=_TOKEN)
    assert_same_answers(_remote(fake, "readings.parquet", keys^), scan_parquet(lake.readings), ROWS)
    assert_true(fake^.stop() > 0)


def test_a_wrong_secret_or_key_id_is_the_stores_refusal_naming_no_secret() raises:
    var lake = Lake.write("s3_wrong")
    var fake = _fake(lake)
    _assert_bind_refusal(
        _refusal(fake, "readings.parquet", aws_keys("lake-reader", key_id=_KEY_ID, secret=_WRONG_SECRET)),
        None,
        "StoreError[PERMISSION_DENIED] GetObject s3://lake/readings.parquet status=403"
        " s3_code=SignatureDoesNotMatch"
        " s3_message=The request signature does not match the one calculated from the request.",
    )
    _assert_bind_refusal(
        _refusal(fake, "readings.parquet", aws_keys("lake-reader", key_id=_WRONG_KEY_ID, secret=_SECRET)),
        None,
        "StoreError[PERMISSION_DENIED] GetObject s3://lake/readings.parquet status=403"
        " s3_code=InvalidAccessKeyId"
        " s3_message=The AWS Access Key Id you provided does not exist in our records.",
    )
    # The refusals were the credentials', not the store's: the right keys read.
    assert_same_answers(_remote(fake, "readings.parquet", _keys()), scan_parquet(lake.readings), ROWS)
    _ = fake^.stop()


def test_a_key_the_bucket_does_not_hold_is_not_found_naming_it() raises:
    var lake = Lake.write("s3_missing")
    var fake = _fake(lake)
    _assert_bind_refusal(
        _refusal(fake, "nosuch.parquet", _keys()),
        None,
        "StoreError[NOT_FOUND] GetObject s3://lake/nosuch.parquet status=404"
        " s3_code=NoSuchKey s3_message=The specified key does not exist.",
    )
    _ = fake^.stop()


def test_ambient_anonymous_and_a_profile_are_refused_before_any_request() raises:
    var lake = Lake.write("s3_unread")
    var fake = _fake(lake)
    var name = String("add_sql_binding name=#frame-source-1: ")
    _assert_bind_refusal(
        _refusal(fake, "readings.parquet", ambient()),
        String("CREDENTIALS_NOT_FOUND"),
        "CREDENTIALS_NOT_FOUND: " + name
        + "the source names no credential, or ambient, which this library does not resolve;"
        " name a sealed credential",
    )
    _assert_bind_refusal(
        _refusal(fake, "readings.parquet", anonymous()),
        String("BIND_SOURCE_UNSUPPORTED"),
        "BIND_SOURCE_UNSUPPORTED: " + name + "credential=anonymous: unsigned s3:// reads are not served",
    )
    _assert_bind_refusal(
        _refusal(fake, "readings.parquet", aws_profile("lake-profile", profile="analytics")),
        String("BIND_SOURCE_UNSUPPORTED"),
        "BIND_SOURCE_UNSUPPORTED: " + name
        + "credential=lake-profile: an AwsProfile is not read by this library; seal AwsKeys",
    )
    assert_equal(fake^.stop(), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
