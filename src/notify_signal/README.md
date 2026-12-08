# `notify_signal`

## Responsibility

How the notification service tells open browsers that a person's inbox changed, through the
environment's relay
([docs/design/environment_relay.md](https://github.com/komira-ai/komira/blob/main/docs/design/environment_relay.md),
sections 3 and 6.2). After a publish or a transition (read, acknowledge, resolve, retire) has
committed, the service calls `inbox_stale(people)` with every person whose inbox that change
touched, and each distinct person gets one stale signal on their inbox share:

| What | Value |
|---|---|
| the share | `<app>/inbox/<segment>`, from `inbox_share(app, sub)`, e.g. `notifications/inbox/u-7f3a` |
| the publish | `POST /v1/publish` `{"share":"notifications/inbox/u-7f3a","ref":"inbox"}` |
| the frame a browser gets | `{"type":"stale","share":"notifications/inbox/u-7f3a","ref":"inbox"}` |

The signal carries no notification: no id, kind, title or body. A browser that receives it marks its
inbox views stale and refetches them from the service's API, which is the record. The port takes
people, not a notification, so nothing of a notification can reach the relay through it.

- `share`: `inbox_share`, `inbox_segment` and `inbox_signal`. A sub that is a share segment (1 to
  64 bytes of ALPHA, DIGIT, `.`, `_`, `~`, `-`) and does not start with `~` is its own segment;
  any other sub is `~` and the first 62 hex digits of its SHA-256, so every person has one share,
  and two people share one only through a collision of 248 bits of SHA-256. The service names the share it grants a browser with the same
  function.
- `port`: `InboxSignal`, the port; `SignalReport` (`people`, `signalled`, `sockets`, `failed`,
  `failure`); `distinct_people`; `RecordingInboxSignal`, which sends nothing and keeps each call,
  for the tests of a service built on the port.
- `relay_signal`: `RelayInboxSignal[C, T, K]`, the port over `relay_sdk`'s `RelayClient`, with the
  service's app name (the client id of its `RelayClient`).

`inbox_stale` never raises: a signal only tells a browser to refetch sooner, so a relay that is
down never fails the publish or transition that called it. A person whose sub cannot be read is
failed alone; the first call the relay fails ends the round, and the people after it are failed
without a call, so a relay that is down costs one call's deadline. Nothing is retried. Each call
with a failure writes one log line under `notify_signal`,
`notify_signal: <failed> of <people> inbox signals not sent: relay: <code>`, which holds no sub
and nothing of a notification; `failures_named()` and `last_failure()` show it.

What raises is the construction alone, `relay: bad_share` for an app name no share can start with:
the service's configuration, checked once at its boot. No pointer type appears in the public
surface.

## Examples

Every example below runs as a test when the package is built. None opens a socket.

A person's share, and the exact publish body of their signal:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from relay_sdk import publish_body
from notify_signal import inbox_segment, inbox_share, inbox_signal

var share = inbox_share("notifications", "u-7f3a")
assert_equal(share.value(), "notifications/inbox/u-7f3a")
assert_equal(publish_body(share, inbox_signal()), '{"share":"notifications/inbox/u-7f3a","ref":"inbox"}')
assert_true(inbox_segment("alice@example.test").startswith("~"))

var refused = String("")
try:
    _ = inbox_share("notifications", "")
except e:
    refused = String(e)
assert_equal(refused, "relay: bad_body")
```

A service written against the port, tested with the recording stand-in; the line a failed call
writes (`RelayInboxSignal` takes a live `RelayClient`, so its examples are the loopback tests):

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo module
from notify_signal import InboxSignal, RecordingInboxSignal, SignalReport, distinct_people, signal_failure_line


def after_publish[S: InboxSignal](mut signal: S, recipients: List[String]) -> SignalReport:
    return signal.inbox_stale(recipients)


def main() raises:
    var signal = RecordingInboxSignal()
    var recipients: List[String] = ["u-7f3a", "u-91c2", "u-7f3a"]
    var report = after_publish(signal, recipients)
    assert_true(report.ok())
    assert_equal(report.people, 2)
    assert_equal(len(signal.calls[0]), 2)

    signal.failure = String("relay: unreachable")
    var down = after_publish(signal, recipients)
    assert_equal(down.failed, 2)
    assert_equal(down.failure, "relay: unreachable")
    assert_equal(signal_failure_line(down), "notify_signal: 2 of 2 inbox signals not sent: relay: unreachable")
    assert_equal(len(distinct_people(recipients)), 2)
```
