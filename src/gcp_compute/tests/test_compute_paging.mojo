# A paged Compute Engine listing reads every page. A list answers at most
# `maxResults` items and, when more remain, a `nextPageToken`; the caller
# sends that token back as `pageToken` until a page names none (absent or
# empty). The generated client sends one page per call; the loop here is
# the caller's, kept by gcp_core's `PageCursor`, which also stops on a
# server that hands back the token it was just sent.
#
# Each page is a separate dial of http_core's ScriptedConnector (the
# answers say `Connection: close`), with its own write capture, so each
# test checks the request line of every page and that the items of every
# page reach the caller, in page order. No socket is opened.
from std.memory import ArcPointer
from std.testing import assert_equal

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_compute.compute import (
    AggregatedListMachineTypesRequest,
    ListZonesRequest,
    MachineTypesClient,
    ZonesClient,
)
from gcp_core import PageCursor, StaticTokenSource
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from proto_codec.codec import decode_json


comptime _RT = BlockingRuntime[NoopSink]
comptime SC = ScriptedConnector
comptime TS = StaticTokenSource


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _ok(body: String) -> List[UInt8]:
    return _bytes(
        String("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n")
        + "Content-Length: "
        + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n"
        + body
    )


def _connector(
    pages: List[String], captures: List[ArcPointer[List[UInt8]]]
) -> SC:
    """A connector that answers dial i with page i, recording what dial i
    wrote in captures[i]."""
    var c = SC.with_stream_tls(
        ScriptedStream.from_read_script_with_capture(_ok(pages[0]), captures[0])
    )
    for i in range(1, len(pages)):
        c.arm_next(
            ScriptedStream.from_read_script_with_capture(_ok(pages[i]), captures[i])
        )
    return c^


def _captures(n: Int) -> List[ArcPointer[List[UInt8]]]:
    var out = List[ArcPointer[List[UInt8]]]()
    for _ in range(n):
        out.append(ArcPointer[List[UInt8]](List[UInt8]()))
    return out^


def _head(capture: ArcPointer[List[UInt8]]) -> String:
    """The request line of one dial."""
    return String(String(unsafe_from_utf8=Span(capture[])).split("\r\n")[0])


def _machine_type_page(names: List[String], token: String) -> String:
    """An aggregated machineTypes page: `names` in us-central1-a, a warning
    scope beside them, and `token` as nextPageToken unless empty."""
    var types = String("")
    for i in range(len(names)):
        if i > 0:
            types += ","
        types += String('{"name":"') + names[i] + '","guestCpus":2,"zone":"us-central1-a"}'
    var page = (
        String('{"kind":"compute#machineTypeAggregatedList","items":{')
        + '"zones/us-central1-a":{"machineTypes":['
        + types
        + "]},"
        + '"zones/us-east1-b":{"warning":{"code":"NO_RESULTS_ON_PAGE"}}}'
    )
    if token.byte_length() > 0:
        page += String(',"nextPageToken":"') + token + '"'
    return page + "}"


def _read_machine_types(
    mut c: MachineTypesClient[SC, TS], max_pages: Int
) raises -> List[String]:
    """Every machine type name of us-central1-a, read page by page to the
    last, as a caller reads the aggregated list."""
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var cursor = PageCursor(max_pages)
    var names = List[String]()
    while not cursor.done():
        var req = decode_json[AggregatedListMachineTypesRequest](
            '{"project":"demo-project","maxResults":2}'
        )
        var token = cursor.page_token()
        if token.byte_length() > 0:
            req.page_token = token^
        var page = c.aggregated_list[_RT](req, reactor)
        if "zones/us-central1-a" in page.items:
            ref types = page.items["zones/us-central1-a"].machine_types
            for i in range(len(types)):
                names.append(types[i].name.value().copy())
        cursor.advance(page.next_page_token.or_else(String("")))
    return names^


def test_an_aggregated_list_reads_every_page() raises:
    # Three pages; the second token holds bytes a query must encode.
    var pages = List[String]()
    pages.append(_machine_type_page(["a2-highgpu-1g", "e2-small"], "Cg9tYWNo/aW5l+dHlwZQ=="))
    pages.append(_machine_type_page(["g4-standard-48", "n1-standard-4"], "page-3"))
    pages.append(_machine_type_page(["n1-standard-8"], ""))
    var captures = _captures(3)
    var c = MachineTypesClient[SC, TS](
        HttpClient[SC].with_defaults(_connector(pages, captures)),
        TS(String("test-access-token")),
    )
    c.set_rest_host(String("localhost"))
    var names = _read_machine_types(c, 10)
    assert_equal(len(names), 5)
    assert_equal(names[0], "a2-highgpu-1g")
    assert_equal(names[1], "e2-small")
    assert_equal(names[2], "g4-standard-48")
    assert_equal(names[3], "n1-standard-4")
    assert_equal(names[4], "n1-standard-8")
    assert_equal(c._client._connector.connect_call_count(), 3)
    comptime _PATH = "GET /compute/v1/projects/demo-project/aggregated/machineTypes?maxResults=2"
    assert_equal(_head(captures[0]), _PATH + " HTTP/1.1")
    assert_equal(
        _head(captures[1]),
        _PATH + "&pageToken=Cg9tYWNo%2FaW5l%2BdHlwZQ%3D%3D HTTP/1.1",
    )
    assert_equal(_head(captures[2]), _PATH + "&pageToken=page-3 HTTP/1.1")


def test_a_zone_list_reads_every_page() raises:
    # A plain list pages the same way; an empty nextPageToken is the last
    # page, as an absent one is.
    var pages = List[String]()
    pages.append(
        '{"items":[{"name":"us-central1-a"},{"name":"us-central1-b"}],"nextPageToken":"z2"}'
    )
    pages.append('{"items":[{"name":"us-east1-b"}],"nextPageToken":""}')
    var captures = _captures(2)
    var c = ZonesClient[SC, TS](
        HttpClient[SC].with_defaults(_connector(pages, captures)),
        TS(String("test-access-token")),
    )
    c.set_rest_host(String("localhost"))
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var cursor = PageCursor()
    var names = List[String]()
    while not cursor.done():
        var req = decode_json[ListZonesRequest]('{"project":"demo-project","maxResults":2}')
        var token = cursor.page_token()
        if token.byte_length() > 0:
            req.page_token = token^
        var page = c.list[_RT](req, reactor)
        for i in range(len(page.items)):
            names.append(page.items[i].name.value().copy())
        cursor.advance(page.next_page_token.or_else(String("")))
    assert_equal(cursor.pages(), 2)
    assert_equal(len(names), 3)
    assert_equal(names[0], "us-central1-a")
    assert_equal(names[1], "us-central1-b")
    assert_equal(names[2], "us-east1-b")
    assert_equal(
        _head(captures[0]),
        "GET /compute/v1/projects/demo-project/zones?maxResults=2 HTTP/1.1",
    )
    assert_equal(
        _head(captures[1]),
        "GET /compute/v1/projects/demo-project/zones?maxResults=2&pageToken=z2 HTTP/1.1",
    )


def test_a_page_with_no_items_is_not_the_last() raises:
    # A middle page may hold only warnings; the listing goes on while a
    # token is named.
    var pages = List[String]()
    pages.append(_machine_type_page(["e2-small"], "p2"))
    pages.append(
        '{"items":{"zones/us-east1-b":{"warning":{"code":"NO_RESULTS_ON_PAGE"}}},'
        + '"nextPageToken":"p3"}'
    )
    pages.append(_machine_type_page(["n1-standard-4"], ""))
    var captures = _captures(3)
    var c = MachineTypesClient[SC, TS](
        HttpClient[SC].with_defaults(_connector(pages, captures)),
        TS(String("test-access-token")),
    )
    c.set_rest_host(String("localhost"))
    var names = _read_machine_types(c, 10)
    assert_equal(len(names), 2)
    assert_equal(names[0], "e2-small")
    assert_equal(names[1], "n1-standard-4")
    assert_equal(c._client._connector.connect_call_count(), 3)


def test_a_repeated_token_stops_the_listing() raises:
    # A server that answers the token it was sent would be read forever;
    # the cursor refuses the second page that repeats it.
    var pages = List[String]()
    pages.append(_machine_type_page(["e2-small"], "again"))
    pages.append(_machine_type_page(["e2-small"], "again"))
    var captures = _captures(2)
    var c = MachineTypesClient[SC, TS](
        HttpClient[SC].with_defaults(_connector(pages, captures)),
        TS(String("test-access-token")),
    )
    c.set_rest_host(String("localhost"))
    var got = String("")
    try:
        _ = _read_machine_types(c, 10)
    except e:
        got = String(e)
    assert_equal(
        got,
        "PageCursor: the server returned the page token it was sent (page 2);"
        " stopping instead of looping",
    )
    assert_equal(c._client._connector.connect_call_count(), 2)


def test_the_listing_stops_at_its_page_limit() raises:
    # A listing longer than the caller's page limit is refused, not cut
    # short in silence.
    var pages = List[String]()
    pages.append(_machine_type_page(["e2-small"], "p2"))
    pages.append(_machine_type_page(["e2-medium"], "p3"))
    var captures = _captures(2)
    var c = MachineTypesClient[SC, TS](
        HttpClient[SC].with_defaults(_connector(pages, captures)),
        TS(String("test-access-token")),
    )
    c.set_rest_host(String("localhost"))
    var got = String("")
    try:
        _ = _read_machine_types(c, 2)
    except e:
        got = String(e)
    assert_equal(got, "PageCursor: more than 2 pages; stopping")
    assert_equal(c._client._connector.connect_call_count(), 2)


def test_a_listing_of_exactly_the_page_limit_is_read() raises:
    # The limit bounds the pages read, not one fewer: a listing whose last
    # page is the limit's is read whole.
    var pages = List[String]()
    pages.append(_machine_type_page(["e2-small"], "p2"))
    pages.append(_machine_type_page(["e2-medium"], ""))
    var captures = _captures(2)
    var c = MachineTypesClient[SC, TS](
        HttpClient[SC].with_defaults(_connector(pages, captures)),
        TS(String("test-access-token")),
    )
    c.set_rest_host(String("localhost"))
    var names = _read_machine_types(c, 2)
    assert_equal(len(names), 2)
    assert_equal(names[0], "e2-small")
    assert_equal(names[1], "e2-medium")
    assert_equal(c._client._connector.connect_call_count(), 2)


def main() raises:
    test_an_aggregated_list_reads_every_page()
    test_a_zone_list_reads_every_page()
    test_a_page_with_no_items_is_not_the_last()
    test_a_repeated_token_stops_the_listing()
    test_the_listing_stops_at_its_page_limit()
    test_a_listing_of_exactly_the_page_limit_is_read()
    print("OK")
