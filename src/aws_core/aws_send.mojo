# =============================================================================
# aws_core/aws_send.mojo -- the transport half of a send
# =============================================================================
#
# `send_sigv4_signed_request` is what a generated client's `send` calls: it
# signs the request (`build_sigv4_signed_request`), sends it over
# http_client through the connector the client's factory makes, and
# retries a failed attempt as `AwsRetryClassifier` and the AWS SDKs'
# standard retry mode say (aws_retry.mojo), spending from the client's
# `AwsRetryQuota`. Every operation is retried alike, whatever its method,
# as botocore retries it, but for a conditional write the service may have
# acted on (`aws_request_is_conditional`, read off the method and `extra`),
# which is not resent. It returns the last response, successful or not:
# a generated client raises a failed one with its own error builder. When
# no response arrives and the failure is not retried, it raises.
#
# EVERY ATTEMPT IS SIGNED AGAIN, reading the clock again (`AwsClock`), so a
# retry carries a fresh X-Amz-Date: a signature older than five minutes is
# answered RequestTimeTooSkewed. Every attempt is signed with the credential
# the client read for the call; `DefaultChainCredsSource` hands out one with
# at least its mandatory refresh window left, and that window is the retry
# deadline (`aws_standard_retry_policy`).
#
# S3's 200 whose body is an <Error> (botocore's `_handle_200_error`) is read
# here as a 500 when the caller says the operation can answer one
# (`s3_200_error`). The generated S3 client says so for each operation
# botocore's `_should_handle_200_error` names: one with an output shape
# whose payload is not a blob or a string, so not GetObject, whose body may
# be an object that is itself an XML document with an <Error> root.
#
# A DynamoDB response whose `x-amz-crc32` is not its body's CRC-32 is a
# failed attempt too, a 200 included (botocore's `RetryDDBChecksumError`);
# once no retry follows it is returned as it is.
#
# `send_sigv4_signed_request_with` is the same send over injected seams:
# the transport (`AwsHttpTransport`), the signing clock, the retry loop (its
# monotonic clock, sleeper and random source) and a retry budget (the
# client's `AwsRetryQuota`, or any retry `RetryBudget`). The
# hermetic tests drive it with a scripted connector, a stepping clock and a
# sleeper that records; `send_sigv4_signed_request` binds the process's
# clocks and a blocking sleep.
#
# `send_unsigned_request` and `send_unsigned_request_with` are the same
# sends for an operation the model marks anonymous (`authtype` `none`,
# `auth` `smithy.api#noAuth`): each attempt is `build_unsigned_request`,
# with no signature, so they take no credential, region or signing clock.
# They retry exactly as the signed sends do.
#
# The connector is made once per call, so the attempts of one call share
# its HTTP client (and a kept-alive connection) and the connector's dials.
# That client is built from the caller's `HttpClientConfig`, which has no
# default: it bounds each attempt (`request_timeout_us`) and the response
# body. A process serving requests under a platform deadline passes
# `HttpClientConfig.for_serving_ceiling(ceiling_us)`; clamping to that
# ceiling is the caller's job, not this function's.
# WHOSE REACTOR. Each send has two forms. The form that takes `[RT: Runtime]`
# and `mut reactor: Reactor[RT.Sink]` runs every attempt on that reactor,
# the caller's: a task passes a reactor of its step, a synchronous program
# the reactor of the `BlockingRuntime` it built. It starts no runtime. The
# form without a reactor runs on a `BlockingRuntime` the transport builds at
# its first such send, and blocks its thread; on a thread that drives a
# runtime that build raises `NestedRuntimeError`. The call blocks its thread
# either way, until the answer arrives. Nothing is pooled across calls.
#
# A RESPONSE BODY IS BUFFERED WHOLE, up to http_client's default cap
# of 100 MiB (`HttpClientConfig.max_response_body_bytes`). A larger body,
# such as an S3 GetObject of a bigger object without a Range, fails with
# `HttpError[BODY_TOO_LARGE]`, which is raised at once, not retried: no
# resend changes the size (botocore has no cap). Read such an object in
# ranges.
#
# `AwsHttpTransport.send[RT]`'s default sends through the transport's `send`
# without a reactor, so a double that never touches a socket implements
# only that.
#
# The retry loop is retry's `system_retry_loop`: the process's
# monotonic clock and a blocking `std.time.sleep`, which a binary holding
# the HTTP client can call (async_rt declares no `nanosleep` of its own).
# =============================================================================

from std.memory import ArcPointer, Pointer

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from http_client.body import BytesBody
from http_client.client import (
    HttpClient,
    HttpClientConfig,
    build_request_with_body,
)
from http_client.error import HTTP_ERROR_NONE, HTTP_ERROR_STALLED
from http_client.header_map import HeaderMap
from http_client.url import Url
from http_core.codec.types import HttpMethod
from http_core.transport.io_stream import Connector
from retry import (
    MonotonicClock,
    RetryBudget,
    RetryLoop,
    RetryPolicy,
    RetryRng,
    Sleeper,
    system_retry_loop,
)

from ._text import sub
from .aws_codec import aws_is_error_status
from .aws_error import aws_json_error_info
from .aws_request import HttpResult
from .aws_retry import (
    AWS_DYNAMODB_CRC32_HEADER,
    AwsAttempt,
    AwsRetryClassifier,
    AwsRetryQuota,
    aws_dynamodb_crc32_mismatch,
    aws_request_is_conditional,
    aws_standard_retry_policy,
)
from .aws_xml import aws_xml_body_is_error, aws_xml_error_info
from .credential import AwsCredential
from .credential_transport import CredentialHttpRequest
from .endpoint import AwsEndpoint
from .signed_request import (
    AwsPayloadSigning,
    build_sigv4_signed_request,
    build_unsigned_request,
)
from .sigv4 import Header
from .sources import AwsClock, SystemAwsClock


trait AwsHttpTransport(Movable, Deinitable):
    """Sends one signed request and returns the response. Raises when no
    response arrives; the message of a http_client failure starts
    `HttpError[<kind>]`, which `AwsRetryClassifier` reads."""

    def send(mut self, req: CredentialHttpRequest) raises -> HttpResult:
        ...

    def send[
        RT: Runtime
    ](
        mut self, req: CredentialHttpRequest, mut reactor: Reactor[RT.Sink]
    ) raises -> HttpResult:
        """`send` on `reactor`, the reactor of the caller's runtime `RT`,
        borrowed for the call. The default is `send` without the reactor,
        for a transport that opens no connection (a test double); a
        transport that sends over a connection does the I/O on `reactor`."""
        _ = reactor
        return self.send(req)


struct _OnReactor[
    X: AwsHttpTransport,
    Rt: Runtime,
    xo: Origin[mut=True],
    ro: Origin[mut=True],
](AwsHttpTransport, Movable, Deinitable):
    """A transport and the caller's reactor, as one `AwsHttpTransport`
    whose `send` is the transport's `send[RT]` on that reactor: what the
    retry loop sends through in the forms that take a reactor."""

    # SAFETY: both pointers are taken from `ref` arguments of `__init__`
    # whose origins `xo` and `ro` are this struct's parameters, so the
    # borrow checker keeps the transport and the reactor alive, and not
    # used elsewhere, for as long as this value lives. Each is built and
    # dropped inside one call of a `*_with[RT]` send, whose `origin_of(transport)` and
    # `origin_of(reactor)` are `xo` and `ro`.
    var _transport: Pointer[Self.X, Self.xo]
    var _reactor: Pointer[Reactor[Self.Rt.Sink], Self.ro]

    def __init__(
        out self,
        ref [Self.xo] transport: Self.X,
        ref [Self.ro] reactor: Reactor[Self.Rt.Sink],
    ):
        self._transport = Pointer(to=transport)
        self._reactor = Pointer(to=reactor)

    def send(mut self, req: CredentialHttpRequest) raises -> HttpResult:
        return self._transport[].send[Self.Rt](req, self._reactor[])


def _http_method(method: String) raises -> HttpMethod:
    if method == "GET":
        return HttpMethod.get()
    if method == "PUT":
        return HttpMethod.put()
    if method == "POST":
        return HttpMethod.post()
    if method == "DELETE":
        return HttpMethod.delete()
    if method == "HEAD":
        return HttpMethod.head()
    if method == "PATCH":
        return HttpMethod.patch()
    if method == "OPTIONS":
        return HttpMethod.options()
    raise Error("an AWS request method is not one HTTP sends: " + method)


def _url_of(req: CredentialHttpRequest) -> Url:
    """The request's URL: its scheme, host (an IPv6 literal without its
    brackets), port, and target split at the first '?'."""
    var host = req.host.copy()
    var n = req.host.byte_length()
    if n >= 2 and req.host.startswith("[") and req.host.endswith("]"):
        host = sub(req.host, 1, n - 1)
    var path = req.target.copy()
    var query = String("")
    var q = req.target.find("?").or_else(-1)
    if q >= 0:
        path = sub(req.target, 0, q)
        query = sub(req.target, q + 1, req.target.byte_length())
    var url = Url(
        scheme=req.scheme.copy(), host=host^, port=UInt16(req.port), path=path^
    )
    url.query = query^
    return url^


struct AwsConnectorTransport[C: Connector](AwsHttpTransport, Movable, Deinitable):
    """`AwsHttpTransport` over http_client: one `HttpClient` on the
    connector it is given. `send[RT]` runs on the caller's reactor; `send`
    without one runs on a `BlockingRuntime` of the transport's own, built at
    its first call (module header). Building the transport starts no
    runtime."""

    var _client: HttpClient[Self.C]
    # The runtime of `send` without a reactor: None until its first call.
    var _rt: Optional[BlockingRuntime[NoopSink]]
    # What the sends since `begin_request` came to (`request_outcome`).
    var _stalled: Bool
    var _maybe_reached: Bool
    var _not_sent: UInt8

    def __init__(out self, var connector: Self.C) raises:
        """A client from `HttpClientConfig.defaults()`: for a process with
        no containing request deadline (a job, a CLI, a test)."""
        self._client = HttpClient[Self.C].with_defaults(connector^)
        self._rt = None
        self._stalled = False
        self._maybe_reached = False
        self._not_sent = HTTP_ERROR_NONE

    def __init__(out self, config: HttpClientConfig, var connector: Self.C) raises:
        """A client from the caller's `config`."""
        self._client = HttpClient[Self.C](config, connector^)
        self._rt = None
        self._stalled = False
        self._maybe_reached = False
        self._not_sent = HTTP_ERROR_NONE

    def begin_request(mut self):
        """Start the record `request_outcome` reads: call it before the
        attempts of one request (`send_sigv4_signed_request_with`)."""
        self._stalled = False
        self._maybe_reached = False
        self._not_sent = HTTP_ERROR_NONE

    def request_outcome(self) -> UInt8:
        """What every `send` since `begin_request` came to, as an
        `HttpError` kind (`HttpClient.last_send_outcome`):

          * `HTTP_ERROR_STALLED` when any attempt was sent and got no byte
            of an answer before its deadline;
          * else `HTTP_ERROR_NONE` when any attempt got an answer (a 503
            that was retried included) or failed in a way the client does
            not record: the request may have reached the service;
          * else the last attempt's `HTTP_ERROR_CONNECT_FAILED` or
            `HTTP_ERROR_URL_INVALID`: no attempt reached the service.

        `HTTP_ERROR_NONE` too when nothing was sent."""
        if self._stalled:
            return HTTP_ERROR_STALLED
        if self._maybe_reached:
            return HTTP_ERROR_NONE
        return self._not_sent

    def _note_failed_send(mut self, kind: UInt8):
        """Fold a failed attempt the client recorded as `kind` into the
        record (`request_outcome`)."""
        if kind == HTTP_ERROR_STALLED:
            self._stalled = True
        elif kind == HTTP_ERROR_NONE:
            self._maybe_reached = True
        else:
            self._not_sent = kind

    def set_test_clock(mut self, clock_cell: ArcPointer[Int]):
        """Drive this transport's request deadline from `clock_cell`
        (microseconds) instead of the system clock; see
        `HttpClient.set_test_clock`. Production code never calls this."""
        self._client.set_test_clock(clock_cell)

    def http_config(self) -> HttpClientConfig:
        """The config this transport's HTTP client was built from."""
        return self._client.config()

    def send(mut self, req: CredentialHttpRequest) raises -> HttpResult:
        """`send[RT]` on a `BlockingRuntime` of this transport's own, built
        at the first call; the build raises `NestedRuntimeError` on a thread
        that drives a runtime."""
        if not self._rt:
            self._rt = BlockingRuntime[NoopSink].new(
                NoopSink(_placeholder=UInt8(0))
            )
        var rt = self._rt.take()
        try:
            var out = self.send[BlockingRuntime[NoopSink]](req, rt.reactor())
            self._rt = rt^
            return out^
        except e:
            self._rt = rt^
            raise e^

    def send[
        RT: Runtime
    ](
        mut self, req: CredentialHttpRequest, mut reactor: Reactor[RT.Sink]
    ) raises -> HttpResult:
        """Send `req` on `reactor`, the reactor of the caller's runtime
        `RT`; a failure is folded into `request_outcome`, a request refused
        before the client sends it as one that may have reached."""
        var sending = False
        try:
            var headers = HeaderMap()
            for i in range(len(req.headers)):
                headers.append(req.headers[i].name.copy(), req.headers[i].value.copy())
            var creq = build_request_with_body[BytesBody](
                _http_method(req.method),
                _url_of(req),
                headers^,
                BytesBody.from_bytes(req.body.copy()),
            )
            sending = True
            var resp = self._client.send_buffered[RT, BytesBody](creq^, reactor)
            self._maybe_reached = True
            var entries = resp.headers.entries()
            var out = HttpResult(Int(resp.status), resp.body.take_bytes())
            for i in range(len(entries)):
                out.add_header(entries[i].name.copy(), entries[i].value.copy())
            return out^
        except e:
            if sending:
                self._note_failed_send(self._client.last_send_outcome())
            else:
                self._maybe_reached = True
            raise e^


def _starts_with_byte(body: List[UInt8], c: UInt8) -> Bool:
    for i in range(len(body)):
        var b = body[i]
        if b == UInt8(0x20) or b == UInt8(0x09) or b == UInt8(0x0A) or b == UInt8(0x0D):
            continue
        return b == c
    return False


def aws_response_error_code(res: HttpResult) -> String:
    """The AWS error code a response names, whatever its protocol: an XML
    body's (`aws_xml_error_info`), else the awsJson reading
    (`aws_json_error_info`: `x-amzn-query-error`, `X-Amzn-Errortype`, the
    body's `__type`). "" when it names none."""
    if _starts_with_byte(res.body, UInt8(0x3C)):
        return aws_xml_error_info(res.status, res.body, String("")).code
    return aws_json_error_info(res.to_response()).code


def _attempt_of(
    res: HttpResult, service: String, s3_200_error: Bool
) -> Optional[AwsAttempt]:
    """The failed attempt `res` is, or None when it succeeded."""
    var crc = service == "dynamodb" and aws_dynamodb_crc32_mismatch(
        res.header(String(AWS_DYNAMODB_CRC32_HEADER)), res.body
    )
    if aws_is_error_status(res.status):
        return AwsAttempt.response(res.status, aws_response_error_code(res), crc)
    if s3_200_error and aws_xml_body_is_error(res.to_response()):
        return AwsAttempt.response(500, aws_response_error_code(res), crc)
    if crc:
        return AwsAttempt.response(res.status, String(""), True)
    return None


comptime _NESTED_RUNTIME_ERROR = "NestedRuntimeError"
"""How the message of async_rt's `NestedRuntimeError` starts."""


def _send_once[X: AwsHttpTransport](
    mut transport: X, req: CredentialHttpRequest, mut error: String
) raises -> Optional[HttpResult]:
    """One attempt: its response, or None with `error` set when none
    arrived. A `NestedRuntimeError` (a send without a reactor on a thread
    that drives a runtime) is raised at once: no attempt can run there, so
    it is not retried as a transport failure."""
    try:
        return transport.send(req)
    except e:
        var message = String(e)
        if message.startswith(_NESTED_RUNTIME_ERROR):
            raise e^
        error = message^
        return None


def _send_with_retries[
    X: AwsHttpTransport,
    K: AwsClock,
    L: MonotonicClock,
    S: Sleeper,
    R: RetryRng,
    B: RetryBudget,
](
    mut transport: X,
    mut clock: K,
    mut retry: RetryLoop[L, S, R],
    mut budget: B,
    method: String,
    cred: Optional[AwsCredential],
    region: String,
    service: String,
    endpoint: AwsEndpoint,
    uri: String,
    content_type: String,
    body: List[UInt8],
    extra: List[Header],
    s3_200_error: Bool,
    payload: AwsPayloadSigning,
    s3express_session: Bool = False,
) raises -> HttpResult:
    """The attempts of every send: each one signed with `cred` at `clock`'s
    time (`build_sigv4_signed_request`, as an S3 Express session when
    `s3express_session`) or, with no `cred`, unsigned
    (`build_unsigned_request`), which reads neither `clock`, `region` nor
    `payload`; sent through `transport` and retried as the module header
    says."""
    var classifier = AwsRetryClassifier(
        service.copy(), conditional=aws_request_is_conditional(method, extra)
    )
    retry.start()
    while True:
        var req: CredentialHttpRequest
        if cred:
            req = build_sigv4_signed_request(
                method,
                cred.value(),
                region,
                service,
                endpoint,
                uri,
                content_type,
                Span(body),
                extra,
                clock,
                payload,
                s3express_session=s3express_session,
            )
        else:
            req = build_unsigned_request(
                method, endpoint, uri, content_type, Span(body), extra
            )
        var error = String("")
        var got = _send_once(transport, req, error)
        if not got:
            var d = retry.after_outcome(
                classifier, AwsAttempt.transport(error^), budget
            )
            if not d.retry:
                raise Error(
                    String("the AWS request got no response (")
                    + String(retry.attempts())
                    + " attempts): "
                    + d.reason
                )
            continue
        var res = got.take()
        var failed = _attempt_of(res, service, s3_200_error)
        if not failed:
            retry.after_success(budget)
            return res^
        var d = retry.after_outcome(classifier, failed.take(), budget)
        if not d.retry:
            return res^


def send_sigv4_signed_request_with[
    X: AwsHttpTransport,
    K: AwsClock,
    L: MonotonicClock,
    S: Sleeper,
    R: RetryRng,
    B: RetryBudget,
](
    mut transport: X,
    mut clock: K,
    mut retry: RetryLoop[L, S, R],
    mut budget: B,
    method: String,
    cred: AwsCredential,
    region: String,
    service: String,
    endpoint: AwsEndpoint,
    uri: String,
    content_type: String,
    body: List[UInt8],
    extra: List[Header],
    s3_200_error: Bool = False,
    payload: AwsPayloadSigning = AwsPayloadSigning.hashed(),
    s3express_session: Bool = False,
) raises -> HttpResult:
    """`send_sigv4_signed_request` over the given seams (module header).

    Each attempt is built by `build_sigv4_signed_request` at `clock`'s
    time and sent through `transport`; a failed one is read by
    `AwsRetryClassifier` and `retry` decides, sleeps and counts. Returns
    the first successful response, or the last failed one once no retry
    follows. Raises when the last attempt got no response, naming the
    transport's error and why it was not retried. `s3_200_error` states
    that a 200 whose body is an <Error> is S3's error (the module
    header). A conditional write (`aws_request_is_conditional` over
    `method` and `extra`) is not resent once the service may have acted on
    it. `s3express_session` states that `cred` is an S3 Express One Zone
    session: every attempt sends and signs its token as
    x-amz-s3session-token (`build_sigv4_signed_request`)."""
    return _send_with_retries(
        transport,
        clock,
        retry,
        budget,
        method,
        Optional[AwsCredential](cred),
        region,
        service,
        endpoint,
        uri,
        content_type,
        body,
        extra,
        s3_200_error,
        payload,
        s3express_session,
    )


def send_sigv4_signed_request_with[
    X: AwsHttpTransport,
    K: AwsClock,
    L: MonotonicClock,
    S: Sleeper,
    R: RetryRng,
    B: RetryBudget,
    //,
    RT: Runtime,
](
    mut transport: X,
    mut clock: K,
    mut retry: RetryLoop[L, S, R],
    mut budget: B,
    method: String,
    cred: AwsCredential,
    region: String,
    service: String,
    endpoint: AwsEndpoint,
    uri: String,
    content_type: String,
    body: List[UInt8],
    extra: List[Header],
    mut reactor: Reactor[RT.Sink],
    s3_200_error: Bool = False,
    payload: AwsPayloadSigning = AwsPayloadSigning.hashed(),
    s3express_session: Bool = False,
) raises -> HttpResult:
    """`send_sigv4_signed_request_with` with every attempt sent on
    `reactor`, the reactor of the caller's runtime `RT`, through
    `transport.send[RT]`; it starts no runtime. Signed, retried, returned
    and raised exactly as the form without a reactor is."""
    var through = _OnReactor[X, RT, origin_of(transport), origin_of(reactor)](
        transport, reactor
    )
    return _send_with_retries(
        through,
        clock,
        retry,
        budget,
        method,
        Optional[AwsCredential](cred),
        region,
        service,
        endpoint,
        uri,
        content_type,
        body,
        extra,
        s3_200_error,
        payload,
        s3express_session,
    )


def send_sigv4_signed_request[C: Connector](
    mk_connector: def () raises thin -> C,
    http_config: HttpClientConfig,
    mut retry_quota: AwsRetryQuota,
    method: String,
    cred: AwsCredential,
    region: String,
    service: String,
    endpoint: AwsEndpoint,
    uri: String,
    content_type: String,
    body: List[UInt8],
    extra: List[Header],
    s3_200_error: Bool = False,
) raises -> HttpResult:
    """Sign `method uri` for (`region`, `service`) with `cred`, send it to
    `endpoint` over a connector `mk_connector` makes, through an HTTP
    client built from `http_config` (the caller's; it has no default), and
    retry as the AWS SDKs' standard mode does (aws_retry.mojo): at most
    three sends, full jitter from 1 s, every attempt signed at the wall
    clock's time, each retry paid for from `retry_quota`, the calling
    client's; a conditional write is not resent once the service may have
    acted on it. The content type and every `extra` header are signed
    (signed_request.mojo). `s3_200_error` is
    `send_sigv4_signed_request_with`'s. Returns the last response; raises
    when the last attempt got none."""
    var transport = AwsConnectorTransport[C](http_config, mk_connector())
    var clock = SystemAwsClock()
    var loop = system_retry_loop(aws_standard_retry_policy())
    return send_sigv4_signed_request_with(
        transport,
        clock,
        loop,
        retry_quota,
        method,
        cred,
        region,
        service,
        endpoint,
        uri,
        content_type,
        body,
        extra,
        s3_200_error=s3_200_error,
    )


def send_sigv4_signed_request[
    C: Connector, //, RT: Runtime
](
    mk_connector: def () raises thin -> C,
    http_config: HttpClientConfig,
    mut retry_quota: AwsRetryQuota,
    method: String,
    cred: AwsCredential,
    region: String,
    service: String,
    endpoint: AwsEndpoint,
    uri: String,
    content_type: String,
    body: List[UInt8],
    extra: List[Header],
    mut reactor: Reactor[RT.Sink],
    s3_200_error: Bool = False,
) raises -> HttpResult:
    """`send_sigv4_signed_request` with every attempt sent on `reactor`,
    the reactor of the caller's runtime `RT`, borrowed for the call: a task
    passes a reactor of its step, a synchronous program the reactor of the
    `BlockingRuntime` it built. It starts no runtime. Signed, retried,
    returned and raised exactly as the form without a reactor is."""
    var transport = AwsConnectorTransport[C](http_config, mk_connector())
    var clock = SystemAwsClock()
    var loop = system_retry_loop(aws_standard_retry_policy())
    return send_sigv4_signed_request_with[RT](
        transport,
        clock,
        loop,
        retry_quota,
        method,
        cred,
        region,
        service,
        endpoint,
        uri,
        content_type,
        body,
        extra,
        reactor,
        s3_200_error=s3_200_error,
    )


def send_unsigned_request_with[
    X: AwsHttpTransport,
    L: MonotonicClock,
    S: Sleeper,
    R: RetryRng,
    B: RetryBudget,
](
    mut transport: X,
    mut retry: RetryLoop[L, S, R],
    mut budget: B,
    method: String,
    service: String,
    endpoint: AwsEndpoint,
    uri: String,
    content_type: String,
    body: List[UInt8],
    extra: List[Header],
    s3_200_error: Bool = False,
) raises -> HttpResult:
    """`send_sigv4_signed_request_with` for an anonymous operation: each
    attempt is `build_unsigned_request`, with no signature, so no
    credential, region or signing clock is taken. `service` names the
    service the retry classifier reads (DynamoDB's checksum, S3's
    200-with-<Error>). Retried, returned and raised exactly as the signed
    send is."""
    # Never read: an unsigned attempt carries no date.
    var clock = SystemAwsClock()
    return _send_with_retries(
        transport,
        clock,
        retry,
        budget,
        method,
        Optional[AwsCredential](),
        String(""),
        service,
        endpoint,
        uri,
        content_type,
        body,
        extra,
        s3_200_error,
        AwsPayloadSigning.hashed(),
    )


def send_unsigned_request_with[
    X: AwsHttpTransport,
    L: MonotonicClock,
    S: Sleeper,
    R: RetryRng,
    B: RetryBudget,
    //,
    RT: Runtime,
](
    mut transport: X,
    mut retry: RetryLoop[L, S, R],
    mut budget: B,
    method: String,
    service: String,
    endpoint: AwsEndpoint,
    uri: String,
    content_type: String,
    body: List[UInt8],
    extra: List[Header],
    mut reactor: Reactor[RT.Sink],
    s3_200_error: Bool = False,
) raises -> HttpResult:
    """`send_unsigned_request_with` with every attempt sent on `reactor`,
    the reactor of the caller's runtime `RT`, through `transport.send[RT]`;
    it starts no runtime. Retried, returned and raised exactly as the form
    without a reactor is."""
    var through = _OnReactor[X, RT, origin_of(transport), origin_of(reactor)](
        transport, reactor
    )
    return send_unsigned_request_with(
        through,
        retry,
        budget,
        method,
        service,
        endpoint,
        uri,
        content_type,
        body,
        extra,
        s3_200_error=s3_200_error,
    )


def send_unsigned_request[C: Connector](
    mk_connector: def () raises thin -> C,
    http_config: HttpClientConfig,
    mut retry_quota: AwsRetryQuota,
    method: String,
    service: String,
    endpoint: AwsEndpoint,
    uri: String,
    content_type: String,
    body: List[UInt8],
    extra: List[Header],
    s3_200_error: Bool = False,
) raises -> HttpResult:
    """`send_sigv4_signed_request` for an anonymous operation: `method uri`
    sent UNSIGNED to `endpoint` (`build_unsigned_request`), over a
    connector `mk_connector` makes, through an HTTP client built from
    `http_config`, and retried as the signed send is, each retry paid for
    from `retry_quota`. Returns the last response; raises when the last
    attempt got none."""
    var transport = AwsConnectorTransport[C](http_config, mk_connector())
    var loop = system_retry_loop(aws_standard_retry_policy())
    return send_unsigned_request_with(
        transport,
        loop,
        retry_quota,
        method,
        service,
        endpoint,
        uri,
        content_type,
        body,
        extra,
        s3_200_error=s3_200_error,
    )


def send_unsigned_request[
    C: Connector, //, RT: Runtime
](
    mk_connector: def () raises thin -> C,
    http_config: HttpClientConfig,
    mut retry_quota: AwsRetryQuota,
    method: String,
    service: String,
    endpoint: AwsEndpoint,
    uri: String,
    content_type: String,
    body: List[UInt8],
    extra: List[Header],
    mut reactor: Reactor[RT.Sink],
    s3_200_error: Bool = False,
) raises -> HttpResult:
    """`send_unsigned_request` with every attempt sent on `reactor`, the
    reactor of the caller's runtime `RT`, borrowed for the call. It starts
    no runtime. Retried, returned and raised exactly as the form without a
    reactor is."""
    var transport = AwsConnectorTransport[C](http_config, mk_connector())
    var loop = system_retry_loop(aws_standard_retry_policy())
    return send_unsigned_request_with[RT](
        transport,
        loop,
        retry_quota,
        method,
        service,
        endpoint,
        uri,
        content_type,
        body,
        extra,
        reactor,
        s3_200_error=s3_200_error,
    )
