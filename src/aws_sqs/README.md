# aws_sqs

An Amazon SQS client, generated at build time from botocore's pinned `sqs`
model (awsJson 1.0). The module `aws_sqs.aws_sqs` holds, for each
of the operations it carries (CreateQueue, GetQueueUrl, GetQueueAttributes,
SetQueueAttributes, SendMessage, ReceiveMessage, DeleteMessage, DeleteQueue):

- a request struct (`SQS<Operation>Request`) and its builder
  `build_<operation>_request`, which returns a aws_core `AwsRequest`;
- a response parser `parse_<operation>_response` over a aws_core
  `AwsResponse`;
- an endpoint resolver `resolve_<operation>_endpoint`, which runs the
  service's published endpoint ruleset (`aws_sqs_endpoint_rules()`)
  over an `SQSEndpointConfig`;
- `SQSClient`, which resolves each call's endpoint, signs it with SigV4
  (signing name `sqs`) and sends it over the http_core `Connector` it
  is given, retrying throttles, 5xx answers and failed sends as botocore's
  standard mode does. Every send and operation is generic over the caller's
  `Runtime` (`client.get_queue_url[Rt](input, reactor)`) and takes the
  caller's `Reactor[Rt.Sink]`.

SQS's other operations (the batch ones among them) are not generated. The
package reads no environment: the region, the endpoint, the credentials and
the transport are the caller's. Every request carries
`x-amzn-query-mode: true`, and an error's code is read from SQS's
`x-amzn-query-error` header (the legacy query code, such as
`AWS.SimpleQueueService.NonExistentQueue`), as botocore reports it.

## Examples

Build a long-poll ReceiveMessage request. Nothing is sent; the request is
plain data:

```mojo module
from std.testing import assert_equal, assert_true
from aws_sqs.aws_sqs import SQSReceiveMessageRequest, build_receive_message_request


def main() raises:
    var input = SQSReceiveMessageRequest(
        String("https://sqs.us-east-1.amazonaws.com/123456789012/jobs")
    )
    input.set_max_number_of_messages(Int32(10))
    input.set_wait_time_seconds(Int32(20))
    var req = build_receive_message_request(input)
    assert_equal(req.method, "POST")
    assert_equal(req.uri, "/")
    assert_equal(req.header(String("X-Amz-Target")), "AmazonSQS.ReceiveMessage")
    assert_equal(req.header(String("x-amzn-query-mode")), "true")
    assert_equal(
        req.body_text(),
        '{"QueueUrl":"https://sqs.us-east-1.amazonaws.com/123456789012/jobs",'
        + '"MaxNumberOfMessages":10,"WaitTimeSeconds":20}',
    )
```

Build a SendMessage request to a FIFO queue, with its message group and
deduplication ids. The body is a JSON string on the wire, escaped:

```mojo module
from std.testing import assert_equal
from aws_sqs.aws_sqs import SQSSendMessageRequest, build_send_message_request


def main() raises:
    var msg = SQSSendMessageRequest(
        String("https://sqs.us-east-1.amazonaws.com/123456789012/jobs.fifo"),
        String('{"job":42}'),
    )
    msg.set_message_group_id(String("builds"))
    msg.set_message_deduplication_id(String("job-42"))
    var sent = build_send_message_request(msg)
    assert_equal(sent.header(String("X-Amz-Target")), "AmazonSQS.SendMessage")
    assert_equal(
        sent.body_text(),
        '{"QueueUrl":"https://sqs.us-east-1.amazonaws.com/123456789012/jobs.fifo",'
        + '"MessageBody":"{\\"job\\":42}","MessageDeduplicationId":"job-42",'
        + '"MessageGroupId":"builds"}',
    )
```

Decode a ReceiveMessage answer, and read an error the way the client does
(the code from the `x-amzn-query-error` header, the modeled error shape from
the body):

```mojo module
from std.testing import assert_equal
from aws_core import AwsResponse, aws_json_error_info
from aws_sqs.aws_sqs import SQSQueueDoesNotExist, parse_receive_message_response
from json import parse_json_value


def main() raises:
    var out = parse_receive_message_response(
        AwsResponse.of_text(
            200,
            String(
                '{"Messages":[{"MessageId":"m-1","ReceiptHandle":"handle-1",'
                + '"Body":"hello"}]}'
            ),
        )
    )
    var msgs = out.messages.value().copy()
    assert_equal(len(msgs), 1)
    assert_equal(msgs[0].body.value(), "hello")
    assert_equal(msgs[0].receipt_handle.value(), "handle-1")

    var resp = AwsResponse.of_text(
        400,
        String(
            '{"__type":"com.amazonaws.sqs#QueueDoesNotExist",'
            + '"message":"The specified queue does not exist."}'
        ),
    )
    resp.add_header(
        String("x-amzn-query-error"),
        String("AWS.SimpleQueueService.NonExistentQueue;Sender"),
    )
    var info = aws_json_error_info(resp)
    assert_equal(info.code, "AWS.SimpleQueueService.NonExistentQueue")
    var err = SQSQueueDoesNotExist.from_aws_json(parse_json_value(resp.body_text()))
    assert_equal(err.message.value(), "The specified queue does not exist.")
```

Resolve the endpoint a call goes to, through the embedded ruleset:

```mojo module
from std.testing import assert_equal
from aws_sqs.aws_sqs import SQSEndpointConfig, SQSGetQueueUrlRequest, aws_sqs_endpoint_rules
from aws_sqs.aws_sqs import resolve_get_queue_url_endpoint


def main() raises:
    var rules = aws_sqs_endpoint_rules()
    var regional = resolve_get_queue_url_endpoint(
        rules, SQSEndpointConfig(String("eu-west-1")), SQSGetQueueUrlRequest(String("jobs"))
    )
    assert_equal(regional.url, "https://sqs.eu-west-1.amazonaws.com")
    var fips = SQSEndpointConfig(String("us-east-1"))
    fips.use_fips = Optional[Bool](True)
    assert_equal(
        resolve_get_queue_url_endpoint(rules, fips, SQSGetQueueUrlRequest(String("jobs"))).url,
        "https://sqs-fips.us-east-1.amazonaws.com",
    )
```

The client, given a connector. Here it is http_core's
`ScriptedConnector`, which answers from a canned HTTP response and opens no
socket; a real program passes a TCP or TLS connector instead. Each call takes
the caller's runtime type and its reactor; this program builds a
`BlockingRuntime` and passes `rt.reactor()`:

```mojo module
from std.testing import assert_equal
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, StaticCredsSource
from aws_sqs.aws_sqs import SQSClient, SQSEndpointConfig, SQSGetQueueUrlRequest
from http_client.client import HttpClientConfig
from http_core.transport.scripted import ScriptedConnector, ScriptedStream


def _sqs_answer() raises -> ScriptedConnector:
    var body = String('{"QueueUrl":"http://localhost:9324/000000000000/jobs"}')
    var wire = (
        String("HTTP/1.1 200 OK\r\nContent-Type: application/x-amz-json-1.0\r\n")
        + "Content-Length: " + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n" + body
    )
    var bytes = List[UInt8]()
    bytes.extend(Span(wire.as_bytes()))
    return ScriptedConnector.with_stream(ScriptedStream.from_read_script(bytes^))


comptime Rt = BlockingRuntime[NoopSink]


def main() raises:
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    var config = SQSEndpointConfig()
    config.endpoint = Optional[String](String("http://localhost:9324"))
    var client = SQSClient[ScriptedConnector, StaticCredsSource](
        _sqs_answer,
        HttpClientConfig.defaults(),
        StaticCredsSource(
            AwsCredential(String("AKIDEXAMPLE"), String("secret-example"), String(""))
        ),
        String("us-east-1"),
        config^,
    )
    var found = client.get_queue_url[Rt](SQSGetQueueUrlRequest(String("jobs")), rt.reactor())
    assert_equal(found.queue_url.value(), "http://localhost:9324/000000000000/jobs")
```

Send a message through the client. The scripted connector answers as SQS
does, with the new message's id and its body's MD5:

```mojo module
from std.testing import assert_equal
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, StaticCredsSource
from aws_sqs.aws_sqs import SQSClient, SQSEndpointConfig, SQSSendMessageRequest
from http_client.client import HttpClientConfig
from http_core.transport.scripted import ScriptedConnector, ScriptedStream


def _sent_answer() raises -> ScriptedConnector:
    var body = String(
        '{"MD5OfMessageBody":"5d41402abc4b2a76b9719d911017c592",'
        + '"MessageId":"0f8c8a3e-0000-4000-8000-000000000007"}'
    )
    var wire = (
        String("HTTP/1.1 200 OK\r\nContent-Type: application/x-amz-json-1.0\r\n")
        + "Content-Length: " + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n" + body
    )
    var bytes = List[UInt8]()
    bytes.extend(Span(wire.as_bytes()))
    return ScriptedConnector.with_stream(ScriptedStream.from_read_script(bytes^))


comptime Rt = BlockingRuntime[NoopSink]


def main() raises:
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    var dlq_config = SQSEndpointConfig()
    dlq_config.endpoint = Optional[String](String("http://localhost:9324"))
    var sender = SQSClient[ScriptedConnector, StaticCredsSource](
        _sent_answer,
        HttpClientConfig.defaults(),
        StaticCredsSource(
            AwsCredential(String("AKIDEXAMPLE"), String("secret-example"), String(""))
        ),
        String("us-east-1"),
        dlq_config^,
    )
    var sent_out = sender.send_message[Rt](
        SQSSendMessageRequest(String("http://localhost:9324/000000000000/jobs-dlq"), String("hello")),
        rt.reactor(),
    )
    assert_equal(sent_out.message_id.value(), "0f8c8a3e-0000-4000-8000-000000000007")
    assert_equal(sent_out.md5_of_message_body.value(), "5d41402abc4b2a76b9719d911017c592")
```
