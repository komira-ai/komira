# The GetProducts responses aws_pricing decodes, and the error forms the
# Price List service answers with. The wire texts are written here from the
# AWS Price List API reference (GetProducts: `FormatVersion`, `PriceList`,
# `NextToken`; "Common Errors"), with made-up SKUs and tokens. Each
# `PriceList` item is a JSON document carried as a string, as the service
# sends it: the parser returns the string whole, and the document inside
# reads with the json package.
#
# Errors. The model's GetProducts error shapes carry one member, `Message`.
# A caller reads a failure through aws_core's `aws_json_error_info`: the
# code from the `X-Amzn-Errortype` header when the response has one, else
# the body's `__type`, either one cut to the short name; the message from
# `Message`; the request id from `x-amzn-RequestId`. A throttled answer is
# recognised with `aws_is_throttling_code`; this service's other errors are
# not throttling.
from aws_pricing.aws_pricing import (
    PricingAccessDeniedException,
    PricingExpiredNextTokenException,
    PricingInternalErrorException,
    PricingInvalidNextTokenException,
    PricingNotFoundException,
    PricingThrottlingException,
    parse_get_products_response,
)
from aws_core import (
    AwsResponse,
    aws_is_error_status,
    aws_is_throttling_code,
    aws_json_error_info,
)
from json import parse_json_value
from std.testing import assert_equal, assert_false, assert_raises, assert_true


def _wire_item(sku: String) -> String:
    """A price list item as it travels: a JSON document inside a JSON string."""
    return String(
        '"{\\"product\\":{\\"sku\\":\\"' + sku + '\\"},\\"serviceCode\\":\\"AmazonEC2\\"}"'
    )


def _doc(sku: String) -> String:
    """The document a `_wire_item` carries once the string is read."""
    return String('{"product":{"sku":"' + sku + '"},"serviceCode":"AmazonEC2"}')


def test_a_page_with_a_next_token() raises:
    var body = String(
        '{"FormatVersion":"aws_v1","PriceList":['
        + _wire_item(String("SKU1"))
        + ","
        + _wire_item(String("SKU2"))
        + '],"NextToken":"tok-2"}'
    )
    var resp = parse_get_products_response(AwsResponse.of_text(200, body))
    assert_equal(resp.format_version.value(), "aws_v1")
    var items = resp.price_list.value().copy()
    assert_equal(len(items), 2)
    assert_equal(items[0], _doc(String("SKU1")))
    assert_equal(items[1], _doc(String("SKU2")))
    assert_equal(resp.next_token.value(), "tok-2")


def test_an_item_is_a_json_document() raises:
    var body = String('{"PriceList":[' + _wire_item(String("SKU7")) + "]}")
    var resp = parse_get_products_response(AwsResponse.of_text(200, body))
    var items = resp.price_list.value().copy()
    var item = parse_json_value(items[0].copy())
    assert_equal(item.get(String("serviceCode")).as_string(), "AmazonEC2")
    assert_equal(item.get(String("product")).get(String("sku")).as_string(), "SKU7")


def test_the_last_page_has_no_token() raises:
    var body = String(
        '{"FormatVersion":"aws_v1","PriceList":[' + _wire_item(String("SKU3")) + "]}"
    )
    var resp = parse_get_products_response(AwsResponse.of_text(200, body))
    assert_equal(len(resp.price_list.value()), 1)
    assert_false(Bool(resp.next_token))


def test_an_empty_price_list() raises:
    var resp = parse_get_products_response(
        AwsResponse.of_text(200, String('{"FormatVersion":"aws_v1","PriceList":[]}'))
    )
    assert_true(Bool(resp.price_list))
    assert_equal(len(resp.price_list.value()), 0)
    assert_false(Bool(resp.next_token))


def test_null_members_unknown_keys_and_empty_body() raises:
    var nulls = parse_get_products_response(
        AwsResponse.of_text(
            200,
            String('{"PriceList":null,"NextToken":null,"FutureMember":{"x":1}}'),
        )
    )
    assert_false(Bool(nulls.price_list))
    assert_false(Bool(nulls.next_token))
    assert_false(Bool(nulls.format_version))
    var empty = parse_get_products_response(AwsResponse.of_text(200, String("")))
    assert_false(Bool(empty.price_list))
    assert_false(Bool(empty.next_token))


def test_a_body_that_is_not_json_is_refused() raises:
    with assert_raises():
        _ = parse_get_products_response(
            AwsResponse.of_text(200, String('{"PriceList":["{}"'))
        )


def test_throttling_is_read_from_the_body() raises:
    var resp = AwsResponse.of_text(
        400,
        String(
            '{"__type":"com.amazonaws.pricing#ThrottlingException",'
            + '"Message":"Rate exceeded"}'
        ),
    )
    resp.add_header(String("x-amzn-RequestId"), String("5c1f2a9e-0000-4000-8000-1234567890ab"))
    assert_true(aws_is_error_status(resp.status))
    var info = aws_json_error_info(resp)
    assert_equal(info.status, 400)
    assert_equal(info.code, "ThrottlingException")
    assert_equal(info.message, "Rate exceeded")
    assert_equal(info.request_id, "5c1f2a9e-0000-4000-8000-1234567890ab")
    assert_true(aws_is_throttling_code(info.code))


def test_error_codes_of_the_model() raises:
    var codes = List[String]()
    codes.append(String("InvalidNextTokenException"))
    codes.append(String("AccessDeniedException"))
    codes.append(String("NotFoundException"))
    codes.append(String("ExpiredNextTokenException"))
    codes.append(String("InternalErrorException"))
    codes.append(String("InvalidParameterException"))
    for i in range(len(codes)):
        var resp = AwsResponse.of_text(
            400,
            String('{"__type":"' + codes[i] + '","Message":"m ' + codes[i] + '"}'),
        )
        var info = aws_json_error_info(resp)
        assert_equal(info.code, codes[i])
        assert_equal(info.message, "m " + codes[i])
        assert_false(aws_is_throttling_code(info.code))


def test_error_from_the_header() raises:
    # X-Amzn-Errortype wins over the body, and its `:<uri>` tail is cut.
    var resp = AwsResponse.of_text(
        400,
        String('{"__type":"InvalidNextTokenException","Message":"bad token"}'),
    )
    resp.add_header(
        String("X-Amzn-Errortype"),
        String("AccessDeniedException:http://internal.example/coral/com.amazonaws.pricing/"),
    )
    var info = aws_json_error_info(resp)
    assert_equal(info.code, "AccessDeniedException")
    assert_equal(info.message, "bad token")
    assert_false(aws_is_throttling_code(info.code))


def test_error_without_a_code() raises:
    # A gateway's HTML 503 names no code: the status is what is left.
    var info = aws_json_error_info(
        AwsResponse.of_text(503, String("<html>Service Unavailable</html>"))
    )
    assert_equal(info.status, 503)
    assert_equal(info.code, "")
    assert_equal(info.message, "")
    assert_false(aws_is_throttling_code(info.code))


def test_generated_error_shapes_carry_the_message() raises:
    var body = parse_json_value(String('{"__type":"X","Message":"the message"}'))
    assert_equal(PricingThrottlingException.from_aws_json(body).message.value(), "the message")
    assert_equal(PricingAccessDeniedException.from_aws_json(body).message.value(), "the message")
    assert_equal(PricingInvalidNextTokenException.from_aws_json(body).message.value(), "the message")
    assert_equal(PricingExpiredNextTokenException.from_aws_json(body).message.value(), "the message")
    assert_equal(PricingNotFoundException.from_aws_json(body).message.value(), "the message")
    assert_equal(PricingInternalErrorException.from_aws_json(body).message.value(), "the message")
    var bare = parse_json_value(String("{}"))
    assert_false(Bool(PricingNotFoundException.from_aws_json(bare).message))


def main() raises:
    test_a_page_with_a_next_token()
    test_an_item_is_a_json_document()
    test_the_last_page_has_no_token()
    test_an_empty_price_list()
    test_null_members_unknown_keys_and_empty_body()
    test_a_body_that_is_not_json_is_refused()
    test_throttling_is_read_from_the_body()
    test_error_codes_of_the_model()
    test_error_from_the_header()
    test_error_without_a_code()
    test_generated_error_shapes_carry_the_message()
    print("OK")
