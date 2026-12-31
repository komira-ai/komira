# Where aws_pricing sends GetProducts.
#
# The endpoint comes from the Price List service's published endpoint
# ruleset, embedded in the generated module and resolved over
# `PricingEndpointConfig`. Rows: every case of botocore's pricing endpoint
# tests (read from the pinned archive at test time, never copied), then the
# cases a caller of this library depends on, by name: the regional default,
# FIPS, dual-stack, a custom endpoint (LocalStack), and the ruleset's
# refusals. Last, `aws_pricing_host`, the host name the module also exports:
# the regional name for a region, and an empty region refused by name.
from json import (
    JSON_ARRAY,
    JSON_BOOL,
    JSON_NUMBER,
    JSON_OBJECT,
    JSON_STRING,
    JsonValue,
    parse_json_value,
)
from aws_core import (
    EndpointRuleSet,
    ResolvedEndpoint,
    aws_signing_target,
)
from aws_pricing.aws_pricing import (
    PricingEndpointConfig,
    PricingGetProductsRequest,
    aws_pricing_endpoint_rules,
    aws_pricing_host,
    build_get_products_request,
    resolve_get_products_endpoint,
)
from std.testing import assert_equal, assert_raises


comptime _CASES = "tests/functional/endpoint-rules/pricing/endpoint-tests-1.json"

# The case counts at the pinned botocore release: a shrunken file cannot
# pass as the suite.
comptime _EXPECTED_CASES = 22
comptime _EXPECTED_ERROR_CASES = 3


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _find(v: JsonValue, key: String) -> Int:
    if v.kind != JSON_OBJECT:
        return -1
    for i in range(len(v.obj_keys)):
        if v.obj_keys[i] == key:
            return i
    return -1


def _member_or_empty(v: JsonValue, key: String) -> JsonValue:
    var i = _find(v, key)
    if i < 0:
        return JsonValue.empty_object()
    return v.children[i].copy()


def _json_equal(a: JsonValue, b: JsonValue) -> Bool:
    """Structural equality: object members by key in any order."""
    if a.kind != b.kind:
        return False
    if a.kind == JSON_BOOL:
        return a.bool_val == b.bool_val
    if a.kind == JSON_STRING or a.kind == JSON_NUMBER:
        return a.text == b.text
    if a.kind == JSON_ARRAY:
        if len(a.children) != len(b.children):
            return False
        for i in range(len(a.children)):
            if not _json_equal(a.children[i], b.children[i]):
                return False
        return True
    if a.kind == JSON_OBJECT:
        if len(a.obj_keys) != len(b.obj_keys):
            return False
        for i in range(len(a.obj_keys)):
            var j = _find(b, a.obj_keys[i])
            if j < 0 or not _json_equal(a.children[i], b.children[j]):
                return False
        return True
    return True


def _case_config(tc: JsonValue) raises -> PricingEndpointConfig:
    """The generated config holding exactly the case's parameters."""
    var c = PricingEndpointConfig()
    var pi = _find(tc, "params")
    if pi < 0:
        return c^
    ref p = tc.children[pi]
    for i in range(len(p.obj_keys)):
        ref name = p.obj_keys[i]
        ref v = p.children[i]
        if name == "Region" and v.kind == JSON_STRING:
            c.region = Optional[String](v.text)
        elif name == "Endpoint" and v.kind == JSON_STRING:
            c.endpoint = Optional[String](v.text)
        elif name == "UseFIPS" and v.kind == JSON_BOOL:
            c.use_fips = Optional[Bool](v.bool_val)
        elif name == "UseDualStack" and v.kind == JSON_BOOL:
            c.use_dual_stack = Optional[Bool](v.bool_val)
        else:
            raise Error("a case parameter the pricing config has no field for: " + name)
    return c^


def _check_case(rules: EndpointRuleSet, tc: JsonValue, mut why: String) raises -> Bool:
    var config = _case_config(tc)
    var input = PricingGetProductsRequest(String("AmazonEC2"))
    ref expect = tc.children[_find(tc, "expect")]
    var ei = _find(expect, "endpoint")
    if ei >= 0:
        ref want = expect.children[ei]
        var url = want.children[_find(want, "url")].text
        try:
            var got = resolve_get_products_endpoint(rules, config, input)
            if got.url != url:
                why = "url " + got.url + ", expected " + url
                return False
            var props = _member_or_empty(want, "properties")
            if not _json_equal(got.properties, props):
                why = "properties " + got.properties.serialize() + ", expected " + props.serialize()
                return False
            var headers = _member_or_empty(want, "headers")
            if not _json_equal(got.headers, headers):
                why = "headers " + got.headers.serialize() + ", expected " + headers.serialize()
                return False
            if config.region:
                var region = config.region.value()
                var t = aws_signing_target(got, region, String("pricing"))
                if t.signing_name != "pricing" or t.signing_region != region:
                    why = "signs as " + t.signing_name + "/" + t.signing_region
                    return False
            else:
                # A custom endpoint needs no region to resolve, and there is
                # then none to sign with.
                try:
                    _ = aws_signing_target(got, String(""), String("pricing"))
                    why = "signed with no region"
                    return False
                except e:
                    if String(e).find("no signing region").or_else(-1) < 0:
                        why = "signing refused with: " + String(e)
                        return False
        except e:
            why = "raised: " + String(e)
            return False
        return True
    var msg = expect.children[_find(expect, "error")].text
    try:
        var got = resolve_get_products_endpoint(rules, config, input)
        why = "endpoint " + got.url + ", expected the error '" + msg + "'"
        return False
    except e:
        if String(e).find(msg).or_else(-1) < 0:
            why = "raised '" + String(e) + "', expected '" + msg + "'"
            return False
    return True


def test_botocore_endpoint_cases() raises:
    var rules = aws_pricing_endpoint_rules()
    var doc = parse_json_value(_read(_CASES))
    ref cases = doc.children[_find(doc, "testCases")]
    var n = len(cases.children)
    assert_equal(n, _EXPECTED_CASES, "the staged pricing endpoint cases")
    var errors = 0
    var failed = 0
    var report = String("")
    for i in range(n):
        ref tc = cases.children[i]
        ref expect = tc.children[_find(tc, "expect")]
        if _find(expect, "error") >= 0:
            errors += 1
        var why = String("")
        if not _check_case(rules, tc, why):
            failed += 1
            var d = _find(tc, "documentation")
            report += "  " + (tc.children[d].text if d >= 0 else String("")) + ": " + why + "\n"
    assert_equal(errors, _EXPECTED_ERROR_CASES, "the error cases")
    if failed > 0:
        raise Error(String(failed) + " of " + String(n) + " pricing endpoint cases failed:\n" + report)


# ---- the cases this library's callers depend on -------------------------------


def _resolve(config: PricingEndpointConfig) raises -> ResolvedEndpoint:
    return resolve_get_products_endpoint(
        aws_pricing_endpoint_rules(),
        config,
        PricingGetProductsRequest(String("AmazonEC2")),
    )


def test_regional_default() raises:
    var got = _resolve(PricingEndpointConfig(String("us-east-1")))
    assert_equal(got.url, "https://api.pricing.us-east-1.amazonaws.com")
    var t = aws_signing_target(got, String("us-east-1"), String("pricing"))
    assert_equal(t.signing_name, "pricing")
    assert_equal(t.signing_region, "us-east-1")
    assert_equal(t.endpoint.host_header(), "api.pricing.us-east-1.amazonaws.com")
    assert_equal(
        _resolve(PricingEndpointConfig(String("eu-central-1"))).url,
        "https://api.pricing.eu-central-1.amazonaws.com",
    )
    assert_equal(
        _resolve(PricingEndpointConfig(String("ap-south-1"))).url,
        "https://api.pricing.ap-south-1.amazonaws.com",
    )
    var cn = _resolve(PricingEndpointConfig(String("cn-north-1")))
    assert_equal(cn.url, "https://api.pricing.cn-north-1.amazonaws.com.cn")


def test_fips_and_dual_stack() raises:
    var fips = PricingEndpointConfig(String("us-east-1"))
    fips.use_fips = Optional[Bool](True)
    assert_equal(_resolve(fips).url, "https://api.pricing-fips.us-east-1.amazonaws.com")
    var dual = PricingEndpointConfig(String("us-east-1"))
    dual.use_dual_stack = Optional[Bool](True)
    assert_equal(_resolve(dual).url, "https://api.pricing.us-east-1.api.aws")
    var both = PricingEndpointConfig(String("us-east-1"))
    both.use_fips = Optional[Bool](True)
    both.use_dual_stack = Optional[Bool](True)
    assert_equal(_resolve(both).url, "https://api.pricing-fips.us-east-1.api.aws")


def test_custom_endpoint() raises:
    var config = PricingEndpointConfig(String("us-east-1"))
    config.endpoint = Optional[String](String("http://127.0.0.1:4566"))
    var got = _resolve(config)
    assert_equal(got.url, "http://127.0.0.1:4566")
    var t = aws_signing_target(got, String("us-east-1"), String("pricing"))
    assert_equal(t.endpoint.host_header(), "127.0.0.1:4566")
    assert_equal(t.signing_region, "us-east-1")
    assert_equal(
        t.endpoint.url_for(
            build_get_products_request(PricingGetProductsRequest(String("AmazonEC2"))).uri
        ),
        "http://127.0.0.1:4566/",
    )


def test_ruleset_refusals() raises:
    with assert_raises(contains="Invalid Configuration: Missing Region"):
        _ = _resolve(PricingEndpointConfig())
    var fips = PricingEndpointConfig(String("us-east-1"))
    fips.endpoint = Optional[String](String("http://127.0.0.1:4566"))
    fips.use_fips = Optional[Bool](True)
    with assert_raises(contains="FIPS and custom endpoint are not supported"):
        _ = _resolve(fips)
    var dual = PricingEndpointConfig(String("us-east-1"))
    dual.endpoint = Optional[String](String("http://127.0.0.1:4566"))
    dual.use_dual_stack = Optional[Bool](True)
    with assert_raises(contains="Dualstack and custom endpoint are not supported"):
        _ = _resolve(dual)


def test_the_host_of_a_region() raises:
    assert_equal(aws_pricing_host(String("us-east-1")), "api.pricing.us-east-1.amazonaws.com")
    assert_equal(aws_pricing_host(String("eu-central-1")), "api.pricing.eu-central-1.amazonaws.com")
    with assert_raises(contains="aws_pricing_host: REFUSED an EMPTY region"):
        _ = aws_pricing_host(String(""))


def main() raises:
    test_botocore_endpoint_cases()
    test_regional_default()
    test_fips_and_dual_stack()
    test_custom_endpoint()
    test_ruleset_refusals()
    test_the_host_of_a_region()
    print("OK")
