# gcp_cloudbilling

A REST/JSON client for the Google Cloud Billing Catalog v1, generated at
build time from the pinned googleapis protos. `CloudCatalogClient[C, T]` sends
through http_client's `HttpClient` over the http_core `Connector` it is
given, takes each request's bearer token from a gcp_core `GcpTokenSource`,
and raises a non-2xx answer through gcp_core's `gcp_status_error`. It reads
no environment.

One method is generated: ListSkus (`services.skus.list`), the SKUs of one
service, each with its description, its category (`usageType` OnDemand or
Preemptible), the regions that offer it and its tiered prices
(`google.type.Money`). A list answers one page at a time: send the page's
`next_page_token` back as the request's `page_token` until it is empty
(gcp_core's `PageCursor` keeps that loop). ListServices is not generated; a
caller names its service by id (`services/6F81-5844-456A` is Compute Engine).
The client starts at `cloudbilling.googleapis.com`.

The client, its request and the SKU messages are in
`gcp_cloudbilling.cloud_catalog`, `Money` in `.money`.

## Examples

The example sends over http_core's `ScriptedConnector`, which answers from a
script and records what was written: no socket is opened and `localhost`
needs no name lookup. Reading the Compute Engine SKUs priced in US dollars,
every page of them:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_cloudbilling.cloud_catalog import CloudCatalogClient, ListSkusRequest
from gcp_core import PageCursor, StaticTokenSource
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from proto_codec.codec import decode_json

comptime Runtime = BlockingRuntime[NoopSink]

def http_answer(body: String) -> List[UInt8]:
    var text = (
        String("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n")
        + "Content-Length: " + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n" + body
    )
    var out = List[UInt8]()
    out.extend(Span(text.as_bytes()))
    return out^

# Two pages: the first names the second.
var connector = ScriptedConnector.with_stream_tls(ScriptedStream.from_read_script(http_answer(
    '{"skus":[{"skuId":"0009-6F35-3126","description":"N1 Predefined Instance Core running in Americas",'
    + '"category":{"usageType":"OnDemand"},"serviceRegions":["us-central1"],'
    + '"pricingInfo":[{"pricingExpression":{"usageUnit":"h","tieredRates":'
    + '[{"unitPrice":{"currencyCode":"USD","nanos":31611000}}]}}]}],"nextPageToken":"page-2"}'
)))
connector.arm_next(ScriptedStream.from_read_script(http_answer(
    '{"skus":[{"skuId":"1A2B-3C4D-5E6F","description":"Nvidia L4 GPU running in Americas",'
    + '"category":{"usageType":"OnDemand"},"serviceRegions":["us-central1"]}]}'
)))
var c = CloudCatalogClient[ScriptedConnector, StaticTokenSource](
    HttpClient[ScriptedConnector].with_defaults(connector^),
    StaticTokenSource(String("test-access-token")),
)
c.set_rest_host(String("localhost"))
var rt = Runtime.new(NoopSink(_placeholder=UInt8(0)))
ref reactor = rt.reactor()

var cursor = PageCursor()
var ids = List[String]()
while not cursor.done():
    var req = decode_json[ListSkusRequest](
        '{"parent":"services/6F81-5844-456A","currencyCode":"USD","pageSize":5000}'
    )
    req.page_token = cursor.page_token()
    var page = c.list_skus[Runtime](req, reactor)
    for i in range(len(page.skus)):
        ids.append(page.skus[i].sku_id.copy())
    cursor.advance(page.next_page_token)

assert_equal(cursor.pages(), 2)
assert_equal(len(ids), 2)
assert_equal(ids[0], "0009-6F35-3126")
assert_equal(ids[1], "1A2B-3C4D-5E6F")
```

A unit price is `units` whole currency units plus `nanos` billionths; a tier
that states no `startUsageAmount` starts at zero, as proto3 JSON leaves a zero
out.
