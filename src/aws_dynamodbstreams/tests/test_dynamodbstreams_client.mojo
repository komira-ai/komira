# The generated DynamoDB Streams client
# (`DynamoDBStreamsClient`) end to end over
# http_client and http_core's ScriptedConnector (no socket): a
# GetShardIterator answered, and a GetRecords whose iterator has expired,
# raised under its code with the service's message. The error is a 400
# naming no code botocore retries, so nothing is retried.
#
# Then the DescribeStream request as it reached the wire: the client is
# given aws_core's AwsEchoConnector, whose answer is an awsJson error
# naming the request head, so the row asserts the request line, the Host the
# endpoint ruleset resolved, the awsJson target and content type and the
# SigV4 scope, through the generated client.
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_dynamodbstreams.aws_dynamodbstreams import (
    DynamoDBStreamsDescribeStreamInput,
    DynamoDBStreamsClient,
    DynamoDBStreamsEndpointConfig,
    DynamoDBStreamsGetRecordsInput,
    DynamoDBStreamsGetShardIteratorInput,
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

comptime _ARN = "arn:aws:dynamodb:us-east-1:123456789012:table/jobs/stream/2026-10-01T00:00:00.000"
comptime _SHARD = "shardId-00000001790812800000-0a1b2c3d"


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
            + "\r\nContent-Type: application/x-amz-json-1.0\r\nContent-Length: "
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
            '{"ShardIterator":"arn:aws:dynamodb:us-east-1:000000000000:iterator/AAAA"}',
            "x-amzn-RequestId: e9b0a6c4-0000-4000-8000-1234567890aa\r\n",
        )
    )


def _mk_err() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _answer(
            400,
            "Bad Request",
            '{"__type":"com.amazonaws.dynamodb.v20120810#ExpiredIteratorException","message":"Iterator expired"}',
            "x-amzn-RequestId: e9b0a6c4-0000-4000-8000-1234567890ab\r\n",
        )
    )


def _client[C: Connector](
    mk: def () raises thin -> C,
) raises -> DynamoDBStreamsClient[C, StaticCredsSource]:
    var config = DynamoDBStreamsEndpointConfig()
    config.endpoint = Optional[String](String("http://127.0.0.1:4566"))
    return DynamoDBStreamsClient[C, StaticCredsSource](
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


def test_get_shard_iterator() raises:
    var client = _client(_mk_ok)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var out = client.get_shard_iterator[_Rt](DynamoDBStreamsGetShardIteratorInput(String(_ARN), String(_SHARD), String("TRIM_HORIZON")), rt.reactor())
    assert_equal(out.shard_iterator.value(), "arn:aws:dynamodb:us-east-1:000000000000:iterator/AAAA")


def test_an_error_is_raised_under_its_code() raises:
    var client = _client(_mk_err)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    with assert_raises(contains="DynamoDBStreams.GetRecords failed: HTTP 400 ExpiredIteratorException Iterator expired"):
        _ = client.get_records[_Rt](DynamoDBStreamsGetRecordsInput(String("arn:aws:dynamodb:us-east-1:000000000000:iterator/OLD")), rt.reactor())


def _mk_echo() raises -> AwsEchoConnector:
    return AwsEchoConnector.json()


def test_describe_stream_on_the_wire() raises:
    var client = _client(_mk_echo)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var wire = String("")
    try:
        _ = client.describe_stream[_Rt](DynamoDBStreamsDescribeStreamInput(String(_ARN)), rt.reactor())
    except e:
        var text = String(e)
        var marker = String("DescribeStream failed: HTTP 400 ") + AWS_ECHO_CODE + " "
        var at = text.find(marker).or_else(-1)
        assert_true(at >= 0, text)
        wire = String(text[byte = at + marker.byte_length() : text.byte_length()]).lower()
    assert_true(wire.startswith("post / http/1.1 | "), wire)
    for want in [
        "host: 127.0.0.1:4566",
        "x-amz-target: dynamodbstreams_20120810.describestream",
        "content-type: application/x-amz-json-1.0",
        "/us-east-1/dynamodb/aws4_request, signedheaders=",
    ]:
        assert_true(wire.find(want).or_else(-1) >= 0, String(want) + " is not in " + wire)
    # awsJson 1.0 sends no query-mode header: only SQS asks for one.
    assert_true(wire.find("x-amzn-query-mode").or_else(-1) < 0, wire)


def main() raises:
    test_get_shard_iterator()
    test_an_error_is_raised_under_its_code()
    test_describe_stream_on_the_wire()
    print("OK")
