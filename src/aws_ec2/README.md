# aws_ec2

An Amazon EC2 client generated at build time from botocore's `ec2` service
model (ec2Query). EC2's model declares several hundred operations; this
package has the ones for an instance's, a spot request's and a security
group's lifecycle (`RunInstances`, `DescribeInstances`, `TerminateInstances`,
`DescribeSpotInstanceRequests`, `CancelSpotInstanceRequests`, `DescribeVpcs`,
`DescribeSubnets`, `CreateSecurityGroup`, `DescribeSecurityGroups`,
`AuthorizeSecurityGroupIngress`, `RevokeSecurityGroupIngress` and
`DeleteSecurityGroup`), and the ones for choosing and reserving capacity: the
instance type catalog and where each type is offered
(`DescribeInstanceTypes`, `DescribeInstanceTypeOfferings`), spot price
history (`DescribeSpotPriceHistory`), Capacity Block offerings and their
purchase (`DescribeCapacityBlockOfferings`, `PurchaseCapacityBlock`) and
capacity reservations (`DescribeCapacityReservations`).

The listing calls page with `NextToken` and `MaxResults`: the result's
`next_token` is sent back as the next request's `NextToken` until a page has
none.

The module `aws_ec2.aws_ec2` has, for each operation, a
request struct (`EC2RunInstancesRequest`, ...), `build_<op>_request` (a POST
to `/` with a form body `Action=<Operation>&Version=2016-11-15&...`, lists
under their singular names from 1, as botocore's EC2 serializer writes
them), `parse_<op>_response` (the members of the XML root) and
`resolve_<op>_endpoint` (EC2's published endpoint ruleset, embedded in the
module, over an `EC2EndpointConfig`). `EC2Client[C, S]` puts them together:
each call resolves its endpoint, signs with SigV4 (signing name `ec2`) using
the credentials source `S`, sends over the `http_core` `Connector` `C`
it is given, retries as botocore's standard mode does (EC2's
`RequestLimitExceeded` throttle included), and returns the decoded result or
raises `EC2.<Operation> failed: HTTP <status> <code> <message>`. When a
`RunInstances` caller leaves `ClientToken` unset, the client fills it with a
fresh UUID once per call, so a retried launch does not launch twice. Each
call takes the caller's runtime type and its reactor:
`client.describe_instances[Rt](input, rt.reactor())`.

One departure from botocore: a 200 with an empty body parses as a result
with no members set. The package reads no environment variable and no
credential file.

## Examples

A `RunInstances` request: required counts in the constructor, lists written
under their singular names:

```mojo module
from std.testing import assert_equal
from aws_ec2.aws_ec2 import EC2RunInstancesRequest, EC2TerminateInstancesRequest, build_run_instances_request, build_terminate_instances_request


def main() raises:
    var input = EC2RunInstancesRequest(Int32(1), Int32(1))  # MaxCount, MinCount
    input.set_image_id(String("ami-0abcdef1234567890"))
    input.set_instance_type(String("t3.micro"))
    var groups: List[String] = ["sg-0aaa", "sg-0bbb"]
    input.set_security_group_ids(groups^)
    input.set_client_token(String("launch-0001"))
    var req = build_run_instances_request(input)
    assert_equal(req.method, "POST")
    assert_equal(req.uri, "/")
    assert_equal(req.header(String("Content-Type")), "application/x-www-form-urlencoded; charset=utf-8")
    assert_equal(
        req.body_text(),
        "Action=RunInstances&Version=2016-11-15"
        + "&ImageId=ami-0abcdef1234567890&InstanceType=t3.micro&MaxCount=1&MinCount=1"
        + "&SecurityGroupId.1=sg-0aaa&SecurityGroupId.2=sg-0bbb&ClientToken=launch-0001",
    )

    var ids: List[String] = ["i-0123456789abcdef0"]
    assert_equal(
        build_terminate_instances_request(EC2TerminateInstancesRequest(ids^)).body_text(),
        "Action=TerminateInstances&Version=2016-11-15&InstanceId.1=i-0123456789abcdef0",
    )
```

A paged listing: `DescribeInstanceTypes` answered in two pages. The first
page names a `next_token`, which goes into the next request, and the second
has none, so the walk ends:

```mojo module
from std.testing import assert_equal
from aws_core import AwsResponse
from aws_ec2.aws_ec2 import (
    EC2DescribeInstanceTypesRequest,
    build_describe_instance_types_request,
    parse_describe_instance_types_response,
)


def main() raises:
    var input = EC2DescribeInstanceTypesRequest()
    input.set_max_results(Int32(5))
    assert_equal(
        build_describe_instance_types_request(input).body_text(),
        "Action=DescribeInstanceTypes&Version=2016-11-15&MaxResults=5",
    )

    var first = parse_describe_instance_types_response(
        AwsResponse.of_text(
            200,
            String(
                '<DescribeInstanceTypesResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">'
                + "<requestId>r-1</requestId><instanceTypeSet><item>"
                + "<instanceType>m5.large</instanceType></item></instanceTypeSet>"
                + "<nextToken>page-2</nextToken></DescribeInstanceTypesResponse>"
            ),
        )
    )
    var first_rows = first.instance_types.value().copy()
    assert_equal(first_rows[0].instance_type.value(), "m5.large")
    assert_equal(first.next_token.value(), "page-2")

    input.set_next_token(first.next_token.value().copy())
    assert_equal(
        build_describe_instance_types_request(input).body_text(),
        "Action=DescribeInstanceTypes&Version=2016-11-15&MaxResults=5&NextToken=page-2",
    )

    var second = parse_describe_instance_types_response(
        AwsResponse.of_text(
            200,
            String(
                '<DescribeInstanceTypesResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">'
                + "<requestId>r-2</requestId><instanceTypeSet><item>"
                + "<instanceType>m5.xlarge</instanceType></item></instanceTypeSet>"
                + "</DescribeInstanceTypesResponse>"
            ),
        )
    )
    var second_rows = second.instance_types.value().copy()
    assert_equal(second_rows[0].instance_type.value(), "m5.xlarge")
    assert_equal(Bool(second.next_token), False)
```

A Capacity Block bought from an offering (`PurchaseCapacityBlock` has no
client token, so a caller checks `DescribeCapacityReservations` before it
buys again), and the reservation it answers with:

```mojo module
from std.testing import assert_equal
from aws_core import AwsResponse
from aws_ec2.aws_ec2 import EC2PurchaseCapacityBlockRequest, build_purchase_capacity_block_request, parse_describe_capacity_reservations_response, parse_purchase_capacity_block_response


def main() raises:
    var buy = EC2PurchaseCapacityBlockRequest(String("cbr-0123456789abcdef0"), String("Linux/UNIX"))
    assert_equal(
        build_purchase_capacity_block_request(buy).body_text(),
        "Action=PurchaseCapacityBlock&Version=2016-11-15"
        + "&CapacityBlockOfferingId=cbr-0123456789abcdef0&InstancePlatform=Linux%2FUNIX",
    )

    var bought = parse_purchase_capacity_block_response(
        AwsResponse.of_text(
            200,
            String(
                '<PurchaseCapacityBlockResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">'
                + "<requestId>r-1</requestId><capacityReservation>"
                + "<capacityReservationId>cr-0123456789abcdef0</capacityReservationId>"
                + "<instanceType>p5.48xlarge</instanceType><state>payment-pending</state>"
                + "<reservationType>capacity-block</reservationType>"
                + "</capacityReservation></PurchaseCapacityBlockResponse>"
            ),
        )
    )
    var reservation = bought.capacity_reservation.value().copy()
    assert_equal(reservation.capacity_reservation_id.value(), "cr-0123456789abcdef0")
    assert_equal(reservation.state.value(), "payment-pending")

    var listed = parse_describe_capacity_reservations_response(
        AwsResponse.of_text(
            200,
            String(
                '<DescribeCapacityReservationsResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">'
                + "<requestId>r-2</requestId><capacityReservationSet><item>"
                + "<capacityReservationId>cr-0123456789abcdef0</capacityReservationId><state>active</state>"
                + "</item></capacityReservationSet></DescribeCapacityReservationsResponse>"
            ),
        )
    )
    assert_equal(listed.capacity_reservations.value()[0].state.value(), "active")
    assert_equal(Bool(listed.next_token), False)
```

Where a call goes, from the endpoint ruleset:

```mojo module
from std.testing import assert_equal
from aws_ec2.aws_ec2 import EC2DescribeInstancesRequest, EC2EndpointConfig, aws_ec2_endpoint_rules, resolve_describe_instances_endpoint


def main() raises:
    var rules = aws_ec2_endpoint_rules()
    var input = EC2DescribeInstancesRequest()
    assert_equal(
        resolve_describe_instances_endpoint(rules, EC2EndpointConfig(String("us-west-2")), input).url,
        "https://ec2.us-west-2.amazonaws.com",
    )
    assert_equal(
        resolve_describe_instances_endpoint(rules, EC2EndpointConfig(String("cn-north-1")), input).url,
        "https://ec2.cn-north-1.amazonaws.com.cn",
    )
```

Reading answers: a `TerminateInstances` result decoded, and EC2's error
document read through `aws_core.aws_query_error`:

```mojo module
from std.testing import assert_equal
from aws_core import AwsResponse, aws_query_error
from aws_ec2.aws_ec2 import parse_terminate_instances_response


def main() raises:
    var out = parse_terminate_instances_response(
        AwsResponse.of_text(
            200,
            String(
                '<TerminateInstancesResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">'
                + "<requestId>r-1</requestId><instancesSet><item>"
                + "<instanceId>i-0123456789abcdef0</instanceId>"
                + "<currentState><code>32</code><name>shutting-down</name></currentState>"
                + "<previousState><code>16</code><name>running</name></previousState>"
                + "</item></instancesSet></TerminateInstancesResponse>"
            ),
        )
    )
    var changes = out.terminating_instances.value().copy()
    assert_equal(len(changes), 1)
    assert_equal(changes[0].instance_id.value(), "i-0123456789abcdef0")
    assert_equal(changes[0].current_state.value().code.value(), Int32(32))
    assert_equal(changes[0].previous_state.value().name.value(), "running")

    var e = aws_query_error(
        AwsResponse.of_text(
            400,
            String(
                "<Response><Errors><Error><Code>InvalidGroup.NotFound</Code>"
                + "<Message>The security group 'sg-0aaa' does not exist</Message></Error></Errors>"
                + "<RequestID>r-2</RequestID></Response>"
            ),
        )
    )
    assert_equal(e.code, "InvalidGroup.NotFound")
    assert_equal(e.request_id, "r-2")
```

The other listing requests: where an instance type is offered, the spot
price history of two types in one zone, the Capacity Block offerings of a
duration, and the capacity reservations in a state. Each list is written
under its singular name from 1, and a `NextToken` from the page before goes
on the request as it is:

```mojo module
from std.testing import assert_equal
from aws_ec2.aws_ec2 import (
    EC2DescribeCapacityBlockOfferingsRequest,
    EC2DescribeCapacityReservationsRequest,
    EC2DescribeInstanceTypeOfferingsRequest,
    EC2DescribeSpotPriceHistoryRequest,
    EC2Filter,
    build_describe_capacity_block_offerings_request,
    build_describe_capacity_reservations_request,
    build_describe_instance_type_offerings_request,
    build_describe_spot_price_history_request,
)


def main() raises:
    var offerings = EC2DescribeInstanceTypeOfferingsRequest()
    offerings.set_location_type(String("availability-zone"))
    var type_filter = EC2Filter()
    type_filter.set_name(String("instance-type"))
    var wanted: List[String] = ["g5.xlarge"]
    type_filter.set_values(wanted^)
    var type_filters = List[EC2Filter]()
    type_filters.append(type_filter^)
    offerings.set_filters(type_filters^)
    assert_equal(
        build_describe_instance_type_offerings_request(offerings).body_text(),
        "Action=DescribeInstanceTypeOfferings&Version=2016-11-15"
        + "&LocationType=availability-zone&Filter.1.Name=instance-type&Filter.1.Value.1=g5.xlarge",
    )

    var prices = EC2DescribeSpotPriceHistoryRequest()
    var types: List[String] = ["g5.xlarge", "m7i.large"]
    prices.set_instance_types(types^)
    prices.set_availability_zone(String("us-east-1a"))
    prices.set_max_results(Int32(50))
    assert_equal(
        build_describe_spot_price_history_request(prices).body_text(),
        "Action=DescribeSpotPriceHistory&Version=2016-11-15"
        + "&InstanceType.1=g5.xlarge&InstanceType.2=m7i.large&AvailabilityZone=us-east-1a&MaxResults=50",
    )

    assert_equal(
        build_describe_capacity_block_offerings_request(EC2DescribeCapacityBlockOfferingsRequest(Int32(24))).body_text(),
        "Action=DescribeCapacityBlockOfferings&Version=2016-11-15&CapacityDurationHours=24",
    )

    var reservations = EC2DescribeCapacityReservationsRequest()
    reservations.set_next_token(String("page-2"))
    reservations.set_max_results(Int32(5))
    var state_filter = EC2Filter()
    state_filter.set_name(String("state"))
    var states: List[String] = ["active"]
    state_filter.set_values(states^)
    var state_filters = List[EC2Filter]()
    state_filters.append(state_filter^)
    reservations.set_filters(state_filters^)
    assert_equal(
        build_describe_capacity_reservations_request(reservations).body_text(),
        "Action=DescribeCapacityReservations&Version=2016-11-15"
        + "&NextToken=page-2&MaxResults=5&Filter.1.Name=state&Filter.1.Value.1=active",
    )
```

The client end to end, with no socket: `http_core`'s
`ScriptedConnector` answers with canned HTTP responses, so each call is
built, resolved, signed, sent, and its answer decoded or raised, all in
memory. A real program passes a connector that dials the network instead.

```mojo module
from std.testing import assert_equal, assert_raises
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, StaticCredsSource
from aws_ec2.aws_ec2 import EC2Client, EC2DescribeInstancesRequest, EC2EndpointConfig, EC2TerminateInstancesRequest
from http_client.client import HttpClientConfig
from http_core.transport.scripted import ScriptedConnector, ScriptedStream


comptime Rt = BlockingRuntime[NoopSink]


def _answer(status: Int, reason: String, body: String) -> ScriptedStream:
    var text = (
        String("HTTP/1.1 ") + String(status) + " " + reason
        + "\r\nContent-Type: text/xml;charset=UTF-8\r\nContent-Length: "
        + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n" + body
    )
    var raw = List[UInt8]()
    raw.extend(Span(text.as_bytes()))
    return ScriptedStream.from_read_script(raw^)


def _running_answer() raises -> ScriptedConnector:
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


def _missing_answer() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(
        _answer(
            400,
            "Bad Request",
            "<Response><Errors><Error><Code>InvalidInstanceID.NotFound</Code>"
            + "<Message>The instance ID 'i-0fedcba9876543210' does not exist</Message>"
            + "</Error></Errors><RequestID>r-2</RequestID></Response>",
        )
    )


def _ec2(mk: def () raises thin -> ScriptedConnector) raises -> EC2Client[ScriptedConnector, StaticCredsSource]:
    # A custom endpoint: the scripted connector is plain HTTP and dials nothing.
    var config = EC2EndpointConfig()
    config.endpoint = Optional[String](String("http://127.0.0.1:4566"))
    return EC2Client[ScriptedConnector, StaticCredsSource](
        mk,
        HttpClientConfig.defaults(),
        StaticCredsSource(AwsCredential(String("AKIDEXAMPLE"), String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"), String(""))),
        String("us-east-1"),
        config^,
    )


def main() raises:
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    var client = _ec2(_running_answer)
    var out = client.describe_instances[Rt](EC2DescribeInstancesRequest(), rt.reactor())
    var instances = out.reservations.value()[0].instances.value().copy()
    assert_equal(instances[0].instance_id.value(), "i-0123456789abcdef0")
    assert_equal(instances[0].state.value().name.value(), "running")

    var missing = _ec2(_missing_answer)
    var ids: List[String] = ["i-0fedcba9876543210"]
    with assert_raises(contains="EC2.TerminateInstances failed: HTTP 400 InvalidInstanceID.NotFound"):
        _ = missing.terminate_instances[Rt](EC2TerminateInstancesRequest(ids^), rt.reactor())
```
