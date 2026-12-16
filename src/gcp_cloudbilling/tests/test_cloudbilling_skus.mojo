# CloudCatalog.ListSkus (`services.skus.list`) through the generated client:
# the request line a caller pricing Compute Engine machines sends, and a page
# of SKUs decoded field by field.
#
# Each test sends one request over http_core's ScriptedConnector with a write
# capture (no socket), pointed at `localhost` (no name lookup). The answers
# are written from the Cloud Billing Catalog v1 REST reference: a SKU names
# its description, its category (`usageType` OnDemand or Preemptible), the
# regions that offer it, and its pricing, whose tiered rates each hold a
# `startUsageAmount` (left out when zero, as proto3 JSON leaves out a zero)
# and a `unitPrice` (google.type.Money: `units`, an int64 written as a string
# or a number, and `nanos`, each left out when zero). Members the client does
# not name are skipped.
from std.memory import ArcPointer
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_cloudbilling.cloud_catalog import CloudCatalogClient, ListSkusRequest
from gcp_core import StaticTokenSource
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from proto_codec.codec import decode_json


comptime _RT = BlockingRuntime[NoopSink]
comptime SC = ScriptedConnector
comptime TS = StaticTokenSource

# The Compute Engine service of the catalog.
comptime _COMPUTE = "services/6F81-5844-456A"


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


def _client(
    capture: ArcPointer[List[UInt8]], answer: String
) raises -> CloudCatalogClient[SC, TS]:
    var c = CloudCatalogClient[SC, TS](
        HttpClient[SC].with_defaults(
            SC.with_stream_tls(
                ScriptedStream.from_read_script_with_capture(_ok(answer), capture)
            )
        ),
        TS(String("test-access-token")),
    )
    c.set_rest_host(String("localhost"))
    return c^


def _wire(capture: ArcPointer[List[UInt8]]) -> String:
    return String(unsafe_from_utf8=Span(capture[]))


def _head(capture: ArcPointer[List[UInt8]]) -> String:
    return String(_wire(capture).split("\r\n")[0])


# A core SKU on demand: one tier from zero, units as a string.
comptime _N1_CORE = (
    '{"name":"services/6F81-5844-456A/skus/0009-6F35-3126",'
    + '"skuId":"0009-6F35-3126",'
    + '"description":"N1 Predefined Instance Core running in Americas",'
    + '"category":{"serviceDisplayName":"Compute Engine","resourceFamily":"Compute",'
    + '"resourceGroup":"N1Standard","usageType":"OnDemand"},'
    + '"serviceRegions":["us-central1","us-east1"],'
    + '"pricingInfo":[{"summary":"","pricingExpression":{"usageUnit":"h",'
    + '"displayQuantity":1,"usageUnitDescription":"hour","baseUnit":"s",'
    + '"baseUnitConversionFactor":3600,'
    + '"tieredRates":[{"unitPrice":{"currencyCode":"USD","units":"0","nanos":31611000}}]},'
    + '"currencyConversionRate":1,"effectiveTime":"2026-12-01T08:00:00.000Z"}],'
    + '"serviceProviderName":"Google",'
    + '"geoTaxonomy":{"type":"MULTI_REGIONAL","regions":["us-central1","us-east1"]}}'
)

# An accelerator SKU on Spot: two tiers, the first from zero with no
# `startUsageAmount`, units as a number in the second and nanos left out.
comptime _L4_SPOT = (
    '{"name":"services/6F81-5844-456A/skus/1A2B-3C4D-5E6F",'
    + '"skuId":"1A2B-3C4D-5E6F",'
    + '"description":"Spot Preemptible Nvidia L4 GPU running in Americas",'
    + '"category":{"resourceFamily":"Compute","resourceGroup":"GPU","usageType":"Preemptible"},'
    + '"serviceRegions":["us-central1"],'
    + '"pricingInfo":[{"pricingExpression":{"usageUnit":"h","tieredRates":['
    + '{"unitPrice":{"currencyCode":"USD","units":"0","nanos":224000000}},'
    + '{"startUsageAmount":744,"unitPrice":{"currencyCode":"USD","units":2}}'
    + "]}}]}"
)


def test_list_skus_request_line() raises:
    # The parent is the path; the currency, the page size and the page
    # token are the query, in the order the request declares them.
    var capture = ArcPointer[List[UInt8]](List[UInt8]())
    var c = _client(capture, '{"skus":[]}')
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    _ = c.list_skus[_RT](
        decode_json[ListSkusRequest](
            String('{"parent":"')
            + _COMPUTE
            + '","currencyCode":"USD","pageSize":5000,"pageToken":"CgR0b2s="}'
        ),
        reactor,
    )
    assert_equal(
        _head(capture),
        "GET /v1/services/6F81-5844-456A/skus"
        + "?currencyCode=USD&pageSize=5000&pageToken=CgR0b2s%3D HTTP/1.1",
    )
    var wire = _wire(capture)
    assert_true("\r\nHost: localhost\r\n" in wire)
    assert_true("\r\nauthorization: Bearer test-access-token\r\n" in wire)
    # A GET sends no body.
    assert_true(wire.endswith("\r\n\r\n"))


def test_list_skus_decodes_a_page() raises:
    var capture = ArcPointer[List[UInt8]](List[UInt8]())
    var c = _client(
        capture,
        String('{"skus":[') + _N1_CORE + "," + _L4_SPOT + '],"nextPageToken":"CgR0b2s="}',
    )
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var page = c.list_skus[_RT](
        decode_json[ListSkusRequest](
            String('{"parent":"') + _COMPUTE + '","currencyCode":"USD"}'
        ),
        reactor,
    )
    assert_equal(page.next_page_token, "CgR0b2s=")
    assert_equal(len(page.skus), 2)

    ref core = page.skus[0]
    assert_equal(core.name, "services/6F81-5844-456A/skus/0009-6F35-3126")
    assert_equal(core.sku_id, "0009-6F35-3126")
    assert_equal(core.description, "N1 Predefined Instance Core running in Americas")
    assert_equal(core.category.value().usage_type, "OnDemand")
    assert_equal(core.category.value().resource_group, "N1Standard")
    assert_equal(len(core.service_regions), 2)
    assert_equal(core.service_regions[0], "us-central1")
    assert_equal(core.service_regions[1], "us-east1")
    assert_equal(core.service_provider_name, "Google")
    assert_equal(len(core.pricing_info), 1)
    ref pricing = core.pricing_info[0]
    assert_equal(pricing.currency_conversion_rate, 1.0)
    assert_true(Bool(pricing.effective_time))
    ref expression = pricing.pricing_expression.value()
    assert_equal(expression.usage_unit, "h")
    assert_equal(expression.base_unit, "s")
    assert_equal(expression.base_unit_conversion_factor, 3600.0)
    assert_equal(len(expression.tiered_rates), 1)
    ref rate = expression.tiered_rates[0]
    assert_equal(rate.start_usage_amount, 0.0)
    ref price = rate.unit_price.value()
    assert_equal(price.currency_code, "USD")
    assert_equal(price.units, 0)
    assert_equal(price.nanos, 31611000)

    ref spot = page.skus[1]
    assert_equal(spot.description, "Spot Preemptible Nvidia L4 GPU running in Americas")
    assert_equal(spot.category.value().usage_type, "Preemptible")
    assert_equal(len(spot.service_regions), 1)
    assert_false(Bool(spot.geo_taxonomy))
    ref tiers = spot.pricing_info[0].pricing_expression.value().tiered_rates
    assert_equal(len(tiers), 2)
    assert_equal(tiers[0].start_usage_amount, 0.0)
    assert_equal(tiers[0].unit_price.value().nanos, 224000000)
    assert_equal(tiers[1].start_usage_amount, 744.0)
    assert_equal(tiers[1].unit_price.value().units, 2)
    assert_equal(tiers[1].unit_price.value().nanos, 0)


def test_the_last_page_names_no_token() raises:
    var capture = ArcPointer[List[UInt8]](List[UInt8]())
    var c = _client(capture, String('{"skus":[') + _N1_CORE + "]}")
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var page = c.list_skus[_RT](
        decode_json[ListSkusRequest](String('{"parent":"') + _COMPUTE + '"}'),
        reactor,
    )
    assert_equal(len(page.skus), 1)
    assert_equal(page.next_page_token, "")
    # Nothing optional set: the request has no query.
    assert_equal(_head(capture), "GET /v1/services/6F81-5844-456A/skus HTTP/1.1")


def test_a_parent_that_is_not_a_service_is_refused() raises:
    # The parent must be `services/<id>`: a bare id, or a path with more
    # segments, names another resource and is refused before any dial.
    var bad: List[String] = [
        "6F81-5844-456A",
        "services/6F81-5844-456A/skus",
        "services/",
        "",
    ]
    var expected: List[String] = [
        "path variable `parent` does not match `services/*`",
        "path variable `parent` does not match `services/*`",
        "path variable `parent` has an empty, `.` or `..` segment",
        "path variable `parent` does not match `services/*`",
    ]
    for i in range(len(bad)):
        var capture = ArcPointer[List[UInt8]](List[UInt8]())
        var c = _client(capture, '{"skus":[]}')
        var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        var req = decode_json[ListSkusRequest](
            String('{"parent":"') + _COMPUTE + '","currencyCode":"USD"}'
        )
        req.parent = bad[i].copy()
        var got = String("")
        try:
            _ = c.list_skus[_RT](req, reactor)
        except e:
            got = String(e)
        assert_equal(got, expected[i], bad[i])
        assert_equal(c._client._connector.connect_call_count(), 0)


def main() raises:
    test_list_skus_request_line()
    test_list_skus_decodes_a_page()
    test_the_last_page_names_no_token()
    test_a_parent_that_is_not_a_service_is_refused()
    print("OK")
