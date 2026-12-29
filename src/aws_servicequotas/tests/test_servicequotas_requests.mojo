# The GetServiceQuota request aws_servicequotas builds, exactly: method,
# path, the awsJson 1.1 headers (X-Amz-Target
# `ServiceQuotasV20190624.GetServiceQuota` and Content-Type
# `application/x-amz-json-1.1`) and the body, members in the model's order
# and an unset ContextId absent. Rows: the two quotas an EC2 capacity check
# reads (Running On-Demand Standard instances, L-1216C47A, and All Standard
# Spot Instance Requests, L-34B43A08) for the service code `ec2`, and one
# with a ContextId. Then the model's lower bound, which
# `build_get_service_quota_request` checks before any byte is written: a
# service code or a quota code of length 0 is refused by name.
from aws_servicequotas.aws_servicequotas import (
    SERVICEQUOTAS_CONTENT_TYPE,
    SERVICEQUOTAS_SERVICE,
    SERVICEQUOTAS_TARGET_PREFIX,
    ServiceQuotasGetServiceQuotaRequest,
    build_get_service_quota_request,
)
from aws_core import AwsRequest
from std.testing import assert_equal, assert_raises


def _check_envelope(req: AwsRequest) raises:
    assert_equal(req.method, "POST")
    assert_equal(req.uri, "/")
    assert_equal(req.header(String("X-Amz-Target")), "ServiceQuotasV20190624.GetServiceQuota")
    assert_equal(req.header(String("Content-Type")), "application/x-amz-json-1.1")
    assert_equal(len(req.header_names), 2)


def test_wire_constants() raises:
    assert_equal(SERVICEQUOTAS_TARGET_PREFIX, "ServiceQuotasV20190624")
    assert_equal(SERVICEQUOTAS_CONTENT_TYPE, "application/x-amz-json-1.1")
    assert_equal(SERVICEQUOTAS_SERVICE, "servicequotas")


def test_running_on_demand_standard_instances() raises:
    var req = build_get_service_quota_request(
        ServiceQuotasGetServiceQuotaRequest(String("ec2"), String("L-1216C47A"))
    )
    _check_envelope(req)
    assert_equal(req.body_text(), '{"ServiceCode":"ec2","QuotaCode":"L-1216C47A"}')


def test_all_standard_spot_instance_requests() raises:
    var req = build_get_service_quota_request(
        ServiceQuotasGetServiceQuotaRequest(String("ec2"), String("L-34B43A08"))
    )
    _check_envelope(req)
    assert_equal(req.body_text(), '{"ServiceCode":"ec2","QuotaCode":"L-34B43A08"}')


def test_a_context_id_is_sent_after_the_codes() raises:
    var input = ServiceQuotasGetServiceQuotaRequest(String("ec2"), String("L-1216C47A"))
    input.set_context_id(String("arn:aws:ec2:us-east-1:123456789012:instance/i-0123456789abcdef0"))
    var req = build_get_service_quota_request(input)
    _check_envelope(req)
    assert_equal(
        req.body_text(),
        '{"ServiceCode":"ec2","QuotaCode":"L-1216C47A",'
        + '"ContextId":"arn:aws:ec2:us-east-1:123456789012:instance/i-0123456789abcdef0"}',
    )


def test_an_empty_code_is_refused_before_a_request_exists() raises:
    with assert_raises(contains="ServiceCode: the model states min length 1, got 0"):
        _ = build_get_service_quota_request(
            ServiceQuotasGetServiceQuotaRequest(String(""), String("L-1216C47A"))
        )
    with assert_raises(contains="QuotaCode: the model states min length 1, got 0"):
        _ = build_get_service_quota_request(
            ServiceQuotasGetServiceQuotaRequest(String("ec2"), String(""))
        )


def test_a_one_byte_code_is_inside_the_bound() raises:
    var req = build_get_service_quota_request(
        ServiceQuotasGetServiceQuotaRequest(String("e"), String("L"))
    )
    _check_envelope(req)
    assert_equal(req.body_text(), '{"ServiceCode":"e","QuotaCode":"L"}')


def main() raises:
    test_wire_constants()
    test_running_on_demand_standard_instances()
    test_all_standard_spot_instance_requests()
    test_a_context_id_is_sent_after_the_codes()
    test_an_empty_code_is_refused_before_a_request_exists()
    test_a_one_byte_code_is_inside_the_bound()
    print("OK")
