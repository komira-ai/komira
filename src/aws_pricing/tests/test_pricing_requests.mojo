# The GetProducts request aws_pricing builds, exactly: method, path, the
# awsJson 1.1 headers (X-Amz-Target `AWSPriceListService.GetProducts`,
# Content-Type `application/x-amz-json-1.1`) and the body, members in the
# model's order (ServiceCode, Filters, FormatVersion, NextToken, MaxResults)
# and an unset member absent. The rows are the catalog query of a price
# reader (AWS Price List API reference, GetProducts): one service, five
# TERM_MATCH filters, format version `aws_v1`, a page of 100, then the
# next page by `NextToken`, and the service code alone. The model's bounds
# are checked before a request exists.
from aws_pricing.aws_pricing import (
    PRICING_CONTENT_TYPE,
    PRICING_FILTER_TYPE_TERM_MATCH,
    PRICING_TARGET_PREFIX,
    PricingFilter,
    PricingGetProductsRequest,
    build_get_products_request,
)
from aws_core import AwsRequest
from std.testing import assert_equal, assert_false, assert_raises


comptime _EXPECTED_FILTERS = (
    '"Filters":['
    + '{"Type":"TERM_MATCH","Field":"regionCode","Value":"us-east-1"},'
    + '{"Type":"TERM_MATCH","Field":"operatingSystem","Value":"Linux"},'
    + '{"Type":"TERM_MATCH","Field":"tenancy","Value":"Shared"},'
    + '{"Type":"TERM_MATCH","Field":"preInstalledSw","Value":"NA"},'
    + '{"Type":"TERM_MATCH","Field":"capacitystatus","Value":"Used"}]'
)


def _term(field: String, value: String) -> PricingFilter:
    return PricingFilter(String(PRICING_FILTER_TYPE_TERM_MATCH), field.copy(), value.copy())


def _catalog_filters() -> List[PricingFilter]:
    var filters = List[PricingFilter]()
    filters.append(_term(String("regionCode"), String("us-east-1")))
    filters.append(_term(String("operatingSystem"), String("Linux")))
    filters.append(_term(String("tenancy"), String("Shared")))
    filters.append(_term(String("preInstalledSw"), String("NA")))
    filters.append(_term(String("capacitystatus"), String("Used")))
    return filters^


def _catalog_query() -> PricingGetProductsRequest:
    var input = PricingGetProductsRequest(String("AmazonEC2"))
    input.set_filters(_catalog_filters())
    input.set_format_version(String("aws_v1"))
    input.set_max_results(Int32(100))
    return input^


def _check_envelope(req: AwsRequest) raises:
    assert_equal(req.method, "POST")
    assert_equal(req.uri, "/")
    assert_equal(req.header(String("X-Amz-Target")), "AWSPriceListService.GetProducts")
    assert_equal(req.header(String("Content-Type")), "application/x-amz-json-1.1")
    # awsJson carries everything in the body: no query, no other header.
    assert_equal(len(req.header_names), 2)


def test_wire_constants() raises:
    assert_equal(PRICING_TARGET_PREFIX, "AWSPriceListService")
    assert_equal(PRICING_CONTENT_TYPE, "application/x-amz-json-1.1")
    assert_equal(PRICING_FILTER_TYPE_TERM_MATCH, "TERM_MATCH")


def test_catalog_query() raises:
    var req = build_get_products_request(_catalog_query())
    _check_envelope(req)
    assert_equal(
        req.body_text(),
        '{"ServiceCode":"AmazonEC2",'
        + _EXPECTED_FILTERS
        + ',"FormatVersion":"aws_v1","MaxResults":100}',
    )


def test_catalog_query_next_page() raises:
    var input = _catalog_query()
    input.set_next_token(String("tok-2"))
    var req = build_get_products_request(input)
    _check_envelope(req)
    assert_equal(
        req.body_text(),
        '{"ServiceCode":"AmazonEC2",'
        + _EXPECTED_FILTERS
        + ',"FormatVersion":"aws_v1","NextToken":"tok-2","MaxResults":100}',
    )


def test_service_code_only() raises:
    var req = build_get_products_request(PricingGetProductsRequest(String("AmazonS3")))
    _check_envelope(req)
    assert_equal(req.body_text(), '{"ServiceCode":"AmazonS3"}')
    assert_false(req.body_text().find("Filters").or_else(-1) >= 0)
    assert_false(req.body_text().find("NextToken").or_else(-1) >= 0)


def test_an_empty_filter_list_is_sent_as_empty() raises:
    # Presence is not emptiness: a list the caller set is `[]`, one it did
    # not set is absent.
    var input = PricingGetProductsRequest(String("AmazonEC2"))
    input.set_filters(List[PricingFilter]())
    var req = build_get_products_request(input)
    assert_equal(req.body_text(), '{"ServiceCode":"AmazonEC2","Filters":[]}')


def test_filter_types_and_escapes() raises:
    var input = PricingGetProductsRequest(String("AmazonEC2"))
    var filters = List[PricingFilter]()
    filters.append(PricingFilter(String("ANY_OF"), String("instanceType"), String('a"b\\c')))
    filters.append(PricingFilter(String("CONTAINS"), String("location"), String("US East")))
    input.set_filters(filters^)
    var req = build_get_products_request(input)
    assert_equal(
        req.body_text(),
        '{"ServiceCode":"AmazonEC2","Filters":['
        + '{"Type":"ANY_OF","Field":"instanceType","Value":"a\\"b\\\\c"},'
        + '{"Type":"CONTAINS","Field":"location","Value":"US East"}]}',
    )


def test_max_results_bounds() raises:
    # GetProductsMaxResults: min 1, max 100.
    var low = PricingGetProductsRequest(String("AmazonEC2"))
    low.set_max_results(Int32(0))
    with assert_raises(contains="MaxResults: the model states min value 1"):
        _ = build_get_products_request(low)
    var high = PricingGetProductsRequest(String("AmazonEC2"))
    high.set_max_results(Int32(101))
    with assert_raises(contains="MaxResults: the model states max value 100"):
        _ = build_get_products_request(high)
    var first = PricingGetProductsRequest(String("AmazonEC2"))
    first.set_max_results(Int32(1))
    assert_equal(
        build_get_products_request(first).body_text(),
        '{"ServiceCode":"AmazonEC2","MaxResults":1}',
    )
    var last = PricingGetProductsRequest(String("AmazonEC2"))
    last.set_max_results(Int32(100))
    assert_equal(
        build_get_products_request(last).body_text(),
        '{"ServiceCode":"AmazonEC2","MaxResults":100}',
    )


def test_filter_list_bound() raises:
    # Filters: at most 50.
    var fifty = List[PricingFilter]()
    for _ in range(50):
        fifty.append(_term(String("tenancy"), String("Shared")))
    var ok = PricingGetProductsRequest(String("AmazonEC2"))
    ok.set_filters(fifty.copy())
    _ = build_get_products_request(ok)
    fifty.append(_term(String("tenancy"), String("Shared")))
    var over = PricingGetProductsRequest(String("AmazonEC2"))
    over.set_filters(fifty^)
    with assert_raises(contains="Filters: the model states max size 50"):
        _ = build_get_products_request(over)


def test_filter_member_and_version_bounds() raises:
    # Field and Value: min length 1; FormatVersion: min length 1.
    var no_field = PricingGetProductsRequest(String("AmazonEC2"))
    var f1 = List[PricingFilter]()
    f1.append(_term(String(""), String("Linux")))
    no_field.set_filters(f1^)
    with assert_raises(contains="PricingFilter.Field: the model states min length 1"):
        _ = build_get_products_request(no_field)
    var no_value = PricingGetProductsRequest(String("AmazonEC2"))
    var f2 = List[PricingFilter]()
    f2.append(_term(String("operatingSystem"), String("")))
    no_value.set_filters(f2^)
    with assert_raises(contains="PricingFilter.Value: the model states min length 1"):
        _ = build_get_products_request(no_value)
    var no_version = PricingGetProductsRequest(String("AmazonEC2"))
    no_version.set_format_version(String(""))
    with assert_raises(contains="FormatVersion: the model states min length 1"):
        _ = build_get_products_request(no_version)


def main() raises:
    test_wire_constants()
    test_catalog_query()
    test_catalog_query_next_page()
    test_service_code_only()
    test_an_empty_filter_list_is_sent_as_empty()
    test_filter_types_and_escapes()
    test_max_results_bounds()
    test_filter_list_bound()
    test_filter_member_and_version_bounds()
    print("OK")
