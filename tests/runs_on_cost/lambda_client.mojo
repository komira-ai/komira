# The AWS Lambda Runtime API, as aws_lambda_http's pump needs it: a
# LambdaInvocationTransport over http_client, for the every-place program.
#
# komira has no Runtime API client yet (aws_lambda_http's BUCK: a binary
# supplies the forwarding adapter), so this program carries the smallest one,
# and the program with every place compiled in pays for the HTTP client a
# Lambda build needs. The Runtime API address is a value the caller read from
# AWS_LAMBDA_RUNTIME_API; this file reads no environment.

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime

from aws_lambda_http.pump import LambdaInvocationTransport, LambdaInvokeEvent
from http_client.body import BytesBody, EmptyBody
from http_client.client import (
    HttpClient,
    build_get_request,
    build_request_with_body,
)
from http_client.header_map import HeaderMap
from http_client.url import Url
from http_core.codec.types import HTTP_METHOD_POST, HttpMethod
from http_core.transport.kernel_tcp import KernelTcpConnector
from json import write_json_string


# The Runtime API's version path segment, fixed by the API.
comptime _API_VERSION = "2018-06-01"

comptime _Rt = BlockingRuntime[NoopSink]
comptime _Client = HttpClient[KernelTcpConnector]


struct RuntimeApiTransport(LambdaInvocationTransport, Movable, Deinitable):
    """The four Runtime API calls over plain HTTP to `host:port`."""

    var _base: String

    def __init__(out self, api_address: String):
        self._base = (
            String("http://") + api_address + "/" + _API_VERSION + "/runtime"
        )

    def next_invocation(mut self) raises -> LambdaInvokeEvent:
        var req = build_get_request(
            Url.parse(self._base + "/invocation/next"), HeaderMap()
        )
        # 0: http_client's default deadline, 600 s. A poll that waits longer
        # raises and ends the pump; the program is built, never run.
        var client = _Client.with_request_timeout_us(
            KernelTcpConnector(_placeholder=UInt8(0)), 0
        )
        var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        var resp = client.send_buffered[_Rt, EmptyBody](req^, reactor)
        if Int(resp.status) != 200:
            raise Error(
                String("runtime api: next invocation answered ")
                + String(Int(resp.status))
            )
        var id = resp.headers.get(String("Lambda-Runtime-Aws-Request-Id"))
        if not id:
            raise Error(
                "runtime api: next invocation has no"
                " Lambda-Runtime-Aws-Request-Id"
            )
        var body = resp.body.take_bytes()
        return LambdaInvokeEvent(id.value(), String(unsafe_from_utf8=Span(body)))

    def respond_ok(mut self, request_id: String, payload: String) raises:
        self._post(
            String("/invocation/") + request_id + "/response", payload
        )

    def report_error(mut self, request_id: String, message: String) raises:
        self._post(
            String("/invocation/") + request_id + "/error", _error_json(message)
        )

    def report_init_error(mut self, message: String) raises:
        self._post(String("/init/error"), _error_json(message))

    def _post(mut self, path: String, body: String) raises:
        var headers = HeaderMap()
        headers.append(String("Content-Type"), String("application/json"))
        var bytes = List[UInt8]()
        for b in body.as_bytes():
            bytes.append(b)
        var req = build_request_with_body[BytesBody](
            HttpMethod(code=HTTP_METHOD_POST),
            Url.parse(self._base + path),
            headers^,
            BytesBody.from_bytes(bytes^),
        )
        var client = _Client.with_request_timeout_us(
            KernelTcpConnector(_placeholder=UInt8(0)), 0
        )
        var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        var resp = client.send_buffered[_Rt, BytesBody](req^, reactor)
        if Int(resp.status) != 202:
            raise Error(
                String("runtime api: POST ")
                + path
                + " answered "
                + String(Int(resp.status))
            )


def _error_json(message: String) -> String:
    """The Runtime API's error document, the message written as a JSON
    string."""
    var buf = List[UInt8]()
    for b in String('{"errorType":"Runtime.Error","errorMessage":').as_bytes():
        buf.append(b)
    write_json_string(buf, message)
    buf.append(UInt8(ord("}")))
    return String(unsafe_from_utf8=Span(buf))
