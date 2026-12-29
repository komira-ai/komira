# The requests aws_sqs builds, exactly: method, path, the awsJson
# 1.0 headers (X-Amz-Target `AmazonSQS.<Operation>`, Content-Type
# `application/x-amz-json-1.0`, and `x-amzn-query-mode: true`, which SQS's
# model asks for as an awsQueryCompatible service) and the body, members
# in the model's order and an unset member absent. One or more rows per
# operation, in the shapes the Amazon SQS API reference documents for its
# JSON protocol: a queue created with attributes and tags, a queue looked
# up by name (and in another account), its attributes read and set, a
# long-poll receive, a message deleted, a queue deleted, a message sent (to a
# FIFO queue with its group and deduplication ids, with only its body, and
# with a delay and attributes).
from aws_sqs.aws_sqs import (
    SQSQUEUE_ATTRIBUTE_NAME_ALL,
    SQSQUEUE_ATTRIBUTE_NAME_APPROXIMATE_NUMBER_OF_MESSAGES,
    SQS_CONTENT_TYPE,
    SQS_TARGET_PREFIX,
    SQSCreateQueueRequest,
    SQSDeleteMessageRequest,
    SQSDeleteQueueRequest,
    SQSGetQueueAttributesRequest,
    SQSGetQueueUrlRequest,
    SQSMessageAttributeValue,
    SQSMessageSystemAttributeValue,
    SQSReceiveMessageRequest,
    SQSSendMessageRequest,
    SQSSetQueueAttributesRequest,
    build_create_queue_request,
    build_delete_message_request,
    build_delete_queue_request,
    build_get_queue_attributes_request,
    build_get_queue_url_request,
    build_receive_message_request,
    build_send_message_request,
    build_set_queue_attributes_request,
)
from aws_core import AwsRequest
from json import parse_json_value
from std.testing import assert_equal, assert_false


comptime _QUEUE = "https://sqs.us-east-1.amazonaws.com/123456789012/jobs"


def _check_envelope(req: AwsRequest, op: String) raises:
    assert_equal(req.method, "POST")
    assert_equal(req.uri, "/")
    assert_equal(req.header(String("X-Amz-Target")), "AmazonSQS." + op)
    assert_equal(req.header(String("Content-Type")), "application/x-amz-json-1.0")
    assert_equal(req.header(String("x-amzn-query-mode")), "true")
    assert_equal(len(req.header_names), 3)


def test_wire_constants() raises:
    assert_equal(SQS_TARGET_PREFIX, "AmazonSQS")
    assert_equal(SQS_CONTENT_TYPE, "application/x-amz-json-1.0")


def test_create_queue() raises:
    var input = SQSCreateQueueRequest(String("jobs.fifo"))
    var attrs = Dict[String, String]()
    attrs["FifoQueue"] = String("true")
    attrs["VisibilityTimeout"] = String("60")
    attrs["RedrivePolicy"] = String(
        '{"deadLetterTargetArn":"arn:aws:sqs:us-east-1:123456789012:dlq.fifo",'
        + '"maxReceiveCount":"5"}'
    )
    input.set_attributes(attrs^)
    var tags = Dict[String, String]()
    tags["team"] = String("platform")
    input.set_tags(tags^)
    var req = build_create_queue_request(input)
    _check_envelope(req, String("CreateQueue"))
    # A map's entries in the caller's insertion order; a JSON string in an
    # attribute value is a string, escaped.
    assert_equal(
        req.body_text(),
        '{"QueueName":"jobs.fifo","Attributes":{"FifoQueue":"true",'
        + '"VisibilityTimeout":"60","RedrivePolicy":"{\\"deadLetterTargetArn\\":'
        + '\\"arn:aws:sqs:us-east-1:123456789012:dlq.fifo\\",\\"maxReceiveCount\\":'
        + '\\"5\\"}"},"tags":{"team":"platform"}}',
    )


def test_create_queue_name_only() raises:
    var req = build_create_queue_request(SQSCreateQueueRequest(String("jobs")))
    _check_envelope(req, String("CreateQueue"))
    assert_equal(req.body_text(), '{"QueueName":"jobs"}')


def test_get_queue_url() raises:
    var req = build_get_queue_url_request(SQSGetQueueUrlRequest(String("jobs")))
    _check_envelope(req, String("GetQueueUrl"))
    assert_equal(req.body_text(), '{"QueueName":"jobs"}')
    var other = SQSGetQueueUrlRequest(String("jobs"))
    other.set_queue_owner_aws_account_id(String("210987654321"))
    assert_equal(
        build_get_queue_url_request(other).body_text(),
        '{"QueueName":"jobs","QueueOwnerAWSAccountId":"210987654321"}',
    )


def test_get_queue_attributes() raises:
    var input = SQSGetQueueAttributesRequest(String(_QUEUE))
    var names: List[String] = [
        String(SQSQUEUE_ATTRIBUTE_NAME_APPROXIMATE_NUMBER_OF_MESSAGES),
        String("QueueArn"),
    ]
    input.set_attribute_names(names^)
    var req = build_get_queue_attributes_request(input)
    _check_envelope(req, String("GetQueueAttributes"))
    assert_equal(
        req.body_text(),
        '{"QueueUrl":"' + String(_QUEUE)
        + '","AttributeNames":["ApproximateNumberOfMessages","QueueArn"]}',
    )
    var all = SQSGetQueueAttributesRequest(String(_QUEUE))
    var all_names: List[String] = [String(SQSQUEUE_ATTRIBUTE_NAME_ALL)]
    all.set_attribute_names(all_names^)
    assert_equal(
        build_get_queue_attributes_request(all).body_text(),
        '{"QueueUrl":"' + String(_QUEUE) + '","AttributeNames":["All"]}',
    )


def test_set_queue_attributes() raises:
    var attrs = Dict[String, String]()
    attrs["MessageRetentionPeriod"] = String("1209600")
    var req = build_set_queue_attributes_request(
        SQSSetQueueAttributesRequest(String(_QUEUE), attrs^)
    )
    _check_envelope(req, String("SetQueueAttributes"))
    assert_equal(
        req.body_text(),
        '{"QueueUrl":"' + String(_QUEUE)
        + '","Attributes":{"MessageRetentionPeriod":"1209600"}}',
    )
    # A required map that is empty is still sent: presence is not emptiness.
    var none = build_set_queue_attributes_request(
        SQSSetQueueAttributesRequest(String(_QUEUE), Dict[String, String]())
    )
    assert_equal(none.body_text(), '{"QueueUrl":"' + String(_QUEUE) + '","Attributes":{}}')


def test_receive_message_long_poll() raises:
    var input = SQSReceiveMessageRequest(String(_QUEUE))
    var sys_names: List[String] = [String("ApproximateReceiveCount"), String("SentTimestamp")]
    input.set_message_system_attribute_names(sys_names^)
    var attr_names: List[String] = [String("All")]
    input.set_message_attribute_names(attr_names^)
    input.set_max_number_of_messages(Int32(10))
    input.set_visibility_timeout(Int32(30))
    input.set_wait_time_seconds(Int32(20))
    var req = build_receive_message_request(input)
    _check_envelope(req, String("ReceiveMessage"))
    assert_equal(
        req.body_text(),
        '{"QueueUrl":"' + String(_QUEUE)
        + '","MessageSystemAttributeNames":["ApproximateReceiveCount","SentTimestamp"],'
        + '"MessageAttributeNames":["All"],"MaxNumberOfMessages":10,'
        + '"VisibilityTimeout":30,"WaitTimeSeconds":20}',
    )


def test_receive_message_fifo_attempt() raises:
    var input = SQSReceiveMessageRequest(String(_QUEUE))
    input.set_receive_request_attempt_id(String("attempt-0001"))
    assert_equal(
        build_receive_message_request(input).body_text(),
        '{"QueueUrl":"' + String(_QUEUE) + '","ReceiveRequestAttemptId":"attempt-0001"}',
    )


def test_delete_message() raises:
    var req = build_delete_message_request(
        SQSDeleteMessageRequest(String(_QUEUE), String("AQEBexample+receipt/handle=="))
    )
    _check_envelope(req, String("DeleteMessage"))
    assert_equal(
        req.body_text(),
        '{"QueueUrl":"' + String(_QUEUE)
        + '","ReceiptHandle":"AQEBexample+receipt/handle=="}',
    )


def test_delete_queue() raises:
    var req = build_delete_queue_request(SQSDeleteQueueRequest(String(_QUEUE)))
    _check_envelope(req, String("DeleteQueue"))
    assert_equal(req.body_text(), '{"QueueUrl":"' + String(_QUEUE) + '"}')


def test_send_message_fifo() raises:
    var input = SQSSendMessageRequest(
        String(_QUEUE) + ".fifo", String('{"Records":[{"EventSource":"aws:sns"}]}')
    )
    input.set_message_deduplication_id(String("dedup-0001"))
    input.set_message_group_id(String("alarms"))
    var req = build_send_message_request(input)
    _check_envelope(req, String("SendMessage"))
    # The body is a JSON string, escaped; the ids follow it in the model's
    # order (deduplication id, then group id), not the order they were set.
    assert_equal(
        req.body_text(),
        '{"QueueUrl":"' + String(_QUEUE)
        + '.fifo","MessageBody":"{\\"Records\\":[{\\"EventSource\\":\\"aws:sns\\"}]}",'
        + '"MessageDeduplicationId":"dedup-0001","MessageGroupId":"alarms"}',
    )


def test_send_message_body_only() raises:
    # A dead letter to a standard queue: the body alone. A
    # newline, a tab and a non-ASCII byte in the body: the escapes JSON
    # needs, and UTF-8 copied as it is.
    var req = build_send_message_request(
        SQSSendMessageRequest(String(_QUEUE), String("line one\n\tcafé"))
    )
    _check_envelope(req, String("SendMessage"))
    assert_equal(
        req.body_text(),
        '{"QueueUrl":"' + String(_QUEUE) + '","MessageBody":"line one\\n\\tcafé"}',
    )


def test_send_message_delay_and_attributes() raises:
    var input = SQSSendMessageRequest(String(_QUEUE), String("hello"))
    input.set_delay_seconds(Int32(0))
    var attrs = Dict[String, SQSMessageAttributeValue]()
    var kind = SQSMessageAttributeValue(String("String"))
    kind.set_string_value(String("build"))
    attrs["kind"] = kind^
    var blob = SQSMessageAttributeValue(String("Binary"))
    var bytes: List[UInt8] = [UInt8(0), UInt8(1), UInt8(2), UInt8(255)]
    blob.set_binary_value(bytes^)
    attrs["blob"] = blob^
    input.set_message_attributes(attrs^)
    var sys = Dict[String, SQSMessageSystemAttributeValue]()
    var trace = SQSMessageSystemAttributeValue(String("String"))
    trace.set_string_value(String("Root=1-5759e988-bd862e3fe1be46a994272793"))
    sys["AWSTraceHeader"] = trace^
    input.set_message_system_attributes(sys^)
    var req = build_send_message_request(input)
    _check_envelope(req, String("SendMessage"))
    # A delay of zero is set, so it is sent; a Binary attribute is base64.
    assert_equal(
        req.body_text(),
        '{"QueueUrl":"' + String(_QUEUE) + '","MessageBody":"hello","DelaySeconds":0,'
        + '"MessageAttributes":{"kind":{"StringValue":"build","DataType":"String"},'
        + '"blob":{"BinaryValue":"AAEC/w==","DataType":"Binary"}},'
        + '"MessageSystemAttributes":{"AWSTraceHeader":{"StringValue":'
        + '"Root=1-5759e988-bd862e3fe1be46a994272793","DataType":"String"}}}',
    )


def _send_with_attributes() -> String:
    return (
        String('{"QueueUrl":"https://sqs.us-east-1.amazonaws.com/123456789012/jobs",')
        + '"MessageBody":"hello","DelaySeconds":5,'
        + '"MessageAttributes":{"kind":{"StringValue":"build","DataType":"String"}},'
        + '"MessageSystemAttributes":{"AWSTraceHeader":{"StringValue":'
        + '"Root=1-5759e988-bd862e3fe1be46a994272793","DataType":"String"}},'
        + '"MessageDeduplicationId":"dedup-0002","MessageGroupId":"alarms"}'
    )


def test_send_message_request_read_from_its_json() raises:
    # The request as a stand-in for SQS reads it off the wire: every member,
    # the nested system attribute included, and written back byte for byte.
    var got = SQSSendMessageRequest.from_aws_json(parse_json_value(_send_with_attributes()))
    assert_equal(got.queue_url, String(_QUEUE))
    assert_equal(got.message_body, "hello")
    assert_equal(Int(got.delay_seconds.value()), 5)
    var attrs = got.message_attributes.value().copy()
    assert_equal(len(attrs), 1)
    assert_equal(attrs["kind"].data_type, "String")
    assert_equal(attrs["kind"].string_value.value(), "build")
    var sys = got.message_system_attributes.value().copy()
    assert_equal(len(sys), 1)
    assert_equal(sys["AWSTraceHeader"].data_type, "String")
    assert_equal(
        sys["AWSTraceHeader"].string_value.value(), "Root=1-5759e988-bd862e3fe1be46a994272793"
    )
    assert_false(Bool(sys["AWSTraceHeader"].binary_value))
    assert_equal(got.message_deduplication_id.value(), "dedup-0002")
    assert_equal(got.message_group_id.value(), "alarms")
    assert_equal(got.to_aws_json().serialize(), _send_with_attributes())


def test_send_message_request_json_nulls_are_unset() raises:
    # An explicit null is no member: the optional members stay unset and the
    # request written back carries only the required two.
    var got = SQSSendMessageRequest.from_aws_json(
        parse_json_value(
            String(
                '{"QueueUrl":"q","MessageBody":"b","DelaySeconds":null,'
                + '"MessageSystemAttributes":null,"MessageGroupId":null}'
            )
        )
    )
    assert_false(Bool(got.delay_seconds))
    assert_false(Bool(got.message_system_attributes))
    assert_false(Bool(got.message_group_id))
    assert_equal(got.to_aws_json().serialize(), '{"QueueUrl":"q","MessageBody":"b"}')


def main() raises:
    test_wire_constants()
    test_create_queue()
    test_create_queue_name_only()
    test_get_queue_url()
    test_get_queue_attributes()
    test_set_queue_attributes()
    test_receive_message_long_poll()
    test_receive_message_fifo_attempt()
    test_delete_message()
    test_delete_queue()
    test_send_message_fifo()
    test_send_message_body_only()
    test_send_message_delay_and_attributes()
    test_send_message_request_read_from_its_json()
    test_send_message_request_json_nulls_are_unset()
    print("OK")
