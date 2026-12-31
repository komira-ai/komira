# `notify_client`

## Responsibility

The producer's side of the notification service (its design, `docs/design/notification_service.md`,
is proposed in komira-ai/komira#2311): an app publishes
and resolves its notifications, and keys a condition that recurs so the service tells a person once per
occurrence or once per time bucket.

- **Publish and resolve as an app.** `NotifyClient.publish` POSTs a `Notice` to `/v1/notifications`
  with the app's access token, which oauth's `ClientCredentialSource` gets from the issuer by the
  client-credentials grant (`HttpTokenTransport` is its transport over `http_client`). `resolve`
  publishes the same notice with `resolve: true`, and the service resolves the notification of its
  dedupe key.
- **Never raising into the caller.** `publish` and `resolve` do not raise. A token that could not be
  had, a call that got no answer and an answer that refused the call are each a FAILED
  `NotifyOutcome`, and nothing is retried: the next publish of the same key is the retry, and the
  service's key makes a repeat harmless.
- **Naming a failure once.** Each FAILED call writes exactly one line at error level under the tag
  `notify_client` (`notify_client: publish of kind <kind>, key <key>, failed: <detail>`), the failure
  verbatim and never the notice's title or body; a success writes none. `failures_named()` and
  `last_failure()` show what was written.
- **The time bucket.** `service_event_bucket(now_us)` is `floor(now_us / 300 s)`, a floor for negative
  times too, and `bucketed_dedupe_key` puts it last in the key: at most one notification per instance
  per bucket, held by the service's key across the producer's restarts and replicas. A condition that
  straddles a grid line is told twice; the bound is one per bucket.
- **The key builders.** `dedupe_key(kind, parts)` is `<kind>:<part>:...` and refuses a kind that is not
  `[a-z][a-z0-9_]{0,62}`, an empty part, a part holding `:`, a byte outside printable ASCII and a key
  over 200 bytes, so a producer's mistake is its own error at once.

- **The caller's runtime.** The package starts no runtime and names none. `publish` and `resolve`
  drive their request on the reactor their caller passes in; a synchronous caller passes the reactor
  of the `BlockingRuntime` its program built. oauth's token transport takes no reactor per call, so
  `HttpTokenTransport` is given its reactor once, when its caller builds it.

Not here: an app's kinds (each producer declares its own), the service itself, push and mail, and
reading a person's inbox.

## API

Everything is exported from `notify_client`:

- `SERVICE_EVENT_WINDOW_US`, `service_event_bucket(now_us: Int64) -> Int64`
- `dedupe_key(kind, parts) raises -> String`, `bucketed_dedupe_key(kind, parts, now_us) raises -> String`,
  `check_kind(kind) raises`, `DEDUPE_KEY_MAX_BYTES`, `KIND_MAX_BYTES`
- `Notice(kind, title, *, severity=, body=, source_ref=, link=, dedupe_key=, recipients=)`,
  `NotifyPerson(iss, sub)`, `SEVERITY_INFO`, `SEVERITY_WARNING`, `SEVERITY_ERROR`, `SEVERITY_CRITICAL`,
  `notice_json(notice, resolve) -> String`
- `NotifyOutcome` (`kind`, `http_status`, `notification_id`, `code`, `detail`, `ok()`), the kinds
  `NOTIFY_CREATED`, `NOTIFY_REPEATED`, `NOTIFY_NO_RECIPIENTS`, `NOTIFY_RESOLVED`,
  `NOTIFY_NOTHING_LIVE`, `NOTIFY_FAILED`, `notify_outcome_name(kind)`,
  `read_notify_reply(status, body, resolve) -> NotifyOutcome`
- `NotifyClient[C: Connector, T: TokenEndpointTransport](http, tokens, endpoint) raises`, its
  `publish[RT: Runtime](notice, now_us, reactor) -> NotifyOutcome`,
  `resolve[RT: Runtime](notice, now_us, reactor) -> NotifyOutcome` (`reactor` is the caller's
  `Reactor[RT.Sink]`), `failures_named()`, `last_failure()`, `tokens()` and `endpoint()`
- `NotifyEndpoint.https(host, port) raises`, `NotifyEndpoint.loopback_plaintext(port) raises`,
  `url() raises`
- `HttpTokenTransport[RT: Runtime, C: Connector](http, reactor)` (`reactor` is a `Reactor[RT.Sink]`
  its caller builds) and its `post_form(url, form) raises`
- `failure_line(verb, notice, detail) -> String`, `NOTIFY_PATH`, `JSON_CONTENT_TYPE`,
  `FORM_CONTENT_TYPE`, `LOOPBACK_HOST`

## Examples

Every example below runs as a test when the package is built. None opens a connection: the last one
drives the client over `http_core`'s scripted connector.

The bucket is a floor, and a key ends with it:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from notify_client import SERVICE_EVENT_WINDOW_US, bucketed_dedupe_key, dedupe_key, service_event_bucket


def main() raises:
    assert_equal(service_event_bucket(SERVICE_EVENT_WINDOW_US * 4 + 5), Int64(4))
    assert_equal(service_event_bucket(Int64(-1)), Int64(-1))
    var job: List[String] = [String("j-1")]
    assert_equal(
        bucketed_dedupe_key("service_crashloop", job, SERVICE_EVENT_WINDOW_US * 4),
        "service_crashloop:j-1:4",
    )
    var review: List[String] = [String("r-7"), String("person-2")]
    assert_equal(dedupe_key("review_pending", review), "review_pending:r-7:person-2")

    var colon: List[String] = [String("a:b")]
    var refused = String()
    try:
        _ = dedupe_key("job_failed", colon)
    except e:
        refused = String(e)
    assert_equal(refused, "notify_client: key part 0 holds a ':'")
```

A notice's body leaves out what it does not name, and an answer is read to an outcome that never
raises:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from notify_client import (
    NOTIFY_CREATED,
    NOTIFY_FAILED,
    Notice,
    notice_json,
    read_notify_reply,
)


def main() raises:
    var n = Notice("job_failed", "A job failed", dedupe_key=String("job_failed:j-1"))
    assert_equal(notice_json(n, False), '{"kind":"job_failed","title":"A job failed","dedupeKey":"job_failed:j-1"}')

    var created = List[UInt8]()
    created.extend(Span(String('{"notification":{"id":"env-1.n.1"},"created":true}').as_bytes()))
    var o = read_notify_reply(201, created, False)
    assert_equal(o.kind, NOTIFY_CREATED)
    assert_equal(o.notification_id, "env-1.n.1")

    var unknown = List[UInt8]()
    unknown.extend(Span(String('{"code":"unknown_kind","message":"the kind is not declared"}').as_bytes()))
    var f = read_notify_reply(422, unknown, False)
    assert_equal(f.kind, NOTIFY_FAILED)
    assert_equal(f.detail, "HTTP 422 unknown_kind: the kind is not declared")
```

A client publishes with the app's token, on the reactor of the runtime its caller built; a token
endpoint that cannot be reached is a FAILED outcome, named in one line, and the call returns:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from std.memory import ArcPointer
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from encoding import base64_url_decode_nopad
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from jose import JwsSigner
from oauth import ClientCredentialSource
from secret_store import SecretValue
from notify_client import HttpTokenTransport, Notice, NotifyClient, NotifyEndpoint, NOTIFY_FAILED


def main() raises:
    comptime RT = BlockingRuntime[NoopSink]
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    var unreachable = ScriptedConnector()
    unreachable.arm_connect_error(111)
    var key = base64_url_decode_nopad("jpsQnnGQmL-YBIffH1136cspYG6-0iY7X1fCE9-E9LI")
    var tokens = ClientCredentialSource[HttpTokenTransport[RT, ScriptedConnector]](
        HttpTokenTransport[RT, ScriptedConnector](
            HttpClient[ScriptedConnector].with_defaults(unreachable^),
            # The transport's own reactor: the mock backend, as the connector is scripted.
            Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK),
        ),
        JwsSigner.es256(SecretValue(Span(key))),
        client_id="app-jobs",
        token_endpoint="https://issuer.example/token",
        assertion_audience="https://issuer.example",
        resource="https://notify.example",
        scope="",
    )
    var sent = ArcPointer[List[UInt8]](List[UInt8]())
    var service = ScriptedConnector.with_stream_tls(
        ScriptedStream.from_read_script_with_capture(List[UInt8](), sent)
    )
    var client = NotifyClient[ScriptedConnector, HttpTokenTransport[RT, ScriptedConnector]](
        HttpClient[ScriptedConnector].with_defaults(service^),
        tokens^,
        NotifyEndpoint.https("notify.example.com", 443),
    )
    ref reactor = rt.reactor()
    var outcome = client.publish[RT](Notice("job_failed", "A job failed"), 1_793_491_200_000_000, reactor)
    assert_equal(outcome.kind, NOTIFY_FAILED)
    assert_equal(client.failures_named(), 1)
    assert_equal(
        client.last_failure(),
        "notify_client: publish of kind job_failed, key none, failed:"
        " no access token: OAuthError: the token request failed",
    )
    assert_equal(len(sent[]), 0)
```

A notice can name its recipients and its severity; a resolve's answer, the outcome names, the
endpoint and the failure line:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from notify_client import (
    DEDUPE_KEY_MAX_BYTES,
    FORM_CONTENT_TYPE,
    JSON_CONTENT_TYPE,
    KIND_MAX_BYTES,
    LOOPBACK_HOST,
    NOTIFY_NO_RECIPIENTS,
    NOTIFY_NOTHING_LIVE,
    NOTIFY_PATH,
    NOTIFY_REPEATED,
    NOTIFY_RESOLVED,
    SEVERITY_CRITICAL,
    SEVERITY_ERROR,
    SEVERITY_INFO,
    SEVERITY_WARNING,
    Notice,
    NotifyEndpoint,
    NotifyOutcome,
    NotifyPerson,
    check_kind,
    failure_line,
    notice_json,
    notify_outcome_name,
    read_notify_reply,
)


def main() raises:
    check_kind("review_pending")
    var reviewers: List[NotifyPerson] = [NotifyPerson("https://issuer.example", "person-2")]
    var pending = Notice(
        "review_pending",
        "A review is waiting for you",
        severity=String(SEVERITY_INFO),
        dedupe_key=String("review_pending:r-7"),
        recipients=reviewers^,
    )
    assert_equal(
        notice_json(pending, True),
        '{"kind":"review_pending","severity":"info","title":"A review is waiting for you",'
        + '"dedupeKey":"review_pending:r-7","recipients":[{"iss":"https://issuer.example","sub":"person-2"}],'
        + '"resolve":true}',
    )

    var resolved = List[UInt8]()
    resolved.extend(Span(String('{"notification":{"id":"env-1.n.4","state":"resolved"}}').as_bytes()))
    var r = read_notify_reply(200, resolved, True)
    assert_equal(r.kind, NOTIFY_RESOLVED)
    assert_true(r.ok())
    assert_equal(notify_outcome_name(r.kind), "resolved")
    assert_equal(notify_outcome_name(NOTIFY_REPEATED), "repeated")
    assert_equal(notify_outcome_name(NOTIFY_NO_RECIPIENTS), "no_recipients")
    assert_equal(notify_outcome_name(NOTIFY_NOTHING_LIVE), "nothing_live")
    assert_false(NotifyOutcome.failed(503, String("store_unavailable"), String("HTTP 503")).ok())
    assert_equal(
        failure_line("resolve", pending, "HTTP 503 store_unavailable"),
        "notify_client: resolve of kind review_pending, key review_pending:r-7, failed: HTTP 503 store_unavailable",
    )

    var fake = NotifyEndpoint.loopback_plaintext(8123)
    assert_equal(fake.host, LOOPBACK_HOST)
    assert_equal(fake.url().authority(), "127.0.0.1:8123")
    assert_equal(NOTIFY_PATH, "/v1/notifications")
    assert_equal(JSON_CONTENT_TYPE, "application/json; charset=utf-8")
    assert_equal(FORM_CONTENT_TYPE, "application/x-www-form-urlencoded")
    assert_equal(DEDUPE_KEY_MAX_BYTES, 200)
    assert_equal(KIND_MAX_BYTES, 63)
    assert_equal(SEVERITY_WARNING, "warning")
    assert_equal(SEVERITY_ERROR, "error")
    assert_equal(SEVERITY_CRITICAL, "critical")
```
