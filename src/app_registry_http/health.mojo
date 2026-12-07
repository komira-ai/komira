# =============================================================================
# app_registry_http/health.mojo -- `HealthBoard`, the health each app last
#   reported, as List and Get show it.
# =============================================================================
#
# An app pushes its own state with Report health: `up`, `degraded` or `down`
# (docs/design/app_integration_framework.md, "Health"). The board keeps, per
# app name, the state and the time it changed to it (`since`): a report of
# the state the app is already in keeps `since`. An app that never reported
# is `unknown`, since the board started.
#
# The board is in memory: a restart forgets what was reported, and every app
# is `unknown` again until its next report. The design keeps health in the
# registry's store so a new poller carries on; that store and the poller are
# not built yet, and the reply's shape does not change when they are.
# =============================================================================

comptime HEALTH_UNKNOWN: StaticString = "unknown"


@fieldwise_init
struct Health(Copyable, Movable):
    """An app's health: its state and the time it changed to it
    (microseconds since the epoch)."""

    var state: String
    var since_us: Int64


@fieldwise_init
struct _Entry(Copyable, Movable):
    var name: String
    var health: Health


struct HealthBoard(Movable):
    """The health each app last reported (see the module header)."""

    var _entries: List[_Entry]
    var _started_us: Int64

    def __init__(out self, started_us: Int64):
        self._entries = List[_Entry]()
        self._started_us = started_us

    def _find(self, name: String) -> Int:
        for i in range(len(self._entries)):
            if self._entries[i].name == name:
                return i
        return -1

    def report(mut self, name: String, var state: String, now_us: Int64):
        """Record a report: a new state from `now_us`, or the same state
        with its `since` kept."""
        var at = self._find(name)
        if at < 0:
            self._entries.append(_Entry(name=name.copy(), health=Health(state=state^, since_us=now_us)))
        elif self._entries[at].health.state != state:
            self._entries[at].health = Health(state=state^, since_us=now_us)

    def health_of(self, name: String) -> Health:
        """The app's health; `unknown` since the board started when it never
        reported."""
        var at = self._find(name)
        if at < 0:
            return Health(state=String(HEALTH_UNKNOWN), since_us=self._started_us)
        return self._entries[at].health.copy()
