# aws_metrics

Reads a workload's Amazon CloudWatch metrics as metrics_reader's queries and
pages. Hand-written, not generated: it sends one
operation, GetMetricData, over awsJson 1.0.

- `get_metric_data.mojo` is pure: `build_get_metric_data_body` writes the
  request body for one `CloudWatchMetricStat` (namespace, metric, dimensions,
  period, statistic) over a window, newest first; `parse_get_metric_data_response`
  decodes a page (`CloudWatchPage` of `CloudWatchResult`s and its
  `next_token`); `ecs_service_dimensions` turns an ECS service ARN into its
  `ClusterName` and `ServiceName` dimensions; `cloudwatch_period_ok` says
  whether GetMetricData accepts a period; `get_metric_data_error` turns a
  failed answer into an error.
- `CloudWatchMetricsReader` is a reader for one namespace and a fixed set of
  dimensions, with `MetricsReader`'s contract. It is not a `MetricsReader`:
  each `read[RT](q, reactor)` takes the caller's runtime type and its reactor,
  and the reader starts no runtime. It maps a `MetricsQuery` to GetMetricData, refuses what
  CloudWatch cannot answer (raw points, `group_by`, negated matchers, a step
  that is not an accepted period) before any call, follows `NextToken` up to
  a page limit, and signs (signing name `monitoring`) and sends each call
  through aws_core over the transport it is given.
  `cloudwatch_endpoint(region)` is the regional endpoint.

The builder refuses, rather than sends, a request the service would reject
or answer with the wrong numbers: an empty namespace, metric or statistic,
too many dimensions, an unaccepted period, an empty window, a point limit out
of range. A response whose timestamps and values differ in length is
refused. No FIPS endpoint is offered. The package reads no environment and
starts no runtime.

## Examples

The request body for an ECS service's average CPU, one-minute periods:

```mojo module
from std.testing import assert_equal, assert_false, assert_raises, assert_true
from aws_metrics import CloudWatchMetricStat, build_get_metric_data_body
from aws_metrics import ecs_service_dimensions


def main() raises:
    var stat = CloudWatchMetricStat(
        String("AWS/ECS"),
        String("CPUUtilization"),
        ecs_service_dimensions(String("arn:aws:ecs:us-east-1:111122223333:service/prod/api")),
        60,
        String("Average"),
    )
    var body = build_get_metric_data_body(stat, Int64(1789120800), Int64(1789207200), 1440, String(""))
    assert_equal(
        body,
        String(
            '{"StartTime":1789120800,"EndTime":1789207200,"MetricDataQueries":'
            + '[{"Id":"m1","MetricStat":{"Metric":{"Namespace":"AWS/ECS",'
            + '"MetricName":"CPUUtilization","Dimensions":[{"Name":"ClusterName",'
            + '"Value":"prod"},{"Name":"ServiceName","Value":"api"}]},"Period":60,'
            + '"Stat":"Average"},"ReturnData":true}],"ScanBy":"TimestampDescending",'
            + '"MaxDatapoints":1440}'
        ),
    )
```

What is refused before anything is sent:

```mojo module
from std.testing import assert_false, assert_raises, assert_true
from aws_metrics import CloudWatchMetricStat, build_get_metric_data_body, ecs_service_dimensions
from aws_metrics import CloudWatchDimension, cloudwatch_period_ok


def main() raises:
    assert_true(cloudwatch_period_ok(5))
    assert_true(cloudwatch_period_ok(300))
    assert_false(cloudwatch_period_ok(90))
    # A service ARN without its cluster would match that name in every cluster.
    with assert_raises(contains="without a cluster"):
        _ = ecs_service_dimensions(String("arn:aws:ecs:us-east-1:111122223333:service/api"))
    var bad = CloudWatchMetricStat(
        String("AWS/ECS"), String("CPUUtilization"), List[CloudWatchDimension](), 90, String("Sum")
    )
    with assert_raises(contains="a period of 90 s"):
        _ = build_get_metric_data_body(bad, Int64(0), Int64(60), 1, String(""))
```

Decode a page of results; a mismatched pair of arrays is refused:

```mojo module
from std.testing import assert_equal, assert_raises
from aws_metrics import parse_get_metric_data_response


def main() raises:
    var page = parse_get_metric_data_response(
        String(
            '{"MetricDataResults":[{"Id":"m1","Label":"CPUUtilization",'
            + '"Timestamps":[1789120860,1789120800],"Values":[42.5,40.0],'
            + '"StatusCode":"Complete"}],"NextToken":"next/1"}'
        )
    )
    assert_equal(page.next_token, "next/1")
    assert_equal(len(page.results), 1)
    assert_equal(page.results[0].status_code, "Complete")
    assert_equal(page.results[0].timestamps[0], Int64(1789120860))
    assert_equal(page.results[0].values[0], 42.5)
    with assert_raises(contains="has 2 timestamps and 1 values"):
        _ = parse_get_metric_data_response(
            String('{"MetricDataResults":[{"Id":"m1","Timestamps":[1,2],"Values":[3],"StatusCode":"Complete"}]}')
        )
```

The regional endpoint the reader is pointed at:

```mojo module
from std.testing import assert_equal
from aws_metrics import cloudwatch_endpoint


def main() raises:
    var endpoint = cloudwatch_endpoint(String("eu-west-1"))
    assert_equal(endpoint.url_for(String("/")), "https://monitoring.eu-west-1.amazonaws.com/")
```

One read, on the reactor of a runtime the program built, over a transport that
replays one answer (the newest period first, each stamped with its period's
start; the sample is stamped with its period's end):

```mojo module
from std.testing import assert_equal, assert_false
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from aws_core import (
    AwsCredential,
    AwsHttpTransport,
    CredentialHttpRequest,
    FixedClock,
    HttpResult,
    StaticCredsSource,
)
from aws_metrics import (
    CloudWatchMetricsReader,
    cloudwatch_endpoint,
    ecs_service_dimensions,
)
from metrics_reader import MetricsAggregation, MetricsMatcher, MetricsQuery

comptime Rt = BlockingRuntime[NoopSink]


struct OneAnswer(AwsHttpTransport, Movable, Deinitable):
    def __init__(out self):
        pass

    def send[
        RT: Runtime
    ](
        mut self, req: CredentialHttpRequest, mut reactor: Reactor[RT.Sink]
    ) raises -> HttpResult:
        _ = reactor
        var body = List[UInt8]()
        body.extend(
            Span(
                String(
                    '{"MetricDataResults":[{"Id":"m1","Label":"x",'
                    + '"Timestamps":[1789120800],"Values":[42.5],'
                    + '"StatusCode":"Complete"}]}'
                ).as_bytes()
            )
        )
        return HttpResult(200, body^)


def main() raises:
    var reader = CloudWatchMetricsReader[OneAnswer, FixedClock, StaticCredsSource](
        OneAnswer(),
        FixedClock(1789207200),
        StaticCredsSource(
            AwsCredential(String("AKIDEXAMPLE"), String("secret"), String(""))
        ),
        String("us-east-1"),
        cloudwatch_endpoint(String("us-east-1")),
        String("AWS/ECS"),
        ecs_service_dimensions(
            String("arn:aws:ecs:us-east-1:111122223333:service/prod/api")
        ),
    )
    var q = MetricsQuery(
        Int64(1789120800) * Int64(1_000_000_000),
        Int64(1789124399) * Int64(1_000_000_000),
        String("CPUUtilization"),
        List[MetricsMatcher](),
        MetricsAggregation.mean(),
        Int64(60_000),
        List[String](),
        10,
        1440,
    )
    assert_equal(reader.refusal(q), String(""))
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    var page = reader.read[Rt](q, rt.reactor())
    assert_false(page.truncated)
    assert_equal(len(page.series), 1)
    assert_equal(page.series[0].samples[0].time_ns, Int64(1789120860) * Int64(1_000_000_000))
    assert_equal(page.series[0].samples[0].value, 42.5)
```
