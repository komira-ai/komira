# The generated EC2 client (`EC2Client`) end to end over
# http_client and http_core's ScriptedConnector (no socket),
# sent to a custom endpoint: a DescribeInstances answered with its
# reservations, and a TerminateInstances answered with ec2's
# <Response><Errors><Error> document, raised under the error's code and
# message (a 400 naming no code botocore retries, so nothing is retried).
#
# Then the DescribeVpcs request as it reached the wire: the client is given
# aws_core's AwsEchoConnector, whose answer is an XML error naming the
# request head, so the row asserts the request line, the Host, the form
# Content-Type and the SigV4 scope, through the generated client.
#
# Then the verbs over their seams (`<verb>_with`: a transport that records
# each signed request and answers from a script, a fixed signing clock, a
# retry loop whose sleeper records):
#
# - RunInstances' ClientToken, the model's idempotency token. Left unset, the
#   client fills it with a fresh version 4 UUID once per call, as botocore's
#   generate_idempotent_uuid does, so a launch answered 503 and resent
#   carries the same token both times; a second call draws a new one. A
#   token the caller sets is sent as given, on every attempt.
# - RequestLimitExceeded, EC2's throttle (a 503 with the ec2Query error
#   document): a DescribeInstances answered with it is resent after one
#   backoff, and the second answer is returned.
# - Paging: the listing calls (DescribeInstanceTypes,
#   DescribeInstanceTypeOfferings, DescribeSpotPriceHistory,
#   DescribeCapacityBlockOfferings, DescribeCapacityReservations) answer a
#   page with a next token until the last page has none. A caller loop that
#   sets the request's NextToken from the result's next_token reads every
#   row of every page in order: the first send carries no token, each later
#   send carries the token the page before answered, and the request's other
#   parameters (MaxResults) are the same on every send. A page answered with
#   an empty set and no token ends the walk after one send; a throttled page
#   is resent after one backoff and the walk still reads every page.
# - PurchaseCapacityBlock, which has no idempotency token: the request
#   carries no ClientToken, the reservation is read from the answer, and a
#   refusal (400 InsufficientInstanceCapacity) is raised under its code.
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from aws_ec2.aws_ec2 import (
    EC2DescribeCapacityBlockOfferingsRequest,
    EC2DescribeCapacityReservationsRequest,
    EC2DescribeInstanceTypeOfferingsRequest,
    EC2DescribeInstanceTypesRequest,
    EC2DescribeInstancesRequest,
    EC2DescribeSpotPriceHistoryRequest,
    EC2DescribeVpcsRequest,
    EC2Client,
    EC2EndpointConfig,
    EC2PurchaseCapacityBlockRequest,
    EC2RunInstancesRequest,
    EC2TerminateInstancesRequest,
    parse_describe_capacity_block_offerings_response,
    parse_describe_capacity_reservations_response,
    parse_describe_instance_type_offerings_response,
    parse_describe_instance_types_response,
    parse_describe_instances_response,
    parse_describe_spot_price_history_response,
    parse_purchase_capacity_block_response,
    parse_run_instances_response,
)
from aws_core import (
    AWS_ECHO_CODE,
    AwsCredential,
    AwsEchoConnector,
    AwsHttpTransport,
    CredentialHttpRequest,
    FixedClock,
    HttpResult,
    StaticCredsSource,
    aws_standard_retry_policy,
)
from http_client.client import HttpClientConfig
from http_core.transport.io_stream import Connector
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from retry import ManualClock, NoBudget, RecordingSleeper, RetryLoop, SplitMix64Rng
from std.testing import assert_equal, assert_false, assert_raises, assert_true


comptime _Rt = BlockingRuntime[NoopSink]


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _answer(status: Int, reason: String, body: String) -> ScriptedStream:
    return ScriptedStream.from_read_script(
        _bytes(
            String("HTTP/1.1 ")
            + String(status)
            + " "
            + reason
            + "\r\nContent-Type: text/xml;charset=UTF-8\r\nContent-Length: "
            + String(body.byte_length())
            + "\r\nConnection: close\r\n"
            + "\r\n"
            + body
        )
    )


def _mk_found() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _answer(
            200,
            "OK",
            '<DescribeInstancesResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">'
            + "<requestId>r-1</requestId><reservationSet><item>"
            + "<reservationId>r-0a1b2c3d4e5f60718</reservationId><instancesSet><item>"
            + "<instanceId>i-0123456789abcdef0</instanceId>"
            + "<instanceState><code>16</code><name>running</name></instanceState>"
            + "</item></instancesSet></item></reservationSet></DescribeInstancesResponse>",
        )
    )


def _mk_missing() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _answer(
            400,
            "Bad Request",
            "<Response><Errors><Error><Code>InvalidInstanceID.NotFound</Code>"
            + "<Message>The instance ID 'i-0fedcba9876543210' does not exist</Message>"
            + "</Error></Errors><RequestID>5a2c9a5f-0000-4000-8000-1234567890aa</RequestID></Response>",
        )
    )


def _client[C: Connector](
    mk: def () raises thin -> C,
) raises -> EC2Client[C, StaticCredsSource]:
    var config = EC2EndpointConfig()
    config.endpoint = Optional[String](String("http://127.0.0.1:4566"))
    return EC2Client[C, StaticCredsSource](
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


def test_describe_instances() raises:
    var client = _client(_mk_found)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var out = client.describe_instances[_Rt](EC2DescribeInstancesRequest(), rt.reactor())
    var reservations = out.reservations.value().copy()
    assert_equal(len(reservations), 1)
    var instances = reservations[0].instances.value().copy()
    assert_equal(instances[0].instance_id.value(), "i-0123456789abcdef0")
    assert_equal(instances[0].state.value().name.value(), "running")


def test_a_missing_instance_is_raised_under_its_code() raises:
    var client = _client(_mk_missing)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var ids: List[String] = ["i-0fedcba9876543210"]
    with assert_raises(
        contains=(
            "EC2.TerminateInstances failed: HTTP 400 InvalidInstanceID.NotFound"
            " The instance ID 'i-0fedcba9876543210' does not exist"
        )
    ):
        _ = client.terminate_instances[_Rt](EC2TerminateInstancesRequest(ids^), rt.reactor())


def _mk_echo() raises -> AwsEchoConnector:
    return AwsEchoConnector.xml()


def test_describe_vpcs_on_the_wire() raises:
    var client = _client(_mk_echo)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var wire = String("")
    try:
        _ = client.describe_vpcs[_Rt](EC2DescribeVpcsRequest(), rt.reactor())
    except e:
        var text = String(e)
        var marker = String("DescribeVpcs failed: HTTP 400 ") + AWS_ECHO_CODE + " "
        var at = text.find(marker).or_else(-1)
        assert_true(at >= 0, text)
        wire = String(text[byte = at + marker.byte_length() : text.byte_length()]).lower()
    assert_true(wire.startswith("post / http/1.1 | "), wire)
    for want in [
        "host: 127.0.0.1:4566",
        "content-type: application/x-www-form-urlencoded; charset=utf-8",
        "/us-east-1/ec2/aws4_request, signedheaders=content-type;host;x-amz-date,",
    ]:
        assert_true(wire.find(want).or_else(-1) >= 0, String(want) + " is not in " + wire)


struct Script(AwsHttpTransport, Movable, Deinitable):
    """Records each signed request and answers it with the next scripted
    (status, body)."""

    var sent: List[CredentialHttpRequest]
    var statuses: List[Int]
    var bodies: List[String]

    def __init__(out self):
        self.sent = List[CredentialHttpRequest]()
        self.statuses = List[Int]()
        self.bodies = List[String]()

    def answer(mut self, status: Int, body: String):
        self.statuses.append(status)
        self.bodies.append(body)

    def send[RT: Runtime](mut self, req: CredentialHttpRequest, mut reactor: Reactor[RT.Sink]) raises -> HttpResult:
        _ = reactor
        var i = len(self.sent)
        self.sent.append(req.copy())
        if i >= len(self.statuses):
            raise Error("the script has no answer for send " + String(i + 1))
        return HttpResult(self.statuses[i], _bytes(self.bodies[i]))

    def form_value(self, i: Int, name: String) raises -> String:
        """The value of parameter `name` in send `i`'s form body, or "" when
        the body holds none."""
        var body = self.sent[i].body_text()
        var key = name + "="
        for part in body.split("&"):
            var p = String(part)
            if p.startswith(key):
                return String(p[byte = key.byte_length() : p.byte_length()])
        return String("")


comptime _UNAVAILABLE = (
    "<Response><Errors><Error><Code>Unavailable</Code>"
    "<Message>The server is overloaded.</Message></Error></Errors>"
    "<RequestID>r-503</RequestID></Response>"
)

comptime _THROTTLED = (
    "<Response><Errors><Error><Code>RequestLimitExceeded</Code>"
    "<Message>Request limit exceeded.</Message></Error></Errors>"
    "<RequestID>r-throttle</RequestID></Response>"
)

comptime _LAUNCHED = (
    '<RunInstancesResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">'
    "<requestId>r-1</requestId><reservationId>r-0a1b2c3d4e5f60718</reservationId>"
    "<ownerId>123456789012</ownerId><instancesSet><item>"
    "<instanceId>i-0123456789abcdef0</instanceId></item></instancesSet>"
    "</RunInstancesResponse>"
)

comptime _FOUND = (
    '<DescribeInstancesResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">'
    "<requestId>r-2</requestId><reservationSet/></DescribeInstancesResponse>"
)


def _loop() raises -> RetryLoop[ManualClock, RecordingSleeper, SplitMix64Rng]:
    return RetryLoop[ManualClock, RecordingSleeper, SplitMix64Rng](
        aws_standard_retry_policy(), ManualClock(), RecordingSleeper(), SplitMix64Rng(7)
    )


def _launch(
    mut client: EC2Client[ScriptedConnector, StaticCredsSource],
    input: EC2RunInstancesRequest,
    mut transport: Script,
    mut reactor: Reactor[NoopSink],
) raises:
    """One RunInstances call over `transport`, which must end in a launch."""
    # 2026-10-01T00:00:00Z.
    var clock = FixedClock(1790812800)
    var retry = _loop()
    var budget = NoBudget()
    var res = client.run_instances_with[_Rt](input, transport, clock, retry, budget, reactor)
    assert_equal(res.status, 200)
    var out = parse_run_instances_response(res^.into_response())
    assert_equal(out.reservation_id.value(), "r-0a1b2c3d4e5f60718")


def _is_uuid4(t: String) -> Bool:
    var b = t.as_bytes()
    if len(b) != 36:
        return False
    for i in range(36):
        var c = b[i]
        if i == 8 or i == 13 or i == 18 or i == 23:
            if c != 0x2D:
                return False
        elif not ((c >= 0x30 and c <= 0x39) or (c >= 0x61 and c <= 0x66)):
            return False
    return b[14] == 0x34 and (b[19] == 0x38 or b[19] == 0x39 or b[19] == 0x61 or b[19] == 0x62)


def test_an_unset_client_token_is_filled_once_per_call() raises:
    var client = _client(_mk_found)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var transport = Script()
    transport.answer(503, String(_UNAVAILABLE))
    transport.answer(200, String(_LAUNCHED))
    transport.answer(200, String(_LAUNCHED))
    var input = EC2RunInstancesRequest(Int32(1), Int32(1))
    input.set_image_id(String("ami-0abcdef1234567890"))
    _launch(client, input, transport, rt.reactor())
    assert_equal(len(transport.sent), 2)
    var token = transport.form_value(0, String("ClientToken"))
    assert_true(_is_uuid4(token), token)
    # The resend is the same launch: the same token, the same body.
    assert_equal(transport.form_value(1, String("ClientToken")), token)
    assert_equal(transport.sent[1].body_text(), transport.sent[0].body_text())
    # The caller's input is not changed, and a second call is a new launch.
    assert_false(Bool(input.client_token))
    _launch(client, input, transport, rt.reactor())
    assert_equal(len(transport.sent), 3)
    var second = transport.form_value(2, String("ClientToken"))
    assert_true(_is_uuid4(second), second)
    assert_true(second != token, second)


def test_a_client_token_the_caller_sets_is_sent_as_given() raises:
    var client = _client(_mk_found)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var transport = Script()
    transport.answer(503, String(_UNAVAILABLE))
    transport.answer(200, String(_LAUNCHED))
    var input = EC2RunInstancesRequest(Int32(1), Int32(1))
    input.set_client_token(String("launch-0001"))
    _launch(client, input, transport, rt.reactor())
    assert_equal(len(transport.sent), 2)
    assert_equal(transport.form_value(0, String("ClientToken")), "launch-0001")
    assert_equal(transport.form_value(1, String("ClientToken")), "launch-0001")


def test_a_throttled_call_is_resent_after_a_backoff() raises:
    var client = _client(_mk_found)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var transport = Script()
    transport.answer(503, String(_THROTTLED))
    transport.answer(200, String(_FOUND))
    # 2026-10-01T00:00:00Z.
    var clock = FixedClock(1790812800)
    var retry = _loop()
    var budget = NoBudget()
    var res = client.describe_instances_with[_Rt](
        EC2DescribeInstancesRequest(), transport, clock, retry, budget,
        rt.reactor(),
    )
    assert_equal(res.status, 200)
    _ = parse_describe_instances_response(res^.into_response())
    assert_equal(len(transport.sent), 2)
    assert_equal(len(retry.sleeper().slept), 1)


def _row(tag: String, value: String) -> String:
    return String("<item><") + tag + ">" + value + "</" + tag + "></item>"


def _page(root: String, set_name: String, rows: List[String], token: String) -> String:
    """One answer of a listing call: the rows in `set_name` (an empty element
    for none) and, when `token` is not empty, the token of the next page."""
    var body = String('<') + root + 'Response xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">'
    body += "<requestId>r-page</requestId>"
    if len(rows) == 0:
        body += "<" + set_name + "/>"
    else:
        body += "<" + set_name + ">"
        for i in range(len(rows)):
            body += rows[i]
        body += "</" + set_name + ">"
    if token != "":
        body += "<nextToken>" + token + "</nextToken>"
    body += "</" + root + "Response>"
    return body^


def _three_pages(root: String, set_name: String, tag: String, vals: List[String]) -> Script:
    """A script of three pages of two rows each (`vals`, in order): the first
    answers the token page-2, the second page-3, the third none."""
    var transport = Script()
    for p in range(3):
        var rows = List[String]()
        rows.append(_row(tag, vals[2 * p]))
        rows.append(_row(tag, vals[2 * p + 1]))
        var token = String("")
        if p < 2:
            token = String("page-") + String(p + 2)
        transport.answer(200, _page(root, set_name, rows, token))
    return transport^


def _check_walk(
    transport: Script,
    token_name: String,
    max_name: String,
    seen: List[String],
    want: List[String],
) raises:
    """Three sends: none carries a token on the first, each later one the
    token the page before answered, and MaxResults is the same on all."""
    assert_equal(len(transport.sent), 3)
    assert_equal(transport.form_value(0, token_name), "")
    assert_equal(transport.form_value(1, token_name), "page-2")
    assert_equal(transport.form_value(2, token_name), "page-3")
    for i in range(3):
        assert_equal(transport.form_value(i, max_name), "5")
    assert_equal(len(seen), len(want))
    for i in range(len(want)):
        assert_equal(seen[i], want[i])


def test_describe_instance_types_reads_every_page() raises:
    var client = _client(_mk_found)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var want: List[String] = ["m5.large", "m5.xlarge", "c6i.large", "c6i.xlarge", "r6i.large", "r6i.xlarge"]
    var transport = _three_pages(String("DescribeInstanceTypes"), String("instanceTypeSet"), String("instanceType"), want)
    # 2026-10-01T00:00:00Z.
    var clock = FixedClock(1790812800)
    var retry = _loop()
    var budget = NoBudget()
    var input = EC2DescribeInstanceTypesRequest()
    input.set_max_results(Int32(5))
    var seen = List[String]()
    while True:
        var res = client.describe_instance_types_with[_Rt](input, transport, clock, retry, budget, rt.reactor())
        assert_equal(res.status, 200)
        var out = parse_describe_instance_types_response(res^.into_response())
        var rows = out.instance_types.value().copy()
        for i in range(len(rows)):
            seen.append(rows[i].instance_type.value().copy())
        if not out.next_token:
            break
        input.set_next_token(out.next_token.value().copy())
    _check_walk(transport, String("NextToken"), String("MaxResults"), seen, want)


def test_describe_instance_type_offerings_reads_every_page() raises:
    var client = _client(_mk_found)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var want: List[String] = ["us-east-1a", "us-east-1b", "us-east-1c", "us-east-1d", "us-east-1e", "us-east-1f"]
    var transport = _three_pages(
        String("DescribeInstanceTypeOfferings"), String("instanceTypeOfferingSet"), String("location"), want
    )
    # 2026-10-01T00:00:00Z.
    var clock = FixedClock(1790812800)
    var retry = _loop()
    var budget = NoBudget()
    var input = EC2DescribeInstanceTypeOfferingsRequest()
    input.set_max_results(Int32(5))
    var seen = List[String]()
    while True:
        var res = client.describe_instance_type_offerings_with[_Rt](input, transport, clock, retry, budget, rt.reactor())
        assert_equal(res.status, 200)
        var out = parse_describe_instance_type_offerings_response(res^.into_response())
        var rows = out.instance_type_offerings.value().copy()
        for i in range(len(rows)):
            seen.append(rows[i].location.value().copy())
        if not out.next_token:
            break
        input.set_next_token(out.next_token.value().copy())
    _check_walk(transport, String("NextToken"), String("MaxResults"), seen, want)


def test_describe_spot_price_history_reads_every_page() raises:
    var client = _client(_mk_found)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var want: List[String] = ["0.0310", "0.0320", "0.0330", "0.0340", "0.0350", "0.0360"]
    var transport = _three_pages(String("DescribeSpotPriceHistory"), String("spotPriceHistorySet"), String("spotPrice"), want)
    # 2026-10-01T00:00:00Z.
    var clock = FixedClock(1790812800)
    var retry = _loop()
    var budget = NoBudget()
    var input = EC2DescribeSpotPriceHistoryRequest()
    input.set_max_results(Int32(5))
    var seen = List[String]()
    while True:
        var res = client.describe_spot_price_history_with[_Rt](input, transport, clock, retry, budget, rt.reactor())
        assert_equal(res.status, 200)
        var out = parse_describe_spot_price_history_response(res^.into_response())
        var rows = out.spot_price_history.value().copy()
        for i in range(len(rows)):
            seen.append(rows[i].spot_price.value().copy())
        if not out.next_token:
            break
        input.set_next_token(out.next_token.value().copy())
    _check_walk(transport, String("NextToken"), String("MaxResults"), seen, want)


def test_describe_capacity_block_offerings_reads_every_page() raises:
    var client = _client(_mk_found)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var want: List[String] = [
        "cbr-0123456789abcdef0",
        "cbr-0123456789abcdef1",
        "cbr-0123456789abcdef2",
        "cbr-0123456789abcdef3",
        "cbr-0123456789abcdef4",
        "cbr-0123456789abcdef5",
    ]
    var transport = _three_pages(
        String("DescribeCapacityBlockOfferings"),
        String("capacityBlockOfferingSet"),
        String("capacityBlockOfferingId"),
        want,
    )
    # 2026-10-01T00:00:00Z.
    var clock = FixedClock(1790812800)
    var retry = _loop()
    var budget = NoBudget()
    var input = EC2DescribeCapacityBlockOfferingsRequest(Int32(24))
    input.set_max_results(Int32(5))
    var seen = List[String]()
    while True:
        var res = client.describe_capacity_block_offerings_with[_Rt](input, transport, clock, retry, budget, rt.reactor())
        assert_equal(res.status, 200)
        var out = parse_describe_capacity_block_offerings_response(res^.into_response())
        var rows = out.capacity_block_offerings.value().copy()
        for i in range(len(rows)):
            seen.append(rows[i].capacity_block_offering_id.value().copy())
        if not out.next_token:
            break
        input.set_next_token(out.next_token.value().copy())
    _check_walk(transport, String("NextToken"), String("MaxResults"), seen, want)
    # The required duration is sent on every page.
    for i in range(3):
        assert_equal(transport.form_value(i, String("CapacityDurationHours")), "24")


def test_describe_capacity_reservations_reads_every_page() raises:
    var client = _client(_mk_found)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var want: List[String] = [
        "cr-0123456789abcdef0",
        "cr-0123456789abcdef1",
        "cr-0123456789abcdef2",
        "cr-0123456789abcdef3",
        "cr-0123456789abcdef4",
        "cr-0123456789abcdef5",
    ]
    var transport = _three_pages(
        String("DescribeCapacityReservations"), String("capacityReservationSet"), String("capacityReservationId"), want
    )
    # 2026-10-01T00:00:00Z.
    var clock = FixedClock(1790812800)
    var retry = _loop()
    var budget = NoBudget()
    var input = EC2DescribeCapacityReservationsRequest()
    input.set_max_results(Int32(5))
    var seen = List[String]()
    while True:
        var res = client.describe_capacity_reservations_with[_Rt](input, transport, clock, retry, budget, rt.reactor())
        assert_equal(res.status, 200)
        var out = parse_describe_capacity_reservations_response(res^.into_response())
        var rows = out.capacity_reservations.value().copy()
        for i in range(len(rows)):
            seen.append(rows[i].capacity_reservation_id.value().copy())
        if not out.next_token:
            break
        input.set_next_token(out.next_token.value().copy())
    _check_walk(transport, String("NextToken"), String("MaxResults"), seen, want)


def test_an_empty_page_without_a_token_ends_the_walk() raises:
    var client = _client(_mk_found)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var transport = Script()
    transport.answer(200, _page(String("DescribeInstanceTypes"), String("instanceTypeSet"), List[String](), String("")))
    # 2026-10-01T00:00:00Z.
    var clock = FixedClock(1790812800)
    var retry = _loop()
    var budget = NoBudget()
    var input = EC2DescribeInstanceTypesRequest()
    input.set_max_results(Int32(5))
    var rows = 0
    var pages = 0
    while True:
        var res = client.describe_instance_types_with[_Rt](input, transport, clock, retry, budget, rt.reactor())
        assert_equal(res.status, 200)
        var out = parse_describe_instance_types_response(res^.into_response())
        pages += 1
        rows += len(out.instance_types.value())
        if not out.next_token:
            break
        input.set_next_token(out.next_token.value().copy())
    assert_equal(pages, 1)
    assert_equal(rows, 0)
    assert_equal(len(transport.sent), 1)
    assert_equal(transport.form_value(0, String("NextToken")), "")


def test_an_empty_capacity_reservation_page_ends_the_walk() raises:
    var client = _client(_mk_found)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var transport = Script()
    transport.answer(
        200, _page(String("DescribeCapacityReservations"), String("capacityReservationSet"), List[String](), String(""))
    )
    # 2026-10-01T00:00:00Z.
    var clock = FixedClock(1790812800)
    var retry = _loop()
    var budget = NoBudget()
    var res = client.describe_capacity_reservations_with[_Rt](
        EC2DescribeCapacityReservationsRequest(), transport, clock, retry, budget,
        rt.reactor(),
    )
    assert_equal(res.status, 200)
    var out = parse_describe_capacity_reservations_response(res^.into_response())
    assert_false(Bool(out.next_token))
    assert_equal(len(out.capacity_reservations.value()), 0)
    assert_equal(len(transport.sent), 1)


def test_a_throttled_page_is_resent_and_the_walk_reads_every_page() raises:
    var client = _client(_mk_found)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var want: List[String] = ["0.0310", "0.0320", "0.0330", "0.0340", "0.0350", "0.0360"]
    var pages = _three_pages(String("DescribeSpotPriceHistory"), String("spotPriceHistorySet"), String("spotPrice"), want)
    # The second page is answered with the throttle first.
    var transport = Script()
    transport.answer(pages.statuses[0], pages.bodies[0])
    transport.answer(503, String(_THROTTLED))
    transport.answer(pages.statuses[1], pages.bodies[1])
    transport.answer(pages.statuses[2], pages.bodies[2])
    # 2026-10-01T00:00:00Z.
    var clock = FixedClock(1790812800)
    var retry = _loop()
    var budget = NoBudget()
    var input = EC2DescribeSpotPriceHistoryRequest()
    input.set_max_results(Int32(5))
    var seen = List[String]()
    while True:
        var res = client.describe_spot_price_history_with[_Rt](input, transport, clock, retry, budget, rt.reactor())
        assert_equal(res.status, 200)
        var out = parse_describe_spot_price_history_response(res^.into_response())
        var rows = out.spot_price_history.value().copy()
        for i in range(len(rows)):
            seen.append(rows[i].spot_price.value().copy())
        if not out.next_token:
            break
        input.set_next_token(out.next_token.value().copy())
    assert_equal(len(seen), len(want))
    for i in range(len(want)):
        assert_equal(seen[i], want[i])
    # Four sends: page 1, the throttled page 2, page 2 again, page 3.
    assert_equal(len(transport.sent), 4)
    assert_equal(transport.form_value(0, String("NextToken")), "")
    assert_equal(transport.form_value(1, String("NextToken")), "page-2")
    assert_equal(transport.form_value(2, String("NextToken")), "page-2")
    assert_equal(transport.sent[2].body_text(), transport.sent[1].body_text())
    assert_equal(transport.form_value(3, String("NextToken")), "page-3")
    assert_equal(len(retry.sleeper().slept), 1)


comptime _PURCHASED = (
    '<PurchaseCapacityBlockResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">'
    "<requestId>r-1</requestId><capacityReservation>"
    "<capacityReservationId>cr-0123456789abcdef0</capacityReservationId>"
    "<instanceType>p5.48xlarge</instanceType><availabilityZone>us-east-1a</availabilityZone>"
    "<state>payment-pending</state></capacityReservation>"
    "<capacityBlockSet><item><capacityBlockId>cb-0123456789abcdef0</capacityBlockId>"
    "<state>active</state></item></capacityBlockSet></PurchaseCapacityBlockResponse>"
)


def test_a_capacity_block_purchase_returns_the_reservation() raises:
    var client = _client(_mk_found)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    var transport = Script()
    transport.answer(200, String(_PURCHASED))
    # 2026-10-01T00:00:00Z.
    var clock = FixedClock(1790812800)
    var retry = _loop()
    var budget = NoBudget()
    var input = EC2PurchaseCapacityBlockRequest(String("cbr-0123456789abcdef0"), String("Windows"))
    var res = client.purchase_capacity_block_with[_Rt](input, transport, clock, retry, budget, rt.reactor())
    assert_equal(res.status, 200)
    var out = parse_purchase_capacity_block_response(res^.into_response())
    var reservation = out.capacity_reservation.value().copy()
    assert_equal(reservation.capacity_reservation_id.value(), "cr-0123456789abcdef0")
    assert_equal(reservation.state.value(), "payment-pending")
    var blocks = out.capacity_blocks.value().copy()
    assert_equal(len(blocks), 1)
    assert_equal(blocks[0].capacity_block_id.value(), "cb-0123456789abcdef0")
    assert_equal(len(transport.sent), 1)
    assert_equal(transport.form_value(0, String("CapacityBlockOfferingId")), "cbr-0123456789abcdef0")
    assert_equal(transport.form_value(0, String("InstancePlatform")), "Windows")
    # The operation has no idempotency token, so the client adds none.
    assert_equal(transport.form_value(0, String("ClientToken")), "")
    assert_false(transport.sent[0].body_text().find("ClientToken").or_else(-1) >= 0)


def _mk_no_capacity() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _answer(
            400,
            "Bad Request",
            "<Response><Errors><Error><Code>InsufficientInstanceCapacity</Code>"
            + "<Message>There is no capacity for the offering.</Message>"
            + "</Error></Errors><RequestID>5a2c9a5f-0000-4000-8000-1234567890bb</RequestID></Response>",
        )
    )


def test_a_refused_capacity_block_purchase_is_raised_under_its_code() raises:
    var client = _client(_mk_no_capacity)
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    with assert_raises(
        contains=(
            "EC2.PurchaseCapacityBlock failed: HTTP 400 InsufficientInstanceCapacity"
            " There is no capacity for the offering."
        )
    ):
        _ = client.purchase_capacity_block[_Rt](
            EC2PurchaseCapacityBlockRequest(String("cbr-0123456789abcdef0"), String("Windows")),
            rt.reactor(),
        )


def main() raises:
    test_describe_instances()
    test_a_missing_instance_is_raised_under_its_code()
    test_describe_vpcs_on_the_wire()
    test_an_unset_client_token_is_filled_once_per_call()
    test_a_client_token_the_caller_sets_is_sent_as_given()
    test_a_throttled_call_is_resent_after_a_backoff()
    test_describe_instance_types_reads_every_page()
    test_describe_instance_type_offerings_reads_every_page()
    test_describe_spot_price_history_reads_every_page()
    test_describe_capacity_block_offerings_reads_every_page()
    test_describe_capacity_reservations_reads_every_page()
    test_an_empty_page_without_a_token_ends_the_walk()
    test_an_empty_capacity_reservation_page_ends_the_walk()
    test_a_throttled_page_is_resent_and_the_walk_reads_every_page()
    test_a_capacity_block_purchase_returns_the_reservation()
    test_a_refused_capacity_block_purchase_is_raised_under_its_code()
    print("OK")
