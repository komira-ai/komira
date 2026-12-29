# gcp_monitoring

Reads a project's Cloud Monitoring metrics as metrics_reader's queries and
pages. `CloudMonitoringMetricsReader` is a reader for one project with
`MetricsReader`'s contract: it maps a `MetricsQuery` to Cloud Monitoring
`timeSeries.list` calls (a filter, an interval, an optional alignment and
reduction, a page size), sends each through the generated
gcp_monitoring_client `MetricServiceClient.list_time_series` with a bearer
token from a gcp_core token source, follows `nextPageToken` up to a page limit, and
merges a series continued on a later page into one. A non-2xx answer raises
through gcp_core's `gcp_status_error`, which never quotes the body.

It starts no runtime. `read[RT](query, reactor)` takes the caller's runtime
as `RT` and sends each call on the reactor the caller passes: a synchronous
program builds a `BlockingRuntime` and passes its reactor, and code on a
runtime's worker passes the reactor it was handed. Because
`MetricsReader.read` takes no reactor, the reader does not conform to that
trait and does not plug into metrics_reader's route.

The adapter under it is pure and public: `monitoring_filter` writes the
filter (values quoted, a label key that is not a plain identifier refused),
`list_time_series_request` builds the generated request and refuses what the
service would refuse (an empty filter, a bad project, a time before 1970, an
alignment period under 60 s, a reducer with no aligner, an aligner or reducer
the pinned protos do not declare, a page size outside 1 to 100000), and
`parse_time_series_list_response` reads a response body into series whose
points are oldest first.

It reads no environment: the project, the host, the connector, the token
source and the runtime are the caller's. It does not write metrics, and it
reads only numeric values (a distribution or string value is refused: ask for
an aggregation that reduces it).

## Examples

The filter for a metric and two label conditions. A label named
`resource.<k>` selects the monitored resource's label; a value is quoted
with its `"` and `\` escaped, and a key that could extend the filter is
refused:

```mojo module
from std.testing import assert_equal, assert_raises
from gcp_monitoring import monitoring_filter
from metrics_reader import MetricsMatcher


def main() raises:
    var matchers = List[MetricsMatcher]()
    matchers.append(MetricsMatcher.eq(String("response_code"), String("200")))
    matchers.append(MetricsMatcher.neq(String("resource.service_name"), String('a"b')))
    assert_equal(
        monitoring_filter(String("run.googleapis.com/request_count"), matchers),
        String(
            'metric.type = "run.googleapis.com/request_count"'
            + ' AND metric.labels.response_code = "200"'
            + ' AND resource.labels.service_name != "a\\"b"'
        ),
    )

    var injected = List[MetricsMatcher]()
    injected.append(MetricsMatcher.eq(String('x" OR metric.type = "y'), String("1")))
    with assert_raises(contains="is not a plain identifier"):
        _ = monitoring_filter(String("m"), injected)
```

The request for one hour of a metric, summed per series over 5-minute
windows, and one the service would refuse:

```mojo module
from std.testing import assert_equal, assert_raises
from gcp_monitoring import TimeSeriesListRequest, list_time_series_request


comptime HOUR_NS = Int64(3600) * Int64(1_000_000_000)


def main() raises:
    var start = Int64(1789207200) * Int64(1_000_000_000)  # 2026-09-12T10:00:00Z

    var request = list_time_series_request(
        TimeSeriesListRequest(
            String("demo-project"),
            String('metric.type = "run.googleapis.com/request_count"'),
            start,
            start + HOUR_NS,
            300,                  # alignment period, seconds
            String("ALIGN_SUM"),  # per-series aligner
            String(""),           # no cross-series reducer
            List[String](),       # so no group-by fields
            1000,                 # page size
            String(""),           # first page
        )
    )
    assert_equal(request.name, String("projects/demo-project"))
    assert_equal(request.interval.value().start_time.value().to_proto3_json(), String("2026-09-12T10:00:00Z"))
    assert_equal(request.aggregation.value().alignment_period.value().to_proto3_json(), String("300s"))
    assert_equal(request.view.json_name(), String("FULL"))
    assert_equal(request.page_size, Int32(1000))

    with assert_raises(contains="at least 60 s"):
        _ = list_time_series_request(
            TimeSeriesListRequest(
                String("demo-project"), String('metric.type = "m"'), start, start + HOUR_NS,
                30, String("ALIGN_SUM"), String(""), List[String](), 1000, String(""),
            )
        )
```

A response body, read. Points arrive newest first on the wire and come back
oldest first, with their times in UNIX epoch nanoseconds; an `int64Value` is
a JSON string and is read as a number:

```mojo module
from std.testing import assert_equal
from gcp_monitoring import parse_time_series_list_response


def main() raises:
    var page = parse_time_series_list_response(
        String(
            '{"timeSeries":[{"metric":{"type":"run.googleapis.com/request_count",'
            + '"labels":{"response_code":"200"}},'
            + '"resource":{"type":"cloud_run_revision","labels":{"service_name":"api"}},'
            + '"valueType":"INT64","points":['
            + '{"interval":{"endTime":"2026-09-12T10:02:00Z"},"value":{"int64Value":"7"}},'
            + '{"interval":{"endTime":"2026-09-12T10:01:00Z"},"value":{"int64Value":"42"}}]}],'
            + '"nextPageToken":"page-2"}'
        )
    )
    assert_equal(page.next_page_token, String("page-2"))
    assert_equal(len(page.series), 1)
    ref series = page.series[0]
    assert_equal(series.metric_type, String("run.googleapis.com/request_count"))
    assert_equal(series.metric_labels[0].key, String("response_code"))
    assert_equal(series.resource_labels[0].value, String("api"))
    assert_equal(len(series.points), 2)
    assert_equal(series.points[0].value, 42.0)  # oldest first
    assert_equal(series.points[1].value, 7.0)
    assert_equal(series.points[1].time_ns - series.points[0].time_ns, Int64(60) * Int64(1_000_000_000))
```

A read, on the reactor of the runtime the program built. The connector is
http_core's `ScriptedConnector`, which answers from a canned response; no
socket is opened:

```mojo module
from std.testing import assert_equal, assert_false
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_core import StaticTokenSource
from gcp_monitoring import CloudMonitoringMetricsReader
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from metrics_reader import MetricsAggregation, MetricsMatcher, MetricsQuery


comptime Runtime = BlockingRuntime[NoopSink]


def main() raises:
    var answer = String(
        '{"timeSeries":[{"metric":{"type":"run.googleapis.com/request_count",'
        + '"labels":{"response_code":"200"}},"resource":{"type":"cloud_run_revision"},'
        + '"valueType":"INT64","points":['
        + '{"interval":{"endTime":"2026-09-12T10:01:00Z"},"value":{"int64Value":"42"}}]}]}'
    )
    var reply_text = (
        String("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n")
        + "Content-Length: " + String(answer.byte_length())
        + "\r\nConnection: close\r\n\r\n" + answer
    )
    var reply = List[UInt8]()
    reply.extend(Span(reply_text.as_bytes()))
    var conn = ScriptedConnector()
    conn.arm(ScriptedStream.from_read_script(reply^))

    var reader = CloudMonitoringMetricsReader[ScriptedConnector, StaticTokenSource](
        HttpClient[ScriptedConnector].with_defaults(conn^),
        StaticTokenSource(String("a-token")),
        String("demo-project"),
    )
    reader.set_host(String("localhost"), 8085, plaintext=True)

    var start = Int64(1789207200) * Int64(1_000_000_000)  # 2026-09-12T10:00:00Z
    var query = MetricsQuery(
        start,
        start + Int64(120) * Int64(1_000_000_000),
        String("run.googleapis.com/request_count"),
        List[MetricsMatcher](),
        MetricsAggregation.sum(),
        60_000,          # step, ms
        List[String](),  # no group-by
        10,              # series limit
        100,             # point limit
    )
    assert_equal(reader.refusal(query), String(""))

    var rt = Runtime.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var page = reader.read[Runtime](query, reactor)
    assert_equal(len(page.series), 1)
    assert_false(page.truncated)
    assert_equal(page.series[0].label(String("response_code")).value(), String("200"))
    assert_equal(page.series[0].samples[0].value, 42.0)
```
