# A paged ListSkus reads every page. The Compute Engine service has more
# SKUs than one page holds (`pageSize` at most 5000), so a caller sends each
# page's `nextPageToken` back as `pageToken` until a page names none (an
# empty token: ListSkusResponse's `next_page_token` is a plain string). The
# generated client sends one page per call; the loop is the caller's, kept by
# gcp_core's `PageCursor`, which also stops on a server that hands back the
# token it was just sent.
#
# Each page is a separate dial of http_core's ScriptedConnector (the answers
# say `Connection: close`), with its own write capture, so each test checks
# the request line of every page and that the SKUs of every page reach the
# caller, in page order. No socket is opened.
from std.memory import ArcPointer
from std.testing import assert_equal

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_cloudbilling.cloud_catalog import CloudCatalogClient, ListSkusRequest
from gcp_core import PageCursor, StaticTokenSource
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from proto_codec.codec import decode_json


comptime _RT = BlockingRuntime[NoopSink]
comptime SC = ScriptedConnector
comptime TS = StaticTokenSource

comptime _PATH = "GET /v1/services/6F81-5844-456A/skus?currencyCode=USD&pageSize=2"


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


def _page(ids: List[String], token: String) -> String:
    """A ListSkus page holding a SKU per id, and `token` as nextPageToken
    unless empty."""
    var skus = String("")
    for i in range(len(ids)):
        if i > 0:
            skus += ","
        skus += (
            String('{"name":"services/6F81-5844-456A/skus/')
            + ids[i]
            + '","skuId":"'
            + ids[i]
            + '","description":"N1 Predefined Instance Core running in Americas"}'
        )
    var page = String('{"skus":[') + skus + "]"
    if token.byte_length() > 0:
        page += String(',"nextPageToken":"') + token + '"'
    return page + "}"


def _client(
    pages: List[String], captures: List[ArcPointer[List[UInt8]]]
) raises -> CloudCatalogClient[SC, TS]:
    """A client whose dial i answers page i, recording what dial i wrote in
    captures[i]."""
    var connector = SC.with_stream_tls(
        ScriptedStream.from_read_script_with_capture(_ok(pages[0]), captures[0])
    )
    for i in range(1, len(pages)):
        connector.arm_next(
            ScriptedStream.from_read_script_with_capture(_ok(pages[i]), captures[i])
        )
    var c = CloudCatalogClient[SC, TS](
        HttpClient[SC].with_defaults(connector^), TS(String("test-access-token"))
    )
    c.set_rest_host(String("localhost"))
    return c^


def _captures(n: Int) -> List[ArcPointer[List[UInt8]]]:
    var out = List[ArcPointer[List[UInt8]]]()
    for _ in range(n):
        out.append(ArcPointer[List[UInt8]](List[UInt8]()))
    return out^


def _head(capture: ArcPointer[List[UInt8]]) -> String:
    return String(String(unsafe_from_utf8=Span(capture[])).split("\r\n")[0])


def _read_every_sku(
    mut c: CloudCatalogClient[SC, TS], max_pages: Int
) raises -> List[String]:
    """The id of every SKU of the Compute Engine service, read page by page
    to the last, as a caller reads the catalog."""
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var cursor = PageCursor(max_pages)
    var ids = List[String]()
    while not cursor.done():
        var req = decode_json[ListSkusRequest](
            '{"parent":"services/6F81-5844-456A","currencyCode":"USD","pageSize":2}'
        )
        req.page_token = cursor.page_token()
        var page = c.list_skus[_RT](req, reactor)
        for i in range(len(page.skus)):
            ids.append(page.skus[i].sku_id.copy())
        cursor.advance(page.next_page_token)
    return ids^


def test_a_sku_listing_reads_every_page() raises:
    # Three pages; the first token holds bytes a query must encode.
    var pages = List[String]()
    pages.append(_page(["0009-6F35-3126", "0013-863C-A2FF"], "CgR0b2s/Mg+A=="))
    pages.append(_page(["1A2B-3C4D-5E6F", "2C3D-4E5F-6A7B"], "page-3"))
    pages.append(_page(["F00D-0001-0002"], ""))
    var captures = _captures(3)
    var c = _client(pages, captures)
    var ids = _read_every_sku(c, 10)
    assert_equal(len(ids), 5)
    assert_equal(ids[0], "0009-6F35-3126")
    assert_equal(ids[1], "0013-863C-A2FF")
    assert_equal(ids[2], "1A2B-3C4D-5E6F")
    assert_equal(ids[3], "2C3D-4E5F-6A7B")
    assert_equal(ids[4], "F00D-0001-0002")
    assert_equal(c._client._connector.connect_call_count(), 3)
    assert_equal(_head(captures[0]), _PATH + " HTTP/1.1")
    assert_equal(
        _head(captures[1]), _PATH + "&pageToken=CgR0b2s%2FMg%2BA%3D%3D HTTP/1.1"
    )
    assert_equal(_head(captures[2]), _PATH + "&pageToken=page-3 HTTP/1.1")


def test_a_page_with_no_skus_is_not_the_last() raises:
    # A page may hold no SKU and still name a next page.
    var pages = List[String]()
    pages.append(_page(["0009-6F35-3126"], "p2"))
    pages.append(_page(List[String](), "p3"))
    pages.append(_page(["F00D-0001-0002"], ""))
    var captures = _captures(3)
    var c = _client(pages, captures)
    var ids = _read_every_sku(c, 10)
    assert_equal(len(ids), 2)
    assert_equal(ids[0], "0009-6F35-3126")
    assert_equal(ids[1], "F00D-0001-0002")
    assert_equal(c._client._connector.connect_call_count(), 3)


def test_a_single_page_listing() raises:
    var pages = List[String]()
    pages.append(_page(["0009-6F35-3126"], ""))
    var captures = _captures(1)
    var c = _client(pages, captures)
    var ids = _read_every_sku(c, 10)
    assert_equal(len(ids), 1)
    assert_equal(c._client._connector.connect_call_count(), 1)
    assert_equal(_head(captures[0]), _PATH + " HTTP/1.1")


def test_a_repeated_token_stops_the_listing() raises:
    var pages = List[String]()
    pages.append(_page(["0009-6F35-3126"], "again"))
    pages.append(_page(["0009-6F35-3126"], "again"))
    var captures = _captures(2)
    var c = _client(pages, captures)
    var got = String("")
    try:
        _ = _read_every_sku(c, 10)
    except e:
        got = String(e)
    assert_equal(
        got,
        "PageCursor: the server returned the page token it was sent (page 2);"
        " stopping instead of looping",
    )
    assert_equal(c._client._connector.connect_call_count(), 2)


def test_the_listing_stops_at_its_page_limit() raises:
    var pages = List[String]()
    pages.append(_page(["0009-6F35-3126"], "p2"))
    pages.append(_page(["1A2B-3C4D-5E6F"], "p3"))
    var captures = _captures(2)
    var c = _client(pages, captures)
    var got = String("")
    try:
        _ = _read_every_sku(c, 2)
    except e:
        got = String(e)
    assert_equal(got, "PageCursor: more than 2 pages; stopping")
    assert_equal(c._client._connector.connect_call_count(), 2)


def test_a_listing_of_exactly_the_page_limit_is_read() raises:
    # The limit bounds the pages read, not one fewer.
    var pages = List[String]()
    pages.append(_page(["0009-6F35-3126"], "p2"))
    pages.append(_page(["1A2B-3C4D-5E6F"], ""))
    var captures = _captures(2)
    var c = _client(pages, captures)
    var ids = _read_every_sku(c, 2)
    assert_equal(len(ids), 2)
    assert_equal(ids[0], "0009-6F35-3126")
    assert_equal(ids[1], "1A2B-3C4D-5E6F")
    assert_equal(c._client._connector.connect_call_count(), 2)


def main() raises:
    test_a_sku_listing_reads_every_page()
    test_a_page_with_no_skus_is_not_the_last()
    test_a_single_page_listing()
    test_a_repeated_token_stops_the_listing()
    test_the_listing_stops_at_its_page_limit()
    test_a_listing_of_exactly_the_page_limit_is_read()
    print("OK")
