# =============================================================================
# hostkeeper_hook/timing.mojo -- the bounds a hook's waits are built from,
# in seconds. A hook holds its declared step timeouts to them, so that the
# updater never kills a step in the middle of a wait.
# =============================================================================

comptime POLL_SECS: UInt64 = 10
"""The time between two looks at the host while a step waits for it to hold
no lease."""

comptime PREPARE_MARGIN_SECS: UInt64 = 60
"""How much longer than the drain wait the declared `prepare` timeout must
be: the version check, the cordon calls and the record writes happen around
the wait."""

comptime START_WAIT_SECS: UInt64 = 120
"""How long a started unit has to become active."""

comptime CUTOVER_MARGIN_SECS: UInt64 = 60
"""The margin `cutover` keeps between the end of its wait for the stop and
the declared timeout, besides the start wait."""

comptime VERIFY_MARGIN_SECS: UInt64 = 15
"""The margin `verify` keeps between the end of its wait and the declared
timeout."""

comptime ROLLBACK_MARGIN_SECS: UInt64 = 60
"""The margin `rollback` keeps between the end of its waits and the declared
timeout."""
