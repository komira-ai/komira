# objectstore_s3

Amazon S3, and S3-compatible services, as a objectstore store, built on
the generated `aws_s3` client:

- `S3Config`: region, endpoint, addressing style (virtual-hosted or path),
  FIPS and dual-stack, retry policy, request concurrency, listing page size.
  Every setting is a constructor argument, checked when it is built; nothing
  reads the environment.
- `S3Store`: the object verbs (HEAD, GET, ranged and suffix GET,
  ListObjectsV2, DELETE, conditional PUT, multipart upload, coalesced range
  fetch), retried within the store's own retry quota.
  `S3ConditionalStore` presents one bucket as objectstore's
  `CloneableConditionalWriteStore`; `S3Fs` presents one as fs's
  `FileSystem` (each open file reads one object version).
- The runtime: `S3Store`, `S3ConditionalStore`, `S3Fs`, `S3ScanFs` and
  `S3Streams` are generic over `[RT: Runtime]`, and each takes a factory of
  that runtime's reactors (`mk_reactor`) beside its connector factory. The
  package names no runtime and builds none: every store sends, and
  refreshes its credential, on a reactor of its own from the factory (one
  per worker of a concurrent read, fork_join's helper threads included), so
  a task of the caller's runtime reads S3 without `NestedRuntimeError`.
- `S3ConditionalStore.get_stream` and `put_stream`: objectstore's
  `StreamingStore` on S3. A GET is read in pieces of a fixed window and handed
  on in chunks; a PUT is drawn into a fixed set of pieces and sent as one
  PutObject when the body ends before they fill, else as a multipart upload
  of parts of that size, aborted if anything fails. `S3StreamConfig` sets
  the piece size, how many pieces a read holds and how many make a part; the
  pieces are allocated once, so a body of any length holds no more. The
  precondition of a streamed PUT rides on its PutObject or
  CompleteMultipartUpload: a create over a held key is `ALREADY_EXISTS`, a
  409 `ConditionalRequestConflict` is `CONFLICT`. `list_page` is the
  `PagedListStore` listing, one page per call. Every streamed PutObject and
  part carries `x-amz-checksum-sha256` of its bytes, which S3 checks;
  `put_stream_sha256` also names the SHA-256 the whole body must have, and a
  body without it is `BAD_DIGEST` with nothing stored.
- User metadata: the `PutOptions` of `put_stream`, `put_stream_sha256` and
  `create_upload` name objectstore's `UserMetadata`, sent as one
  `x-amz-meta-<key>` header an entry, the key lower-case, on the PutObject or
  the CreateMultipartUpload that begins the object; a write that names none
  sends none, as before. `head` reads the `x-amz-meta-*` headers of the
  HeadObject answer into `ObjectMeta.user_metadata` as they came, keys
  lower-cased, even an entry objectstore would refuse to write (another
  writer's, past S3's 2 KiB on a server that takes it). A copy keeps the source's metadata: CopyObject copies
  it, and a copy in UploadPartCopy parts creates its upload with the
  metadata the HEAD of the source answered. An entry S3 would refuse never
  reaches the wire: `UserMetadata.set` refuses it.
- Content type: the `ContentType` the same `PutOptions` name is sent as the
  `Content-Type` of the PutObject or the CreateMultipartUpload that begins
  the object; a write that names none sends no `Content-Type`, as before.
  CopyObject keeps the source's (S3's default); a copy in UploadPartCopy
  parts names none, since `head` does not answer one.
- The rest of objectstore's `RefinedStore` on S3: `delete_if_match`
  (DeleteObject under If-Match), `copy_object` (CopyObject, or a multipart
  upload of UploadPartCopy parts for a source larger than
  `S3Config.copy_part_bytes`, every part pinned to the source's ETag), and
  the `MultipartStore` steps, whose completion takes If-Match and
  If-None-Match: *. `get_if_match` reads a whole object only under its
  ETag. `delete_objects` deletes many keys with DeleteObjects, 1000 a
  request, and reports each key S3 did not delete as an `S3DeleteFailure`.
- `S3Config(..., ca_file=...)`: a custom `https://` endpoint whose
  certificate a private CA signed. The store trusts the CAs of that PEM file
  and no others, and reads it when the store is built.
- `classify_http_status` and `s3_store_error`: an S3 answer as a
  `StoreError` kind (a 409 `ConditionalRequestConflict` counts as a lost
  precondition, like a 412; a 400 `BadDigest` is `BAD_DIGEST`, a 400
  `InvalidPart` `INVALID_PART`) and the one message shape every verb
  raises.
- A request that got no answer, on every verb (buffered or streamed, copy,
  delete, ranges and multipart included), is named by how far it got, as
  the HTTP client recorded it by where it failed
  (`HttpClient.last_send_outcome`), never from the error's text:
  `NOT_SENT` when the name lookup, the TCP connect or the TLS handshake
  failed, the endpoint's scheme did not match the connector, or the
  credential source had no credential (nothing was dialed); `STALLED` when
  it was sent and no byte of an answer came within the HTTP client's
  request timeout (`HttpClientConfig.request_timeout_us`), on any attempt
  of a retried request; `TRANSPORT` for anything else: an answer cut short,
  a peer that closed before answering, a retried request one attempt of
  which was answered. A 5xx answer is `TRANSPORT` too.
- `S3ByteRange` and the Content-Range checks: the one place a half-open byte
  window becomes HTTP's closed `Range` header, and the checks a 206 answer
  must pass.
- `S3ExpressSessions`: S3 Express One Zone sessions. A directory bucket
  (`<base>--<zone-id>--x-s3`) is reached at its zonal endpoint and signed
  with a session made by CreateSession; `S3Store` keeps one session per
  bucket in this cache, shared by every copy of the handle, renews it 45
  seconds before it expires with one renewal in flight per bucket, and
  resends a request S3 refused as `ExpiredToken` once with a new session.
  `S3Config(..., s3express_session_auth=False)` signs a directory bucket's
  requests with plain SigV4 under `s3express` and the caller's credential
  instead, with no session, which S3 also accepts.
  A directory bucket lists its keys in no order: `S3Store.list`, `S3Fs.list`
  and `list_with_delimiter` make no key-order promise for any bucket.
- `S3PresignSigner`: presigned GET and PUT URLs (SigV4 query signing, only
  `host` signed).
- `S3ScanFs`: fs's `ScanFsOpener` for S3, the value an engine is handed with a
  plan that scans S3: it opens one `S3Fs` per bucket a scan names, with one
  configuration, connector factory, credential source and clock, and refuses
  another scheme with `SCAN_FS_UNSERVED`. An opened `S3Fs` keys its objects in
  a shared footer cache under `s3://<bucket>/` (`key_prefix`).

Every verb that reaches S3 needs a network and credentials; the examples below
are the parts that run offline: configuration, error mapping, ranges, URL
presigning with a fixed clock, a directory bucket's zonal endpoint and
session, and opening a scan's file system, which dials
nothing.

## Examples

Configuration is checked when it is built:

```mojo module
from std.testing import assert_equal, assert_true, assert_false, assert_raises
from objectstore_s3 import AddressingStyle, S3Config, s3_standard_retry_policy


def main() raises:
    var c = S3Config.aws("eu-west-1")
    assert_equal(c.region, "eu-west-1")
    assert_false(c.addressing.is_path())  # virtual-hosted by default
    assert_equal(c.max_inflight, 64)
    assert_equal(c.list_page_size, 1000)

    var compatible = S3Config("us-east-1", addressing=AddressingStyle.path(), max_inflight=4, retry=s3_standard_retry_policy())
    assert_true(compatible.endpoint_config().force_path_style.value())

    with assert_raises(contains="the region is empty"):
        _ = S3Config("", retry=s3_standard_retry_policy())
    with assert_raises(contains="list_page_size must be 1 to 1000"):
        _ = S3Config("us-east-1", list_page_size=1001, retry=s3_standard_retry_policy())
```

The pieces of the streamed verbs: 1 MiB pieces, a read in 2 of them, and a
part of 8 by default; a part must be one S3 takes (5 MiB to 5 GiB):

```mojo module
from std.testing import assert_equal, assert_raises
from objectstore_s3 import S3Config, S3StreamConfig, s3_standard_retry_policy


def main() raises:
    var streams = S3StreamConfig.defaults()
    assert_equal(streams.piece_bytes, 1024 * 1024)
    assert_equal(streams.read_pieces, 2)
    assert_equal(streams.part_bytes(), 8 * 1024 * 1024)

    var small = S3StreamConfig(piece_bytes=1024 * 1024, read_pieces=1, part_pieces=5)
    var streamed = S3Config("us-east-1", retry=s3_standard_retry_policy(), streams=small)
    assert_equal(streamed.streams.part_bytes(), 5 * 1024 * 1024)

    with assert_raises(contains="part_pieces * piece_bytes must be 5242880 to 5368709120 bytes, got 4 * 1048576"):
        _ = S3StreamConfig(piece_bytes=1024 * 1024, part_pieces=4)
```

An S3 answer as an object-store error:

```mojo module
from std.testing import assert_equal, assert_true, assert_false
from objectstore import STORE_ERR_NOT_FOUND, STORE_ERR_PRECONDITION, STORE_ERR_THROTTLED
from objectstore_s3 import classify_http_status, s3_store_error, store_error_kind_from_message


def main() raises:
    assert_equal(classify_http_status(404, "NoSuchKey", "").kind, STORE_ERR_NOT_FOUND)
    assert_equal(classify_http_status(409, "ConditionalRequestConflict", "").kind, STORE_ERR_PRECONDITION)
    assert_true(classify_http_status(503, "SlowDown", "").is_retryable())
    assert_equal(classify_http_status(503, "SlowDown", "").kind, STORE_ERR_THROTTLED)
    assert_false(classify_http_status(412, "PreconditionFailed", "").is_retryable())

    var message = String(s3_store_error("HeadObject", "lake", "k", 404, "404", ""))
    assert_equal(message, "StoreError[NOT_FOUND] HeadObject s3://lake/k status=404 s3_code=404")
    assert_equal(store_error_kind_from_message(message), STORE_ERR_NOT_FOUND)
```

A request that got no answer: its kind from how far the HTTP client
recorded it got:

```mojo module
from std.testing import assert_equal
from http_client.error import HTTP_ERROR_CONNECT_FAILED, HTTP_ERROR_NONE, HTTP_ERROR_STALLED
from objectstore import STORE_ERR_NOT_SENT, STORE_ERR_STALLED, STORE_ERR_TRANSPORT
from objectstore_s3 import store_error_kind_from_message
from objectstore_s3.errors import s3_send_error


def main() raises:
    var unsent = String(s3_send_error(HTTP_ERROR_CONNECT_FAILED, "GetObject", "s3://lake/k", "connect refused"))
    assert_equal(unsent, "StoreError[NOT_SENT] GetObject s3://lake/k: connect refused")
    assert_equal(store_error_kind_from_message(unsent), STORE_ERR_NOT_SENT)
    var stalled = String(s3_send_error(HTTP_ERROR_STALLED, "GetObject", "s3://lake/k", "deadline"))
    assert_equal(store_error_kind_from_message(stalled), STORE_ERR_STALLED)
    var cut = String(s3_send_error(HTTP_ERROR_NONE, "GetObject", "s3://lake/k", "peer closed"))
    assert_equal(store_error_kind_from_message(cut), STORE_ERR_TRANSPORT)
```

A refused checksum and a refused part are kinds of their own; the size of
one copy request and a private CA are settings, checked when they are
built; a key a batch delete did not delete is named with S3's code:

```mojo module
from std.testing import assert_equal, assert_raises
from objectstore import STORE_ERR_BAD_DIGEST, STORE_ERR_INVALID_PART
from objectstore_s3 import (
    S3Config,
    S3DeleteFailure,
    S3_DEFAULT_COPY_PART_BYTES,
    S3_DELETE_OBJECTS_MAX_KEYS,
    classify_http_status,
    s3_standard_retry_policy,
)


def main() raises:
    assert_equal(classify_http_status(400, "BadDigest", "").kind, STORE_ERR_BAD_DIGEST)
    assert_equal(classify_http_status(400, "InvalidPart", "").kind, STORE_ERR_INVALID_PART)

    var c = S3Config("us-east-1", retry=s3_standard_retry_policy())
    assert_equal(c.copy_part_bytes, S3_DEFAULT_COPY_PART_BYTES)
    with assert_raises(contains="copy_part_bytes must be 5242880 to 5368709120"):
        _ = S3Config("us-east-1", retry=s3_standard_retry_policy(), copy_part_bytes=1024)
    with assert_raises(contains="ca_file is for a custom https:// endpoint"):
        _ = S3Config("us-east-1", endpoint="http://127.0.0.1:9000", retry=s3_standard_retry_policy(), ca_file="ca.pem")
    var private = S3Config(
        "us-east-1", endpoint="https://objects.example:9000", retry=s3_standard_retry_policy(), ca_file="ca.pem"
    )
    assert_equal(private.ca_file, "ca.pem")

    assert_equal(S3_DELETE_OBJECTS_MAX_KEYS, 1000)
    var failed = S3DeleteFailure("logs/a", "AccessDenied", "Access Denied")
    assert_equal(String(failed), "logs/a: AccessDenied (Access Denied)")
```

Byte ranges, and the check a 206 answer must pass:

```mojo module
from std.testing import assert_equal, assert_raises
from objectstore_s3 import S3ByteRange, s3_check_partial, s3_parse_content_range, s3_suffix_range_header


def main() raises:
    var asked = S3ByteRange.of_length(10, 4)  # bytes [10, 14)
    assert_equal(asked.header(), "bytes=10-13")
    assert_equal(s3_suffix_range_header(8), "bytes=-8")

    var answered = s3_parse_content_range("bytes 10-13/100")
    assert_equal(answered.total, 100)
    s3_check_partial(asked, answered, 4)  # the 206 matches what was asked
    with assert_raises(contains="starts at byte 9"):
        s3_check_partial(asked, s3_parse_content_range("bytes 9-12/100"), 4)
```

A presigned download URL, signed with a fixed clock and the documentation's
example key, so the signature is reproducible:

```mojo module
from std.testing import assert_equal, assert_true
from aws_core import AwsCredential, FixedClock, StaticCredsSource
from objectstore_s3 import S3Config, S3PresignSigner


def main() raises:
    var now = 1790000000  # 20260921T141320Z
    var signer = S3PresignSigner[StaticCredsSource, FixedClock](
        "examplebucket",
        S3Config.aws("us-east-1"),
        StaticCredsSource(AwsCredential("AKIAIOSFODNN7EXAMPLE", "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", "")),
        FixedClock(now),
    )
    var url = signer.presign_download("test.txt", 3600)
    assert_equal(url.method, "GET")
    assert_equal(url.expires_unix_seconds, Int64(now + 3600))
    assert_true("&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20260921%2Fus-east-1%2Fs3%2Faws4_request" in url.url)
    assert_true("&X-Amz-SignedHeaders=host&X-Amz-Expires=3600" in url.url)
    assert_true(url.url.endswith("&X-Amz-Signature=6798df2c76303ed78e600fe26fee836b2fc1bbe2eb7209fd5c778b0d47d8a347"))
```

A directory bucket's zonal endpoint, and its CreateSession answer read as a
session (`S3Store` sends the request; passing an `S3ExpressSessions` to
several stores shares their sessions):

```mojo module
from std.testing import assert_equal, assert_false
from aws_s3.aws_s3 import aws_s3_endpoint_rules
from objectstore_s3 import S3Config, S3ExpressSessions, s3express_create_session_target, s3express_session_from_xml


def main() raises:
    var target = s3express_create_session_target(
        aws_s3_endpoint_rules(), S3Config.aws("us-west-2").endpoint_config(), "mybucket--usw2-az1--x-s3", "us-west-2"
    )
    assert_equal(target.endpoint.host, "mybucket--usw2-az1--x-s3.s3express-usw2-az1.us-west-2.amazonaws.com")
    assert_equal(target.signing_name, "s3express")
    assert_false(target.s3express_session)  # CreateSession itself is plain SigV4

    var answer = String(
        "<CreateSessionResult><Credentials><SessionToken>tok</SessionToken>"
        + "<SecretAccessKey>secret</SecretAccessKey><AccessKeyId>key</AccessKeyId>"
        + "<Expiration>2026-09-21T14:18:20Z</Expiration></Credentials></CreateSessionResult>"
    )
    var body = List[UInt8]()
    body.extend(Span(answer.as_bytes()))
    var session = s3express_session_from_xml(body, "AKIDEXAMPLE")
    assert_equal(session.credential.session_token, "tok")
    assert_equal(session.expiry_unix_seconds, 1790000300)
    var shared = S3ExpressSessions()  # hand a copy to each store that shares
```

The cache on its own, with a maker that answers offline (`S3Store` is the
maker a store passes): a fresh session is reused, one within
`S3EXPRESS_RENEW_BEFORE_SECONDS` of expiry is renewed, and `invalidate`
drops a session S3 refused as expired, but only if it is still the cached
one:

```mojo module
from std.testing import assert_equal
from aws_core import AwsCredential
from objectstore_s3 import S3ExpressSession, S3ExpressSessionMaker, S3ExpressSessions


struct OfflineMaker(S3ExpressSessionMaker, Movable):
    var made: Int
    var now: Int

    def __init__(out self, now: Int):
        self.made = 0
        self.now = now

    def create_s3express_session(
        mut self, bucket: String, account: AwsCredential
    ) raises -> S3ExpressSession:
        self.made += 1
        return S3ExpressSession(
            AwsCredential("session-key", "session-secret", "tok" + String(self.made)),
            self.now + 300,
            account.access_key_id,
        )

    def s3express_now_unix_seconds(mut self) -> Int:
        return self.now


def main() raises:
    var account = AwsCredential("AKIDEXAMPLE", "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "")
    var bucket = String("mybucket--usw2-az1--x-s3")
    var sessions = S3ExpressSessions()
    var maker = OfflineMaker(1790000000)
    assert_equal(sessions.session_for(bucket, account, maker).session_token, "tok1")
    var copy = sessions.copy()  # a copy shares the cache
    assert_equal(copy.session_for(bucket, account, maker).session_token, "tok1")
    assert_equal(maker.made, 1)
    maker.now += 255  # 45 s before tok1 expires: renewed
    assert_equal(sessions.session_for(bucket, account, maker).session_token, "tok2")
    sessions.invalidate(bucket, "tok1")  # a stale token: tok2 is kept
    assert_equal(sessions.session_for(bucket, account, maker).session_token, "tok2")
    sessions.invalidate(bucket, "tok2")  # S3 refused tok2 as expired
    assert_equal(sessions.session_for(bucket, account, maker).session_token, "tok3")
    assert_equal(maker.made, 3)
```

The file system a scan of a bucket reads, opened from the plan's scheme code
and bucket, on the program's runtime and a factory of its reactors; nothing
is dialed, and no reactor made, until the first read:

```mojo module
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_raises

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, StaticCredsSource, SystemAwsClock
from http_client.client import HttpClientConfig
from http_client.scheme_connector import KernelSchemeConnector, kernel_plain_scheme_connector
from objectstore_s3 import S3Config, S3ScanFs
from plan_expr.fs_descriptor_pod import FS_SCHEME_GCS, FS_SCHEME_S3

# The program's runtime: a synchronous caller's.
comptime RT = BlockingRuntime[NoopSink]


def mk_reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


def main() raises:
    var opener = S3ScanFs[RT, KernelSchemeConnector, StaticCredsSource, SystemAwsClock](
        S3Config.custom_endpoint("us-east-1", "http://127.0.0.1:9000"),
        kernel_plain_scheme_connector,
        mk_reactor,
        HttpClientConfig.defaults(),
        StaticCredsSource(AwsCredential("AKIDEXAMPLE", "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "")),
        SystemAwsClock(),
    )
    var fs = opener.open_scan_fs(FS_SCHEME_S3, "lake")
    assert_equal(fs.bucket(), "lake")
    assert_equal(fs.key_prefix(), "s3://lake/")
    assert_equal(fs.stores_built(), 0)
    with assert_raises(contains="SCAN_FS_UNSERVED: no file system of this run reads gs://raw"):
        _ = opener.open_scan_fs(FS_SCHEME_GCS, "raw")
```
