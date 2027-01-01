# aws_core

The hand-written AWS runtime under the generated `komira_aws_<service>`
clients. It holds:

- `AwsCredential` and AWS Signature Version 4: header signing
  (`build_sigv4_signed_request`, the socket-free half of a send, also with
  an S3 Express One Zone session's token), query signing for presigned URLs
  (`sigv4_presign`) and a signing key cache.
- The server's side of SigV4: `sigv4_claim` and `sigv4_verify` check a
  request's signature, in the Authorization header or in a presigned URL,
  against the secret of the key it names and the server's clock, refusing
  with an `AwsRefusal` that holds AWS's error code; `AwsChunkedDecoder`
  decodes an `aws-chunked` body, checking each chunk's signature against
  the chain of the verified request (`SigV4ChunkChain`).
- The AWS SDK default credential chain (`resolve_aws_credentials`,
  `resolve_aws_region`): explicit parameters, the standard `AWS_*`
  environment variables, web identity, the shared config and credentials
  files, the container endpoint and instance metadata, in that order. The
  environment, the files, the network and the clock are seams
  (`EnvSource`, `FileSource`, `CredentialTransport`, `AwsClock`); `MapEnv`,
  `MapFiles` and `FixedClock` are in-memory ones, and `ProcessEnv`,
  `ProcessFiles` and `SystemAwsClock` read the real process.
- The wire runtime a generated client calls: `AwsRequest` / `AwsResponse`,
  the awsJson, awsQuery / ec2Query, restJson1 and restXml codecs, and the
  error readers (`aws_json_error_info`, `aws_query_error`,
  `aws_xml_error_info`).
- Endpoint resolution: `EndpointRuleSet`, an interpreter of a service's
  Smithy endpoint ruleset over the partitions table, and
  `aws_signing_target`.
- The send: `send_sigv4_signed_request` signs, sends over a
  `http_core` `Connector` and retries as botocore's standard mode
  does (`AwsRetryClassifier`, `AwsRetryQuota`). `AwsEchoConnector` is a test
  double that answers each request with its own head.
  `AwsConnectorTransport.request_outcome` says how far the attempts since
  `begin_request` got, from what the HTTP client recorded
  (`HttpClient.last_send_outcome`): STALLED if any attempt stalled, NONE
  if any was answered or failed another way, else the CONNECT_FAILED or
  URL_INVALID of a request no attempt of which left.
- The streaming send: `AwsStreamingTransport` and
  `send_sigv4_signed_streaming_request` send a body of any size, drawn from
  a `http_client` `RequestBody` in pieces, and hand a 2xx body out in the
  pieces of a `BodyPieceWindow`, at most its count held at once; an error
  answer is read whole up to the client's response cap
  (`AwsStreamingResponse.error_result`). It sends once and never retries;
  `last_outcome` is how far that one attempt got.
- Whose reactor a send runs on: every send, the streaming send and its
  reads, the credential chain and a credential transport take the caller's
  runtime type `RT` and its reactor, a `mut reactor: Reactor[RT.Sink]`
  argument borrowed for the call. A task passes a reactor of its step; a
  synchronous program passes the reactor of the `BlockingRuntime` it built.
  The package starts no runtime: none of these has a form without a
  reactor. A credential source's `credentials()` with no reactor sends
  nothing: the default chain's hands out its cached credential and, when a
  refresh is due, refuses as a failed refresh
  (`AWS_CHAIN_REFRESH_NEEDS_A_REACTOR`); `credentials[RT](reactor)`
  refreshes.

It has no service operations of its own: those are the generated clients.
Nothing here reads the environment or a file except through the seams
above.

## Examples

A request signed with SigV4 at a fixed clock, with the documentation's
example key (no real credential, no network). The `Authorization` value is
the one an independent SigV4 implementation computes for the same bytes:

```mojo module
from std.testing import assert_equal, assert_true
from aws_core import AwsCredential, AwsEndpoint, AwsRequest, FixedClock, Header, build_sigv4_signed_request, resolve_endpoint


def main() raises:
    # The operation's request, as a generated `build_<op>_request` returns it.
    var op = AwsRequest(String("POST"), String("/"))
    op.set_header(String("X-Amz-Target"), String("AmazonSQS.ListQueues"))
    op.set_body_text(String('{"QueueNamePrefix":"komira"}'))

    var extra: List[Header] = [Header(String("X-Amz-Target"), String("AmazonSQS.ListQueues"))]
    var clock = FixedClock(1789819200)  # 2026-09-19T12:00:00Z
    var signed = build_sigv4_signed_request(
        op.method,
        AwsCredential(String("AKIDEXAMPLE"), String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"), String("")),
        String("us-east-1"),
        String("sqs"),
        resolve_endpoint(Optional[AwsEndpoint](), "sqs.us-east-1.amazonaws.com"),
        op.uri,
        String("application/x-amz-json-1.0"),
        Span(op.body),
        extra,
        clock,
    )
    assert_equal(signed.host, "sqs.us-east-1.amazonaws.com")
    assert_equal(signed.header("X-Amz-Date"), "20260919T120000Z")
    assert_equal(
        signed.header("Authorization"),
        "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20260919/us-east-1/sqs/aws4_request, "
        + "SignedHeaders=content-type;host;x-amz-date;x-amz-target, "
        + "Signature=adc12ae3fb53dd6bd84d4e3d83cced795f392b959673a4323604188e64e6d52b",
    )
    # The secret signs; it is never sent.
    assert_true(String(unsafe_from_utf8=Span(signed.to_wire())).find("wJalrXUtnFEMI").or_else(-1) < 0)
```

An S3 Express One Zone directory bucket is signed with a session its
owner made with CreateSession: `aws_signing_target` takes the ruleset's
`sigv4-s3express` scheme only from a caller that says it holds sessions,
and the signer then sends and signs the session's token as
`x-amz-s3session-token`, never `X-Amz-Security-Token`. The signature is the
one an independent SigV4 implementation computes:

```mojo module
from std.testing import assert_equal
from json import JsonValue, parse_json_value
from aws_core import AwsCredential, FixedClock, Header, ResolvedEndpoint, aws_signing_target, build_sigv4_signed_request


def main() raises:
    var zonal = ResolvedEndpoint(
        String("https://mybucket--usw2-az1--x-s3.s3express-usw2-az1.us-west-2.amazonaws.com"),
        JsonValue.empty_object(),
        parse_json_value(
            '{"authSchemes": [{"name": "sigv4-s3express", "signingName": "s3express",'
            + ' "signingRegion": "us-west-2", "disableDoubleEncoding": true}]}'
        ),
    )
    var target = aws_signing_target(zonal, String("us-west-2"), String("s3"), allow_s3express_session=True)
    assert_equal(target.s3express_session, True)

    # The session's credentials, as CreateSession answered them.
    var session = AwsCredential(
        String("AKIDEXAMPLE"), String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"), String("EXAMPLE-SESSION-TOKEN")
    )
    var clock = FixedClock(1789819200)  # 2026-09-19T12:00:00Z
    var none = List[UInt8]()
    var signed = build_sigv4_signed_request(
        String("GET"),
        session,
        target.signing_region,
        target.signing_name,
        target.endpoint,
        String("/photos/2026/a%20b.jpg"),
        String(""),
        Span(none),
        List[Header](),
        clock,
        s3express_session=target.s3express_session,
    )
    assert_equal(signed.header("x-amz-s3session-token"), "EXAMPLE-SESSION-TOKEN")
    assert_equal(signed.header("X-Amz-Security-Token"), "")
    assert_equal(
        signed.header("Authorization"),
        "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20260919/us-west-2/s3express/aws4_request, "
        + "SignedHeaders=host;x-amz-content-sha256;x-amz-date;x-amz-s3session-token, "
        + "Signature=93539b7aeefd65e6bcef58f53c62cc693a9e18a6e02f0522d7261e647f3973a9",
    )
```

A presigned URL checked as a server checks it: the claim names the key, the
server finds its secret, and the URL is good until it expires. Then an
`aws-chunked` body with a trailing checksum, decoded as it arrives:

```mojo module
from std.testing import assert_equal, assert_true
from aws_core import AwsChunkedDecoder, AwsCredential, Header, SigV4SigningContext, SigV4VerifyContext, UNSIGNED_PAYLOAD, aws_chunked_framing, sigv4_claim, sigv4_presign, sigv4_verify


def main() raises:
    var secret = String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY")
    var host: List[Header] = [Header(String("Host"), String("examplebucket.s3.us-east-1.amazonaws.com"))]
    # Signed at 2026-09-01T00:00:00Z, good for ten minutes.
    var signer = SigV4SigningContext(
        AwsCredential(String("AKIDEXAMPLE"), secret, String("")),
        String("us-east-1"),
        String("s3"),
        String("20260901T000000Z"),
        normalize_path=False,
        uri_encode_path=False,
    )
    var url = sigv4_presign(String("GET"), String("/photos/cat.jpg"), host, String(UNSIGNED_PAYLOAD), signer, 600).signed_target

    var claim = sigv4_claim(url, host)
    assert_equal(claim.access_key_id, "AKIDEXAMPLE")
    var a_minute_later = SigV4VerifyContext(String("us-east-1"), String("s3"), 1788220860, normalize_path=False, uri_encode_path=False)
    var verified = sigv4_verify(claim, String("GET"), url, host, String(UNSIGNED_PAYLOAD), secret, a_minute_later)
    assert_true(verified.presigned)

    var ten_minutes_later = SigV4VerifyContext(String("us-east-1"), String("s3"), 1788221400, normalize_path=False, uri_encode_path=False)
    var refusal = String("")
    try:
        _ = sigv4_verify(claim, String("GET"), url, host, String(UNSIGNED_PAYLOAD), secret, ten_minutes_later)
    except e:
        refusal = String(e)
    assert_equal(refusal, "AccessDenied: Request has expired.")

    var head: List[Header] = [
        Header(String("x-amz-content-sha256"), String("STREAMING-UNSIGNED-PAYLOAD-TRAILER")),
        Header(String("x-amz-decoded-content-length"), String("5")),
        Header(String("x-amz-trailer"), String("x-amz-checksum-crc32")),
    ]
    var framing = aws_chunked_framing(head)
    var decoder = AwsChunkedDecoder(framing.value(), None, 4096)
    var body = String("5\r\nhello\r\n0\r\nx-amz-checksum-crc32:NhCmhg==\r\n\r\n")
    var piece = body.as_bytes()
    var data = List[UInt8]()
    var at = 0
    while at < len(piece):
        var run = decoder.next_data(piece, at)
        for i in range(len(run)):
            data.append(run[i])
    assert_equal(String(unsafe_from_utf8=Span(data)), "hello")
    assert_equal(decoder.finish().value(), "NhCmhg==")
```

The default credential chain over an in-memory environment and in-memory
files: `AWS_PROFILE` picks a profile of the shared credentials file, and the
region comes from the shared config file. Nothing here reads the real
environment, the real home directory or the network; a program passes
`ProcessEnv`, `ProcessFiles` and a real transport instead.

```mojo module
from std.testing import assert_equal
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from aws_core import AwsCredentialParams, CredentialHttpRequest, CredentialHttpResponse, CredentialTransport, FixedClock, MapEnv, MapFiles, resolve_aws_credentials, resolve_aws_region

comptime Rt = BlockingRuntime[NoopSink]


struct NoNetwork(CredentialTransport, Movable):
    """A transport for a chain that must not reach the network."""

    def __init__(out self):
        pass

    def send[RT: Runtime](
        mut self, req: CredentialHttpRequest, mut reactor: Reactor[RT.Sink]
    ) raises -> CredentialHttpResponse:
        raise Error("this example opens no connection")


def main() raises:
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    var env = MapEnv()
    env.set("HOME", "/home/example")
    env.set("AWS_PROFILE", "deploy")
    var files = MapFiles()
    files.put("/home/example/.aws/config", "[profile deploy]\nregion = eu-west-1\n")
    files.put(
        "/home/example/.aws/credentials",
        "[deploy]\naws_access_key_id = AKIAIOSFODNN7EXAMPLE\n"
        + "aws_secret_access_key = wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY\n",
    )
    var params = AwsCredentialParams()
    var transport = NoNetwork()
    var clock = FixedClock(1790812800)

    var resolved = resolve_aws_credentials[Rt](params, env, files, transport, clock, rt.reactor())
    assert_equal(resolved.source, "profile deploy")
    assert_equal(resolved.credential.access_key_id, "AKIAIOSFODNN7EXAMPLE")
    assert_equal(resolve_aws_region(params, env, files), "eu-west-1")
```

An STS AssumeRole with an inline session policy, which narrows what the
returned credential may do: the policy is the form's last field, inside the
signed body. The signature is the one an independent SigV4 implementation
computes for the same bytes:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from aws_core import AwsCredential, build_assume_role

var policy = String(
    '{"Statement":[{"Effect":"Allow","Action":["s3:PutObject","s3:DeleteObject"],'
    + '"Resource":"arn:aws:s3:::example-logs/js-0123456789abcdef/*"}]}'
)
var req = build_assume_role(
    String("arn:aws:iam::123456789012:role/example-log-role"),
    String("js-0123456789abcdef"),
    String(""),  # no external id
    String("3600"),
    String("us-west-2"),
    AwsCredential(String("AKIAIOSFODNN7EXAMPLE"), String("wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"), String("")),
    String("20260915T120000Z"),
    policy=policy,
)
assert_true(req.body_text().find("&DurationSeconds=3600&Policy=%7B%22Statement%22").or_else(-1) > 0)
assert_equal(
    req.header("Authorization"),
    "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20260915/us-west-2/sts/aws4_request, "
    + "SignedHeaders=content-type;host;x-amz-date, "
    + "Signature=5825371a9d591327714767407a5e0b81101775ca366ffb830577780016504a0c",
)
```

Reading a failed answer: an awsJson error (the code from `__type`, cut to
its short name) and an awsQuery error document:

```mojo module
from std.testing import assert_equal, assert_true
from aws_core import AwsResponse, aws_is_error_status, aws_json_error_info, aws_query_error


def main() raises:
    var resp = AwsResponse.of_text(
        400,
        String('{"__type":"com.amazonaws.dynamodb.v20120810#ResourceNotFoundException","message":"Requested resource not found"}'),
    )
    resp.add_header(String("x-amzn-RequestId"), String("req-1"))
    assert_true(aws_is_error_status(resp.status))
    var info = aws_json_error_info(resp)
    assert_equal(info.code, "ResourceNotFoundException")
    assert_equal(info.message, "Requested resource not found")
    assert_equal(info.request_id, "req-1")

    var e = aws_query_error(
        AwsResponse.of_text(
            404,
            String(
                "<ErrorResponse><Error><Type>Sender</Type><Code>NoSuchEntity</Code>"
                + "<Message>The role with name gone cannot be found.</Message></Error>"
                + "<RequestId>req-2</RequestId></ErrorResponse>"
            ),
        )
    )
    assert_equal(e.status, 404)
    assert_equal(e.code, "NoSuchEntity")
    assert_equal(e.request_id, "req-2")
```

A body larger than the client's response cap, read in pieces: here the cap
is 1 KiB, the object 2,500 bytes, and the window two pieces of 1,000 bytes.
A scripted connector plays the server, so nothing leaves the process:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, AwsEndpoint, AwsPayloadSigning, AwsStreamingTransport, FixedClock, Header, send_sigv4_signed_streaming_request
from http_client import BodyPieceWindow, EmptyBody, HttpClientConfig
from http_core.transport.scripted import ScriptedConnector, ScriptedStream

comptime Rt = BlockingRuntime[NoopSink]


def main() raises:
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    var answer = List[UInt8]()
    answer.extend(Span("HTTP/1.1 200 OK\r\nContent-Length: 2500\r\n\r\n".as_bytes()))
    for i in range(2500):
        answer.append(UInt8(i % 256))
    var config = HttpClientConfig.defaults()
    config.max_response_body_bytes = 1024
    var transport = AwsStreamingTransport[ScriptedConnector](
        config, ScriptedConnector.with_stream(ScriptedStream.from_read_script(answer^))
    )
    var clock = FixedClock(1789819200)
    var resp = send_sigv4_signed_streaming_request[Rt](
        transport,
        clock,
        String("GET"),
        AwsCredential(String("AKIDEXAMPLE"), String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"), String("")),
        String("us-east-1"),
        String("s3"),
        AwsEndpoint.parse(String("http://127.0.0.1:9000"), String("s3")),
        String("/bucket/object"),
        String(""),
        EmptyBody.new(),
        List[Header](),
        AwsPayloadSigning.hashed(),  # an empty body: its hash is known
        rt.reactor(),
    )
    assert_equal(resp.status, 200)
    assert_false(resp.is_error())

    var window = BodyPieceWindow(pieces=2, piece_bytes=1000)
    var sizes = List[Int]()
    while True:
        var got = transport.next_piece[Rt](resp, window, rt.reactor())
        if not got:
            break
        var piece = got.take()
        sizes.append(len(piece))
        window.give_back(piece^)  # held pieces never exceed window.pieces()
    assert_equal(len(sizes), 3)
    assert_equal(sizes[0], 1000)
    assert_equal(sizes[2], 500)
    assert_equal(resp.delivered_bytes(), 2500)
    assert_equal(window.held(), 0)
```

How far a request that got no answer got: here no attempt could dial (the
scripted connector has nothing armed), so none reached the service:

```mojo module
from std.testing import assert_equal
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsConnectorTransport, CredentialHttpRequest
from http_client import HTTP_ERROR_CONNECT_FAILED, HTTP_ERROR_NONE, HttpClientConfig
from http_core.transport.scripted import ScriptedConnector

comptime Rt = BlockingRuntime[NoopSink]


def main() raises:
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    var transport = AwsConnectorTransport[ScriptedConnector](HttpClientConfig.defaults(), ScriptedConnector())
    transport.begin_request()
    assert_equal(transport.request_outcome(), HTTP_ERROR_NONE)
    var req = CredentialHttpRequest(String("GET"), String("http"), String("127.0.0.1"), 9000, String("/k"))
    for _ in range(2):
        try:
            _ = transport.send[Rt](req, rt.reactor())
        except:
            pass
    assert_equal(transport.request_outcome(), HTTP_ERROR_CONNECT_FAILED)
```

A synchronous program builds its own `BlockingRuntime` and passes its
reactor to the send and to the credential source. A scripted connector plays
the server, so nothing leaves the process:

```mojo module
from std.testing import assert_equal
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, AwsEndpoint, AwsRetryQuota, Header, StaticCredsSource, send_sigv4_signed_request
from http_client import HttpClientConfig
from http_core.transport.scripted import ScriptedConnector, ScriptedStream

comptime Rt = BlockingRuntime[NoopSink]


def ok_server() raises -> ScriptedConnector:
    var answer = List[UInt8]()
    answer.extend(Span("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".as_bytes()))
    return ScriptedConnector.with_stream(ScriptedStream.from_read_script(answer^))


def main() raises:
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    var source = StaticCredsSource(
        AwsCredential(String("AKIDEXAMPLE"), String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"), String(""))
    )
    var cred = source.credentials[Rt](rt.reactor())
    var quota = AwsRetryQuota()
    var res = send_sigv4_signed_request[Rt](
        ok_server,
        HttpClientConfig.defaults(),
        quota,
        String("GET"),
        cred,
        String("us-east-1"),
        String("s3"),
        AwsEndpoint.parse(String("http://127.0.0.1:9000"), String("s3")),
        String("/bucket/object"),
        String(""),
        List[UInt8](),
        List[Header](),
        rt.reactor(),
    )
    assert_equal(res.status, 200)
    assert_equal(String(unsafe_from_utf8=Span(res.body)), "ok")
```
