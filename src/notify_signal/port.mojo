# =============================================================================
# notify_signal/port.mojo -- `InboxSignal`, the port the notification service
#   tells open browsers through, its `SignalReport`, and `RecordingInboxSignal`,
#   the stand-in a service's own tests run with.
# =============================================================================
#
# THE CALL. After a publish, or a transition (read, acknowledge, resolve,
# retire), has committed, the service calls `inbox_stale(people)` with every
# person whose inbox that change touched: the recipients of a new
# notification, or the people holding an inbox row of the one that changed.
# Each distinct person gets one stale signal on their inbox share
# (share.mojo); nobody else gets one. A person named twice is signalled once,
# in the order of their first appearance.
#
# NEVER RAISING. A signal only tells a browser to refetch sooner; the inbox
# API is the record, and a browser that missed one sees the change at its next
# poll or reconnect. So `inbox_stale` never raises and never fails the
# publish or transition that called it: what went wrong is in the report.
#
# The port takes people, not a notification: there is no argument through
# which a notification's id, kind, title or body could reach the relay.
# =============================================================================

from std.collections import Set


@fieldwise_init
struct SignalReport(Copyable, Movable, Writable):
    """What one `inbox_stale` call came to.

    - `people`: the distinct people asked for.
    - `signalled`: of those, the people whose signal the relay accepted.
    - `sockets`: the open sockets the relay queued those signals for, summed
      (a count, not an acknowledgement; 0 when nobody had a browser open).
    - `failed`: the people with no signal sent: refused before the call,
      refused by the relay, or not tried after the relay failed a call.
      `people == signalled + failed`.
    - `failure`: the first failure as `relay: <code>`, empty when none."""

    var people: Int
    var signalled: Int
    var sockets: Int
    var failed: Int
    var failure: String

    @staticmethod
    def empty() -> SignalReport:
        return SignalReport(0, 0, 0, 0, String())

    def ok(self) -> Bool:
        """True when every person asked for was signalled."""
        return self.failed == 0

    def write_to[W: Writer](self, mut writer: W):
        writer.write(
            "people=", self.people, " signalled=", self.signalled, " sockets=", self.sockets, " failed=", self.failed
        )
        if self.failure.byte_length() > 0:
            writer.write(" failure=", self.failure)


trait InboxSignal(Movable):
    """The service's one way to tell open browsers that inboxes changed (the
    file header). A conformer never raises out of `inbox_stale`."""

    def inbox_stale(mut self, people: List[String]) -> SignalReport:
        """Send one stale signal to the inbox share of each distinct person in
        `people`, and to no one else. Never raises."""
        ...


def distinct_people(people: List[String]) -> List[String]:
    """`people` with each repeat after the first left out, in order."""
    var seen = Set[String]()
    var out = List[String]()
    for p in people:
        if p not in seen:
            seen.add(p)
            out.append(p)
    return out^


struct RecordingInboxSignal(InboxSignal):
    """An `InboxSignal` that sends nothing and keeps each call's distinct
    people, for the tests of a service built on the port. Set `failure` (a
    `relay: <code>`) to have every later call report all its people failed
    with it, as a relay outage does."""

    var calls: List[List[String]]
    var failure: String

    def __init__(out self):
        self.calls = List[List[String]]()
        self.failure = String()

    def inbox_stale(mut self, people: List[String]) -> SignalReport:
        var asked = distinct_people(people)
        var n = len(asked)
        self.calls.append(asked^)
        if self.failure.byte_length() > 0 and n > 0:
            return SignalReport(n, 0, 0, n, self.failure.copy())
        return SignalReport(n, n, 0, 0, String())
