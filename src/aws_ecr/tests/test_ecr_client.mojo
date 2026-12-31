# The generated Amazon ECR client (`ECRClient`) end to end over
# http_client and http_core's ScriptedConnector (no socket): a
# GetAuthorizationToken answered, and a DescribeRepositories naming a
# repository that does not exist, raised under its code with the service's
# message. The error is a 400 naming no code botocore retries, so nothing is
# retried.
#
# Then the CreateRepository request as it reached the wire: the client is
# given aws_core's AwsEchoConnector, whose answer is an awsJson error
# naming the request head, so the row asserts the request line, the Host the
# endpoint ruleset resolved, the awsJson target and content type and the
# SigV4 scope, through the generated client.
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_ecr.aws_ecr import (
    ECRCreateRepositoryRequest,
    ECRDescribeRepositoriesRequest,
    ECRClient,
    ECREndpointConfig,
    ECRGetAuthorizationTokenRequest,
)
from aws_core import (
    AWS_ECHO_CODE,
    AwsCredential,
    AwsEchoConnector,
    StaticCredsSource,
)
from http_client.client import HttpClientConfig
from http_core.transport.io_stream import Connector
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from std.testing import assert_equal, assert_raises, assert_true

comptime _Rt = BlockingRuntime[NoopSink]


def _named(name: String) -> ECRDescribeRepositoriesRequest:
    var r = ECRDescribeRepositoriesRequest()
    var names: List[String] = [name]
    r.set_repository_names(names^)
    return r^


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
            '{"authorizationData":[{"authorizationToken":"QVdTOnRva2Vu","expiresAt":1790856000.0,"proxyEndpoint":"https://000000000000.dkr.ecr.us-east-1.amazonaws.com"}]}',
            "x-amzn-RequestId: e9b0a6c4-0000-4000-8000-1234567890aa\r\n",
        )
    )


def _mk_err() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _answer(
            400,
            "Bad Request",
            "{\"__type\":\"RepositoryNotFoundException\",\"message\":\"The repository with name 'gone' does not exist in the registry with id '000000000000'\"}",
            "x-amzn-RequestId: e9b0a6c4-0000-4000-8000-1234567890ab\r\n",
        )
    )


def _client[C: Connector](
    mk: def () raises thin -> C,
) raises -> ECRClient[C, StaticCredsSource]:
    var config = ECREndpointConfig()
    config.endpoint = Optional[String](String("http://127.0.0.1:4566"))
    return ECRClient[C, StaticCredsSource](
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


def test_get_authorization_token() raises:
    var client = _client(_mk_ok)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var out = client.get_authorization_token[_Rt](ECRGetAuthorizationTokenRequest(), rt.reactor())
    var data = out.authorization_data.value().copy()
    assert_equal(len(data), 1)
    assert_equal(data[0].authorization_token.value(), "QVdTOnRva2Vu")
    assert_equal(data[0].expires_at.value(), 1790856000.0)


def test_an_error_is_raised_under_its_code() raises:
    var client = _client(_mk_err)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    with assert_raises(contains="ECR.DescribeRepositories failed: HTTP 400 RepositoryNotFoundException The repository with name 'gone' does not exist"):
        _ = client.describe_repositories[_Rt](_named(String("gone")), rt.reactor())


def _mk_echo() raises -> AwsEchoConnector:
    return AwsEchoConnector.json()


def test_create_repository_on_the_wire() raises:
    var client = _client(_mk_echo)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var wire = String("")
    try:
        _ = client.create_repository[_Rt](ECRCreateRepositoryRequest(String("jobs")), rt.reactor())
    except e:
        var text = String(e)
        var marker = String("CreateRepository failed: HTTP 400 ") + AWS_ECHO_CODE + " "
        var at = text.find(marker).or_else(-1)
        assert_true(at >= 0, text)
        wire = String(text[byte = at + marker.byte_length() : text.byte_length()]).lower()
    assert_true(wire.startswith("post / http/1.1 | "), wire)
    for want in [
        "host: 127.0.0.1:4566",
        "x-amz-target: amazonec2containerregistry_v20150921.createrepository",
        "content-type: application/x-amz-json-1.1",
        "/us-east-1/ecr/aws4_request, signedheaders=",
    ]:
        assert_true(wire.find(want).or_else(-1) >= 0, String(want) + " is not in " + wire)
    # awsJson 1.1 sends no query-mode header: only SQS asks for one.
    assert_true(wire.find("x-amzn-query-mode").or_else(-1) < 0, wire)


def main() raises:
    test_get_authorization_token()
    test_an_error_is_raised_under_its_code()
    test_create_repository_on_the_wire()
    print("OK")
