# A paged GetProducts call reads every page. A fake of the service holds
# three pages, each keyed by the NextToken it expects on the request (none,
# `tok-2`, `tok-3`); it checks the token and the filters in the JSON body of
# every request it is given and refuses a request that differs, then answers
# the page. The walk builds each request with `build_get_products_request`,
# parses the answer with `parse_get_products_response` and sets the next
# token from the result until the answer has none. Proven: three requests,
# every item of every page in order, the filters identical on every page,
# the walk stopping at the page with no token, and the fake refusing a
# request that carries the wrong token.
from aws_pricing.aws_pricing import (
    PRICING_FILTER_TYPE_TERM_MATCH,
    PricingFilter,
    PricingGetProductsRequest,
    build_get_products_request,
    parse_get_products_response,
)
from aws_core import AwsRequest, AwsResponse
from json import parse_json_value
from std.testing import assert_equal, assert_raises


comptime _FILTERS = (
    '[{"Type":"TERM_MATCH","Field":"regionCode","Value":"us-east-1"},'
    + '{"Type":"TERM_MATCH","Field":"operatingSystem","Value":"Linux"},'
    + '{"Type":"TERM_MATCH","Field":"tenancy","Value":"Shared"},'
    + '{"Type":"TERM_MATCH","Field":"preInstalledSw","Value":"NA"},'
    + '{"Type":"TERM_MATCH","Field":"capacitystatus","Value":"Used"}]'
)


def _wire_item(sku: String) -> String:
    return String(
        '"{\\"product\\":{\\"sku\\":\\"' + sku + '\\"},\\"serviceCode\\":\\"AmazonEC2\\"}"'
    )


def _doc(sku: String) -> String:
    return String('{"product":{"sku":"' + sku + '"},"serviceCode":"AmazonEC2"}')


struct _FakePricing(Movable):
    """Answers page `calls` when the request carries that page's token."""

    var tokens: List[String]
    var bodies: List[String]
    var calls: Int

    def __init__(out self):
        self.tokens = List[String]()
        self.bodies = List[String]()
        self.calls = 0

    def add_page(mut self, var token: String, var body: String):
        self.tokens.append(token^)
        self.bodies.append(body^)

    def answer(mut self, req: AwsRequest) raises -> AwsResponse:
        if self.calls >= len(self.bodies):
            raise Error("request past the last page")
        var body = parse_json_value(req.body_text())
        var want = self.tokens[self.calls].copy()
        if want == "":
            if body.has(String("NextToken")):
                raise Error("page 1 was sent a token")
        else:
            if not body.has(String("NextToken")):
                raise Error(String("expected token ") + want + String(", the request had none"))
            var got = body.get(String("NextToken")).as_string()
            if got != want:
                raise Error(String("expected token ") + want + String(", got ") + got)
        if body.get(String("ServiceCode")).as_string() != "AmazonEC2":
            raise Error("the service code changed")
        if body.get(String("Filters")).serialize() != String(_FILTERS):
            raise Error("the filters changed")
        var page = self.bodies[self.calls].copy()
        self.calls += 1
        return AwsResponse.of_text(200, page^)


def _fake() -> _FakePricing:
    var fake = _FakePricing()
    fake.add_page(
        String(""),
        String(
            '{"FormatVersion":"aws_v1","PriceList":['
            + _wire_item(String("P1A"))
            + ","
            + _wire_item(String("P1B"))
            + '],"NextToken":"tok-2"}'
        ),
    )
    fake.add_page(
        String("tok-2"),
        String(
            '{"FormatVersion":"aws_v1","PriceList":['
            + _wire_item(String("P2A"))
            + '],"NextToken":"tok-3"}'
        ),
    )
    fake.add_page(
        String("tok-3"),
        String(
            '{"FormatVersion":"aws_v1","PriceList":['
            + _wire_item(String("P3A"))
            + ","
            + _wire_item(String("P3B"))
            + "]}"
        ),
    )
    return fake^


def _term(field: String, value: String) -> PricingFilter:
    return PricingFilter(String(PRICING_FILTER_TYPE_TERM_MATCH), field.copy(), value.copy())


def _query() -> PricingGetProductsRequest:
    var filters = List[PricingFilter]()
    filters.append(_term(String("regionCode"), String("us-east-1")))
    filters.append(_term(String("operatingSystem"), String("Linux")))
    filters.append(_term(String("tenancy"), String("Shared")))
    filters.append(_term(String("preInstalledSw"), String("NA")))
    filters.append(_term(String("capacitystatus"), String("Used")))
    var input = PricingGetProductsRequest(String("AmazonEC2"))
    input.set_filters(filters^)
    input.set_format_version(String("aws_v1"))
    input.set_max_results(Int32(100))
    return input^


def _walk(mut fake: _FakePricing, mut items: List[String]) raises -> Int:
    """Reads pages until an answer has no NextToken; returns the requests made."""
    var input = _query()
    var requests = 0
    while True:
        var resp = fake.answer(build_get_products_request(input))
        requests += 1
        var page = parse_get_products_response(resp)
        if page.price_list:
            var list = page.price_list.value().copy()
            for i in range(len(list)):
                items.append(list[i].copy())
        if page.next_token:
            input.set_next_token(page.next_token.value().copy())
        else:
            break
    return requests


def test_a_paged_call_reads_every_page() raises:
    var fake = _fake()
    var items = List[String]()
    var requests = _walk(fake, items)
    assert_equal(requests, 3)
    assert_equal(fake.calls, 3)
    assert_equal(len(items), 5)
    assert_equal(items[0], _doc(String("P1A")))
    assert_equal(items[1], _doc(String("P1B")))
    assert_equal(items[2], _doc(String("P2A")))
    assert_equal(items[3], _doc(String("P3A")))
    assert_equal(items[4], _doc(String("P3B")))


def test_the_walk_stops_at_a_single_last_page() raises:
    var fake = _FakePricing()
    fake.add_page(String(""), String('{"FormatVersion":"aws_v1","PriceList":[]}'))
    var items = List[String]()
    assert_equal(_walk(fake, items), 1)
    assert_equal(len(items), 0)


def test_the_fake_refuses_a_token_it_was_not_given() raises:
    # The first request again, where the second page's token is expected.
    var fake = _fake()
    _ = fake.answer(build_get_products_request(_query()))
    with assert_raises(contains="expected token tok-2, the request had none"):
        _ = fake.answer(build_get_products_request(_query()))
    var wrong = _query()
    wrong.set_next_token(String("tok-3"))
    with assert_raises(contains="expected token tok-2, got tok-3"):
        _ = fake.answer(build_get_products_request(wrong))
    assert_equal(fake.calls, 1)


def test_the_fake_refuses_a_changed_filter_set() raises:
    var fake = _fake()
    var other = PricingGetProductsRequest(String("AmazonEC2"))
    var one = List[PricingFilter]()
    one.append(_term(String("regionCode"), String("us-east-1")))
    other.set_filters(one^)
    with assert_raises(contains="the filters changed"):
        _ = fake.answer(build_get_products_request(other))
    assert_equal(fake.calls, 0)


def test_the_fake_refuses_a_request_past_the_last_page() raises:
    var fake = _fake()
    var items = List[String]()
    _ = _walk(fake, items)
    with assert_raises(contains="request past the last page"):
        _ = fake.answer(build_get_products_request(_query()))


def main() raises:
    test_a_paged_call_reads_every_page()
    test_the_walk_stops_at_a_single_last_page()
    test_the_fake_refuses_a_token_it_was_not_given()
    test_the_fake_refuses_a_changed_filter_set()
    test_the_fake_refuses_a_request_past_the_last_page()
    print("OK")
