# =============================================================================
# notify_signal/relay_signal.mojo -- `RelayInboxSignal`: the `InboxSignal`
#   port over `relay_sdk`'s `RelayClient`.
# =============================================================================
#
# For each distinct person, in order, one `publish` of `inbox_signal()` to
# `inbox_share(app, sub)` at the relay's admin listener, with the service's
# service token (`POST /v1/publish`, `{"share":"<app>/inbox/<segment>",
# "ref":"inbox"}`). `app` is the service's registered app name, the client id
# its `RelayClient` was made with: the relay refuses a share outside the
# calling app's own (`share_forbidden`).
#
# WHAT A FAILURE DOES. Nothing raises out of `inbox_stale` (port.mojo).
#
#   - A person whose sub cannot be read (`relay: bad_body`) is counted failed,
#     and the others are still signalled.
#   - The first call the relay fails (no service token, no answer, a refusal,
#     a reply that is not the relay's) ends the round: the remaining people
#     are counted failed and not tried, so a relay that is down costs one
#     call's deadline, not one per person. Nothing is retried; the next change
#     signals again, and a browser that missed a signal sees the change at its
#     next poll or reconnect.
#
# NAMED ONCE. A call with any failure writes exactly one log line, at error
# level under the tag `notify_signal`; a call without one writes none:
#
#   notify_signal: <failed> of <people> inbox signals not sent: relay: <code>
#
# The line holds counts and the first failure's code, never a person's sub or
# anything of a notification. The same line is kept as `last_failure()`, and
# `failures_named()` counts the lines written.
# =============================================================================

import log as log
from log import ArgStr

from http_auth import AuthClock
from http_core.transport.io_stream import Connector
from oauth import TokenEndpointTransport
from relay import is_app_name
from relay_sdk import RelayClient, ShareId, Signal

from .port import InboxSignal, SignalReport, distinct_people
from .share import inbox_share, inbox_signal


def signal_failure_line(report: SignalReport) -> String:
    """The log line of a report with a failure (the file header)."""
    return (
        String("notify_signal: ")
        + String(report.failed)
        + " of "
        + String(report.people)
        + " inbox signals not sent: "
        + report.failure
    )


struct RelayInboxSignal[C: Connector, T: TokenEndpointTransport, K: AuthClock](InboxSignal):
    """The port over the relay (the file header).

    - `C`, `T`, `K`: the parameters of the `RelayClient` it publishes with."""

    var _relay: RelayClient[Self.C, Self.T, Self.K]
    var _app: String
    var _signal: Signal
    var _failures_named: Int
    var _last_failure: String

    def __init__(out self, var relay: RelayClient[Self.C, Self.T, Self.K], app: String) raises:
        """Raises `relay: bad_share` for an app name outside
        `[a-z][a-z0-9-]{0,62}`: no share of it could exist. That is the
        service's configuration, checked once at its boot."""
        if not is_app_name(app):
            raise Error("relay: bad_share")
        self._relay = relay^
        self._app = app.copy()
        self._signal = inbox_signal()
        self._failures_named = 0
        self._last_failure = String()

    def inbox_stale(mut self, people: List[String]) -> SignalReport:
        var asked = distinct_people(people)
        var report = SignalReport(len(asked), 0, 0, 0, String())
        for i in range(len(asked)):
            var share = Optional[ShareId]()
            try:
                share = Optional[ShareId](inbox_share(self._app, asked[i]))
            except e:
                report.failed += 1
                if report.failure.byte_length() == 0:
                    report.failure = String(e)
                continue
            try:
                report.sockets += self._relay.publish(share.value(), self._signal)
                report.signalled += 1
            except e:
                report.failed += len(asked) - i
                if report.failure.byte_length() == 0:
                    report.failure = String(e)
                break
        if report.failed > 0:
            var line = signal_failure_line(report)
            log.error["{}", "notify_signal"](ArgStr(line.copy()))
            self._failures_named += 1
            self._last_failure = line^
        return report^

    def failures_named(self) -> Int:
        """How many failure lines this port has written."""
        return self._failures_named

    def last_failure(self) -> String:
        """The last failure line written, empty when none."""
        return self._last_failure.copy()
