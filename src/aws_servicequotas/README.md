# aws_servicequotas

An AWS Service Quotas client for reading one applied quota, generated at
build time from botocore's pinned `service-quotas` model (awsJson 1.1). The
module `aws_servicequotas.aws_servicequotas` holds, for GetServiceQuota:

- a request struct (`ServiceQuotasGetServiceQuotaRequest`) and its builder
  `build_get_service_quota_request`, which returns an aws_core `AwsRequest`
  (POST `/`, `X-Amz-Target: ServiceQuotasV20190624.GetServiceQuota`, a JSON
  body), refusing an empty service code or quota code before a request
  exists;
- a response parser `parse_get_service_quota_response` over an aws_core
  `AwsResponse`, and the modeled error shapes, each read with
  `from_aws_json`;
- an endpoint resolver `resolve_get_service_quota_endpoint`, which runs the
  service's published endpoint ruleset
  (`aws_servicequotas_endpoint_rules()`) over a
  `ServiceQuotasEndpointConfig`;
- `ServiceQuotasClient`, which resolves each call's endpoint, signs it with
  SigV4 (signing name `servicequotas`) and sends it over the http_core
  `Connector` it is given, on the caller's runtime and reactor
  (`get_service_quota[Rt](request, reactor)`), retried as botocore's
  standard mode retries
  (a TooManyRequestsException is a throttling code and is resent after a
  backoff). Its errors carry the HTTP status, the error code and the
  service's message, never the response body.

A quota's `Value` is an `Optional[Float64]`; a quota the account holds no
entry for is answered as a NoSuchResourceException. Other Service Quotas
operations (listing, quota increase requests) are not generated. The package
reads no environment.

## Examples

Build a GetServiceQuota request. Nothing is sent; the request is plain data:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from aws_servicequotas.aws_servicequotas import ServiceQuotasGetServiceQuotaRequest
from aws_servicequotas.aws_servicequotas import build_get_service_quota_request

var input = ServiceQuotasGetServiceQuotaRequest(String("ec2"), String("L-1216C47A"))
var req = build_get_service_quota_request(input)
assert_equal(req.method, "POST")
assert_equal(req.uri, "/")
assert_equal(
    req.header(String("X-Amz-Target")),
    "ServiceQuotasV20190624.GetServiceQuota",
)
assert_equal(req.header(String("Content-Type")), "application/x-amz-json-1.1")
assert_equal(req.body_text(), '{"ServiceCode":"ec2","QuotaCode":"L-1216C47A"}')
```

Decode a GetServiceQuota answer, and read an error with aws_core's
`aws_json_error_info` and the modeled error shape:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from aws_core import AwsResponse, aws_json_error_info
from aws_servicequotas.aws_servicequotas import ServiceQuotasNoSuchResourceException
from aws_servicequotas.aws_servicequotas import parse_get_service_quota_response
from json import parse_json_value

var out = parse_get_service_quota_response(
    AwsResponse.of_text(
        200,
        String('{"Quota":{"ServiceCode":"ec2","QuotaCode":"L-1216C47A","Value":256.0}}'),
    )
)
assert_equal(out.quota.value().value.value(), 256.0)

var resp = AwsResponse.of_text(
    400,
    String('{"__type":"NoSuchResourceException","Message":"The requested resource does not exist."}'),
)
var info = aws_json_error_info(resp)
assert_equal(info.code, "NoSuchResourceException")
var err = ServiceQuotasNoSuchResourceException.from_aws_json(parse_json_value(resp.body_text()))
assert_equal(err.message.value(), "The requested resource does not exist.")
```

Read a quota through the client, here over a scripted connector with no
socket. Each call takes the caller's runtime type and its reactor (here a
`BlockingRuntime` the example builds):

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import AwsCredential, StaticCredsSource
from aws_servicequotas.aws_servicequotas import ServiceQuotasClient
from aws_servicequotas.aws_servicequotas import ServiceQuotasEndpointConfig
from aws_servicequotas.aws_servicequotas import ServiceQuotasGetServiceQuotaRequest
from http_client.client import HttpClientConfig
from http_core.transport.scripted import ScriptedConnector, ScriptedStream


def _script() -> List[UInt8]:
    var body = String('{"Quota":{"QuotaCode":"L-1216C47A","Value":256.0}}')
    var text = (
        String("HTTP/1.1 200 OK\r\nContent-Type: application/x-amz-json-1.1\r\nContent-Length: ")
        + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n"
        + body
    )
    var out = List[UInt8]()
    out.extend(Span(text.as_bytes()))
    return out^


def _connector() raises -> ScriptedConnector:
    return ScriptedConnector.with_stream(ScriptedStream.from_read_script(_script()))


comptime Rt = BlockingRuntime[NoopSink]

var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
var config = ServiceQuotasEndpointConfig()
config.endpoint = Optional[String](String("http://127.0.0.1:4566"))
var client = ServiceQuotasClient[ScriptedConnector, StaticCredsSource](
    _connector,
    HttpClientConfig.defaults(),
    StaticCredsSource(
        AwsCredential(
            String("AKIDEXAMPLE"),
            String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"),
            String(""),
        )
    ),
    String("us-east-1"),
    config^,
)
var got = client.get_service_quota[Rt](
    ServiceQuotasGetServiceQuotaRequest(String("ec2"), String("L-1216C47A")),
    rt.reactor(),
)
assert_equal(got.quota.value().value.value(), 256.0)
```

Resolve the endpoint a call goes to:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from aws_servicequotas.aws_servicequotas import ServiceQuotasEndpointConfig
from aws_servicequotas.aws_servicequotas import ServiceQuotasGetServiceQuotaRequest
from aws_servicequotas.aws_servicequotas import aws_servicequotas_endpoint_rules
from aws_servicequotas.aws_servicequotas import resolve_get_service_quota_endpoint

var resolved = resolve_get_service_quota_endpoint(
    aws_servicequotas_endpoint_rules(),
    ServiceQuotasEndpointConfig(String("us-west-2")),
    ServiceQuotasGetServiceQuotaRequest(String("ec2"), String("L-1216C47A")),
)
assert_equal(resolved.url, "https://servicequotas.us-west-2.amazonaws.com")
```
