# What `FakeS3` (s3_server on a loopback port) answers a request whose
# signature does not check: 403 SignatureDoesNotMatch, as S3 answers it, and
# nothing reaches the store.
#
# Two clients send the requests. objectstore_s3's `S3ConditionalStore`,
# signing with a secret the server does not hold for its key id, sees the
# refusal as the StoreError S3 itself would give it. A request signed here
# with aws_core's signer, then sent with one byte of its signature changed,
# gets the whole S3 error document, compared byte for byte; the same request
# unchanged is answered 200, so the refusal is the signature's.

from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import (
    AwsCredential,
    FixedClock,
    Header,
    SigV4SigningContext,
    StaticCredsSource,
    amz_date_from_unix,
    sigv4_sign_payload_hash,
)
from crypto import hex_lower_array_32, sha256
from http_client.client import HttpClientConfig
from http_core.transport.kernel_tcp import KernelTcpConnector
from objectstore.path import Path
from objectstore_s3 import AddressingStyle, S3ConditionalStore, S3Config
from retry import Backoff, Jitter, RetryPolicy
from s3_server import FakeS3, S3AccessKey, S3ServerConfig

# The runtime type the fake serves under: a test program picks it.
comptime _Fake = FakeS3[BlockingRuntime[NoopSink]]


comptime _KEY_ID = "AKIDEXAMPLE"
comptime _SECRET = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
comptime _OTHER_SECRET = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYOTHERKEY"
# 2026-09-21T14:13:20Z, on both sides.
comptime _NOW = 1790000000

comptime _MISMATCH = "The request signature does not match the one calculated from the request."

comptime _Cond = S3ConditionalStore[
    BlockingRuntime[NoopSink], KernelTcpConnector, StaticCredsSource, FixedClock
]


def _mk_tcp() raises -> KernelTcpConnector:
    return KernelTcpConnector.new()


def _reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


def _fake(bucket: String) raises -> _Fake:
    var keys = List[S3AccessKey]()
    keys.append(S3AccessKey(String(_KEY_ID), String(_SECRET)))
    return _Fake.start(S3ServerConfig(String("us-east-1"), bucket, keys^), _NOW)


def _store(fake: _Fake, bucket: String, secret: String) raises -> _Cond:
    var config = S3Config(
        "us-east-1",
        endpoint=fake.endpoint(),
        addressing=AddressingStyle.path(),
        retry=RetryPolicy(
            Backoff(initial_ms=1, multiplier=2.0, max_ms=2, jitter=Jitter.full()),
            max_attempts=1,
            deadline_ms=Int64(60_000),
        ),
    )
    var creds = StaticCredsSource(AwsCredential(String(_KEY_ID), secret, String("")))
    return _Cond.built(bucket, config^, _mk_tcp, _reactor, HttpClientConfig.defaults(), creds^, FixedClock(_NOW))


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _text(b: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(b))


def _signed_get(fake: _Fake, target: String) raises -> String:
    """A GET of `target`, header-signed with the fake's key as an S3 client
    signs it, as the text sent on the wire."""
    var host = fake.endpoint().replace("http://", "")
    var headers = List[Header]()
    headers.append(Header(String("Host"), host))
    var ctx = SigV4SigningContext(
        AwsCredential(String(_KEY_ID), String(_SECRET), String("")),
        String("us-east-1"),
        String("s3"),
        amz_date_from_unix(_NOW),
        sign_payload_header=True,
        normalize_path=False,
        uri_encode_path=False,
    )
    var empty = List[UInt8]()
    var signed = sigv4_sign_payload_hash(
        String("GET"), target, headers, hex_lower_array_32(sha256(Span(empty))), ctx
    )
    var wire = String("GET ") + target + " HTTP/1.1\r\n"
    for h in headers:
        wire += h.name + ": " + h.value + "\r\n"
    for h in signed.headers_to_add:
        wire += h.name + ": " + h.value + "\r\n"
    wire += "Content-Length: 0\r\n\r\n"
    return wire^


def _changed_signature(wire: String) -> String:
    """`wire` with the last hex digit of its signature changed."""
    var at = wire.find("Signature=").or_else(-1) + 10 + 63
    var digit = String(wire[byte = at : at + 1])
    var other = "0" if digit != "0" else "1"
    return String(wire[byte=0:at]) + other + String(wire[byte = at + 1 :])


def _status_line(answer: String) -> String:
    return String(answer[byte = 0 : answer.find("\r\n").or_else(-1)])


def _body(answer: String) -> String:
    return String(answer[byte = answer.find("\r\n\r\n").or_else(-1) + 4 :])


def test_a_store_signing_with_another_secret_gets_signature_does_not_match() raises:
    """The key id is the server's, the secret is not: the PUT is refused 403
    SignatureDoesNotMatch, the client names it as S3's answer, and the
    server's store holds nothing. The same store with the right secret then
    writes and reads the key."""
    var fake = _fake("sig")
    var wrong = _store(fake, "sig", String(_OTHER_SECRET))
    var refusal = String("")
    try:
        _ = wrong.put(Path.parse("k"), _bytes("refused"))
    except e:
        refusal = String(e)
    var held_after_refusal = len(fake.store().list_with_delimiter(Path.parse("")).objects)
    var right = _store(fake, "sig", String(_SECRET))
    _ = right.put(Path.parse("k"), _bytes("accepted"))
    var got = right.get(Path.parse("k"))
    _ = fake^.stop()
    assert_equal(
        refusal,
        String(
            "StoreError[PERMISSION_DENIED] PutObject s3://sig/k status=403"
            " s3_code=SignatureDoesNotMatch s3_message="
        )
        + _MISMATCH,
    )
    assert_equal(held_after_refusal, 0)
    assert_equal(_text(got), "accepted")


def test_one_changed_signature_digit_gets_the_s3_error_document() raises:
    """A signed GET is answered 404 NoSuchKey (it reached the store); the
    same request with one digit of its signature changed is answered 403
    with S3's error document, whole."""
    var fake = _fake("raw")
    var wire = _signed_get(fake, "/raw/absent")
    var unchanged = _text(fake.exchange(_bytes(wire)))
    var changed = _text(fake.exchange(_bytes(_changed_signature(wire))))
    _ = fake^.stop()
    assert_equal(_status_line(unchanged), "HTTP/1.1 404 Not Found")
    assert_equal(_status_line(changed), "HTTP/1.1 403 Forbidden")
    assert_true(changed.find("x-amz-request-id: 0000000000000002\r\n").or_else(-1) > 0, changed)
    assert_true(changed.find("content-type: application/xml\r\n").or_else(-1) > 0, changed)
    assert_equal(
        _body(changed),
        String('<?xml version="1.0" encoding="UTF-8"?>\n')
        + "<Error><Code>SignatureDoesNotMatch</Code><Message>"
        + _MISMATCH
        + "</Message><Resource>/raw/absent</Resource>"
        + "<RequestId>0000000000000002</RequestId></Error>",
    )


def main() raises:
    test_a_store_signing_with_another_secret_gets_signature_does_not_match()
    test_one_changed_signature_digit_gets_the_s3_error_document()
    print("OK")
