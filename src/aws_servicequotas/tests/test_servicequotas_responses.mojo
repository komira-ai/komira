# The GetServiceQuota answer aws_servicequotas decodes, and the error forms
# Service Quotas answers with. The wire texts are written here from the
# Service Quotas API reference's shapes, with made-up account ids and ARNs.
#
# Answers: a full Quota (codes, names, the value as a double, unit,
# adjustable and global flags, the usage metric with its dimensions map,
# the period, the applied level), a value with a fraction, a value written
# as an integer, an answer with no Quota, and an empty body.
#
# Errors. Service Quotas is awsJson 1.1: the body's `__type` names the error
# shape (bare, or as `<namespace>#<name>`), which aws_core's
# `aws_json_error_info` reads as the code, or the X-Amzn-Errortype header
# does, and its message is in `Message`; the modeled error shapes carry it.
# A quota the account holds no entry for is a NoSuchResourceException,
# a refused caller an AccessDeniedException, and a TooManyRequestsException
# is a throttling code to aws_core's retry classifier, as it is to botocore.
from aws_servicequotas.aws_servicequotas import (
    ServiceQuotasAccessDeniedException,
    ServiceQuotasNoSuchResourceException,
    ServiceQuotasTooManyRequestsException,
    parse_get_service_quota_response,
)
from aws_core import (
    AwsResponse,
    aws_is_error_status,
    aws_is_throttling_code,
    aws_is_transient_code,
    aws_json_error_info,
)
from json import parse_json_value
from std.testing import assert_equal, assert_false, assert_raises, assert_true


comptime _ARN = "arn:aws:servicequotas:us-east-1:123456789012:ec2/L-1216C47A"


def _ok(body: String) -> AwsResponse:
    return AwsResponse.of_text(200, body)


def test_a_full_quota() raises:
    var r = parse_get_service_quota_response(
        _ok(
            String('{"Quota":{"ServiceCode":"ec2","ServiceName":"Amazon Elastic Compute Cloud (Amazon EC2)",')
            + '"QuotaArn":"' + _ARN + '","QuotaCode":"L-1216C47A",'
            + '"QuotaName":"Running On-Demand Standard (A, C, D, H, I, M, R, T, Z) instances",'
            + '"Value":256.0,"Unit":"None","Adjustable":true,"GlobalQuota":false,'
            + '"UsageMetric":{"MetricNamespace":"AWS/EC2","MetricName":"ResourceCount",'
            + '"MetricDimensions":{"Class":"Standard/OnDemand","Resource":"vCPU","Service":"EC2","Type":"Resource"},'
            + '"MetricStatisticRecommendation":"Maximum"},'
            + '"Period":{"PeriodValue":1,"PeriodUnit":"DAY"},'
            + '"QuotaAppliedAtLevel":"ACCOUNT"}}'
        )
    )
    var q = r.quota.value().copy()
    assert_equal(q.service_code.value(), "ec2")
    assert_equal(q.service_name.value(), "Amazon Elastic Compute Cloud (Amazon EC2)")
    assert_equal(q.quota_arn.value(), _ARN)
    assert_equal(q.quota_code.value(), "L-1216C47A")
    assert_equal(q.quota_name.value(), "Running On-Demand Standard (A, C, D, H, I, M, R, T, Z) instances")
    assert_equal(q.value.value(), 256.0)
    assert_equal(q.unit.value(), "None")
    assert_true(q.adjustable.value())
    assert_false(q.global_quota.value())
    assert_equal(q.quota_applied_at_level.value(), "ACCOUNT")
    var metric = q.usage_metric.value().copy()
    assert_equal(metric.metric_namespace.value(), "AWS/EC2")
    assert_equal(metric.metric_name.value(), "ResourceCount")
    assert_equal(metric.metric_statistic_recommendation.value(), "Maximum")
    var dims = metric.metric_dimensions.value().copy()
    assert_equal(len(dims), 4)
    assert_equal(dims["Class"], "Standard/OnDemand")
    assert_equal(dims["Resource"], "vCPU")
    assert_equal(dims["Service"], "EC2")
    assert_equal(dims["Type"], "Resource")
    var period = q.period.value().copy()
    assert_equal(period.period_value.value(), Int32(1))
    assert_equal(period.period_unit.value(), "DAY")
    # A member the answer does not carry is absent, not defaulted.
    assert_false(Bool(q.error_reason))
    assert_false(Bool(q.quota_context))
    assert_false(Bool(q.description))


def test_a_value_with_a_fraction() raises:
    var r = parse_get_service_quota_response(
        _ok(String('{"Quota":{"QuotaCode":"L-34B43A08","Value":12.5,"Adjustable":false,"GlobalQuota":true}}'))
    )
    var q = r.quota.value().copy()
    assert_equal(q.value.value(), 12.5)
    assert_false(q.adjustable.value())
    assert_true(q.global_quota.value())


def test_a_value_written_as_an_integer() raises:
    var r = parse_get_service_quota_response(_ok(String('{"Quota":{"QuotaCode":"L-34B43A08","Value":5}}')))
    assert_equal(r.quota.value().value.value(), 5.0)


def test_a_zero_value_is_present() raises:
    var r = parse_get_service_quota_response(_ok(String('{"Quota":{"Value":0.0}}')))
    var q = r.quota.value().copy()
    assert_true(Bool(q.value))
    assert_equal(q.value.value(), 0.0)


def test_an_answer_with_no_quota() raises:
    var r = parse_get_service_quota_response(_ok(String("{}")))
    assert_false(Bool(r.quota))
    var nulled = parse_get_service_quota_response(_ok(String('{"Quota":null}')))
    assert_false(Bool(nulled.quota))


def test_an_empty_body_is_no_quota() raises:
    var r = parse_get_service_quota_response(_ok(String("")))
    assert_false(Bool(r.quota))


def test_a_body_that_is_not_json_is_refused() raises:
    with assert_raises():
        _ = parse_get_service_quota_response(_ok(String("not json")))


def test_no_such_resource() raises:
    var resp = AwsResponse.of_text(
        400,
        String(
            '{"__type":"NoSuchResourceException",'
            + '"Message":"The requested resource does not exist."}'
        ),
    )
    resp.add_header(String("x-amzn-RequestId"), String("0f8fad5b-d9cb-469f-a165-70867728950e"))
    assert_true(aws_is_error_status(resp.status))
    var info = aws_json_error_info(resp)
    assert_equal(info.code, "NoSuchResourceException")
    assert_equal(info.message, "The requested resource does not exist.")
    assert_equal(info.request_id, "0f8fad5b-d9cb-469f-a165-70867728950e")
    var e = ServiceQuotasNoSuchResourceException.from_aws_json(parse_json_value(resp.body_text()))
    assert_equal(e.message.value(), "The requested resource does not exist.")
    # An account with no entry for the quota is not a retry case.
    assert_false(aws_is_throttling_code(info.code))
    assert_false(aws_is_transient_code(info.code))


def test_a_code_in_the_header_or_with_a_namespace() raises:
    var by_header = AwsResponse.of_text(400, String('{"Message":"The requested resource does not exist."}'))
    by_header.add_header(String("X-Amzn-Errortype"), String("NoSuchResourceException"))
    assert_equal(aws_json_error_info(by_header).code, "NoSuchResourceException")
    var namespaced = AwsResponse.of_text(
        400,
        String('{"__type":"com.amazonaws.servicequotas#NoSuchResourceException","Message":"gone"}'),
    )
    var info = aws_json_error_info(namespaced)
    assert_equal(info.code, "NoSuchResourceException")
    assert_equal(info.message, "gone")


def test_too_many_requests() raises:
    var resp = AwsResponse.of_text(
        400,
        String('{"__type":"TooManyRequestsException","Message":"Too many requests."}'),
    )
    assert_true(aws_is_error_status(resp.status))
    var info = aws_json_error_info(resp)
    assert_equal(info.code, "TooManyRequestsException")
    assert_equal(info.message, "Too many requests.")
    var e = ServiceQuotasTooManyRequestsException.from_aws_json(parse_json_value(resp.body_text()))
    assert_equal(e.message.value(), "Too many requests.")
    # botocore's retry table lists TooManyRequestsException as a throttling
    # error, and aws_core's classifier says the same.
    assert_true(aws_is_throttling_code(info.code))


def test_access_denied() raises:
    var resp = AwsResponse.of_text(
        400,
        String(
            '{"__type":"AccessDeniedException","Message":"User: arn:aws:iam::123456789012:user/example'
            + ' is not authorized to perform: servicequotas:GetServiceQuota"}'
        ),
    )
    var info = aws_json_error_info(resp)
    assert_equal(info.code, "AccessDeniedException")
    var e = ServiceQuotasAccessDeniedException.from_aws_json(parse_json_value(resp.body_text()))
    assert_true(e.message.value().find("servicequotas:GetServiceQuota").or_else(-1) >= 0)
    assert_false(aws_is_throttling_code(info.code))
    assert_false(aws_is_transient_code(info.code))


def test_an_error_shape_without_a_message() raises:
    var e = ServiceQuotasNoSuchResourceException.from_aws_json(parse_json_value(String("{}")))
    assert_false(Bool(e.message))


def main() raises:
    test_a_full_quota()
    test_a_value_with_a_fraction()
    test_a_value_written_as_an_integer()
    test_a_zero_value_is_present()
    test_an_answer_with_no_quota()
    test_an_empty_body_is_no_quota()
    test_a_body_that_is_not_json_is_refused()
    test_no_such_resource()
    test_a_code_in_the_header_or_with_a_namespace()
    test_too_many_requests()
    test_access_denied()
    test_an_error_shape_without_a_message()
    print("OK")
