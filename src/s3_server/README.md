# s3_server

The server side of the S3 REST API, over any `objectstore` `RefinedStore`:
path and virtual-host addressing, the operation from the method and the
query, SigV4 verification through `aws_core` (the `Authorization` header and
presigned URLs, and aws-chunked bodies chunk by chunk), the body's SHA-256
and `x-amz-checksum-*` checks, S3's error document, the XML answers, the
ListObjectsV2 walk with delimiter and continuation tokens, multipart
uploads, copies and DeleteObjects. The store does the work; the server reads
requests and writes answers. And `FakeS3`: the server over objectstore's
shared in-memory store on a loopback port, a fake S3 that checks the
signature of every request, for the tests of S3 clients.

It reads no environment. Every size is fixed when the server is configured.

## Configuration

A server serves one bucket in one region, for the access keys it is given:

<!-- mojo-hidden from std.testing import assert_equal, assert_raises, assert_true, assert_false -->
```mojo
from s3_server import DEFAULT_PIECE_BYTES, S3AccessKey, S3ServerConfig

var keys = List[S3AccessKey]()
keys.append(S3AccessKey(String("AKIDEXAMPLE"), String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY")))
var config = S3ServerConfig(String("us-east-1"), String("photos"), keys^)
assert_equal(config.piece_bytes, DEFAULT_PIECE_BYTES)
assert_true(config.secret_of(String("AKIDEXAMPLE")))
assert_false(config.secret_of(String("AKIDOTHER")))

with assert_raises(contains="no access key is accepted"):
    _ = S3ServerConfig(String("us-east-1"), String("photos"), List[S3AccessKey]())
```

`virtual_host_domains` names the domains under which `<bucket>.<domain>` is
read as virtual-host addressing; with none, every request is path-addressed
(`/<bucket>/<key>`). `piece_bytes` is the most of a body read at a time,
`max_get_bytes` the largest answer a GET holds (a larger window is
NotImplemented: ask for a range), and `max_xml_bytes` the largest XML
request body (DeleteObjects, CompleteMultipartUpload).

## Requests

`S3Handler[S, K]` is an http_server `StreamedRequestDispatcher` over the
store `S` and the clock `K`. Each request goes, in order, through:

1. its signature, over the request as it was sent: an unknown key is 403
   InvalidAccessKeyId, a wrong signature 403 SignatureDoesNotMatch, a
   request more than 15 minutes from the clock 403 RequestTimeTooSkewed;
2. its query and target: a query parameter this server does not read is 501
   NotImplemented naming it, another bucket is NoSuchBucket;
3. its operation:

   | target | request | operation |
   |---|---|---|
   | bucket | `GET ?list-type=2` | ListObjectsV2 |
   | bucket | `POST ?delete` | DeleteObjects |
   | object | `GET`, `HEAD` | GetObject, HeadObject (one Range, If-Match, If-None-Match) |
   | object | `PUT` | PutObject (If-Match, If-None-Match `*` or an ETag) |
   | object | `PUT` with `x-amz-copy-source` | CopyObject (same bucket) |
   | object | `DELETE` | DeleteObject (If-Match) |
   | object | `POST ?uploads` | CreateMultipartUpload |
   | object | `PUT ?partNumber=N&uploadId=U` | UploadPart |
   | object | `POST ?uploadId=U` | CompleteMultipartUpload |
   | object | `DELETE ?uploadId=U` | AbortMultipartUpload |

   Every other operation of S3 is 501 NotImplemented, named in the message;
   a method S3 has no operation for is 405 MethodNotAllowed.

A body is checked as it passes into the store, never held whole: its length,
its `x-amz-content-sha256`, one `x-amz-checksum-crc32`, `-crc32c`, `-sha1` or
`-sha256` (in a header or an aws-chunked trailer), and each chunk's
signature. A body that fails a check is refused (400 XAmzContentSHA256Mismatch,
BadDigest, InvalidDigest) and the store keeps nothing of it; a body the client
ends early or lets stall leaves nothing either, and its connection is dropped
without an answer. Content-MD5 is
NotImplemented: send an `x-amz-checksum-*` header instead.

Every answer carries `x-amz-request-id`, the request's number in the
handler as 16 hex digits. A refusal is S3's error document:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from s3_server import S3Error, error_document, s3_error_status

assert_equal(s3_error_status(String("NoSuchKey")), 404)
assert_equal(s3_error_status(String("SignatureDoesNotMatch")), 403)
assert_equal(s3_error_status(String("NotImplemented")), 501)

var doc = error_document(S3Error(String("NoSuchKey"), String("The specified key does not exist.")), String("/photos/a.jpg"), String("0000000000000001"))
assert_equal(
    doc,
    String('<?xml version="1.0" encoding="UTF-8"?>\n')
    + "<Error><Code>NoSuchKey</Code><Message>The specified key does not exist.</Message>"
    + "<Resource>/photos/a.jpg</Resource><RequestId>0000000000000001</RequestId></Error>",
)
```

## FakeS3

`FakeS3[RT].start(config, now_unix_seconds)` serves the configuration on
127.0.0.1 (the kernel picks the port) from a thread of its own, over an
empty in-memory store, and checks every signature at the fixed time it was
given. A client is pointed at `endpoint()`; `store()` is a handle on the
objects it serves; `faults()` is objectstore's `FaultStore` in front of
them, to fail chosen store calls (answered as s3_server answers that
store's refusal) and count them; `exchange(bytes)` sends one request
written by hand and gives back the whole answer; `stop()` ends the thread
and gives the number of requests answered. The fake never picks a runtime:
the program that uses it names the runtime type `RT` it serves under (here
`BlockingRuntime[NoopSink]`), as a library takes its runtime from its caller:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from objectstore import STORE_OP_GET, Path
from s3_server import FakeS3, S3AccessKey, S3ServerConfig

var keys = List[S3AccessKey]()
keys.append(S3AccessKey(String("AKIDEXAMPLE"), String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY")))
var fake = FakeS3[BlockingRuntime[NoopSink]].start(S3ServerConfig(String("us-east-1"), String("photos"), keys^), 1790000000)
assert_true(fake.endpoint().startswith("http://127.0.0.1:"))

var request = String("GET /photos/a.jpg HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 0\r\n\r\n")
var bytes = List[UInt8]()
bytes.extend(Span(request.as_bytes()))
var answer = String(unsafe_from_utf8=Span(fake.exchange(bytes)))
assert_true(answer.startswith("HTTP/1.1 403 Forbidden"))  # it is not signed
assert_equal(fake.faults().calls(STORE_OP_GET), 0)  # refused before the store

assert_equal(len(fake.store().list_with_delimiter(Path(String(""))).objects), 0)
assert_equal(fake^.stop(), 1)
```

The fake answers what s3_server answers, over the store it holds: what the
store does not do (object versions, metadata, times, bucket operations) is
NotImplemented there too.
