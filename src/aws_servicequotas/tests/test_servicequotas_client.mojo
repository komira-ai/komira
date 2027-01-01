# The generated Service Quotas client (`ServiceQuotasClient`) end to end over
# http_client and http_core's ScriptedConnector (no socket): a
# GetServiceQuota answered with a quota, and a quota the account holds no
# entry for, raised under its code (NoSuchResourceException) with the
# service's message. The error is a 400 naming no code botocore retries, so
# nothing is retried. An error body carrying a field besides the code and
# message does not reach the raised text: the client's errors never carry
# the response body.
#
# Then the request as it reached the wire: the client is given aws_core's
# AwsEchoConnector, whose answer is an awsJson error naming the request
# head, so the row asserts the request line, the Host the endpoint ruleset
# resolved, the awsJson target and content type and the SigV4 scope, through
# the generated client.
#
# Then retries, over a transport that records each attempt and a sleeper
# that records each wait: a TooManyRequestsException is a throttling code to
# aws_core's classifier (as it is to botocore), so the call is resent once
# after one backoff and the same request goes out both times; an
# AccessDeniedException is not retried, and no wait is taken.
#
# Last, the client's two accessors: region() is the region it was built with,
# and into_creds_source() consumes the client and hands back the credential
# source that was moved in, which then builds a second client.
#
# Each call is made on a BlockingRuntime the test builds, naming its type and
# passing its reactor.
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from aws_servicequotas.aws_servicequotas import (
    ServiceQuotasClient,
    ServiceQuotasEndpointConfig,
    ServiceQuotasGetServiceQuotaRequest,
    parse_get_service_quota_response,
)
from aws_core import (
    AWS_ECHO_CODE,
    AwsClock,
    AwsConnectorTransport,
    AwsCredential,
    AwsEchoConnector,
    AwsHttpTransport,
    AwsRetryQuota,
    CredentialHttpRequest,
    HttpResult,
    StaticCredsSource,
    aws_standard_retry_policy,
)
from http_client.client import HttpClientConfig
from http_core.transport.io_stream import Connector
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from retry import ManualClock, RecordingSleeper, RetryLoop, SplitMix64Rng
from std.testing import assert_equal, assert_raises, assert_true


comptime _Rt = BlockingRuntime[NoopSink]

def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _answer(status: Int, reason: String, body: String, headers: String) -> ScriptedStream:
    return ScriptedStream.from_read_script(
        _bytes(
            String("HTTP/1.1 ")
            + String(status)
            + " "
            + reason
            + "\r\nContent-Type: application/x-amz-json-1.1\r\nContent-Length: "
            + String(body.byte_length())
            + "\r\nConnection: close\r\n"
            + headers
            + "\r\n"
            + body
        )
    )


def _mk_ok() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _answer(
            200,
            "OK",
            '{"Quota":{"ServiceCode":"ec2","QuotaCode":"L-1216C47A","QuotaName":"Running On-Demand Standard (A, C, D, H, I, M, R, T, Z) instances","Value":256.0,"Unit":"None","Adjustable":true,"GlobalQuota":false,"QuotaAppliedAtLevel":"ACCOUNT"}}',
            "x-amzn-RequestId: e9b0a6c4-0000-4000-8000-1234567890aa\r\n",
        )
    )


def _mk_err() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _answer(
            400,
            "Bad Request",
            '{"__type":"NoSuchResourceException","Message":"The requested resource does not exist."}',
            "x-amzn-RequestId: e9b0a6c4-0000-4000-8000-1234567890ab\r\n",
        )
    )


def _mk_canary() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _answer(
            400,
            "Bad Request",
            '{"__type":"IllegalArgumentException","Message":"The quota code is not valid.","Detail":"leak-canary"}',
            "x-amzn-RequestId: e9b0a6c4-0000-4000-8000-1234567890ac\r\n",
        )
    )


def _client[C: Connector](
    mk: def () raises thin -> C,
) raises -> ServiceQuotasClient[C, StaticCredsSource]:
    var config = ServiceQuotasEndpointConfig()
    config.endpoint = Optional[String](String("http://127.0.0.1:4566"))
    return ServiceQuotasClient[C, StaticCredsSource](
        mk,
        HttpClientConfig.defaults(),
        StaticCredsSource(
            AwsCredential(
                String("AKIDEXAMPLE"),
                String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"),
                String(""),
            )
        ),
        String("us-east-1"),
        config^,
    )


def _on_demand() -> ServiceQuotasGetServiceQuotaRequest:
    return ServiceQuotasGetServiceQuotaRequest(String("ec2"), String("L-1216C47A"))


def test_get_service_quota() raises:
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var client = _client(_mk_ok)
    var out = client.get_service_quota[_Rt](_on_demand(), rt.reactor())
    var q = out.quota.value().copy()
    assert_equal(q.service_code.value(), "ec2")
    assert_equal(q.quota_code.value(), "L-1216C47A")
    assert_equal(q.value.value(), 256.0)
    assert_equal(q.quota_applied_at_level.value(), "ACCOUNT")


def test_an_error_is_raised_under_its_code() raises:
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var client = _client(_mk_err)
    with assert_raises(
        contains="ServiceQuotas.GetServiceQuota failed: HTTP 400 NoSuchResourceException The requested resource does not exist."
    ):
        _ = client.get_service_quota[_Rt](_on_demand(), rt.reactor())


def test_an_error_does_not_carry_the_body() raises:
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var client = _client(_mk_canary)
    var text = String("")
    try:
        _ = client.get_service_quota[_Rt](_on_demand(), rt.reactor())
    except e:
        text = String(e)
    assert_true(
        text.find("GetServiceQuota failed: HTTP 400 IllegalArgumentException The quota code is not valid.").or_else(-1) >= 0,
        text,
    )
    assert_true(text.find("leak-canary").or_else(-1) < 0, text)
    assert_true(text.find("Detail").or_else(-1) < 0, text)


def test_an_empty_code_is_refused_before_a_send() raises:
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var client = _client(_mk_ok)
    with assert_raises(contains="QuotaCode: the model states min length 1"):
        _ = client.get_service_quota[_Rt](ServiceQuotasGetServiceQuotaRequest(String("ec2"), String("")), rt.reactor())


def _mk_echo() raises -> AwsEchoConnector:
    return AwsEchoConnector.json()


def test_get_service_quota_on_the_wire() raises:
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var client = _client(_mk_echo)
    var wire = String("")
    try:
        _ = client.get_service_quota[_Rt](_on_demand(), rt.reactor())
    except e:
        var text = String(e)
        var marker = String("GetServiceQuota failed: HTTP 400 ") + AWS_ECHO_CODE + " "
        var at = text.find(marker).or_else(-1)
        assert_true(at >= 0, text)
        wire = String(text[byte = at + marker.byte_length() : text.byte_length()]).lower()
    assert_true(wire.startswith("post / http/1.1 | "), wire)
    for want in [
        "host: 127.0.0.1:4566",
        "x-amz-target: servicequotasv20190624.getservicequota",
        "content-type: application/x-amz-json-1.1",
        "/us-east-1/servicequotas/aws4_request, signedheaders=",
    ]:
        assert_true(wire.find(want).or_else(-1) >= 0, String(want) + " is not in " + wire)
    # awsJson 1.1 sends no query-mode header: only SQS asks for one.
    assert_true(wire.find("x-amzn-query-mode").or_else(-1) < 0, wire)


struct _Clock(AwsClock, Movable):
    def __init__(out self):
        pass

    def now_unix_seconds(mut self) -> Int:
        return 1_790_812_800


struct _Recording(AwsHttpTransport, Movable, Deinitable):
    """Keeps each attempt's signed request, then sends it on."""

    var inner: AwsConnectorTransport[ScriptedConnector]
    var sent: List[CredentialHttpRequest]

    def __init__(out self, var c: ScriptedConnector) raises:
        self.inner = AwsConnectorTransport[ScriptedConnector](c^)
        self.sent = List[CredentialHttpRequest]()

    def send[RT: Runtime](mut self, req: CredentialHttpRequest, mut reactor: Reactor[RT.Sink]) raises -> HttpResult:
        self.sent.append(req.copy())
        return self.inner.send[RT](req, reactor)


def _loop() raises -> RetryLoop[ManualClock, RecordingSleeper, SplitMix64Rng]:
    return RetryLoop[ManualClock, RecordingSleeper, SplitMix64Rng](
        aws_standard_retry_policy(), ManualClock(), RecordingSleeper(), SplitMix64Rng(7)
    )


def test_too_many_requests_is_resent_after_one_backoff() raises:
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var c = ScriptedConnector.with_stream(
        _answer(
            400,
            "Bad Request",
            '{"__type":"TooManyRequestsException","Message":"Too many requests."}',
            "x-amzn-RequestId: e9b0a6c4-0000-4000-8000-1234567890ad\r\n",
        )
    )
    c.arm_next(
        _answer(
            200,
            "OK",
            '{"Quota":{"QuotaCode":"L-1216C47A","Value":256.0}}',
            "",
        )
    )
    var t = _Recording(c^)
    var clock = _Clock()
    var loop = _loop()
    var quota = AwsRetryQuota()
    var client = _client(_mk_ok)
    var res = client.get_service_quota_with[_Rt](_on_demand(), t, clock, loop, quota, rt.reactor())
    assert_equal(res.status, 200)
    var out = parse_get_service_quota_response(res^.into_response())
    assert_equal(out.quota.value().value.value(), 256.0)
    assert_equal(len(t.sent), 2)
    # The resend is the same request, body and all, after one wait.
    assert_equal(t.sent[0].body_text(), '{"ServiceCode":"ec2","QuotaCode":"L-1216C47A"}')
    assert_equal(t.sent[1].body_text(), t.sent[0].body_text())
    assert_equal(len(loop.sleeper().slept), 1)


def test_access_denied_is_not_resent() raises:
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var t = _Recording(
        ScriptedConnector.with_stream(
            _answer(
                400,
                "Bad Request",
                '{"__type":"AccessDeniedException","Message":"Not authorized."}',
                "",
            )
        )
    )
    var clock = _Clock()
    var loop = _loop()
    var quota = AwsRetryQuota()
    var client = _client(_mk_ok)
    var res = client.get_service_quota_with[_Rt](_on_demand(), t, clock, loop, quota, rt.reactor())
    assert_equal(res.status, 400)
    assert_equal(len(t.sent), 1)
    assert_equal(len(loop.sleeper().slept), 0)


def test_region_is_the_region_the_client_was_built_with() raises:
    var client = _client(_mk_ok)
    assert_equal(client.region(), "us-east-1")


def test_the_credential_source_comes_back_out_of_the_client() raises:
    var client = _client(_mk_ok)
    var src = client^.into_creds_source()
    var cred = src.credentials()
    assert_equal(cred.access_key_id, "AKIDEXAMPLE")
    assert_equal(cred.secret_access_key, "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY")
    assert_equal(cred.session_token, "")
    # The same source signs for a second client, in another region.
    var again = ServiceQuotasClient[ScriptedConnector, StaticCredsSource](
        _mk_ok, HttpClientConfig.defaults(), src^, String("eu-west-1")
    )
    assert_equal(again.region(), "eu-west-1")
    var back = again^.into_creds_source()
    assert_equal(back.credentials().access_key_id, "AKIDEXAMPLE")


def main() raises:
    test_get_service_quota()
    test_an_error_is_raised_under_its_code()
    test_an_error_does_not_carry_the_body()
    test_an_empty_code_is_refused_before_a_send()
    test_get_service_quota_on_the_wire()
    test_too_many_requests_is_resent_after_one_backoff()
    test_access_denied_is_not_resent()
    test_region_is_the_region_the_client_was_built_with()
    test_the_credential_source_comes_back_out_of_the_client()
    print("OK")
