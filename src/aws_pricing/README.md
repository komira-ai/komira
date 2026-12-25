# aws_pricing

AWS Price List's GetProducts, generated at build time from botocore's pinned
`pricing` model (awsJson 1.1). The module `aws_pricing.aws_pricing` holds:

- `PricingGetProductsRequest`, `PricingFilter` and
  `build_get_products_request`, which returns an aws_core `AwsRequest` (POST
  `/`, `X-Amz-Target: AWSPriceListService.GetProducts`, the members in a JSON
  body, an unset member absent; the model's bounds are checked first);
- `parse_get_products_response`, which decodes a page (`FormatVersion`,
  `PriceList`, `NextToken`) from an aws_core `AwsResponse`; each `PriceList`
  item is a JSON document the service sends as a string, returned as that
  string;
- `resolve_get_products_endpoint`, which runs the service's published
  endpoint ruleset (`aws_pricing_endpoint_rules()`) over a
  `PricingEndpointConfig`.

It is generated in pure mode: there is no client and no transport, and no
other Price List operation. The generator does not make a client for
GetProducts, because the model marks `InternalErrorException` as retryable
and a generated client's send cannot retry a modeled-retryable error the way
botocore does. A caller signs a built request with aws_core's
`build_sigv4_signed_request` (signing name `pricing`) and sends it itself,
retrying as it sees fit. The package reads no environment.

Paging is by `NextToken`: send the request, read the page, and while the
answer has a `NextToken` set it on the same request (filters unchanged) and
send again; an answer with no `NextToken` is the last page.

## Examples

Build the catalog query for one service and read a page of the answer; the
second request carries the page's token:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from aws_core import AwsResponse
from aws_pricing.aws_pricing import PricingFilter, PricingGetProductsRequest
from aws_pricing.aws_pricing import build_get_products_request
from aws_pricing.aws_pricing import parse_get_products_response

var filters = List[PricingFilter]()
filters.append(PricingFilter(String("TERM_MATCH"), String("regionCode"), String("us-east-1")))
filters.append(PricingFilter(String("TERM_MATCH"), String("operatingSystem"), String("Linux")))
var input = PricingGetProductsRequest(String("AmazonEC2"))
input.set_filters(filters^)
input.set_format_version(String("aws_v1"))
input.set_max_results(Int32(100))
var req = build_get_products_request(input)
assert_equal(req.method, "POST")
assert_equal(req.uri, "/")
assert_equal(req.header(String("X-Amz-Target")), "AWSPriceListService.GetProducts")
assert_equal(req.header(String("Content-Type")), "application/x-amz-json-1.1")
assert_equal(
    req.body_text(),
    '{"ServiceCode":"AmazonEC2","Filters":['
    + '{"Type":"TERM_MATCH","Field":"regionCode","Value":"us-east-1"},'
    + '{"Type":"TERM_MATCH","Field":"operatingSystem","Value":"Linux"}],'
    + '"FormatVersion":"aws_v1","MaxResults":100}',
)

var page = parse_get_products_response(
    AwsResponse.of_text(
        200,
        String(
            '{"FormatVersion":"aws_v1","PriceList":["{\\"serviceCode\\":\\"AmazonEC2\\"}"],'
            + '"NextToken":"tok-2"}'
        ),
    )
)
var items = page.price_list.value().copy()
assert_equal(items[0], '{"serviceCode":"AmazonEC2"}')
assert_equal(page.next_token.value(), "tok-2")

input.set_next_token(page.next_token.value().copy())
var next = build_get_products_request(input)
assert_true(next.body_text().find('"NextToken":"tok-2"').or_else(-1) >= 0)
```

Resolve the endpoint of the call:

<!-- mojo-hidden
from std.testing import assert_equal
from aws_pricing.aws_pricing import PricingGetProductsRequest
-->
```mojo
from aws_pricing.aws_pricing import PricingEndpointConfig
from aws_pricing.aws_pricing import aws_pricing_endpoint_rules
from aws_pricing.aws_pricing import resolve_get_products_endpoint

var input = PricingGetProductsRequest(String("AmazonEC2"))
var resolved = resolve_get_products_endpoint(
    aws_pricing_endpoint_rules(),
    PricingEndpointConfig(String("us-east-1")),
    input,
)
assert_equal(resolved.url, "https://api.pricing.us-east-1.amazonaws.com")

var fips = PricingEndpointConfig(String("us-east-1"))
fips.use_fips = Optional[Bool](True)
var fips_resolved = resolve_get_products_endpoint(aws_pricing_endpoint_rules(), fips, input)
assert_equal(fips_resolved.url, "https://api.pricing-fips.us-east-1.amazonaws.com")
```
