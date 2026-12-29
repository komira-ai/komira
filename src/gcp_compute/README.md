# gcp_compute

A REST/JSON client for the methods of Google Compute Engine v1 its callers
make, generated at build time from the pinned googleapis `compute.proto`. Each
`<Service>Client[C, T]` (`InstancesClient`, `ZoneOperationsClient`,
`NetworksClient`, `FirewallsClient`, `BackendServicesClient`, ...) sends
through http_client's `HttpClient` over the http_core
`Connector` it is given, takes each request's bearer token from a
gcp_core `GcpTokenSource`, and raises a non-2xx answer through
gcp_core's `gcp_status_error`. It reads no environment. Every client
starts at `compute.googleapis.com`; `set_rest_host` points it elsewhere.

What is generated: Instances Insert, Get and Delete; ZoneOperations Get and
Wait, RegionOperations and GlobalOperations Wait; Regions Get; Get, Insert
and Delete of Networks and Subnetworks; Firewalls Get, Insert, Patch and
Delete; and Get and Insert (Patch where the load balancer is repointed,
UrlMaps InvalidateCache) of GlobalAddresses, SslCertificates, BackendBuckets,
RegionNetworkEndpointGroups, BackendServices, UrlMaps, TargetHttpProxies,
TargetHttpsProxies and GlobalForwardingRules. And the listings: the
aggregated lists of Instances, MachineTypes and AcceleratorTypes, and the
Zones and Regions lists. Nothing else: no per-zone list, and no deletes of
the load-balancer resources.

A listing answers one page at a time: send the page's `next_page_token` back
as the request's `page_token` until it is absent or empty (gcp_core's
`PageCursor` keeps that loop). An aggregated list holds its items by scope
(`zones/<zone>`), each scope either the list or a `warning` in its place,
and names in `unreachables` the scopes the server could not reach. The
pinned `compute.proto` has no `returnPartialSuccess`, so the client cannot
ask for a partial answer: when a scope fails, the service answers the call
with its default, an error rather than the scopes it could read.

Writes answer Compute Engine's own `Operation` (not google.longrunning's):
its `status` is PENDING, RUNNING or DONE, and a failure is `error.errors`
inside a DONE operation, so DONE alone is not success. A write's optional
`requestId` (which makes a retry idempotent on the server) is sent only when
the caller sets it. A Patch sends only the fields set, so it cannot clear a
list. Compute answers errors in the older envelope with no `error.status`,
so the canonical code is the HTTP status's: a 409 for a resource that
already exists is ABORTED, and the raised text carries the envelope's
`reason` (`alreadyExists`).

Every client, request and message is in `gcp_compute.compute`.

## Examples

The examples send over http_core's `ScriptedConnector`, which answers
from a script and records what was written: no socket is opened and
`localhost` needs no name lookup. Inserting a VM sends the `Instance` as the
body, the project and zone in the path, and answers the zonal operation:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from std.memory import ArcPointer
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_compute.compute import InsertInstanceRequest, Instance, InstancesClient, Operation_Status, WaitZoneOperationRequest, ZoneOperationsClient
from gcp_core import CODE_ABORTED, StaticTokenSource, gcp_status_error_code
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from proto_codec.codec import decode_json_lenient


comptime Runtime = BlockingRuntime[NoopSink]
comptime Http = HttpClient[ScriptedConnector]


def http_answer(status: String, body: String) -> List[UInt8]:
    var text = (
        String("HTTP/1.1 ") + status + "\r\nContent-Type: application/json\r\n"
        + "Content-Length: " + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n" + body
    )
    var out = List[UInt8]()
    out.extend(Span(text.as_bytes()))
    return out^


def scripted_http(answer: List[UInt8], sent: ArcPointer[List[UInt8]]) raises -> Http:
    var stream = ScriptedStream.from_read_script_with_capture(answer.copy(), sent)
    return Http.with_defaults(ScriptedConnector.with_stream_tls(stream^))


def token() raises -> StaticTokenSource:
    return StaticTokenSource(String("test-access-token"))


def main() raises:
    var sent = ArcPointer[List[UInt8]](List[UInt8]())
    var c = InstancesClient[ScriptedConnector, StaticTokenSource](
        scripted_http(
            http_answer("200 OK", '{"name":"operation-1","operationType":"insert","status":"RUNNING"}'),
            sent,
        ),
        token(),
    )
    c.set_rest_host(String("localhost"))
    var rt = Runtime.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var vm = decode_json_lenient[Instance](
        String('{"name":"vm-1","machineType":"zones/us-central1-a/machineTypes/e2-small"}')
    )
    var op = c.insert[Runtime](
        InsertInstanceRequest(vm^, String("demo"), None, None, None, String("us-central1-a")),
        reactor,
    )
    var wire = String(unsafe_from_utf8=Span(sent[]))
    assert_true(wire.startswith(
        "POST /compute/v1/projects/demo/zones/us-central1-a/instances HTTP/1.1\r\n"
    ))
    assert_true("\r\nauthorization: Bearer test-access-token\r\n" in wire)
    assert_true('"name":"vm-1"' in wire)
    assert_false('"zone"' in wire)  # path fields are not repeated in the body
    assert_equal(op.name.value(), "operation-1")
    assert_true(op.status.value() == Operation_Status(Operation_Status.RUNNING))
```

Setting `requestId` (here with `sourceInstanceTemplate`) puts it in the
query; nothing fills one in for the caller:

```mojo module
from std.testing import assert_true
from std.memory import ArcPointer
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_compute.compute import InsertInstanceRequest, Instance, InstancesClient
from gcp_core import StaticTokenSource
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from proto_codec.codec import decode_json_lenient


comptime Runtime = BlockingRuntime[NoopSink]
comptime Http = HttpClient[ScriptedConnector]


def http_answer(status: String, body: String) -> List[UInt8]:
    var text = (
        String("HTTP/1.1 ") + status + "\r\nContent-Type: application/json\r\n"
        + "Content-Length: " + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n" + body
    )
    var out = List[UInt8]()
    out.extend(Span(text.as_bytes()))
    return out^


def scripted_http(answer: List[UInt8], sent: ArcPointer[List[UInt8]]) raises -> Http:
    var stream = ScriptedStream.from_read_script_with_capture(answer.copy(), sent)
    return Http.with_defaults(ScriptedConnector.with_stream_tls(stream^))


def token() raises -> StaticTokenSource:
    return StaticTokenSource(String("test-access-token"))


def main() raises:
    var sent = ArcPointer[List[UInt8]](List[UInt8]())
    var c = InstancesClient[ScriptedConnector, StaticTokenSource](
        scripted_http(http_answer("200 OK", '{"name":"operation-2","status":"PENDING"}'), sent),
        token(),
    )
    c.set_rest_host(String("localhost"))
    var rt = Runtime.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    _ = c.insert[Runtime](
        InsertInstanceRequest(
            decode_json_lenient[Instance](String('{"name":"vm-1"}')),
            String("demo"),
            String("4a1c6f0e-8a7e-4c55-9b61-0f2d1e3c5a7b"),
            String("global/instanceTemplates/worker"),
            None,
            String("us-central1-a"),
        ),
        reactor,
    )
    var wire = String(unsafe_from_utf8=Span(sent[]))
    assert_true(wire.startswith(
        "POST /compute/v1/projects/demo/zones/us-central1-a/instances"
        + "?requestId=4a1c6f0e-8a7e-4c55-9b61-0f2d1e3c5a7b"
        + "&sourceInstanceTemplate=global%2FinstanceTemplates%2Fworker HTTP/1.1\r\n"
    ))
```

Waiting on an operation: a write that failed comes back as a 200 whose
operation is DONE with `error` set, so the caller reads `error` after DONE:

```mojo module
from std.testing import assert_equal, assert_true
from std.memory import ArcPointer
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_compute.compute import Operation_Status, WaitZoneOperationRequest, ZoneOperationsClient
from gcp_core import StaticTokenSource
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream


comptime Runtime = BlockingRuntime[NoopSink]
comptime Http = HttpClient[ScriptedConnector]


def http_answer(status: String, body: String) -> List[UInt8]:
    var text = (
        String("HTTP/1.1 ") + status + "\r\nContent-Type: application/json\r\n"
        + "Content-Length: " + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n" + body
    )
    var out = List[UInt8]()
    out.extend(Span(text.as_bytes()))
    return out^


def scripted_http(answer: List[UInt8], sent: ArcPointer[List[UInt8]]) raises -> Http:
    var stream = ScriptedStream.from_read_script_with_capture(answer.copy(), sent)
    return Http.with_defaults(ScriptedConnector.with_stream_tls(stream^))


def token() raises -> StaticTokenSource:
    return StaticTokenSource(String("test-access-token"))


def main() raises:
    var sent = ArcPointer[List[UInt8]](List[UInt8]())
    var ops = ZoneOperationsClient[ScriptedConnector, StaticTokenSource](
        scripted_http(
            http_answer(
                "200 OK",
                '{"name":"operation-1","status":"DONE","httpErrorStatusCode":409,'
                + '"error":{"errors":[{"code":"RESOURCE_ALREADY_EXISTS",'
                + '"message":"The resource already exists"}]}}',
            ),
            sent,
        ),
        token(),
    )
    ops.set_rest_host(String("localhost"))
    var rt = Runtime.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var op = ops.wait[Runtime](
        WaitZoneOperationRequest(String("operation-1"), String("demo"), String("us-central1-a")),
        reactor,
    )
    var wire = String(unsafe_from_utf8=Span(sent[]))
    assert_true(wire.startswith(
        "POST /compute/v1/projects/demo/zones/us-central1-a/operations/operation-1/wait HTTP/1.1\r\n"
    ))
    assert_true(op.status.value() == Operation_Status(Operation_Status.DONE))
    assert_equal(op.http_error_status_code.value(), 409)
    assert_equal(op.error.value().errors[0].code.value(), "RESOURCE_ALREADY_EXISTS")
```

A non-2xx answer raises. Compute's older envelope names no status, so the
code comes from the HTTP status (409 is ABORTED) and the envelope's
`reason` tells "already exists" apart; no byte of the message is quoted:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from std.memory import ArcPointer
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_compute.compute import InsertInstanceRequest, Instance, InstancesClient
from gcp_core import CODE_ABORTED, StaticTokenSource, gcp_status_error_code
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from proto_codec.codec import decode_json_lenient


comptime Runtime = BlockingRuntime[NoopSink]
comptime Http = HttpClient[ScriptedConnector]


def http_answer(status: String, body: String) -> List[UInt8]:
    var text = (
        String("HTTP/1.1 ") + status + "\r\nContent-Type: application/json\r\n"
        + "Content-Length: " + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n" + body
    )
    var out = List[UInt8]()
    out.extend(Span(text.as_bytes()))
    return out^


def scripted_http(answer: List[UInt8], sent: ArcPointer[List[UInt8]]) raises -> Http:
    var stream = ScriptedStream.from_read_script_with_capture(answer.copy(), sent)
    return Http.with_defaults(ScriptedConnector.with_stream_tls(stream^))


def token() raises -> StaticTokenSource:
    return StaticTokenSource(String("test-access-token"))


def main() raises:
    var sent = ArcPointer[List[UInt8]](List[UInt8]())
    var c = InstancesClient[ScriptedConnector, StaticTokenSource](
        scripted_http(
            http_answer(
                "409 Conflict",
                '{"error":{"code":409,"message":"The resource secret-vm already exists",'
                + '"errors":[{"message":"The resource secret-vm already exists",'
                + '"domain":"global","reason":"alreadyExists"}]}}',
            ),
            sent,
        ),
        token(),
    )
    c.set_rest_host(String("localhost"))
    var rt = Runtime.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var raised = String()
    try:
        _ = c.insert[Runtime](
            InsertInstanceRequest(
                decode_json_lenient[Instance](String('{"name":"secret-vm"}')),
                String("demo"), None, None, None, String("us-central1-a"),
            ),
            reactor,
        )
    except e:
        raised = String(e)
    assert_true(raised.startswith("POST Insert: HTTP 409, ABORTED (code 10), reason alreadyExists, "))
    assert_false("secret-vm" in raised)
    assert_equal(gcp_status_error_code("POST", "Insert", raised), CODE_ABORTED)
```

Reading every page of an aggregated list: the machine types of a zone,
over two pages:

```mojo module
from std.testing import assert_equal
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_compute.compute import AggregatedListMachineTypesRequest, MachineTypesClient
from gcp_core import PageCursor, StaticTokenSource
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from proto_codec.codec import decode_json


comptime Runtime = BlockingRuntime[NoopSink]


def page_answer(body: String) -> List[UInt8]:
    var text = (
        String("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n")
        + "Content-Length: " + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n" + body
    )
    var out = List[UInt8]()
    out.extend(Span(text.as_bytes()))
    return out^


def main() raises:
    var connector = ScriptedConnector.with_stream_tls(ScriptedStream.from_read_script(page_answer(
        '{"items":{"zones/us-central1-a":{"machineTypes":[{"name":"e2-small","guestCpus":2}]}},'
        + '"nextPageToken":"page-2"}'
    )))
    connector.arm_next(ScriptedStream.from_read_script(page_answer(
        '{"items":{"zones/us-central1-a":{"machineTypes":[{"name":"n1-standard-4","guestCpus":4}]},'
        + '"zones/us-east1-b":{"warning":{"code":"NO_RESULTS_ON_PAGE"}}}}'
    )))
    var c = MachineTypesClient[ScriptedConnector, StaticTokenSource](
        HttpClient[ScriptedConnector].with_defaults(connector^),
        StaticTokenSource(String("test-access-token")),
    )
    c.set_rest_host(String("localhost"))
    var rt = Runtime.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()

    var cursor = PageCursor()
    var names = List[String]()
    while not cursor.done():
        var req = decode_json[AggregatedListMachineTypesRequest](
            '{"project":"demo","maxResults":500}'
        )
        var token = cursor.page_token()
        if token.byte_length() > 0:
            req.page_token = token^
        var page = c.aggregated_list[Runtime](req, reactor)
        if "zones/us-central1-a" in page.items:
            ref types = page.items["zones/us-central1-a"].machine_types
            for i in range(len(types)):
                names.append(types[i].name.value().copy())
        cursor.advance(page.next_page_token.or_else(String("")))

    assert_equal(cursor.pages(), 2)
    assert_equal(len(names), 2)
    assert_equal(names[0], "e2-small")
    assert_equal(names[1], "n1-standard-4")
```
