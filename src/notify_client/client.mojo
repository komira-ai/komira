# =============================================================================
# notify_client/client.mojo -- `NotifyClient`: publish and resolve as an app,
#   never raising into the caller, naming each failure once.
# =============================================================================
#
#   POST <endpoint>/v1/notifications
#   Authorization: Bearer <the app's access token>
#   Content-Type: application/json; charset=utf-8
#   <notice.mojo's body>
#
# THE APP'S TOKEN. The app proves which app it is with an access token from
# its OIDC issuer's client-credentials grant (oauth's `ClientCredentialSource`,
# authenticating with the app's `private_key_jwt` key), whose `roles` claim
# holds `publisher` for the app. The client asks the source for the token on
# every call, at the call's own time, and the source serves its held token
# until 60 seconds before it expires. `HttpTokenTransport` is the source's
# transport over http_client.
#
# THE RUNTIME IS THE CALLER'S. The package starts no runtime and names none
# (docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime"). `publish[RT]` and `resolve[RT]` drive their request on the
# reactor the caller passes in, `Reactor[RT.Sink]`, on the calling thread:
# a synchronous caller passes the reactor of the `BlockingRuntime` its
# program built. oauth's `TokenEndpointTransport.post_form(url, form)` takes
# no reactor, so `HttpTokenTransport[RT, C]` is given its reactor once, when
# the caller builds it, and drives the token request on that one.
#
# NEVER RAISING. A notification is never worth failing the caller's own work
# (a restart that landed, a job that ended), so `publish` and `resolve` do not
# raise: a token that could not be had, a call that got no answer and an
# answer that refused the call are each a FAILED outcome. Nothing is retried:
# the caller's next publish of the same condition, with the same key, is the
# retry, and the service's key makes a repeat harmless.
#
# NAMED ONCE. Each FAILED call writes exactly one log line, at error level
# under the tag `notify_client`, and a call that succeeded writes none:
#
#   notify_client: publish of kind <kind>, key <key or "none">, failed: <detail>
#
# where `<detail>` is the failure verbatim (a control byte, a newline in a
# service's message among them, replaced by `?` so the line stays one line):
# `no access token: <the token
# source's error>`, `no answer: <http_client's error>`, or the service's
# `HTTP <status> <code>: <message>`. The line holds the kind, the key and the
# failure, never the notice's title or body. The same line is kept as
# `last_failure()`, and `failures_named()` counts the lines written, so a
# caller and a test can see a failure was named.
#
# THE ENDPOINT. `NotifyEndpoint.https(host, port)` is the service over TLS.
# `NotifyEndpoint.loopback_plaintext(port)` is plain http to 127.0.0.1, for a
# fake service in a test: the bearer token is sent in clear, so the host is
# fixed to the loopback address, and `url` refuses a plaintext endpoint for
# any other host however it was built. The connector given to `HttpClient`
# follows the scheme (http_client refuses an https URL over a plaintext
# connector and an http one over a TLS connector). The deadline of a call is
# the `HttpClient`'s, which the caller configures.
#
# What raises is the construction alone (a host or port refused, a plaintext
# endpoint for another host): that is the producer's configuration, checked
# once at its boot.
# =============================================================================

import log as log
from log import ArgStr

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from http_client.body import BytesBody
from http_client.client import HttpClient, build_request_with_body
from http_client.header_map import HeaderMap
from http_client.url import Url
from http_core.codec.types import HttpMethod
from http_core.transport.io_stream import Connector
from oauth import ClientCredentialSource, TokenEndpointReply, TokenEndpointTransport

from .notice import Notice, notice_json
from .outcome import NOTIFY_FAILED, NotifyOutcome, read_notify_reply


comptime NOTIFY_PATH: String = "/v1/notifications"
comptime JSON_CONTENT_TYPE: String = "application/json; charset=utf-8"
comptime FORM_CONTENT_TYPE: String = "application/x-www-form-urlencoded"
comptime LOOPBACK_HOST: String = "127.0.0.1"
comptime _US_PER_S: Int64 = 1_000_000


def _check_host(host: String) raises:
    """A non-empty run of `[a-z0-9.-]`: the bearer token is sent to it, so a
    `/`, `@`, `:` or `#` must not be able to name another host."""
    var b = host.as_bytes()
    if len(b) == 0:
        raise Error("notify_client: the service host is empty")
    for i in range(len(b)):
        var c = b[i]
        var ok = (
            (c >= UInt8(ord("a")) and c <= UInt8(ord("z")))
            or (c >= UInt8(ord("0")) and c <= UInt8(ord("9")))
            or c == UInt8(ord("."))
            or c == UInt8(ord("-"))
        )
        if not ok:
            raise Error("notify_client: the service host holds a byte outside [a-z0-9.-]")


struct NotifyEndpoint(Copyable, Movable):
    """Where the notification service is (the file header)."""

    var host: String
    var port: UInt16
    var tls: Bool

    def __init__(out self, var host: String, port: UInt16, tls: Bool):
        self.host = host^
        self.port = port
        self.tls = tls

    @staticmethod
    def https(var host: String, port: UInt16) raises -> NotifyEndpoint:
        """The service over TLS. Refused unless the host is a non-empty run of
        `[a-z0-9.-]` and the port is not 0."""
        _check_host(host)
        if port == 0:
            raise Error("notify_client: the service port is 0")
        return NotifyEndpoint(host^, port, True)

    @staticmethod
    def loopback_plaintext(port: UInt16) raises -> NotifyEndpoint:
        """Plain http to 127.0.0.1:`port` (a fake service in a test)."""
        if port == 0:
            raise Error("notify_client: the service port is 0")
        return NotifyEndpoint(String(LOOPBACK_HOST), port, False)

    def url(self) raises -> Url:
        """The publish URL. A plaintext endpoint for any host but 127.0.0.1
        is refused."""
        if self.tls:
            return Url.https(self.host.copy(), self.port, String(NOTIFY_PATH))
        if self.host != String(LOOPBACK_HOST):
            raise Error(
                "notify_client: plain http is only for 127.0.0.1; the bearer"
                " token would cross the network in clear"
            )
        return Url.http(self.host.copy(), self.port, String(NOTIFY_PATH))


struct HttpTokenTransport[RT: Runtime, C: Connector](TokenEndpointTransport, Movable):
    """oauth's token-endpoint transport over http_client: POSTs the form to
    the token endpoint's URL and hands back the status and the body. Raises
    only when no answer came, the URL is malformed or the body is not UTF-8
    text; a refusal is an answer, which `ClientCredentialSource` reads.

    - `RT`: the caller's runtime, which names the reactor's sink.
    - `C`: the connector `HttpClient` dials.

    The request runs on `reactor`, which the caller builds and moves in
    (the file header): oauth's `post_form` takes no reactor."""

    var _http: HttpClient[Self.C]
    var _reactor: Reactor[Self.RT.Sink]

    def __init__(out self, var http: HttpClient[Self.C], var reactor: Reactor[Self.RT.Sink]):
        self._http = http^
        self._reactor = reactor^

    def post_form(mut self, url: String, form: String) raises -> TokenEndpointReply:
        var headers = HeaderMap()
        headers.append(String("Content-Type"), String(FORM_CONTENT_TYPE))
        headers.append(String("Accept"), String("application/json"))
        var req = build_request_with_body[BytesBody](
            HttpMethod.post(), Url.parse(url), headers^, BytesBody.from_str(form)
        )
        var resp = self._http.send_buffered[Self.RT, BytesBody](req^, self._reactor)
        var status = Int(resp.status)
        var bytes = resp.body.take_bytes()
        var text: String
        try:
            text = String(from_utf8=Span(bytes))
        except:
            raise Error("notify_client: the token endpoint's body is not UTF-8 text")
        return TokenEndpointReply(status, text^)


def _one_line(text: String) -> String:
    """`text` with every byte below 0x20 and 0x7F replaced by `?`."""
    var b = text.as_bytes()
    var out = List[UInt8](capacity=len(b))
    for i in range(len(b)):
        var c = b[i]
        if c < UInt8(0x20) or c == UInt8(0x7F):
            out.append(UInt8(ord("?")))
        else:
            out.append(c)
    # Only ASCII control bytes were replaced, each by an ASCII byte, so the
    # UTF-8 of `text` is kept.
    return String(unsafe_from_utf8=Span(out))


def failure_line(verb: String, notice: Notice, detail: String) -> String:
    """The one log line a failed call writes (the file header): a control
    byte in the kind, the key or the detail (a newline in a service's
    message) is replaced by `?`, so the failure is one line."""
    var key = String("none")
    if notice.dedupe_key:
        key = notice.dedupe_key.value().copy()
    return _one_line(
        String("notify_client: ") + verb + " of kind " + notice.kind
        + ", key " + key + ", failed: " + detail
    )


struct NotifyClient[C: Connector, T: TokenEndpointTransport](Movable):
    """Publishes and resolves an app's notifications (the file header).

    - `C`: the connector `HttpClient` dials (a TLS one for `https`, a
      plaintext one for `loopback_plaintext`).
    - `T`: the transport of the app's `ClientCredentialSource`
      (`HttpTokenTransport` in production).

    Each call runs on the reactor its caller passes in (the file header)."""

    var _http: HttpClient[Self.C]
    var _tokens: ClientCredentialSource[Self.T]
    var _endpoint: NotifyEndpoint
    var _failures: Int
    var _last_failure: String

    def __init__(
        out self,
        var http: HttpClient[Self.C],
        var tokens: ClientCredentialSource[Self.T],
        var endpoint: NotifyEndpoint,
    ) raises:
        """Raises when `endpoint.url()` refuses the endpoint, so a plaintext
        endpoint for a host other than 127.0.0.1 is refused at the
        producer's boot, not on each call."""
        _ = endpoint.url()
        self._http = http^
        self._tokens = tokens^
        self._endpoint = endpoint^
        self._failures = 0
        self._last_failure = String()

    def publish[RT: Runtime](
        mut self, notice: Notice, now_us: Int64, mut reactor: Reactor[RT.Sink]
    ) -> NotifyOutcome:
        """Publish `notice` at time `now_us` (microseconds since the epoch),
        the request driven on `reactor`, the caller's. Never raises; a
        failure is a FAILED outcome, named once. A negative `now_us` is such
        a failure: the token source refuses a time before the epoch."""
        return self._call[RT](String("publish"), notice, now_us, False, reactor)

    def resolve[RT: Runtime](
        mut self, notice: Notice, now_us: Int64, mut reactor: Reactor[RT.Sink]
    ) -> NotifyOutcome:
        """Resolve the notification of `notice`'s dedupe key: the notice
        published again with `resolve: true`, the request driven on
        `reactor`, the caller's. The service answers 400
        `resolve_needs_dedupe_key` to a notice with no key. Never raises; a
        failure is a FAILED outcome, named once."""
        return self._call[RT](String("resolve"), notice, now_us, True, reactor)

    def failures_named(self) -> Int:
        """How many failure lines this client has written."""
        return self._failures

    def last_failure(self) -> String:
        """The last failure line written, empty when there was none."""
        return self._last_failure.copy()

    def tokens(mut self) -> ref [self._tokens] ClientCredentialSource[Self.T]:
        """The app's token source."""
        return self._tokens

    def endpoint(self) -> NotifyEndpoint:
        return self._endpoint.copy()

    def _call[RT: Runtime](
        mut self,
        verb: String,
        notice: Notice,
        now_us: Int64,
        resolve: Bool,
        mut reactor: Reactor[RT.Sink],
    ) -> NotifyOutcome:
        var outcome = self._send[RT](notice, now_us, resolve, reactor)
        if outcome.kind == NOTIFY_FAILED:
            var line = failure_line(verb, notice, outcome.detail)
            log.error["{}", "notify_client"](ArgStr(line.copy()))
            self._failures += 1
            self._last_failure = line^
        return outcome^

    def _send[RT: Runtime](
        mut self, notice: Notice, now_us: Int64, resolve: Bool, mut reactor: Reactor[RT.Sink]
    ) -> NotifyOutcome:
        var bearer: String
        try:
            bearer = self._tokens.access_token(now_us // _US_PER_S)
        except e:
            return NotifyOutcome.failed(0, String(), String("no access token: ") + String(e))
        try:
            var headers = HeaderMap()
            headers.append(String("Content-Type"), String(JSON_CONTENT_TYPE))
            headers.append(String("Authorization"), String("Bearer ") + bearer)
            var req = build_request_with_body[BytesBody](
                HttpMethod.post(),
                self._endpoint.url(),
                headers^,
                BytesBody.from_str(notice_json(notice, resolve)),
            )
            var resp = self._http.send_buffered[RT, BytesBody](req^, reactor)
            return read_notify_reply(Int(resp.status), resp.body.take_bytes(), resolve)
        except e:
            return NotifyOutcome.failed(0, String(), String("no answer: ") + String(e))
