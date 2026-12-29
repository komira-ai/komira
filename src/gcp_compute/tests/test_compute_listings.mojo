# The listings of the generated Compute Engine client: the three aggregated
# lists a scaler reads (Instances, MachineTypes and AcceleratorTypes
# AggregatedList) and the zone and region lists (Zones.List, Regions.List).
#
# Each test sends one request through the generated client over http_core's
# ScriptedConnector with a write capture (no socket), checks the request line
# the client wrote (path and query) and decodes an answer written from the
# Compute Engine v1 REST reference: an aggregated list holds its items by
# scope (`zones/<zone>`), each scope either the list of that kind or a
# `warning` in its place, plus the scopes the server could not reach
# (`unreachables`); a plain list holds `items`. Every answer carries members
# the client does not name (`kind`, `selfLink`), which decoding skips.
#
# The paging of these lists (`pageToken` in, `nextPageToken` out, read to
# the last page) is test_compute_paging's.
from std.memory import ArcPointer
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_compute.compute import (
    AcceleratorTypesClient,
    AggregatedListAcceleratorTypesRequest,
    AggregatedListInstancesRequest,
    AggregatedListMachineTypesRequest,
    InstancesClient,
    ListRegionsRequest,
    ListZonesRequest,
    MachineTypesClient,
    RegionsClient,
    ZonesClient,
)
from gcp_core import StaticTokenSource
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from proto_codec.codec import decode_json


comptime _RT = BlockingRuntime[NoopSink]
comptime SC = ScriptedConnector
comptime TS = StaticTokenSource

comptime _ZONE_A = "https://www.googleapis.com/compute/v1/projects/demo-project/zones/us-central1-a"


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _answer(status: String, body: String) -> List[UInt8]:
    return _bytes(
        String("HTTP/1.1 ")
        + status
        + "\r\nContent-Type: application/json\r\n"
        + "Content-Length: "
        + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n"
        + body
    )


def _capture() -> ArcPointer[List[UInt8]]:
    return ArcPointer[List[UInt8]](List[UInt8]())


def _http(
    capture: ArcPointer[List[UInt8]], var answer: List[UInt8]
) raises -> HttpClient[SC]:
    return HttpClient[SC].with_defaults(
        SC.with_stream_tls(
            ScriptedStream.from_read_script_with_capture(answer^, capture)
        )
    )


def _token() raises -> TS:
    return TS(String("test-access-token"))


def _wire(capture: ArcPointer[List[UInt8]]) -> String:
    return String(unsafe_from_utf8=Span(capture[]))


def _head(capture: ArcPointer[List[UInt8]]) -> String:
    """The request line."""
    return String(_wire(capture).split("\r\n")[0])


def test_instances_aggregated_list() raises:
    # A label filter and a page size go in the query, percent-encoded; the
    # answer holds one zone's instances, a zone with only a warning, and a
    # zone the server could not reach.
    var capture = _capture()
    var answer = String(
        '{"kind":"compute#instanceAggregatedList","id":"projects/demo-project/aggregated/instances",'
        + '"items":{'
        + '"zones/us-central1-a":{"instances":[{"kind":"compute#instance","id":"5023812213",'
        + '"name":"job-vm-1","status":"RUNNING","labels":{"role":"job","pool":"gpu"},'
        + '"machineType":"'
        + _ZONE_A
        + '/machineTypes/n1-standard-4",'
        + '"zone":"'
        + _ZONE_A
        + '"}]},'
        + '"zones/us-east1-b":{"warning":{"code":"NO_RESULTS_ON_PAGE",'
        + '"message":"There are no results for scope zones/us-east1-b on this page.",'
        + '"data":[{"key":"scope","value":"zones/us-east1-b"}]}}'
        + '},'
        + '"unreachables":["zones/asia-east1-c"],'
        + '"selfLink":"https://www.googleapis.com/compute/v1/projects/demo-project/aggregated/instances"}'
    )
    var c = InstancesClient[SC, TS](
        _http(capture, _answer("200 OK", answer)), _token()
    )
    c.set_rest_host(String("localhost"))
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var page = c.aggregated_list[_RT](
        decode_json[AggregatedListInstancesRequest](
            String(
                '{"project":"demo-project","filter":"labels.role = \\"job\\"",'
                + '"maxResults":500}'
            )
        ),
        reactor,
    )
    assert_equal(
        _head(capture),
        "GET /compute/v1/projects/demo-project/aggregated/instances"
        + "?filter=labels.role%20%3D%20%22job%22&maxResults=500 HTTP/1.1",
    )
    assert_true(
        "\r\nauthorization: Bearer test-access-token\r\n" in _wire(capture)
    )
    assert_equal(len(page.items), 2)
    ref scope = page.items["zones/us-central1-a"]
    assert_equal(len(scope.instances), 1)
    assert_false(Bool(scope.warning))
    ref vm = scope.instances[0]
    assert_equal(vm.id.value(), UInt64(5023812213))
    assert_equal(vm.name.value(), "job-vm-1")
    assert_equal(vm.status.value(), "RUNNING")
    assert_equal(len(vm.labels), 2)
    assert_equal(vm.labels["role"], "job")
    assert_equal(vm.labels["pool"], "gpu")
    assert_equal(vm.machine_type.value(), _ZONE_A + "/machineTypes/n1-standard-4")
    assert_equal(vm.zone.value(), _ZONE_A)
    ref quiet = page.items["zones/us-east1-b"]
    assert_equal(len(quiet.instances), 0)
    ref warning = quiet.warning.value()
    assert_equal(warning.code.value(), "NO_RESULTS_ON_PAGE")
    assert_equal(len(warning.data), 1)
    assert_equal(warning.data[0].key.value(), "scope")
    assert_equal(warning.data[0].value.value(), "zones/us-east1-b")
    assert_equal(len(page.unreachables), 1)
    assert_equal(page.unreachables[0], "zones/asia-east1-c")
    assert_false(Bool(page.next_page_token))


def test_machine_types_aggregated_list() raises:
    # A machine type with built-in accelerators and an architecture, and
    # one with neither: its `accelerators` is empty, its architecture unset.
    var capture = _capture()
    var answer = String(
        '{"kind":"compute#machineTypeAggregatedList","items":{'
        + '"zones/us-central1-a":{"machineTypes":['
        + '{"kind":"compute#machineType","id":"1000400","name":"a2-highgpu-1g",'
        + '"guestCpus":12,"memoryMb":87040,"architecture":"X86_64",'
        + '"accelerators":[{"guestAcceleratorType":"nvidia-tesla-a100","guestAcceleratorCount":1}],'
        + '"zone":"us-central1-a"},'
        + '{"kind":"compute#machineType","id":"3004","name":"n1-standard-4",'
        + '"guestCpus":4,"memoryMb":15360,"zone":"us-central1-a"}'
        + "]}}}"
    )
    var c = MachineTypesClient[SC, TS](
        _http(capture, _answer("200 OK", answer)), _token()
    )
    c.set_rest_host(String("localhost"))
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var page = c.aggregated_list[_RT](
        decode_json[AggregatedListMachineTypesRequest](
            '{"project":"demo-project","maxResults":500}'
        ),
        reactor,
    )
    assert_equal(
        _head(capture),
        "GET /compute/v1/projects/demo-project/aggregated/machineTypes"
        + "?maxResults=500 HTTP/1.1",
    )
    assert_equal(len(page.items), 1)
    ref types = page.items["zones/us-central1-a"].machine_types
    assert_equal(len(types), 2)
    assert_equal(types[0].name.value(), "a2-highgpu-1g")
    assert_equal(types[0].guest_cpus.value(), 12)
    assert_equal(types[0].memory_mb.value(), 87040)
    assert_equal(types[0].architecture.value(), "X86_64")
    assert_equal(types[0].zone.value(), "us-central1-a")
    assert_equal(len(types[0].accelerators), 1)
    assert_equal(
        types[0].accelerators[0].guest_accelerator_type.value(),
        "nvidia-tesla-a100",
    )
    assert_equal(types[0].accelerators[0].guest_accelerator_count.value(), 1)
    assert_equal(types[1].name.value(), "n1-standard-4")
    assert_equal(types[1].guest_cpus.value(), 4)
    assert_equal(types[1].memory_mb.value(), 15360)
    assert_equal(len(types[1].accelerators), 0)
    assert_false(Bool(types[1].architecture))
    assert_equal(len(page.unreachables), 0)


def test_accelerator_types_aggregated_list() raises:
    var capture = _capture()
    var answer = String(
        '{"kind":"compute#acceleratorTypeAggregatedList","items":{'
        + '"zones/us-central1-a":{"acceleratorTypes":['
        + '{"kind":"compute#acceleratorType","id":"10032","name":"nvidia-l4",'
        + '"description":"NVIDIA L4","maximumCardsPerInstance":8,'
        + '"zone":"'
        + _ZONE_A
        + '"}]},'
        + '"zones/europe-west4-b":{"acceleratorTypes":['
        + '{"name":"nvidia-tesla-t4","maximumCardsPerInstance":4,'
        + '"zone":"europe-west4-b"}]}'
        + "}}"
    )
    var c = AcceleratorTypesClient[SC, TS](
        _http(capture, _answer("200 OK", answer)), _token()
    )
    c.set_rest_host(String("localhost"))
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var page = c.aggregated_list[_RT](
        decode_json[AggregatedListAcceleratorTypesRequest](
            '{"project":"demo-project"}'
        ),
        reactor,
    )
    # No optional parameter set: no query at all.
    assert_equal(
        _head(capture),
        "GET /compute/v1/projects/demo-project/aggregated/acceleratorTypes HTTP/1.1",
    )
    assert_equal(len(page.items), 2)
    ref central = page.items["zones/us-central1-a"].accelerator_types
    assert_equal(len(central), 1)
    assert_equal(central[0].name.value(), "nvidia-l4")
    assert_equal(central[0].maximum_cards_per_instance.value(), 8)
    assert_equal(central[0].zone.value(), _ZONE_A)
    ref west = page.items["zones/europe-west4-b"].accelerator_types
    assert_equal(len(west), 1)
    assert_equal(west[0].name.value(), "nvidia-tesla-t4")
    assert_equal(west[0].maximum_cards_per_instance.value(), 4)


def test_zones_list() raises:
    var capture = _capture()
    var answer = String(
        '{"kind":"compute#zoneList","items":['
        + '{"kind":"compute#zone","id":"2000","name":"us-central1-a","status":"UP",'
        + '"region":"https://www.googleapis.com/compute/v1/projects/demo-project/regions/us-central1",'
        + '"availableCpuPlatforms":["Intel Cascade Lake","AMD Milan"]},'
        + '{"kind":"compute#zone","id":"2001","name":"us-central1-b","status":"DOWN",'
        + '"region":"https://www.googleapis.com/compute/v1/projects/demo-project/regions/us-central1"}'
        + "]}"
    )
    var c = ZonesClient[SC, TS](
        _http(capture, _answer("200 OK", answer)), _token()
    )
    c.set_rest_host(String("localhost"))
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var page = c.list[_RT](
        decode_json[ListZonesRequest](
            '{"project":"demo-project","filter":"name = us-central1-*",'
            + '"maxResults":2,"orderBy":"name"}'
        ),
        reactor,
    )
    assert_equal(
        _head(capture),
        "GET /compute/v1/projects/demo-project/zones"
        + "?filter=name%20%3D%20us-central1-%2A&maxResults=2&orderBy=name HTTP/1.1",
    )
    assert_equal(len(page.items), 2)
    assert_equal(page.items[0].name.value(), "us-central1-a")
    assert_equal(page.items[0].status.value(), "UP")
    assert_equal(
        page.items[0].region.value(),
        "https://www.googleapis.com/compute/v1/projects/demo-project/regions/us-central1",
    )
    assert_equal(len(page.items[0].available_cpu_platforms), 2)
    assert_equal(page.items[0].available_cpu_platforms[1], "AMD Milan")
    assert_equal(page.items[1].name.value(), "us-central1-b")
    assert_equal(page.items[1].status.value(), "DOWN")
    assert_equal(len(page.items[1].available_cpu_platforms), 0)
    assert_false(Bool(page.next_page_token))


def test_regions_list() raises:
    # A region's quotas are numbers that may carry a zero fraction.
    var capture = _capture()
    var answer = String(
        '{"kind":"compute#regionList","items":['
        + '{"kind":"compute#region","id":"1000","name":"us-central1","status":"UP",'
        + '"zones":["'
        + _ZONE_A
        + '"],'
        + '"quotas":[{"metric":"CPUS","limit":24.0,"usage":4},'
        + '{"metric":"NVIDIA_L4_GPUS","limit":8}]}'
        + "]}"
    )
    var c = RegionsClient[SC, TS](
        _http(capture, _answer("200 OK", answer)), _token()
    )
    c.set_rest_host(String("localhost"))
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var page = c.list[_RT](
        decode_json[ListRegionsRequest]('{"project":"demo-project","maxResults":50}'),
        reactor,
    )
    assert_equal(
        _head(capture),
        "GET /compute/v1/projects/demo-project/regions?maxResults=50 HTTP/1.1",
    )
    assert_equal(len(page.items), 1)
    ref region = page.items[0]
    assert_equal(region.name.value(), "us-central1")
    assert_equal(region.status.value(), "UP")
    assert_equal(len(region.zones), 1)
    assert_equal(region.zones[0], _ZONE_A)
    assert_equal(len(region.quotas), 2)
    assert_equal(region.quotas[0].metric.value(), "CPUS")
    assert_equal(region.quotas[0].limit.value(), 24.0)
    assert_equal(region.quotas[0].usage.value(), 4.0)
    assert_equal(region.quotas[1].metric.value(), "NVIDIA_L4_GPUS")
    assert_equal(region.quotas[1].limit.value(), 8.0)
    assert_false(Bool(region.quotas[1].usage))


def test_an_empty_listing() raises:
    # A project with no zone answers no `items` at all; an aggregated list
    # whose every scope is a warning answers scopes with no list.
    var zones_capture = _capture()
    var zones = ZonesClient[SC, TS](
        _http(zones_capture, _answer("200 OK", '{"kind":"compute#zoneList"}')),
        _token(),
    )
    zones.set_rest_host(String("localhost"))
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var empty = zones.list[_RT](
        decode_json[ListZonesRequest]('{"project":"demo-project"}'), reactor
    )
    assert_equal(len(empty.items), 0)
    assert_false(Bool(empty.next_page_token))

    var types_capture = _capture()
    var types = MachineTypesClient[SC, TS](
        _http(
            types_capture,
            _answer(
                "200 OK",
                '{"items":{"zones/us-east1-b":{"warning":{"code":"NO_RESULTS_ON_PAGE"}}}}',
            ),
        ),
        _token(),
    )
    types.set_rest_host(String("localhost"))
    var page = types.aggregated_list[_RT](
        decode_json[AggregatedListMachineTypesRequest]('{"project":"demo-project"}'),
        reactor,
    )
    assert_equal(len(page.items), 1)
    ref scope = page.items["zones/us-east1-b"]
    assert_equal(len(scope.machine_types), 0)
    assert_equal(scope.warning.value().code.value(), "NO_RESULTS_ON_PAGE")


def test_a_refused_listing_raises_without_the_body() raises:
    # A listing the caller may not read raises with the HTTP status mapped
    # to its code and the envelope's reason; the message (which names the
    # project) is counted, never quoted.
    var message = String(
        "Required 'compute.machineTypes.list' permission for 'projects/private-project'"
    )
    var body = (
        String('{"error":{"code":403,"message":"')
        + message
        + '","errors":[{"message":"'
        + message
        + '","domain":"global","reason":"forbidden"}]}}'
    )
    var capture = _capture()
    var c = MachineTypesClient[SC, TS](
        _http(capture, _answer("403 Forbidden", body)), _token()
    )
    c.set_rest_host(String("localhost"))
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var got = String("")
    try:
        _ = c.aggregated_list[_RT](
            decode_json[AggregatedListMachineTypesRequest](
                '{"project":"private-project"}'
            ),
            reactor,
        )
    except e:
        got = String(e)
    assert_equal(
        got,
        String("GET AggregatedList: HTTP 403, PERMISSION_DENIED (code 7),")
        + " reason forbidden, error.status absent or not a status token,"
        + " error.message "
        + String(message.byte_length())
        + " bytes, body "
        + String(body.byte_length())
        + " bytes",
    )
    assert_false("private-project" in got)


def _client_refusal(
    listing: Int, project: String
) raises -> String:
    """What listing `listing` (0 to 4: Instances, MachineTypes and
    AcceleratorTypes AggregatedList, Zones and Regions List) raises for
    `project`; fails if it sends anything first."""
    var capture = _capture()
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var got = String("")
    var dials = -1
    if listing == 0:
        var c = InstancesClient[SC, TS](_http(capture, _answer("200 OK", "{}")), _token())
        c.set_rest_host(String("localhost"))
        var req = decode_json[AggregatedListInstancesRequest]('{"project":"p"}')
        req.project = project.copy()
        try:
            _ = c.aggregated_list[_RT](req, reactor)
        except e:
            got = String(e)
        dials = c._client._connector.connect_call_count()
    elif listing == 1:
        var c = MachineTypesClient[SC, TS](_http(capture, _answer("200 OK", "{}")), _token())
        c.set_rest_host(String("localhost"))
        var req = decode_json[AggregatedListMachineTypesRequest]('{"project":"p"}')
        req.project = project.copy()
        try:
            _ = c.aggregated_list[_RT](req, reactor)
        except e:
            got = String(e)
        dials = c._client._connector.connect_call_count()
    elif listing == 2:
        var c = AcceleratorTypesClient[SC, TS](_http(capture, _answer("200 OK", "{}")), _token())
        c.set_rest_host(String("localhost"))
        var req = decode_json[AggregatedListAcceleratorTypesRequest]('{"project":"p"}')
        req.project = project.copy()
        try:
            _ = c.aggregated_list[_RT](req, reactor)
        except e:
            got = String(e)
        dials = c._client._connector.connect_call_count()
    elif listing == 3:
        var c = ZonesClient[SC, TS](_http(capture, _answer("200 OK", "{}")), _token())
        c.set_rest_host(String("localhost"))
        var req = decode_json[ListZonesRequest]('{"project":"p"}')
        req.project = project.copy()
        try:
            _ = c.list[_RT](req, reactor)
        except e:
            got = String(e)
        dials = c._client._connector.connect_call_count()
    else:
        var c = RegionsClient[SC, TS](_http(capture, _answer("200 OK", "{}")), _token())
        c.set_rest_host(String("localhost"))
        var req = decode_json[ListRegionsRequest]('{"project":"p"}')
        req.project = project.copy()
        try:
            _ = c.list[_RT](req, reactor)
        except e:
            got = String(e)
        dials = c._client._connector.connect_call_count()
    assert_equal(dials, 0, "a refused listing dialled")
    assert_equal(len(capture[]), 0, "a refused listing wrote bytes")
    return got^


def test_a_project_that_names_no_project_is_refused_before_sending() raises:
    # The project is the one path variable of every listing; an empty one,
    # `.` or `..` would name another resource once a URL is normalized, so
    # each listing refuses it before a dial.
    var projects: List[String] = ["", ".", ".."]
    for listing in range(5):
        for i in range(len(projects)):
            assert_equal(
                _client_refusal(listing, projects[i]),
                "path variable `project` is empty, `.` or `..`",
                String("listing ") + String(listing) + " project '" + projects[i] + "'",
            )


def main() raises:
    test_instances_aggregated_list()
    test_machine_types_aggregated_list()
    test_accelerator_types_aggregated_list()
    test_zones_list()
    test_regions_list()
    test_an_empty_listing()
    test_a_refused_listing_raises_without_the_body()
    test_a_project_that_names_no_project_is_refused_before_sending()
    print("OK")
